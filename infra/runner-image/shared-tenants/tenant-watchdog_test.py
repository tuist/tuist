#!/usr/bin/env python3
"""Unit tests for tenant-watchdog.py (runs on Linux and macOS)."""

import importlib.util
import json
import os
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("tenant_watchdog", os.path.join(HERE, "tenant-watchdog.py"))
wd = importlib.util.module_from_spec(spec)
spec.loader.exec_module(wd)

GIB = wd.GIB
CFG = dict(wd.DEFAULTS)
IDLE = {"idle_cores": 6.0, "pressure": wd.PRESSURE_NORMAL}
BUSY = {"idle_cores": 0.2, "pressure": wd.PRESSURE_NORMAL}
A, B = 601, 602


def run(ticks, cfg=CFG):
    """ticks: [(now, samples, system)]; returns [(now, action, uid)]."""
    states, out = {}, []
    for now, samples, system in ticks:
        out += [(now, action, uid) for action, uid, _ in wd.decide(now, samples, system, cfg, states)]
    return out


class DecideTests(unittest.TestCase):
    def test_cpu_over_budget_on_an_idle_vm_is_left_alone(self):
        ticks = [(t, {A: (600.0, GIB)}, IDLE) for t in range(0, 1000, 2)]
        self.assertEqual(run(ticks), [])

    def test_cpu_hog_on_a_contended_vm_is_throttled_then_shut_down_then_killed(self):
        # Kill repeats every kill_after_s while the tenant stays over budget.
        ticks = [(t, {A: (700.0, GIB), B: (90.0, GIB)}, BUSY) for t in range(0, 334, 2)]
        self.assertEqual(run(ticks), [(0, "throttle", A), (300, "shutdown_devices", A), (316, "kill", A),
                                      (332, "kill", A)])

    def test_cpu_grace_outlasts_a_boot(self):
        # A boot or clone saturates the VM for 60 to 90 s; it must not escalate.
        ticks = [(t, {A: (790.0, GIB)}, BUSY) for t in range(0, 92, 2)]
        ticks += [(t, {A: (20.0, GIB)}, IDLE) for t in range(92, 200, 2)]
        self.assertEqual(run(ticks), [(0, "throttle", A), (102, "unthrottle", A)])

    def test_memory_over_budget_escalates_after_its_grace(self):
        ticks = [(t, {A: (10.0, 7 * GIB)}, IDLE) for t in range(0, 60, 2)]
        self.assertEqual(run(ticks), [(0, "throttle", A), (30, "shutdown_devices", A), (46, "kill", A)])

    def test_memory_over_budget_under_warn_pressure_shuts_down_at_once(self):
        warn = {"idle_cores": 6.0, "pressure": wd.PRESSURE_WARN}
        self.assertEqual(run([(0, {A: (10.0, 7 * GIB)}, warn)]), [(0, "throttle", A), (0, "shutdown_devices", A)])

    def test_just_under_budget_is_fine(self):
        ticks = [(t, {A: (199.0, 6 * GIB - 1)}, BUSY) for t in range(0, 400, 2)]
        self.assertEqual(run(ticks), [])

    def test_a_brief_dip_does_not_reset_escalation_but_recovery_does(self):
        hog = {A: (10.0, 7 * GIB)}
        ok = {A: (10.0, GIB)}
        ticks = [(0, hog, IDLE), (20, ok, IDLE), (24, hog, IDLE), (40, hog, IDLE), (54, hog, IDLE)]
        # The dip at 20 lasted under recover_s, so the tenant stays throttled,
        # but the memory grace restarts at 24 (over continuously since then).
        self.assertEqual(run(ticks), [(0, "throttle", A), (54, "shutdown_devices", A)])

    def test_critical_pressure_shuts_down_the_largest_tenant_only(self):
        critical = {"idle_cores": 6.0, "pressure": wd.PRESSURE_CRITICAL}
        samples = {A: (10.0, 3 * GIB), B: (10.0, 5 * GIB)}
        self.assertEqual(run([(0, samples, critical)]), [(0, "shutdown_devices", B)])

    def test_critical_pressure_does_not_pile_on_when_a_tenant_was_just_escalated(self):
        critical = {"idle_cores": 6.0, "pressure": wd.PRESSURE_CRITICAL}
        samples = {A: (10.0, 7 * GIB), B: (10.0, 5 * GIB)}
        self.assertEqual(run([(0, samples, critical)]), [(0, "throttle", A), (0, "shutdown_devices", A)])

    def test_state_of_a_gone_tenant_is_forgotten(self):
        states = {}
        wd.decide(0, {A: (10.0, 7 * GIB)}, IDLE, CFG, states)
        wd.decide(2, {}, IDLE, CFG, states)
        self.assertEqual(states, {})

    def test_one_tenant_over_budget_leaves_the_other_alone(self):
        ticks = [(t, {A: (10.0, 7 * GIB), B: (10.0, 2 * GIB)}, IDLE) for t in range(0, 100, 2)]
        self.assertTrue(all(uid == A for _, _, uid in run(ticks)))


