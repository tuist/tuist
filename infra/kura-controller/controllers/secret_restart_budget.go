package controllers

import (
	"context"
	"sort"
	"strings"
	"time"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"
)

// secretRestartAnnotations move on every instance's pod template at once when
// kura-shared-secrets changes: its resourceVersion, and the digest of each
// instance Secret derived from it. Left alone, one edit (a key rotation)
// restarts the whole fleet in a single reconcile pass, since nothing else
// paces instances against each other.
var secretRestartAnnotations = []string{sharedSecretsRVAnnotation, managedCredentialsDigestAnnotation}

// restartAdmissionTTL bounds how long an admission counts without the cache
// confirming it, so a failed write or a deleted instance cannot hold a slot.
const restartAdmissionTTL = 30 * time.Minute

type restartAdmission struct {
	annotations map[string]string
	at          time.Time
}

// paceSecretRestart lets a secret-driven template change through only while
// fewer than SecretRestartBudget other instances in the namespace are
// restarting. A held instance keeps its previous annotations, so its pods do
// not roll; the 30-second requeue retries it. Other template changes are not
// held. Every admission is recorded in memory under a mutex, because the
// informer cache does not show a write the previous decision just made, and
// only the elected leader reconciles. A zero budget paces nothing.
func (r *KuraInstanceReconciler) paceSecretRestart(ctx context.Context, instance *kurav1alpha1.KuraInstance, sts *appsv1.StatefulSet, previous *corev1.PodTemplateSpec) error {
	if r.SecretRestartBudget <= 0 || sts.ResourceVersion == "" {
		return nil
	}
	rendered := secretAnnotationValues(&sts.Spec.Template)
	if equalAnnotationValues(rendered, secretAnnotationValues(previous)) {
		return nil
	}

	r.restartBudgetMu.Lock()
	defer r.restartBudgetMu.Unlock()
	sets := &appsv1.StatefulSetList{}
	if err := r.List(ctx, sets, client.InNamespace(instance.Namespace), client.MatchingLabels{"app.kubernetes.io/managed-by": "kura-controller"}); err != nil {
		return err
	}
	now := time.Now()
	restarting := r.restartingInstances(instance.Namespace, sets, now)
	delete(restarting, instance.Name)
	if len(restarting) >= r.SecretRestartBudget {
		for _, key := range secretRestartAnnotations {
			if value, ok := previous.Annotations[key]; ok {
				sts.Spec.Template.Annotations[key] = value
			} else {
				delete(sts.Spec.Template.Annotations, key)
			}
		}
		names := make([]string, 0, len(restarting))
		for name := range restarting {
			names = append(names, name)
		}
		sort.Strings(names)
		log.FromContext(ctx).Info("holding secret-driven restart for the fleet restart budget", "restarting", names, "budget", r.SecretRestartBudget)
		return nil
	}
	if r.restartAdmitted == nil {
		r.restartAdmitted = map[string]restartAdmission{}
	}
	r.restartAdmitted[instance.Namespace+"/"+instance.Name] = restartAdmission{annotations: rendered, at: now}
	return nil
}

// restartingInstances names the namespace's instances that are rolling or
// not fully Ready, as the cache shows them, plus those admitted since that the
// cache has not yet shown settled. It prunes the namespace's settled
// admissions.
func (r *KuraInstanceReconciler) restartingInstances(namespace string, sets *appsv1.StatefulSetList, now time.Time) map[string]bool {
	restarting := map[string]bool{}
	byName := map[string]*appsv1.StatefulSet{}
	for i := range sets.Items {
		set := &sets.Items[i]
		byName[set.Name] = set
		if statefulSetRestarting(set) {
			restarting[set.Name] = true
		}
	}
	for key, admission := range r.restartAdmitted {
		name, inNamespace := strings.CutPrefix(key, namespace+"/")
		if !inNamespace {
			continue
		}
		set, found := byName[name]
		settled := found && !statefulSetRestarting(set) && equalAnnotationValues(secretAnnotationValues(&set.Spec.Template), admission.annotations)
		if !found || settled || now.Sub(admission.at) > restartAdmissionTTL {
			delete(r.restartAdmitted, key)
			continue
		}
		restarting[name] = true
	}
	return restarting
}

func statefulSetRestarting(set *appsv1.StatefulSet) bool {
	want := int32(1)
	if set.Spec.Replicas != nil {
		want = *set.Spec.Replicas
	}
	if set.Status.ObservedGeneration < set.Generation || set.Status.ReadyReplicas < want {
		return true
	}
	// An operator's pause and the storage resize's hold leave pods behind for
	// as long as they last, so stale pods alone hold no slot there; a replica
	// the resize takes down still counts while it is not Ready.
	_, resizeHeld := set.Annotations[resizeRolloutHoldAnnotation]
	return set.Status.UpdatedReplicas < want && !resizeHeld && !rolloutPausedByOperator(set)
}

// forgetSecretRestart drops an admission whose write failed, so it does not
// hold a slot until restartAdmissionTTL.
func (r *KuraInstanceReconciler) forgetSecretRestart(instance *kurav1alpha1.KuraInstance) {
	r.restartBudgetMu.Lock()
	defer r.restartBudgetMu.Unlock()
	delete(r.restartAdmitted, instance.Namespace+"/"+instance.Name)
}

func secretAnnotationValues(template *corev1.PodTemplateSpec) map[string]string {
	values := map[string]string{}
	for _, key := range secretRestartAnnotations {
		if value, ok := template.Annotations[key]; ok {
			values[key] = value
		}
	}
	return values
}

func equalAnnotationValues(a, b map[string]string) bool {
	if len(a) != len(b) {
		return false
	}
	for key, value := range a {
		if other, ok := b[key]; !ok || other != value {
			return false
		}
	}
	return true
}
