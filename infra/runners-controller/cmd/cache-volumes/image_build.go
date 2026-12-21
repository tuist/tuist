package main

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"time"

	cachevolumes "github.com/tuist/tuist/infra/runner-cache"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
)

// imageBuildLabel marks the Pods of account image builds (Tuist.Images.Builds)
// in the builds namespace.
const imageBuildLabel = "account-image-builder"

// imageBuildUID owns the volume: root BuildKit in the build's VM writes it.
const imageBuildUID = 0

type imageBuildRequest struct {
	PodName string `json:"pod_name"`
	PodUID  string `json:"pod_uid"`
}

// serveImageBuild answers a Dockerfile build's request for its account's
// BuildKit state: a custom volume its VM loop-mounts itself (MountGuest). The
// server decides the account from the build the Pod runs; the build only asks.
// Any refusal leaves BuildKit on the Pod's ephemeral storage.
func (a *agent) serveImageBuild(w http.ResponseWriter, r *http.Request) {
	asked := time.Now()
	var input imageBuildRequest
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&input); err != nil {
		http.Error(w, "invalid request", http.StatusBadRequest)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
	defer cancel()
	if !a.imageBuildPod(ctx, r, input.PodName, input.PodUID) {
		http.Error(w, "unavailable", http.StatusForbidden)
		return
	}
	if a.requests != nil {
		select {
		case a.requests <- struct{}{}:
			defer func() { <-a.requests }()
		default:
			http.Error(w, "unavailable", http.StatusServiceUnavailable)
			return
		}
	}
	body, _ := json.Marshal(map[string]any{"pod_name": input.PodName, "pod_uid": input.PodUID, "node_name": a.node, "architecture": "amd64", "uid": imageBuildUID, "max_volume_bytes": a.maxVolumeBytes})
	var identity cachevolumes.Identity
	err := a.allocate(ctx, a.serverURL("/image-build"), input.PodUID, asked, body, &identity)
	if errors.Is(err, cachevolumes.ErrCapacity) {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	if err != nil {
		http.Error(w, "unavailable", http.StatusForbidden)
		return
	}
	identity.Mount = cachevolumes.MountGuest
	warm, err := a.store.Acquire(ctx, identity, input.PodName, input.PodUID)
	// A build that started empty or timed out fetches the saved version in the
	// background for the account's next build on this host.
	if err == nil || errors.Is(err, context.DeadlineExceeded) {
		a.prefetch.start(identity)
	}
	if err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{"id": identity.ID, "directory": identity.Scope, "warm": warm})
}

// imageBuildPod reports whether the request comes from the live build Pod it
// names on this node: the caller's address must be that Pod's.
func (a *agent) imageBuildPod(ctx context.Context, r *http.Request, name, uid string) bool {
	if a.imageBuildNamespace == "" || name == "" {
		return false
	}
	pod, err := a.kube.CoreV1().Pods(a.imageBuildNamespace).Get(ctx, name, metav1.GetOptions{})
	ip, _, _ := net.SplitHostPort(r.RemoteAddr)
	return err == nil && pod.Spec.NodeName == a.node && string(pod.UID) == uid && pod.Status.PodIP == ip && ip != "" && pod.Labels["app.kubernetes.io/component"] == imageBuildLabel && pod.DeletionTimestamp == nil && pod.Status.Phase == corev1.PodRunning
}
