package controllers

import (
	"context"
	"testing"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/equality"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
	"sigs.k8s.io/controller-runtime/pkg/client/interceptor"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
)

// A kura-shared-secrets change (a key rotation) moves every instance's pod
// template. The budget lets it restart only so many instances at once and
// holds the rest on their current pods until a slot frees up.
func TestSharedSecretsChangeRestartsAtMostBudgetInstancesAtOnce(t *testing.T) {
	ctx := context.Background()
	names := []string{"kura-a-eu-west", "kura-b-eu-west", "kura-c-eu-west", "kura-d-eu-west"}
	instances := map[string]*kurav1alpha1.KuraInstance{}
	objects := []client.Object{}
	for _, name := range names {
		instance := meshInstance(name, name)
		instance.Spec.Replicas = ptr(int32(2))
		instances[name] = instance
		objects = append(objects, instance)
	}
	shared := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: sharedSecretsName, Namespace: instances[names[0]].Namespace},
		Data:       map[string][]byte{controlPlaneClientSecretKey: []byte("fleet-secret"), analyticsSigningKey: []byte("old")},
	}
	objects = append(objects, shared)
	// Bump a StatefulSet's generation on a spec change, as the apiserver does
	// and the fake client does not; the budget reads a rollout from it.
	bumpGeneration := interceptor.Funcs{Update: func(ctx context.Context, c client.WithWatch, obj client.Object, opts ...client.UpdateOption) error {
		if sts, ok := obj.(*appsv1.StatefulSet); ok {
			stored := &appsv1.StatefulSet{}
			if err := c.Get(ctx, client.ObjectKeyFromObject(sts), stored); err == nil && !equality.Semantic.DeepEqual(stored.Spec, sts.Spec) {
				sts.Generation = stored.Generation + 1
			}
		}
		return c.Update(ctx, obj, opts...)
	}}
	c := fake.NewClientBuilder().WithScheme(meshTestScheme(t)).WithObjects(objects...).WithStatusSubresource(&appsv1.StatefulSet{}).WithInterceptorFuncs(bumpGeneration).Build()
	r := &KuraInstanceReconciler{Client: c, Scheme: c.Scheme(), ManagedCredentials: true, SecretRestartBudget: 2}

	get := func(name string) *appsv1.StatefulSet {
		t.Helper()
		sts := &appsv1.StatefulSet{}
		if err := c.Get(ctx, client.ObjectKeyFromObject(instances[name]), sts); err != nil {
			t.Fatal(err)
		}
		return sts
	}
	apply := func(name string) *appsv1.StatefulSet {
		t.Helper()
		if err := r.applyStatefulSet(ctx, instances[name], false); err != nil {
			t.Fatal(err)
		}
		return get(name)
	}
	settle := func(name string) {
		t.Helper()
		sts := get(name)
		sts.Status = appsv1.StatefulSetStatus{ObservedGeneration: sts.Generation, Replicas: 2, ReadyReplicas: 2, UpdatedReplicas: 2}
		if err := c.Status().Update(ctx, sts); err != nil {
			t.Fatal(err)
		}
	}
	before := map[string]corev1.PodTemplateSpec{}
	for _, name := range names {
		apply(name)
		settle(name)
		before[name] = get(name).Spec.Template
	}
	rolled := func(name string, sts *appsv1.StatefulSet) bool {
		return !equality.Semantic.DeepEqual(before[name], sts.Spec.Template)
	}

	shared.Data[analyticsSigningKey] = []byte("new")
	if err := c.Update(ctx, shared); err != nil {
		t.Fatal(err)
	}
	for _, name := range names[:2] {
		if !rolled(name, apply(name)) {
			t.Fatalf("%s was held with a free slot in the budget", name)
		}
	}
	// a and b fill the budget: their writes are not settled yet.
	if held := apply("kura-c-eu-west"); rolled("kura-c-eu-west", held) {
		t.Fatal("a third instance restarted while two already were, past the budget of 2")
	}

	settle("kura-a-eu-west")
	if !rolled("kura-c-eu-west", apply("kura-c-eu-west")) {
		t.Fatal("a held instance stayed held after a restarting instance settled")
	}
	if rolled("kura-d-eu-west", apply("kura-d-eu-west")) {
		t.Fatal("d restarted while b and c still were")
	}

	r.SecretRestartBudget = 0
	if !rolled("kura-d-eu-west", apply("kura-d-eu-west")) {
		t.Fatal("a zero budget held a restart")
	}
}

