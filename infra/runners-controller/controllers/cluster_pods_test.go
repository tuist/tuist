package controllers

import (
	"context"
	"strconv"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

// blockingPodReader answers each List with one Pod named after the read's
// number, and holds the first read until release is closed.
type blockingPodReader struct {
	client.Reader
	reads    atomic.Int32
	inFlight atomic.Int32
	most     atomic.Int32
	started  chan struct{}
	release  chan struct{}
}

func (b *blockingPodReader) List(_ context.Context, list client.ObjectList, _ ...client.ListOption) error {
	read := b.reads.Add(1)
	now := b.inFlight.Add(1)
	defer b.inFlight.Add(-1)
	for {
		most := b.most.Load()
		if now <= most || b.most.CompareAndSwap(most, now) {
			break
		}
	}
	if read == 1 {
		close(b.started)
		<-b.release
	}
	list.(*corev1.PodList).Items = []corev1.Pod{{ObjectMeta: metav1.ObjectMeta{Name: strconv.Itoa(int(read))}}}
	return nil
}

// Workers asking while a read is in flight wait for one shared read that
// starts after it, instead of each holding the whole cluster's Pods at once.
func TestClusterPodsSharesOneFreshReadAmongWaitingWorkers(t *testing.T) {
	reader := &blockingPodReader{started: make(chan struct{}), release: make(chan struct{})}
	var pods clusterPods
	ctx := context.Background()

	first := make(chan []corev1.Pod)
	go func() {
		got, err := pods.list(ctx, reader)
		if err != nil {
			t.Error(err)
		}
		first <- got
	}()
	<-reader.started

	const waiting = 11
	results := make([][]corev1.Pod, waiting)
	var asked, done sync.WaitGroup
	for i := range waiting {
		asked.Add(1)
		done.Add(1)
		go func() {
			defer done.Done()
			asked.Done()
			got, err := pods.list(ctx, reader)
			if err != nil {
				t.Error(err)
			}
			results[i] = got
		}()
	}
	asked.Wait()
	// Give an unshared reader's goroutines time to start their own reads.
	time.Sleep(50 * time.Millisecond)
	close(reader.release)
	done.Wait()

	if got := (<-first)[0].Name; got != "1" {
		t.Errorf("first worker got read %s, want 1", got)
	}
	for i, got := range results {
		if got[0].Name == "1" {
			t.Errorf("waiting worker %d got read 1, which started before it asked", i)
		}
	}
	if most := reader.most.Load(); most != 1 {
		t.Errorf("%d reads of every Pod ran at once, want 1", most)
	}
}
