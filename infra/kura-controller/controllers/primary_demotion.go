package controllers

import (
	"context"
	"fmt"
	"time"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"
)

// demotedConnectionsAnnotation marks a primary the client Services are moving
// off. Its value names the demotion, so Kura retires the connections open at
// that demotion once, and a later demotion of the same process retires the
// ones opened since.
//
// Moving the Services does not move connections opened before: a REAPI
// client, a remote execution worker or an ingress keeps reading the former
// primary until Kura ages the connection out after five minutes, and that
// replica lacks blobs uploaded to the new primary until it pulls them.
const demotedConnectionsAnnotation = "kura.tuist.dev/retire-demoted-connections"

// demotedConnectionRetirementWindow matches Kura's connection age limit: past
// it, every connection the demotion would retire has been recycled anyway.
const demotedConnectionRetirementWindow = 5 * time.Minute

type demotedConnectionRetirer interface {
	RetireDemoted(ctx context.Context, pod corev1.Pod, serverName, incarnation, demotion string, tlsData map[string][]byte) (int, error)
}

func (r tlsPublicConnectionRetirer) RetireDemoted(ctx context.Context, pod corev1.Pod, serverName, incarnation, demotion string, tlsData map[string][]byte) (int, error) {
	var receipt struct {
		Incarnation string  `json:"incarnation"`
		Demotion    string  `json:"demotion"`
		Remaining   *uint64 `json:"remaining_connections"`
	}
	err := r.post(ctx, pod, serverName, "/_internal/connections/retire-demoted", tlsData, map[string]string{"incarnation": incarnation, "demotion": demotion}, &receipt)
	if err != nil {
		return 0, err
	}
	if receipt.Incarnation != incarnation || receipt.Demotion != demotion || receipt.Remaining == nil {
		return 0, fmt.Errorf("invalid demoted connection retirement receipt")
	}
	return int(*receipt.Remaining), nil
}

func (c *portForwardRuntimeStatusClient) RetireDemoted(ctx context.Context, pod corev1.Pod, serverName, incarnation, demotion string, tlsData map[string][]byte) (int, error) {
	remaining := 0
	_, err := c.peerOperation(ctx, pod, func(ctx context.Context, r tlsPublicConnectionRetirer) (bool, error) {
		var err error
		remaining, err = r.RetireDemoted(ctx, pod, serverName, incarnation, demotion, tlsData)
		return err == nil, err
	})
	return remaining, err
}

// markDemotedPrimary annotates the pod the client Service routes to when this
// pass routes it elsewhere, before the Service moves, so a failed write after
// the move cannot lose the demotion.
func (r *KuraInstanceReconciler) markDemotedPrimary(ctx context.Context, instance *kurav1alpha1.KuraInstance, pods []corev1.Pod, primaryPod string) error {
	service := &corev1.Service{}
	switch err := r.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, service); {
	case apierrors.IsNotFound(err):
		return nil
	case err != nil:
		return err
	}
	previous := service.Spec.Selector[podNameLabel]
	if previous == "" || previous == primaryPod {
		return nil
	}
	for i := range pods {
		pod := &pods[i]
		if pod.Name != previous || pod.DeletionTimestamp != nil || pod.Annotations[demotedConnectionsAnnotation] != "" {
			continue
		}
		before := pod.DeepCopy()
		if pod.Annotations == nil {
			pod.Annotations = map[string]string{}
		}
		pod.Annotations[demotedConnectionsAnnotation] = time.Now().UTC().Format(time.RFC3339Nano)
		return r.Patch(ctx, pod, client.MergeFromWithOptions(before, client.MergeFromWithOptimisticLock{}))
	}
	return nil
}

// retireDemotedPrimaryConnections asks each demoted primary, once another pod
// serves the client Service, to recycle the connections it had at its
// demotion: GOAWAY for HTTP/2, Connection: close for HTTP/1. One accepted
// request is enough, since Kura has signalled every one of them by then. It
// never fails the reconcile: a demotion it cannot retire costs at most the
// connection age limit. It reports whether a demotion is still pending.
func (r *KuraInstanceReconciler) retireDemotedPrimaryConnections(ctx context.Context, instance *kurav1alpha1.KuraInstance, pods []corev1.Pod, primaryPod string, samples map[string]runtimeStatus) bool {
	logger := log.FromContext(ctx)
	pending := false
	for i := range pods {
		pod := &pods[i]
		demotion := pod.Annotations[demotedConnectionsAnnotation]
		if demotion == "" {
			continue
		}
		done, err := r.retireDemotedConnections(ctx, instance, pod, primaryPod, demotion, samples)
		if err != nil {
			logger.Error(err, "retire demoted primary's connections", "pod", pod.Name)
		}
		if !done {
			pending = true
			continue
		}
		before := pod.DeepCopy()
		delete(pod.Annotations, demotedConnectionsAnnotation)
		if err := r.Patch(ctx, pod, client.MergeFromWithOptions(before, client.MergeFromWithOptimisticLock{})); err != nil && !apierrors.IsNotFound(err) {
			logger.Error(err, "clear demoted primary annotation", "pod", pod.Name)
		}
	}
	return pending
}

// retireDemotedConnections reports whether the pod's demotion needs nothing
// more: its connections were retired, or retiring them is impossible or moot.
func (r *KuraInstanceReconciler) retireDemotedConnections(ctx context.Context, instance *kurav1alpha1.KuraInstance, pod *corev1.Pod, primaryPod, demotion string, samples map[string]runtimeStatus) (bool, error) {
	demotedAt, err := time.Parse(time.RFC3339Nano, demotion)
	if pod.Name == primaryPod || pod.DeletionTimestamp != nil || err != nil || time.Since(demotedAt) > demotedConnectionRetirementWindow {
		return true, nil
	}
	status, sampled := samples[pod.Name]
	if !sampled || status.invalidObservation || pod.Status.PodIP == "" {
		return false, nil
	}
	retirer, ok := r.PublicConnectionRetirer.(demotedConnectionRetirer)
	if r.PublicConnectionRetirer == nil {
		retirer, ok = tlsPublicConnectionRetirer{}, true
	}
	if !ok || !status.DemotedConnectionRetirement || status.ConnectionIncarnation == "" {
		return true, nil
	}
	// Retired clients reconnect through the Service, so it must already lead
	// elsewhere.
	if served, err := r.servedByAnotherPod(ctx, instance, pod.Name); err != nil || !served {
		return false, err
	}
	secret := &corev1.Secret{}
	if err := r.Get(ctx, client.ObjectKey{Namespace: instance.Namespace, Name: peerTLSSecretName(instance)}, secret); err != nil {
		return false, err
	}
	serverName := fmt.Sprintf("%s-headless.%s.svc.cluster.local", instance.Name, instance.Namespace)
	remaining, err := retirer.RetireDemoted(ctx, *pod, serverName, status.ConnectionIncarnation, demotion, secret.Data)
	if err != nil {
		return false, err
	}
	log.FromContext(ctx).Info("retired demoted primary's connections", "pod", pod.Name, "demotion", demotion, "open", remaining)
	return true, nil
}
