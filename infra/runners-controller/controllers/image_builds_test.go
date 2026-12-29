package controllers

import (
	"context"
	"fmt"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/utils/ptr"
	"sigs.k8s.io/controller-runtime/pkg/client"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
)

// imageBuilderPod is a builder as the server creates it: 4 GiB and 2 vCPUs
// plus Kata's admission overhead, pinned to `fleet`.
func imageBuilderPod(name, fleet, node string, phase corev1.PodPhase) *corev1.Pod {
	return &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Name: name, Namespace: "tuist-image-builds",
			Labels: map[string]string{imageBuilderComponentLabel: imageBuilderComponent},
		},
		Spec: corev1.PodSpec{
			NodeName:     node,
			NodeSelector: map[string]string{fleetNodePoolLabel: fleet},
			Containers: []corev1.Container{{
				Name: "builder",
				Resources: corev1.ResourceRequirements{Requests: corev1.ResourceList{
					corev1.ResourceMemory: resource.MustParse("4Gi"),
					corev1.ResourceCPU:    resource.MustParse("2"),
				}},
			}},
			Overhead: corev1.ResourceList{
				corev1.ResourceMemory: resource.MustParse("3584Mi"),
				corev1.ResourceCPU:    resource.MustParse("250m"),
			},
		},
		Status: corev1.PodStatus{Phase: phase},
	}
}

func refusedBuilder(name, fleet string, refusedFor time.Duration) *corev1.Pod {
	pod := imageBuilderPod(name, fleet, "", corev1.PodPending)
	pod.Status.Conditions = []corev1.PodCondition{{
		Type:               corev1.PodScheduled,
		Status:             corev1.ConditionFalse,
		Reason:             corev1.PodReasonUnschedulable,
		Message:            "0/18 nodes are available: 1 Insufficient memory.",
		LastTransitionTime: metav1.NewTime(preemptionNow.Add(-refusedFor)),
	}}
	return pod
}

const builderBytes = 4*gib + 3584*1024*1024

func TestFleetBudgetKeepsImageBuildersOut(t *testing.T) {
	sourceBuild := imageBuilderPod("source-build", "runners-linux", "node-b", corev1.PodRunning)
	sourceBuild.Namespace = "tuist-image-sourcebuilds"
	r, _ := sandboxFixture(t,
		sourceBuild,
		linuxNode("node-a", 64),
		linuxNode("node-b", 64),
		imageBuilderPod("bound", "runners-linux", "node-a", corev1.PodRunning),
		refusedBuilder("refused", "runners-linux", 10*time.Second),
		// Not refused long enough, another fleet's, outside the fleet, done.
		refusedBuilder("just-created", "runners-linux", 2*time.Second),
		refusedBuilder("other-fleet", "runners-other", time.Minute),
		imageBuilderPod("elsewhere", "runners-linux", "node-c", corev1.PodRunning),
		imageBuilderPod("done", "runners-linux", "node-b", corev1.PodSucceeded),
	)
	r.MemReserveFraction = 1
	r.ImageBuildsNamespace = "tuist-image-builds"

	memory, err := r.fleetAllocatableResource(context.Background(), "runners-linux", corev1.ResourceMemory)
	if err != nil {
		t.Fatal(err)
	}
	if want := 128*gib - 2*builderBytes; memory != want {
		t.Fatalf("memory budget = %d, want %d (the bound and the refused builder out)", memory, want)
	}

	// Dockerfile builds run in a second namespace; both count.
	r.ImageBuildsNamespace = "tuist-image-builds,tuist-image-sourcebuilds"
	memory, err = r.fleetAllocatableResource(context.Background(), "runners-linux", corev1.ResourceMemory)
	if err != nil {
		t.Fatal(err)
	}
	if want := 128*gib - 3*builderBytes; memory != want {
		t.Fatalf("memory budget with source builds = %d, want %d", memory, want)
	}
	cpu, err := r.fleetAllocatableResource(context.Background(), "runners-linux", corev1.ResourceCPU)
	if err != nil {
		t.Fatal(err)
	}
	if want := int64(128_000 - 3*2250); cpu != want {
		t.Fatalf("CPU budget = %d, want %d", cpu, want)
	}

	r.ImageBuildsNamespace = ""
	if memory, _ := r.fleetAllocatableResource(context.Background(), "runners-linux", corev1.ResourceMemory); memory != 128*gib {
		t.Fatalf("memory budget without account images = %d, want the whole fleet", memory)
	}
}