// The informer cache lags the write a decision just made, so the budget has to
// count its own admissions until the cache shows them.
func TestSecretRestartBudgetCountsAdmissionsTheCacheHasNotShown(t *testing.T) {
	ctx := context.Background()
	names := []string{"kura-a-eu-west", "kura-b-eu-west", "kura-c-eu-west"}
	instances := map[string]*kurav1alpha1.KuraInstance{}
	objects := []client.Object{}
	for _, name := range names {
		instance := meshInstance(name, name)
		instance.Spec.Replicas = ptr(int32(2))
		instances[name] = instance
		objects = append(objects, instance)
	}
	shared := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: sharedSecretsName, Namespace: instances[names[0]].Namespace},
		Data:       map[string][]byte{controlPlaneClientSecretKey: []byte("fleet-secret"), analyticsSigningKey: []byte("old")},
	}
	objects = append(objects, shared)
	var stale *appsv1.StatefulSetList
	staleCache := interceptor.Funcs{List: func(ctx context.Context, c client.WithWatch, list client.ObjectList, opts ...client.ListOption) error {
		if sets, ok := list.(*appsv1.StatefulSetList); ok && stale != nil {
			stale.DeepCopyInto(sets)
			return nil
		}
		return c.List(ctx, list, opts...)
	}}
	c := fake.NewClientBuilder().WithScheme(meshTestScheme(t)).WithObjects(objects...).WithStatusSubresource(&appsv1.StatefulSet{}).WithInterceptorFuncs(staleCache).Build()
	r := &KuraInstanceReconciler{Client: c, Scheme: c.Scheme(), ManagedCredentials: true, SecretRestartBudget: 1}
	apply := func(name string) *appsv1.StatefulSet {
		t.Helper()
		if err := r.applyStatefulSet(ctx, instances[name], false); err != nil {
			t.Fatal(err)
		}
		sts := &appsv1.StatefulSet{}
		if err := c.Get(ctx, client.ObjectKeyFromObject(instances[name]), sts); err != nil {
			t.Fatal(err)
		}
		return sts
	}
	before := map[string]corev1.PodTemplateSpec{}
	for _, name := range names {
		sts := apply(name)
		sts.Status = appsv1.StatefulSetStatus{ObservedGeneration: sts.Generation, Replicas: 2, ReadyReplicas: 2, UpdatedReplicas: 2}
		if err := c.Status().Update(ctx, sts); err != nil {
			t.Fatal(err)
		}
		before[name] = apply(name).Spec.Template
	}
	// The cache keeps showing every instance settled on the old values.
	snapshot := &appsv1.StatefulSetList{}
	if err := c.List(ctx, snapshot, client.InNamespace(shared.Namespace)); err != nil {
		t.Fatal(err)
	}
	stale = snapshot

	shared.Data[analyticsSigningKey] = []byte("new")
	if err := c.Update(ctx, shared); err != nil {
		t.Fatal(err)
	}
	if equality.Semantic.DeepEqual(before["kura-a-eu-west"], apply("kura-a-eu-west").Spec.Template) {
		t.Fatal("the first instance was held with the budget free")
	}
	if !equality.Semantic.DeepEqual(before["kura-b-eu-west"], apply("kura-b-eu-west").Spec.Template) {
		t.Fatal("a second instance restarted past a budget of 1 while the cache had not shown the first write")
	}
}

