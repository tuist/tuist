package podagent

import (
	"context"
	"slices"
	"strings"
	"time"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/log"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/guestnet"
)

// runnerAccountLabel is the server's second mark on a Pod that has a job, for
// when the owner label never landed.
const runnerAccountLabel = "tuist.dev/runner-account"

// ReplaceConflicted stops an idle runner VM that was given an address another VM
// holds, and reports whether it did. The Pod then ends like any other whose VM
// exited, and the runners-controller replaces it.
//
// The VM has no network, so it would otherwise count as a warm runner without
// being able to take a job until the other VM stops: on 2026-12-28 one on
// ber1-runner-b05 waited 53 minutes. Only a VM whose first requests never
// connected and that has no job is stopped.
//
// The guard calls it from its loop, so the stop runs in the background.
func (r *Reconciler) ReplaceConflicted(ctx context.Context, guest guestnet.Guest) bool {
	for k, entry := range r.Store.Snapshot() {
		if entry.VMName != guest.Name {
			continue
		}
		namespace, name, _ := strings.Cut(k, "/")
		pod := &corev1.Pod{}
		if err := r.CachedClient.Get(ctx, types.NamespacedName{Namespace: namespace, Name: name}, pod); err != nil {
			return false
		}
		logger := log.FromContext(ctx).WithValues("pod", k, "vm", entry.VMName, "ip", guest.IP)
		if !neverConnected(pod, entry.StatusDir) {
			logger.Info("runner VM has another VM's address; keeping it, since it may have a job")
			return false
		}
		logger.Info("runner VM has another VM's address and no job; stopping it for a new one")
		if r.Recorder != nil {
			r.Recorder.Event(pod, corev1.EventTypeWarning, "AddressConflict",
				"The VM was given an address another VM on this host uses, so it has no network; stopping it for a new one")
		}
		go func() {
			for r.Store.Get(namespace, name) == entry {
				err := r.Tart.Stop(context.WithoutCancel(ctx), entry.VMName, time.Second)
				if err == nil {
					return
				}
				logger.Error(err, "stop VM with another VM's address; will retry")
				time.Sleep(10 * time.Second)
			}
		}()
		return true
	}
	return false
}

// neverConnected reports whether a runner's guest is waiting for a job and its
// first requests did not even connect. One that connected and then timed out may
// have been given a job. The guest reports no later request, so this relies on
// the guard asking only about a guest it keeps off the network. Anything the
// guest did not report counts against it.
func neverConnected(pod *corev1.Pod, statusDir string) bool {
	if pod.Labels[runnerPodLabel] != "true" || pod.DeletionTimestamp != nil || claimsJob(pod) || pod.Labels[runnerAccountLabel] != "" {
		return false
	}
	if state, _, ok := readRunnerHeartbeat(statusDir); !ok || state != heartbeatStatePolling {
		return false
	}
	unconnected := func(file string) bool {
		fields := map[any]any{}
		for pair := range slices.Chunk(curlTimingFields(statusDir, file, ""), 2) {
			fields[pair[0]] = pair[1]
		}
		return fields["HTTP"] == "000" && fields["Connect"] == 0.0
	}
	if _, warmed := readBootMark(statusDir, prewarmTimingFile); warmed && !unconnected(prewarmTimingFile) {
		return false
	}
	return unconnected(firstPollTimingFile)
}
