package controllers

import (
	"context"
	"fmt"
	"sort"
	"strings"
	"time"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"
)

// The landing check (occupyNodesWithoutDisk, hasLandingNode) reads free
// capacity without reserving it. Two instances reconciled together can both
// see room for one more replica on the same host and both empty their standby;
// the scheduler then places one replacement and leaves the other Pending with
// its warm copy gone. So a pool runs one replica move at a time: the move takes
// the pool's lease before it deletes the old volume and holds it until the
// replacement claim is bound to a new volume, from which point its pod's
// request counts against the host in the next instance's landing check.
//
// The lease is in memory. After a controller restart, a recent unscheduled
// Kura pod of another instance in the same pool stands for the move that was
// in flight.
const (
	// landingLeaseExpiry bounds a lease whose replacement never binds, so a
	// stuck move does not stop the pool for good. The unscheduled pod it
	// leaves still holds the pool for unscheduledLandingWindow.
	landingLeaseExpiry       = 30 * time.Minute
	unscheduledLandingWindow = 30 * time.Minute
)

type landingLease struct {
	instance types.NamespacedName
	claim    string
	oldUID   types.UID
	taken    time.Time
}

// landingPool keys a pool by the node selector its replacements schedule under.
func landingPool(instance *kurav1alpha1.KuraInstance) string {
	selector := nodeSelector(instance)
	parts := make([]string, 0, len(selector))
	for key, value := range selector {
		parts = append(parts, key+"="+value)
	}
	sort.Strings(parts)
	return instance.Namespace + "/" + strings.Join(parts, ",")
}

// rebuildLandingVolume rebuilds a volume, first taking its pool's landing lease
// when the replacement has to land on another host. A move that cannot take
// the lease waits for the next pass.
func (r *KuraInstanceReconciler) rebuildLandingVolume(ctx context.Context, instance *kurav1alpha1.KuraInstance, volume dataVolumeReplacement, serving bool) error {
	if !volume.moves {
		return r.rebuildDataVolume(ctx, instance, volume, serving)
	}
	pool := landingPool(instance)
	key := types.NamespacedName{Namespace: instance.Namespace, Name: instance.Name}
	busy, err := r.poolLanding(ctx, instance, pool, key)
	if err != nil || busy != "" {
		if busy != "" {
			log.FromContext(ctx).V(1).Info("waiting for another Kura replica move in the pool to land", "pvc", volume.claim.Name, "landing", busy)
		}
		return err
	}
	lease := landingLease{instance: key, claim: volume.claim.Name, oldUID: volume.claim.UID, taken: time.Now()}
	r.landingLeasesMu.Lock()
	if r.landingLeases == nil {
		r.landingLeases = map[string]landingLease{}
	}
	if held, ok := r.landingLeases[pool]; ok && held.instance != key {
		r.landingLeasesMu.Unlock()
		return nil
	}
	r.landingLeases[pool] = lease
	r.landingLeasesMu.Unlock()

	rebuildErr := r.rebuildDataVolume(ctx, instance, volume, serving)
	// The rebuild may still be preparing its handover and have deleted
	// nothing; only a move that took the old volume keeps the lease.
	claim := &corev1.PersistentVolumeClaim{}
	err = r.Get(ctx, types.NamespacedName{Namespace: instance.Namespace, Name: volume.claim.Name}, claim)
	switch {
	case apierrors.IsNotFound(err):
	case err != nil:
		if rebuildErr == nil {
			rebuildErr = err
		}
	case claim.UID == volume.claim.UID && claim.DeletionTimestamp == nil:
		r.releaseLandingLease(pool, lease)
	}
	return rebuildErr
}

func (r *KuraInstanceReconciler) releaseLandingLease(pool string, lease landingLease) {
	r.landingLeasesMu.Lock()
	defer r.landingLeasesMu.Unlock()
	if held, ok := r.landingLeases[pool]; ok && held == lease {
		delete(r.landingLeases, pool)
	}
}

// poolLanding names the move another instance has in flight in pool, or ""
// when none is. A lease ends once its replacement claim is bound to a new
// volume, or when it expires.
func (r *KuraInstanceReconciler) poolLanding(ctx context.Context, instance *kurav1alpha1.KuraInstance, pool string, self types.NamespacedName) (string, error) {
	r.landingLeasesMu.Lock()
	lease, ok := r.landingLeases[pool]
	r.landingLeasesMu.Unlock()
	if ok && lease.instance != self {
		landed := time.Since(lease.taken) > landingLeaseExpiry
		if !landed {
			claim := &corev1.PersistentVolumeClaim{}
			err := r.Get(ctx, types.NamespacedName{Namespace: lease.instance.Namespace, Name: lease.claim}, claim)
			switch {
			case err == nil:
				landed = claim.UID != lease.oldUID && claim.Spec.VolumeName != ""
			case !apierrors.IsNotFound(err):
				return "", err
			}
		}
		if !landed {
			return lease.claim, nil
		}
		r.releaseLandingLease(pool, lease)
	}

	pods := &corev1.PodList{}
	if err := r.List(ctx, pods, client.InNamespace(instance.Namespace)); err != nil {
		return "", err
	}
	selector := nodeSelector(instance)
	for i := range pods.Items {
		pod := &pods.Items[i]
		if pod.Spec.NodeName != "" || pod.DeletionTimestamp != nil || pod.Status.Phase != corev1.PodPending {
			continue
		}
		if pod.Labels["app.kubernetes.io/instance"] == instance.Name || time.Since(pod.CreationTimestamp.Time) > unscheduledLandingWindow {
			continue
		}
		if !hasKuraContainer(pod) || !sameSelector(pod.Spec.NodeSelector, selector) {
			continue
		}
		return fmt.Sprintf("unscheduled pod %s", pod.Name), nil
	}
	return "", nil
}

func hasKuraContainer(pod *corev1.Pod) bool {
	for _, container := range pod.Spec.Containers {
		if container.Name == kuraContainerName {
			return true
		}
	}
	return false
}

func sameSelector(a, b map[string]string) bool {
	if len(a) != len(b) {
		return false
	}
	for key, value := range a {
		if b[key] != value {
			return false
		}
	}
	return true
}