// A controller replaced in the middle of a roll (a deploy, a lost leader
// lease) starts with no admissions in memory. It must still count the
// instances the cluster shows rolling, so the new leader does not admit a
// full budget on top of them.
func TestSecretRestartBudgetSurvivesAControllerReplacementMidRoll(t *testing.T) {
	ctx := context.Background()
	names := []string{"kura-a-eu-west", "kura-b-eu-west", "kura-c-eu-west", "kura-d-eu-west"}
	instances := map[string]*kurav1alpha1.KuraInstance{}
	objects := []client.Object{}
	for _, name := range names {
		instance := meshInstance(name, name)
		instance.Spec.Replicas = ptr(int32(2))
		instances[name] = instance
		objects = append(objects, instance)
	}
	shared := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: sharedSecretsName, Namespace: instances[names[0]].Namespace},
		Data:       map[string][]byte{controlPlaneClientSecretKey: []byte("fleet-secret"), analyticsSigningKey: []byte("old")},
	}
	objects = append(objects, shared)
	bumpGeneration := interceptor.Funcs{Update: func(ctx context.Context, c client.WithWatch, obj client.Object, opts ...client.UpdateOption) error {
		if sts, ok := obj.(*appsv1.StatefulSet); ok {
			stored := &appsv1.StatefulSet{}
			if err := c.Get(ctx, client.ObjectKeyFromObject(sts), stored); err == nil && !equality.Semantic.DeepEqual(stored.Spec, sts.Spec) {
				sts.Generation = stored.Generation + 1
			}
		}
		return c.Update(ctx, obj, opts...)
	}}
	c := fake.NewClientBuilder().WithScheme(meshTestScheme(t)).WithObjects(objects...).WithStatusSubresource(&appsv1.StatefulSet{}).WithInterceptorFuncs(bumpGeneration).Build()
	newController := func() *KuraInstanceReconciler {
		return &KuraInstanceReconciler{Client: c, Scheme: c.Scheme(), ManagedCredentials: true, SecretRestartBudget: 2}
	}
	r := newController()

	get := func(name string) *appsv1.StatefulSet {
		t.Helper()
		sts := &appsv1.StatefulSet{}
		if err := c.Get(ctx, client.ObjectKeyFromObject(instances[name]), sts); err != nil {
			t.Fatal(err)
		}
		return sts
	}
	apply := func(name string) *appsv1.StatefulSet {
		t.Helper()
		if err := r.applyStatefulSet(ctx, instances[name], false); err != nil {
			t.Fatal(err)
		}
		return get(name)
	}
	setStatus := func(name string, ready, updated int32) {
		t.Helper()
		sts := get(name)
		sts.Status = appsv1.StatefulSetStatus{ObservedGeneration: sts.Generation, Replicas: 2, ReadyReplicas: ready, UpdatedReplicas: updated}
		if err := c.Status().Update(ctx, sts); err != nil {
			t.Fatal(err)
		}
	}
	before := map[string]corev1.PodTemplateSpec{}
	for _, name := range names {
		apply(name)
		setStatus(name, 2, 2)
		before[name] = get(name).Spec.Template
	}
	rolled := func(name string, sts *appsv1.StatefulSet) bool {
		return !equality.Semantic.DeepEqual(before[name], sts.Spec.Template)
	}

	shared.Data[analyticsSigningKey] = []byte("new")
	if err := c.Update(ctx, shared); err != nil {
		t.Fatal(err)
	}
	for _, name := range names[:2] {
		if !rolled(name, apply(name)) {
			t.Fatalf("%s was held with a free slot in the budget", name)
		}
	}
	// a's write is not yet observed by the StatefulSet controller; b has one
	// pod restarted and the other on its way.
	setStatus("kura-b-eu-west", 1, 1)

	r = newController()
	if rolled("kura-c-eu-west", apply("kura-c-eu-west")) {
		t.Fatal("a replaced controller admitted a third restart while two were rolling, past the budget of 2")
	}
	setStatus("kura-a-eu-west", 2, 2)
	if !rolled("kura-c-eu-west", apply("kura-c-eu-west")) {
		t.Fatal("a held instance stayed held after a restarting instance settled")
	}
	if rolled("kura-d-eu-west", apply("kura-d-eu-west")) {
		t.Fatal("d restarted while b and c still were")
	}
}
