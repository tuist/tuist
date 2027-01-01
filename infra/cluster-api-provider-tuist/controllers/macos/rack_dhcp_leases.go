package macos

import (
	"context"
	"strings"
	"time"

	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
	bootstrap "github.com/tuist/tuist/infra/macos-host-bootstrap"
)

const (
	// DHCPLeasesResetAnnotation on a RackHost asks for the host's DHCP lease
	// list (/var/db/dhcpd_leases) to be cleared once nothing runs on it; its
	// value is the reason. A list that holds an address twice hands a new VM
	// an address another VM still uses. The operator cordons the Node, waits
	// for its runner Pods and every VM to be gone, keeps a copy of the list,
	// removes it, restarts bootpd, uncordons and removes the annotation. A
	// step that fails removes the annotation and leaves the Node cordoned.
	DHCPLeasesResetAnnotation = "tuist.dev/dhcp-leases-reset"
	// DHCPLeasesResetCordonAnnotation marks a cordon the reset placed, so the
	// reset lifts only its own.
	DHCPLeasesResetCordonAnnotation = "tuist.dev/dhcp-leases-reset-cordon"

	dhcpLeasesResetPollInterval = 30 * time.Second
)

// reconcileDHCPLeasesReset runs a requested lease list reset. A zero Result
// means none is requested or it finished.
func (r *RackAppleSiliconMachineReconciler) reconcileDHCPLeasesReset(ctx context.Context, oc *osUpdateContext) (ctrl.Result, error) {
	machine, host := oc.machine, oc.host
	reason, requested := host.Annotations[DHCPLeasesResetAnnotation]
	if !requested {
		return ctrl.Result{}, nil
	}
	if machine.Spec.NodeCluster != nil {
		r.Recorder.Eventf(machine, corev1.EventTypeWarning, "DHCPLeasesResetRefused",
			"Not clearing %s's DHCP leases: its Node is in another cluster, which would not be drained first", host.Name)
		return ctrl.Result{}, r.finishDHCPLeasesReset(ctx, host)
	}
	if st := machine.Status.OSUpdate; st != nil && st.Phase != OSUpdatePhaseSucceeded && st.Phase != OSUpdatePhaseFailed {
		// The update owns the host and its cordon until it ends.
		return ctrl.Result{RequeueAfter: dhcpLeasesResetPollInterval}, nil
	}

	if err := r.cordonNodeForDHCPLeasesReset(ctx, machine.Name, reason); err != nil {
		return ctrl.Result{}, err
	}
	active, err := r.activePodsOn(ctx, machine.Name)
	if err != nil {
		return ctrl.Result{}, err
	}
	if len(active) > 0 {
		r.Recorder.Eventf(machine, corev1.EventTypeNormal, "DHCPLeasesResetWaiting",
			"Clearing %s's DHCP leases once its runner Pods end: %s", host.Name, strings.Join(active, ", "))
		return ctrl.Result{RequeueAfter: dhcpLeasesResetPollInterval}, nil
	}

	session, err := r.openOSUpdateHost(ctx, oc)
	if err != nil {
		r.Recorder.Eventf(machine, corev1.EventTypeWarning, "DHCPLeasesResetUnreachable",
			"Could not reach %s to clear its DHCP leases: %v (will retry)", host.Name, err)
		return ctrl.Result{RequeueAfter: dhcpLeasesResetPollInterval}, nil
	}
	defer session.Close()
	reset, err := session.ResetDHCPLeases(ctx)
	if err != nil {
		// The script stops at its first failing command, so the list may be
		// copied or removed; a person reads the host before asking again.
		r.Recorder.Eventf(machine, corev1.EventTypeWarning, "DHCPLeasesResetFailed",
			"Clearing %s's DHCP leases failed: %v; its Node stays cordoned", host.Name, err)
		return ctrl.Result{}, r.finishDHCPLeasesReset(ctx, host)
	}

	switch reset.State {
	case bootstrap.DHCPLeasesVMsRunning:
		r.Recorder.Eventf(machine, corev1.EventTypeNormal, "DHCPLeasesResetWaiting",
			"Clearing %s's DHCP leases once its VMs stop: %s", host.Name, reset.Detail)
		return ctrl.Result{RequeueAfter: dhcpLeasesResetPollInterval}, nil
	case bootstrap.DHCPLeasesReset, bootstrap.DHCPLeasesAbsent:
		if err := r.uncordonNodeAfterDHCPLeasesReset(ctx, machine.Name); err != nil {
			return ctrl.Result{}, err
		}
		if err := r.finishDHCPLeasesReset(ctx, host); err != nil {
			return ctrl.Result{}, err
		}
		if reset.State == bootstrap.DHCPLeasesAbsent {
			r.Recorder.Eventf(machine, corev1.EventTypeNormal, "DHCPLeasesReset",
				"%s had no DHCP lease list to clear", host.Name)
		} else {
			r.Recorder.Eventf(machine, corev1.EventTypeNormal, "DHCPLeasesReset",
				"Cleared %s's DHCP leases (%s); the old list is at %s", host.Name, reset.Detail, reset.Backup)
		}
		return ctrl.Result{}, nil
	case bootstrap.DHCPLeasesRewritten:
		r.Recorder.Eventf(machine, corev1.EventTypeWarning, "DHCPLeasesResetFailed",
			"bootpd wrote %s's DHCP leases back after the restart (%s; the old list is at %s); its Node stays cordoned",
			host.Name, reset.Detail, reset.Backup)
	default:
		r.Recorder.Eventf(machine, corev1.EventTypeWarning, "DHCPLeasesResetFailed",
			"Not clearing %s's DHCP leases: %s %s; its Node stays cordoned", host.Name, reset.State, reset.Detail)
	}
	return ctrl.Result{}, r.finishDHCPLeasesReset(ctx, host)
}

