package controllers

import (
	"context"
	"fmt"
	"testing"
	"time"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/util/workqueue"
	"sigs.k8s.io/controller-runtime/pkg/controller"
	"sigs.k8s.io/controller-runtime/pkg/event"
	"sigs.k8s.io/controller-runtime/pkg/handler"
	"sigs.k8s.io/controller-runtime/pkg/reconcile"
	"sigs.k8s.io/controller-runtime/pkg/source"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
)

// Every instance requeues itself, so once there are more instances than the
// workers can cycle within the requeue interval the queue is never empty. A
// controller restart lists every instance again, and an instance that has not
// been reconciled since must still get its turn behind instances that keep
// requeueing, otherwise it is never reconciled until something it owns changes.
func TestRestartListedInstanceIsReconciledWhileOthersKeepRequeueing(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	listed := types.NamespacedName{Namespace: "kura", Name: "kura-listed"}
	reconciledListed := make(chan struct{})
	reconciler := reconcile.Func(func(ctx context.Context, req reconcile.Request) (reconcile.Result, error) {
		if req.NamespacedName == listed {
			close(reconciledListed)
			return reconcile.Result{}, nil
		}
		time.Sleep(5 * time.Millisecond)
		return reconcile.Result{RequeueAfter: time.Nanosecond}, nil
	})

	options := kuraInstanceControllerOptions()
	options.Reconciler = reconciler
	options.SkipNameValidation = ptr(true)
	c, err := controller.NewUnmanaged("kurainstance-queue-test", options)
	if err != nil {
		t.Fatal(err)
	}

	events := source.Func(func(ctx context.Context, q workqueue.TypedRateLimitingInterface[reconcile.Request]) error {
		enqueue := handler.EnqueueRequestForObject{}
		for i := 0; i < 8*maxConcurrentReconciles; i++ {
			busy := &kurav1alpha1.KuraInstance{ObjectMeta: metav1.ObjectMeta{Namespace: "kura", Name: fmt.Sprintf("kura-busy-%d", i)}}
			enqueue.Create(ctx, event.CreateEvent{Object: busy}, q)
		}
		instance := &kurav1alpha1.KuraInstance{ObjectMeta: metav1.ObjectMeta{Namespace: listed.Namespace, Name: listed.Name}}
		enqueue.Create(ctx, event.CreateEvent{Object: instance, IsInInitialList: true}, q)
		return nil
	})
	if err := c.Watch(events); err != nil {
		t.Fatal(err)
	}
	go func() { _ = c.Start(ctx) }()

	select {
	case <-reconciledListed:
	case <-time.After(3 * time.Second):
		t.Fatal("instance listed at startup was never reconciled while other instances kept requeueing")
	}
}
