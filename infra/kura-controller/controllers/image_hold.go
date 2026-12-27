package controllers

import (
	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	k8slabels "k8s.io/apimachinery/pkg/labels"
)

// Image holds published in status.imageHold. Each names an operator procedure
// the requested image waits on; the controller never completes it alone.
const (
	imageHoldSpreadUnplaceable = "SpreadUnplaceable"
	imageHoldReplicaMoveHeld   = "ReplicaMoveHeld"
	imageHoldOperator          = "OperatorHold"
)

// operatorImageHoldAnnotation, set by an operator on a StatefulSet whose
// rollout they paused, publishes that pause as an image hold, so the fleet
// rollout continues without the instance. A pause without it still stops the
// rollout, and it means nothing on a StatefulSet that is not paused.
const operatorImageHoldAnnotation = "kura.tuist.dev/operator-image-hold"

func operatorImageHeld(sts *appsv1.StatefulSet) bool {
	return sts.Annotations[operatorImageHoldAnnotation] == "true" && rolloutPausedByOperator(sts)
}

// spreadUnplaceable reports whether the instance requires more distinct values
// of spec.replicaSpreadTopologyKey than its pool offers: fewer Ready,
// schedulable, selected nodes outside evacuation hold a value of the label
// than the instance has replicas. A replica past that count stays Pending
// under the required anti-affinity until a host joins or the spread is
// dropped, so the requested image waits on an operator. colocatedVolumes holds a standby whose volume already sits
// beside its sibling; this covers the pod that has no volume to keep, as after
// a one-host region loses its host and every claim is recreated.
func spreadUnplaceable(instance *kurav1alpha1.KuraInstance, nodes []corev1.Node) bool {
	key := instance.Spec.ReplicaSpreadTopologyKey
	if key == "" || replicas(instance) < 2 {
		return false
	}
	selector := nodeSelector(instance)
	values := map[string]bool{}
	for i := range nodes {
		node := &nodes[i]
		if _, evacuating := node.Annotations[EvacuateNodeAnnotation]; evacuating ||
			node.Spec.Unschedulable || node.DeletionTimestamp != nil || !nodeReady(node) {
			continue
		}
		if !k8slabels.SelectorFromSet(selector).Matches(k8slabels.Set(node.Labels)) {
			continue
		}
		if value, ok := node.Labels[key]; ok {
			values[value] = true
		}
	}
	return int32(len(values)) < replicas(instance)
}