// fullLinuxNode is a 32 GiB node with one busy and three idle 8 GiB runners.
func fullLinuxNode(pool *tuistv1.RunnerPool) []client.Object {
	return []client.Object{
		pool,
		linuxNode("node-a", 32),
		busyLinuxRunner("busy", pool.Name, "node-a", 8),
		idleLinuxRunner("idle-old", pool.Name, "node-a", 8, time.Hour),
		idleLinuxRunner("idle-young", pool.Name, "node-a", 8, 10*time.Minute),
		idleLinuxRunner("idle-just-warm", pool.Name, "node-a", 8, 30*time.Second),
	}
}

func TestAutoscaler_ScalesDownForAWaitingImageBuilder(t *testing.T) {
	for _, tt := range []struct {
		name    string
		builder *corev1.Pod
		want    int32
	}{
		{name: "refused for capacity", builder: refusedBuilder("builder", "runners-linux", 10*time.Second), want: 3},
		{name: "no builder", want: 4},
	} {
		t.Run(tt.name, func(t *testing.T) {
			pool := linuxFleetPool("linux-8gb", 4, 8192, 0, 10)
			objs := fullLinuxNode(pool)
			if tt.builder != nil {
				objs = append(objs, tt.builder)
			}
			r, c := sandboxFixture(t, objs...)
			r.MemReserveFraction = 1
			r.ImageBuildsNamespace = "tuist-image-builds"

			reconcileOnce(t, r, pool.Name)
			got := &tuistv1.RunnerPool{}
			_ = c.Get(context.Background(), client.ObjectKeyFromObject(pool), got)
			if got.Spec.Replicas != tt.want {
				t.Fatalf("Replicas = %d, want %d", got.Spec.Replicas, tt.want)
			}
		})
	}
}

// Within the pool's scale-down cooldown the builder is starved demand that
// the oldest idle runner past its warm grace yields to; the busy one never.
func TestAutoscaler_RetiresAnIdleRunnerForAWaitingImageBuilderDuringCooldown(t *testing.T) {
	for _, tt := range []struct {
		name    string
		builder *corev1.Pod
		want    string
	}{
		{name: "refused for capacity", builder: refusedBuilder("builder", "runners-linux", 10*time.Second), want: "[idle-old=account-image-builds]"},
		{name: "not refused yet", builder: refusedBuilder("builder", "runners-linux", 2*time.Second), want: "[]"},
		{name: "no builder", want: "[]"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			pool := linuxFleetPool("linux-8gb", 4, 8192, 0, 10)
			pool.Spec.Autoscaling.ScaleDownCooldownSeconds = ptr.To[int32](300)
			pool.Status.LastScaleDownAt = &metav1.Time{Time: preemptionNow.Add(-time.Minute)}
			objs := fullLinuxNode(pool)
			if tt.builder != nil {
				objs = append(objs, tt.builder)
			}
			r, c := sandboxFixture(t, objs...)
			r.MemReserveFraction = 1
			r.ImageBuildsNamespace = "tuist-image-builds"

			reconcileOnce(t, r, pool.Name)
			if marked := markedPods(t, c, pool.Name); fmt.Sprint(marked) != tt.want {
				t.Fatalf("marked = %v, want %s", marked, tt.want)
			}
			if tt.want == "[]" {
				return
			}
			got := &tuistv1.RunnerPool{}
			_ = c.Get(context.Background(), client.ObjectKeyFromObject(pool), got)
			if got.Spec.Replicas != 3 {
				t.Fatalf("Replicas = %d, want 3 so the freed seat is not refilled", got.Spec.Replicas)
			}

			// The next tick sees that runner leaving and takes no other.
			reconcileOnce(t, r, pool.Name)
			if marked := markedPods(t, c, pool.Name); len(marked) != 1 {
				t.Fatalf("marked = %v after a second tick, want still one", marked)
			}
		})
	}
}
