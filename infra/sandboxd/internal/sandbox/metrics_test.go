package sandbox

import (
	"context"
	"errors"
	"fmt"
	"testing"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/testutil"
)

func TestObserveCountsRefusalsApartFromErrors(t *testing.T) {
	m := NewMetrics(prometheus.NewRegistry())

	m.observe("pause", nil)
	m.observe("pause", fmt.Errorf("%w: sbx", ErrDisksLoading))
	m.observe("pause", fmt.Errorf("%w: sbx", ErrBusy))
	m.observe("pause", fmt.Errorf("%w: sbx", ErrPausing))
	m.observe("pause", errors.New("snapshot failed"))

	for result, want := range map[string]float64{"ok": 1, "refused": 2, "busy": 1, "error": 1} {
		if got := testutil.ToFloat64(m.Operations.WithLabelValues("pause", result)); got != want {
			t.Errorf("pause %s = %v, want %v", result, got, want)
		}
	}
}

func TestObserveCountsCancelledArchivesApartFromErrors(t *testing.T) {
	m := NewMetrics(prometheus.NewRegistry())

	m.observe("archive", ErrArchiveInterrupted)
	// What an archive answers when its connection ends mid-upload.
	m.observe("archive", fmt.Errorf("archiving /rootfs.ext4: %w", context.Canceled))
	m.observe("archive", fmt.Errorf("archiving /rootfs.ext4: %w", context.DeadlineExceeded))
	m.observe("archive", errors.New("uploading part 3: 503 Service Unavailable"))

	for result, want := range map[string]float64{"cancelled": 2, "error": 2} {
		if got := testutil.ToFloat64(m.Operations.WithLabelValues("archive", result)); got != want {
			t.Errorf("archive %s = %v, want %v", result, got, want)
		}
	}
}
