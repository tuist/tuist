#!/usr/bin/env python3
"""Offline tests for elixir-lock-audit.py: git-pinned dependencies and lockfile-scoped ignores."""

import importlib.util
import pathlib
import tempfile
import unittest

spec = importlib.util.spec_from_file_location(
    "audit", pathlib.Path(__file__).with_name("elixir-lock-audit.py")
)
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)

SHA = "393e26b2884b068342755af63be09472f18453d7"
LOCK = f'''%{{
  "bandit": {{:git, "https://github.com/tuist/bandit", "{SHA}", [branch: "fork"]}},
  "otel_ecto": {{:git, "https://github.com/open-telemetry/contrib.git", "{SHA}", [sparse: "instrumentation/otel_ecto"]}},
  "icons": {{:git, "https://github.com/acme/icons.git", "{SHA}", [tag: "v2", sparse: "optimized", depth: 1]}},
  "plug": {{:hex, :plug, "1.20.6", "abc", [:mix], [], "hexpm", "def"}},
}}
'''

FILES = {
    f"https://raw.githubusercontent.com/tuist/bandit/{SHA}/mix.exs": '@version "1.10.1"',
    f"https://raw.githubusercontent.com/open-telemetry/contrib/{SHA}/instrumentation/otel_ecto/mix.exs":
        'version: "1.2.0",',
}

# Only bandit 1.10.1 is affected, so a git pin read at the wrong version or path stays silent.
AFFECTED = {("bandit", "1.10.1"): ["EEF-CVE-2026-111101", "GHSA-jwh3-j29h-qfmw"]}


def fake_post(_url, body):
    return {"results": [
        {"vulns": [{"id": i} for i in AFFECTED.get((q["package"]["name"], q["version"]), [])]}
        for q in body["queries"]
    ]}


class AuditTest(unittest.TestCase):
    def run_audit(self, ignores=frozenset()):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory).resolve()
            lockfile = root / "registry" / "mix.lock"
            lockfile.parent.mkdir()
            lockfile.write_text(LOCK)
            found = audit.audit([lockfile], set(ignores), root, fetch=FILES.get, post=fake_post)
            return [(str(f[0].relative_to(root)), f[1], f[2], f[3]) for f in found]

    def test_git_pin_is_checked_at_the_version_its_mix_exs_declares(self):
        self.assertIn(("registry/mix.lock", "bandit", "1.10.1", "EEF-CVE-2026-111101"), self.run_audit())

    def test_duplicate_ghsa_record_is_dropped_in_favour_of_eef(self):
        self.assertNotIn("GHSA-jwh3-j29h-qfmw", [f[3] for f in self.run_audit()])

    def test_sparse_git_dependency_reads_its_subdirectory(self):
        self.assertNotIn("otel_ecto", [f[1] for f in self.run_audit()])

    def test_git_dependency_without_a_version_is_reported(self):
        self.assertIn(("registry/mix.lock", "icons", "?", audit.UNRESOLVED), self.run_audit())

    def test_ignores_apply_only_to_their_lockfile(self):
        other = {("server/mix.lock", "bandit", "EEF-CVE-2026-111101")}
        self.assertIn("bandit", [f[1] for f in self.run_audit(other)])
        own = {("registry/mix.lock", "bandit", "EEF-CVE-2026-111101")}
        self.assertNotIn("bandit", [f[1] for f in self.run_audit(own)])


if __name__ == "__main__":
    unittest.main()
