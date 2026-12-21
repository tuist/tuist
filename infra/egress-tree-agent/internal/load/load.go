// Package load turns the tree's per-class byte counters into the recent
// egress rates the agent publishes on its Node, so kura-controller can place
// an account's primary on the box with the most room (see
// infra/kura-controller/controllers/primary_placement.go).
package load

import (
	"encoding/json"
	"math"
	"time"
)

// Annotation is the Node annotation the agent writes and kura-controller
// reads. Its value is a JSON Report.
const Annotation = "tuist.dev/kura-egress-load"

// Class identifies one tenant class's counter. The account rides with the
// minor because the controller can hand a freed minor to another account, and
// a counter must never be differenced across that change.
type Class struct {
	Minor   uint16
	Account string
}

// Report is the published reading. Rates are in Mbit/s, averaged over
// WindowSeconds ending at ObservedAt. TotalMbps counts every tenant class,
// including accounts too small to list; traffic outside the tree (the
// unshaped sibling-sync bypass, the private-network class) is not in it.
type Report struct {
	ObservedAt    time.Time          `json:"observedAt"`
	WindowSeconds int64              `json:"windowSeconds"`
	BudgetMbps    int64              `json:"budgetMbps"`
	TotalMbps     float64            `json:"totalMbps"`
	Accounts      map[string]float64 `json:"accounts"`
}

// MinAccountMbps keeps idle tenants out of the annotation. They still count in
// TotalMbps.
const MinAccountMbps = 1.0

// minSpan is the shortest stretch of samples a report is computed over, so a
// freshly started agent does not publish a rate from one second of traffic.
const minSpan = 30 * time.Second

type sample struct {
	at       time.Time
	counters map[Class]uint64
}

// Tracker keeps the samples of the last Window and reports the rate across
// them.
type Tracker struct {
	Window  time.Duration
	samples []sample
}

// Observe records one reading of every class counter.
func (t *Tracker) Observe(now time.Time, counters map[Class]uint64) {
	copied := make(map[Class]uint64, len(counters))
	for class, bytes := range counters {
		copied[class] = bytes
	}
	t.samples = append(t.samples, sample{at: now, counters: copied})
	// Keep the newest sample at least Window old as the baseline.
	cut := 0
	for i := 1; i < len(t.samples); i++ {
		if now.Sub(t.samples[i].at) >= t.Window {
			cut = i
		}
	}
	t.samples = t.samples[cut:]
}

// Report returns the rates between the oldest retained sample and the newest.
// ok is false until the samples span minSpan. A class absent from either end,
// or whose counter went backwards (the tree or class was recreated), adds
// nothing: its rate over the window is unknown, not zero, but leaving it out
// only ever understates a box's load for one window.
func (t *Tracker) Report(budgetMbps int64) (Report, bool) {
	if len(t.samples) < 2 {
		return Report{}, false
	}
	first, last := t.samples[0], t.samples[len(t.samples)-1]
	span := last.at.Sub(first.at)
	if span < minSpan {
		return Report{}, false
	}
	seconds := span.Seconds()
	perAccount := map[string]float64{}
	total := 0.0
	for class, end := range last.counters {
		start, ok := first.counters[class]
		if !ok || end < start {
			continue
		}
		mbps := float64(end-start) * 8 / 1e6 / seconds
		perAccount[class.Account] += mbps
		total += mbps
	}
	accounts := map[string]float64{}
	for account, mbps := range perAccount {
		if account != "" && mbps >= MinAccountMbps {
			accounts[account] = round(mbps)
		}
	}
	return Report{
		ObservedAt:    last.at.UTC().Truncate(time.Second),
		WindowSeconds: int64(math.Round(seconds)),
		BudgetMbps:    budgetMbps,
		TotalMbps:     round(total),
		Accounts:      accounts,
	}, true
}

// Encode renders the annotation value.
func (r Report) Encode() (string, error) {
	raw, err := json.Marshal(r)
	return string(raw), err
}

func round(mbps float64) float64 {
	return math.Round(mbps*10) / 10
}
