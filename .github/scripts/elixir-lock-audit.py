#!/usr/bin/env python3
"""Audit every tracked mix.lock against OSV, git-pinned dependencies included.

`mix hex.audit` and OSV only see Hex packages. A git dependency (a fork, or an
upstream branch) has no Hex version, so scanners skip it, and a fork that falls
behind upstream security releases stays invisible. This script reads the
version a git dependency declares in its own mix.exs at the locked commit and
checks that version against the Hex advisories for the same package.

Every `mix.lock` git tracks is audited, so a second lockfile, such as an app's
nested Storybook, cannot be missed. Findings that are accepted go in
`.github/elixir-audit-ignore` with a reason. Exit status 1 means unaccepted
findings remain.

Usage: elixir-lock-audit.py [--root DIR] [--ignore FILE] [LOCKFILE ...]
"""

import argparse
import json
import pathlib
import re
import subprocess
import sys
import urllib.request

OSV_BATCH = "https://api.osv.dev/v1/querybatch"
OSV_VULN = "https://api.osv.dev/v1/vulns/{}"
RAW = "https://raw.githubusercontent.com/{owner}/{repo}/{sha}/{path}"
UNRESOLVED = "git-unresolved"

HEX_RE = re.compile(r'^\s*"([\w]+)": \{:hex, :([\w]+), "([^"]+)"', re.M)
GIT_RE = re.compile(r'^\s*"([\w]+)": \{:git, "([^"]+)", "([0-9a-f]{40})", \[([^\]]*)\]', re.M)
SPARSE_RE = re.compile(r'sparse: "([^"]+)"')
VERSION_RE = re.compile(r'(?:\bversion:\s*|@version\s+)"([^"]+)"')
GITHUB_RE = re.compile(r"github\.com[/:]([^/]+)/([^/]+?)(?:\.git)?/?$")


def http_json(url, payload=None):
    data = json.dumps(payload).encode() if payload is not None else None
    request = urllib.request.Request(url, data=data, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=60) as response:
        return json.load(response)


def http_text(url):
    try:
        with urllib.request.urlopen(url, timeout=60) as response:
            return response.read().decode()
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise


def parse_lock(text):
    """Return [(lock key, package, version or None, source)] for Hex and git entries."""
    entries = [(key, package, version, "hex") for key, package, version in HEX_RE.findall(text)]
    for key, url, sha, opts in GIT_RE.findall(text):
        sparse = SPARSE_RE.search(opts)
        entries.append((key, key, None, {"url": url, "sha": sha, "sparse": sparse and sparse.group(1)}))
    return entries


def git_version(source, fetch=http_text):
    """The version the dependency's mix.exs declares at the locked commit, or None."""
    match = GITHUB_RE.search(source["url"])
    if not match:
        return None
    path = f"{source['sparse'].strip('/')}/mix.exs" if source["sparse"] else "mix.exs"
    text = fetch(RAW.format(owner=match.group(1), repo=match.group(2), sha=source["sha"], path=path))
    version = text and VERSION_RE.search(text)
    return version.group(1) if version else None


def osv_findings(queries, post=http_json):
    """Map (package, version) to the advisory IDs OSV reports for it in the Hex ecosystem."""
    keys = sorted(set(queries))
    found = {}
    for start in range(0, len(keys), 500):
        batch = keys[start:start + 500]
        body = {"queries": [{"package": {"name": p, "ecosystem": "Hex"}, "version": v} for p, v in batch]}
        for key, result in zip(batch, post(OSV_BATCH, body)["results"]):
            ids = sorted(v["id"] for v in result.get("vulns", []))
            # OSV lists GHSA and EEF records for the same flaw; keep the EEF one when both exist.
            eef = [i for i in ids if i.startswith("EEF-")]
            found[key] = eef or ids
    return found


def load_ignores(path):
    """`lockfile package ADVISORY_ID` per line, the lockfile relative to the repository root.

    ADVISORY_ID may be `git-unresolved`. `#` starts a comment. Entries are scoped to one
    lockfile so that accepting a finding in one app never hides it in another.
    """
    ignores = set()
    if path.exists():
        for line in path.read_text().splitlines():
            fields = line.split("#", 1)[0].split()
            if fields:
                if len(fields) != 3:
                    raise SystemExit(f"{path}: expected `lockfile package ADVISORY_ID`, got: {line!r}")
                ignores.add(tuple(fields))
    return ignores


def relative(lockfile, root):
    lockfile = lockfile.resolve()
    return lockfile.relative_to(root) if lockfile.is_relative_to(root) else lockfile


def audit(lockfiles, ignores, root, fetch=http_text, post=http_json):
    """Return [(lockfile, package, version, advisory, origin)] findings that are not ignored."""
    resolved = []
    findings = []
    for lockfile in lockfiles:
        for key, package, version, source in parse_lock(lockfile.read_text()):
            origin = "hex"
            if source != "hex":
                origin = f"git {source['url']}@{source['sha'][:12]}"
                version = git_version(source, fetch)
                if version is None:
                    findings.append((lockfile, package, "?", UNRESOLVED, origin))
                    continue
            resolved.append((lockfile, package, version, origin))
    advisories = osv_findings([(p, v) for _, p, v, _ in resolved], post)
    for lockfile, package, version, origin in resolved:
        for advisory in advisories[(package, version)]:
            findings.append((lockfile, package, version, advisory, origin))
    return [f for f in findings if (str(relative(f[0], root)), f[1], f[3]) not in ignores]


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--root", type=pathlib.Path, default=pathlib.Path.cwd())
    parser.add_argument("--ignore", type=pathlib.Path)
    parser.add_argument("lockfiles", nargs="*", type=pathlib.Path)
    args = parser.parse_args(argv)
    root = args.root.resolve()
    lockfiles = args.lockfiles or [
        root / p for p in subprocess.run(
            ["git", "-C", str(root), "ls-files", "mix.lock", "*/mix.lock"],
            check=True, capture_output=True, text=True,
        ).stdout.split()
    ]
    ignores = load_ignores(args.ignore or root / ".github/elixir-audit-ignore")
    findings = audit(lockfiles, ignores, root)
    print(f"Audited {len(lockfiles)} lockfiles.")
    for lockfile, package, version, advisory, origin in sorted(findings, key=lambda f: (str(f[0]), f[1], f[3])):
        where = relative(lockfile, root)
        if advisory == UNRESOLVED:
            print(f"::error file={where}::{package} ({origin}) declares no version in its mix.exs, "
                  f"so its advisories cannot be checked. Pin a Hex release or add `{where} {package} "
                  f"{UNRESOLVED}` to .github/elixir-audit-ignore with a reason.")
        else:
            print(f"::error file={where}::{package} {version} ({origin}) is affected by {advisory}: "
                  f"https://osv.dev/vulnerability/{advisory}")
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
