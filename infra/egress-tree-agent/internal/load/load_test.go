package load

import (
	"encoding/json"
	"testing"
	"time"
)

var t0 = time.Date(2026, 12, 16, 9, 0, 0, 0, time.UTC)

// 75 MB in 60 s is 10 Mbit/s.
const tenMbpsPerMinute = 75_000_000

func TestReportRatesAcrossTheWindowPerAccount(t *testing.T) {
	tracker := &Tracker{Window: 5 * time.Minute}
	acme, acmePrivate := Class{Minor: 0x100, Account: "acme"}, Class{Minor: 0x101, Account: "acme"}
	globex := Class{Minor: 0x200, Account: "globex"}
	for minute := 0; minute <= 7; minute++ {
		tracker.Observe(t0.Add(time.Duration(minute)*time.Minute), map[Class]uint64{
			acme:        uint64(minute) * 60 * tenMbpsPerMinute,
			acmePrivate: uint64(minute) * 5 * tenMbpsPerMinute,
			// Bursts only in the last minute: averaged over the 5-minute
			// window, not reported at its instantaneous rate.
			globex: map[bool]uint64{true: 50 * tenMbpsPerMinute}[minute == 7],
		})
	}
	report, ok := tracker.Report(1000)
	if !ok {
		t.Fatal("no report after seven minutes of samples")
	}
	if report.WindowSeconds != 300 {
		t.Fatalf("window = %ds, want the 300s window, not the whole history", report.WindowSeconds)
	}
	if got := report.Accounts["acme"]; got != 650 {
		t.Fatalf("acme = %v Mbps, want both its classes summed to 650", got)
	}
	if got := report.Accounts["globex"]; got != 100 {
		t.Fatalf("globex = %v Mbps, want its one-minute 500 Mbps burst averaged to 100", got)
	}
	if report.TotalMbps != 750 || report.BudgetMbps != 1000 || !report.ObservedAt.Equal(t0.Add(7*time.Minute)) {
		t.Fatalf("report = %+v", report)
	}
}

func TestReportWaitsForEnoughHistory(t *testing.T) {
	tracker := &Tracker{Window: 5 * time.Minute}
	class := Class{Minor: 0x100, Account: "acme"}
	tracker.Observe(t0, map[Class]uint64{class: 0})
	if _, ok := tracker.Report(1000); ok {
		t.Fatal("reported from a single sample")
	}
	tracker.Observe(t0.Add(10*time.Second), map[Class]uint64{class: 1_000_000})
	if _, ok := tracker.Report(1000); ok {
		t.Fatal("reported from ten seconds of traffic")
	}
	tracker.Observe(t0.Add(time.Minute), map[Class]uint64{class: tenMbpsPerMinute})
	if _, ok := tracker.Report(1000); !ok {
		t.Fatal("no report after a minute")
	}
}

// A recreated tree resets its counters. Differencing across the reset would
// wrap to an absurd rate; a class whose minor went to another account must not
// be charged to the new one.
func TestReportSkipsResetCountersAndReassignedMinors(t *testing.T) {
	tracker := &Tracker{Window: 5 * time.Minute}
	reset := Class{Minor: 0x100, Account: "acme"}
	before, after := Class{Minor: 0x200, Account: "old"}, Class{Minor: 0x200, Account: "new"}
	steady := Class{Minor: 0x300, Account: "globex"}
	tracker.Observe(t0, map[Class]uint64{reset: 900 * tenMbpsPerMinute, before: 0, steady: 0})
	tracker.Observe(t0.Add(time.Minute), map[Class]uint64{reset: tenMbpsPerMinute, after: 10 * tenMbpsPerMinute, steady: 2 * tenMbpsPerMinute})
	report, ok := tracker.Report(1000)
	if !ok {
		t.Fatal("no report")
	}
	if report.TotalMbps != 20 || len(report.Accounts) != 1 || report.Accounts["globex"] != 20 {
		t.Fatalf("report = %+v, want only globex's 20 Mbps", report)
	}
}

func TestReportLeavesIdleAccountsOutButCountsThem(t *testing.T) {
	tracker := &Tracker{Window: 5 * time.Minute}
	tracker.Observe(t0, map[Class]uint64{{Minor: 1, Account: "idle"}: 0, {Minor: 2, Account: "busy"}: 0})
	tracker.Observe(t0.Add(time.Minute), map[Class]uint64{{Minor: 1, Account: "idle"}: 7_000_000, {Minor: 2, Account: "busy"}: tenMbpsPerMinute})
	report, _ := tracker.Report(1000)
	encoded, err := report.Encode()
	if err != nil {
		t.Fatal(err)
	}
	var decoded Report
	if err := json.Unmarshal([]byte(encoded), &decoded); err != nil {
		t.Fatal(err)
	}
	if _, listed := decoded.Accounts["idle"]; listed || decoded.Accounts["busy"] != 10 || decoded.TotalMbps != 10.9 {
		t.Fatalf("decoded = %+v, want busy listed, idle counted only in the total", decoded)
	}
}