// finishDHCPLeasesReset removes the request from the host.
func (r *RackAppleSiliconMachineReconciler) finishDHCPLeasesReset(ctx context.Context, host *infrav1.RackHost) error {
	fresh := &infrav1.RackHost{}
	if err := r.Get(ctx, client.ObjectKeyFromObject(host), fresh); err != nil {
		if apierrors.IsNotFound(err) {
			return nil
		}
		return err
	}
	if _, requested := fresh.Annotations[DHCPLeasesResetAnnotation]; !requested {
		return nil
	}
	base := fresh.DeepCopy()
	delete(fresh.Annotations, DHCPLeasesResetAnnotation)
	if err := r.Patch(ctx, fresh, client.MergeFrom(base)); err != nil {
		return err
	}
	delete(host.Annotations, DHCPLeasesResetAnnotation)
	return nil
}

// cordonNodeForDHCPLeasesReset cordons the Node and marks the cordon as the
// reset's. A Node someone else cordoned keeps its cordon and its marking.
func (r *RackAppleSiliconMachineReconciler) cordonNodeForDHCPLeasesReset(ctx context.Context, name, reason string) error {
	node := &corev1.Node{}
	if err := r.Get(ctx, types.NamespacedName{Name: name}, node); err != nil {
		return err
	}
	if node.Spec.Unschedulable {
		return nil
	}
	base := node.DeepCopy()
	node.Spec.Unschedulable = true
	metav1.SetMetaDataAnnotation(&node.ObjectMeta, DHCPLeasesResetCordonAnnotation, reason)
	return r.Patch(ctx, node, client.MergeFrom(base))
}

// uncordonNodeAfterDHCPLeasesReset lifts a cordon the reset placed, and no other.
func (r *RackAppleSiliconMachineReconciler) uncordonNodeAfterDHCPLeasesReset(ctx context.Context, name string) error {
	node := &corev1.Node{}
	if err := r.Get(ctx, types.NamespacedName{Name: name}, node); err != nil {
		if apierrors.IsNotFound(err) {
			return nil
		}
		return err
	}
	if _, marked := node.Annotations[DHCPLeasesResetCordonAnnotation]; !marked {
		return nil
	}
	base := node.DeepCopy()
	node.Spec.Unschedulable = false
	delete(node.Annotations, DHCPLeasesResetCordonAnnotation)
	return r.Patch(ctx, node, client.MergeFrom(base))
}
