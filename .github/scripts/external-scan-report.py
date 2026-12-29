#!/usr/bin/env python3
"""Turns an external-vulnerability-scan.yml run into the report filed in Vanta.

Usage: external-scan-report.py <out-dir> <nuclei.jsonl> <preflight.tsv>

Reads the Nuclei JSONL findings and the preflight TSV (target, HTTP status,
whether Cloudflare challenged the scanner) and writes report.md and
report.html into <out-dir>. Scan metadata comes from the SCAN_* environment
variables the workflow sets. Exits 2 when there are HIGH or CRITICAL findings.
The workflow runs in a public repository and must not reveal findings, so it
encrypts this report and does not fail on that exit code.
"""

import html
import json
import os
import sys
from collections import Counter

SEVERITIES = ["critical", "high", "medium", "low", "info", "unknown"]
TRIAGE = (
    "Each finding is reviewed and remediated within the remediation timeframes of the "
    "Operations Security Policy, or documented as a false positive or accepted risk."
)


def load_findings(path):
    findings = []
    if os.path.exists(path):
        with open(path) as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    findings.append(json.loads(line))
                except json.JSONDecodeError:
                    # A run cut short by its timeout can leave a partial
                    # last line; report the findings written before it.
                    continue
    unique = {}
    for item in findings:
        info = item.get("info", {})
        key = (item.get("template-id"), item.get("matched-at"), item.get("matcher-name"))
        unique[key] = {
            "severity": (info.get("severity") or "unknown").lower(),
            "template": item.get("template-id", ""),
            "name": info.get("name", ""),
            "host": item.get("host", ""),
            "matched_at": item.get("matched-at", ""),
            "matcher": item.get("matcher-name", "") or "",
            "extracted": ", ".join(item.get("extracted-results") or [])[:200],
            "references": [r for r in (info.get("reference") or []) if r][:2],
        }
    order = {s: i for i, s in enumerate(SEVERITIES)}
    return sorted(unique.values(), key=lambda f: (order.get(f["severity"], 99), f["host"], f["template"]))


def load_preflight(path):
    rows = []
    with open(path) as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if len(parts) == 3:
                rows.append({"target": parts[0], "status": parts[1], "challenged": parts[2] == "yes"})
    return rows


def main():
    out_dir, findings_path, preflight_path = sys.argv[1:4]
    findings = load_findings(findings_path)
    preflight = load_preflight(preflight_path)
    counts = Counter(f["severity"] for f in findings)
    env = os.environ.get
    meta = [
        ("Scan date (UTC)", env("SCAN_STARTED_AT", "")),
        ("Scanner", f"Nuclei {env('SCAN_NUCLEI_VERSION', '')}, templates {env('SCAN_TEMPLATES_VERSION', '')}"),
        ("Scope", ", ".join(p["target"] for p in preflight)),
        ("Template selection", env("SCAN_TEMPLATE_SELECTION", "")),
        ("Load limits", env("SCAN_LOAD_LIMITS", "")),
        ("Source", f"{env('SCAN_SOURCE', 'GitHub Actions')} from GitHub-hosted runners, as any Internet client, with no Cloudflare edge exemptions"),
        ("Run", env("SCAN_RUN_URL", "")),
    ]
    blocking = counts["critical"] + counts["high"]
    verdict = (
        f"{blocking} HIGH or CRITICAL finding(s) require remediation under the vulnerability scanning policy."
        if blocking
        else "No HIGH or CRITICAL findings."
    )

    md = ["# External vulnerability scan report", "", "Tuist GmbH, public-facing production endpoints.", ""]
    md += [f"- **{k}:** {v}" for k, v in meta]
    md += ["", "## Result", "", verdict, "", "| Severity | Findings |", "| --- | --- |"]
    md += [f"| {s.capitalize()} | {counts.get(s, 0)} |" for s in SEVERITIES[:4]]
    md += ["", "## Coverage", "", "| Target | HTTP status of `/` | Challenged by Cloudflare |", "| --- | --- | --- |"]
    md += [f"| {p['target']} | {p['status']} | {'yes' if p['challenged'] else 'no'} |" for p in preflight]
    md += [
        "",
        "Requests Cloudflare challenges never reach the origin. A challenged target was assessed as an "
        "unauthenticated attacker sees it from the Internet: the edge, TLS and every path the edge rules exempt.",
        "",
        "## Findings",
        "",
    ]
    if findings:
        md += ["| Severity | Template | Name | Matched at | Detail |", "| --- | --- | --- | --- | --- |"]
        for f in findings:
            detail = " ".join(x for x in [f["matcher"], f["extracted"]] if x).replace("|", "\\|")
            md.append(f"| {f['severity'].upper()} | {f['template']} | {f['name']} | {f['matched_at']} | {detail} |")
    else:
        md.append("No findings at low severity or above.")
    md += [
        "",
        "## Triage",
        "",
        TRIAGE,
        "",
    ]
    markdown = "\n".join(md)

    def cell(value):
        return f"<td>{html.escape(str(value))}</td>"

    rows_meta = "".join(f"<tr><th>{html.escape(k)}</th>{cell(v)}</tr>" for k, v in meta)
    rows_counts = "".join(f"<tr>{cell(s.capitalize())}{cell(counts.get(s, 0))}</tr>" for s in SEVERITIES[:4])
    rows_cov = "".join(
        f"<tr>{cell(p['target'])}{cell(p['status'])}{cell('yes' if p['challenged'] else 'no')}</tr>" for p in preflight
    )
    rows_findings = "".join(
        f"<tr>{cell(f['severity'].upper())}{cell(f['template'])}{cell(f['name'])}{cell(f['matched_at'])}"
        f"{cell(' '.join(x for x in [f['matcher'], f['extracted']] if x))}</tr>"
        for f in findings
    ) or '<tr><td colspan="5">No findings at low severity or above.</td></tr>'
    page = f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>External vulnerability scan report</title>
<style>body{{font-family:system-ui,sans-serif;margin:2rem;max-width:72rem;color:#111}}
table{{border-collapse:collapse;margin:1rem 0;width:100%}}th,td{{border:1px solid #ccc;padding:.35rem .5rem;text-align:left;vertical-align:top;font-size:.9rem;word-break:break-word}}
th{{background:#f4f4f4}}</style></head><body>
<h1>External vulnerability scan report</h1><p>Tuist GmbH, public-facing production endpoints.</p>
<table>{rows_meta}</table>
<h2>Result</h2><p><strong>{html.escape(verdict)}</strong></p>
<table><tr><th>Severity</th><th>Findings</th></tr>{rows_counts}</table>
<h2>Coverage</h2><table><tr><th>Target</th><th>HTTP status of /</th><th>Challenged by Cloudflare</th></tr>{rows_cov}</table>
<p>Requests Cloudflare challenges never reach the origin. A challenged target was assessed as an unauthenticated attacker sees it from the Internet: the edge, TLS and every path the edge rules exempt.</p>
<h2>Findings</h2><table><tr><th>Severity</th><th>Template</th><th>Name</th><th>Matched at</th><th>Detail</th></tr>{rows_findings}</table>
<h2>Triage</h2><p>{html.escape(TRIAGE)}</p>
</body></html>
"""
    with open(os.path.join(out_dir, "report.md"), "w") as f:
        f.write(markdown)
    with open(os.path.join(out_dir, "report.html"), "w") as f:
        f.write(page)
    return 2 if blocking else 0


if __name__ == "__main__":
    sys.exit(main())