class CapacityTests(unittest.TestCase):
    def test_room(self):
        self.assertIsNone(wd.capacity_refusal(8 * GIB, 4.0, wd.PRESSURE_NORMAL, CFG))

    def test_refusals(self):
        self.assertIn("pressure", wd.capacity_refusal(8 * GIB, 4.0, wd.PRESSURE_WARN, CFG))
        self.assertIn("free", wd.capacity_refusal(4 * GIB - 1, 4.0, wd.PRESSURE_NORMAL, CFG))
        self.assertIn("idle cores", wd.capacity_refusal(8 * GIB, 1.9, wd.PRESSURE_NORMAL, CFG))


TOP = """Processes: 512 total, 3 running, 509 sleeping, 2000 threads
2026/12/21 10:00:00
Load Avg: 1.00, 1.00, 1.00
CPU usage: 50.0% user, 50.0% sys, 0.0% idle
PhysMem: 10G used (2G wired, 1G compressor), 14G unused.

PID    UID  %CPU MEM
999    601  99.0 9G
Processes: 512 total, 3 running, 509 sleeping, 2000 threads
2026/12/21 10:00:02
Load Avg: 1.00, 1.00, 1.00
CPU usage: 12.5% user, 6.25% sys, 81.25% idle
PhysMem: 10G used (2G wired, 1G compressor), 14G unused.

PID    UID  %CPU MEM
1234   601  150.3 1024M+
1235   601  20.0 512K
1300   602  0.0  1.5G-
1      0    1.0  30M
88     501  3.0  200M
"""


class ParseTests(unittest.TestCase):
    def test_parse_top_uses_the_last_sample_and_sums_per_tenant(self):
        samples, idle = wd.parse_top(TOP, 8, 600, 59999)
        self.assertEqual(idle, 6.5)
        self.assertAlmostEqual(samples[601][0], 170.3)
        self.assertEqual(samples[601][1], GIB + 512 * 1024)
        self.assertEqual(samples[602], (0.0, int(1.5 * GIB)))
        self.assertNotIn(0, samples)
        self.assertNotIn(501, samples)

    def test_parse_size(self):
        self.assertEqual(wd.parse_size("12"), 12)
        self.assertEqual(wd.parse_size("3B"), 3)
        self.assertEqual(wd.parse_size("2M+"), 2 << 20)
        self.assertRaises(ValueError, wd.parse_size, "N/A")

    def test_load_config_overrides_and_rejects_unknown_keys(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "watchdog.json")
            self.assertEqual(wd.load_config(path), wd.DEFAULTS)
            with open(path, "w") as f:
                json.dump({"mem_gib": 4, "cpu_grace_s": 10}, f)
            cfg = wd.load_config(path)
            self.assertEqual((cfg["mem_gib"], cfg["cpu_grace_s"]), (4.0, 10))
            with open(path, "w") as f:
                json.dump({"mem_gb": 4}, f)
            self.assertRaises(ValueError, wd.load_config, path)


class AdmitTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.lock = os.path.join(self.tmp.name, "admit.lock")
        self.marker = os.path.join(self.tmp.name, "ran")
        self.cmd = [sys.executable, "-c", f"open({self.marker!r}, 'w')"]

    def tearDown(self):
        self.tmp.cleanup()

    def test_runs_the_command_when_there_is_room(self):
        rc = wd.admit(self.cmd, CFG, lambda: (8 * GIB, 4.0, wd.PRESSURE_NORMAL), self.lock)
        self.assertEqual(rc, 0)
        self.assertTrue(os.path.exists(self.marker))

    def test_refuses_without_running_when_full(self):
        rc = wd.admit(self.cmd, CFG, lambda: (GIB, 4.0, wd.PRESSURE_NORMAL), self.lock)
        self.assertEqual(rc, wd.EX_TEMPFAIL)
        self.assertFalse(os.path.exists(self.marker))

    def test_passes_the_command_exit_code_through(self):
        rc = wd.admit([sys.executable, "-c", "raise SystemExit(3)"], CFG, lambda: (8 * GIB, 4.0, 1), self.lock)
        self.assertEqual(rc, 3)

    def test_refuses_when_another_admitted_command_holds_the_lock(self):
        import fcntl
        holder = open(self.lock, "a")
        fcntl.flock(holder, fcntl.LOCK_EX)
        clock = iter(range(0, 10000, 100))
        try:
            rc = wd.admit(self.cmd, CFG, lambda: (8 * GIB, 4.0, 1), self.lock,
                          clock=lambda: next(clock), sleep=lambda _: None)
        finally:
            holder.close()
        self.assertEqual(rc, wd.EX_TEMPFAIL)
        self.assertFalse(os.path.exists(self.marker))


if __name__ == "__main__":
    unittest.main()
