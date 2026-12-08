package sandbox

import (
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

	for result, want := range map[string]float64{"ok": 1, "refused": 3, "error": 1} {
		if got := testutil.ToFloat64(m.Operations.WithLabelValues("pause", result)); got != want {
			t.Errorf("pause %s = %v, want %v", result, got, want)
		}
	}
}
