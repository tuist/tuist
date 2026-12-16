---
name: breaking-gpui-layouts
description: "Stress-tests Luft's GPUI screens with realistic worst-case data, long names, Unicode, missing fields, empty lists, and large counts. Use when asked to break a UI, find layout edge cases, or verify that a GPUI screen handles real data. Not for web, SwiftUI, or Android UI."
license: MIT
---

# Breaking GPUI layouts

Adapted from Emil Kowalski's [break-ui](https://github.com/emilkowalski/skills/tree/f2a50de0df80919bea4a498af1c7d2b38bce5ebf/skills/break-ui), revision `f2a50de0df80919bea4a498af1c7d2b38bce5ebf`. Copyright (c) 2026 Emil Kowalski; see `LICENSE`. The upstream guide is preserved in `UPSTREAM.md`; this entry point adapts its scope and execution to Luft.

Read [UPSTREAM.md](UPSTREAM.md) and [CATALOG.md](CATALOG.md) before stress-testing. Apply them with these GPUI-specific adaptations:

- Render the actual GPUI component using existing fixtures or test data boundaries. Do not substitute an HTML mockup or add a permanent app-wide demo toggle. Keep temporary harnesses and controls local to validation unless the user requests them.
- Check the real sidebar or pane width, the supported minimum window size, normal and wide windows, light/dark appearance, and larger text where supported. Browser zoom, DOM attributes, CSS, and JavaScript formatting APIs are examples, not GPUI APIs. Use the project's Rust and GPUI equivalents after checking the pinned Zed source.
- Use Luft's shared controls and Noora tokens. Verify long labels do not shrink icons, hide trailing controls, or make workspace switching reflow navigation. Check keyboard access and full-value recovery for truncated text.
- Inspect rendered captures; distinguish observed failures from code-only hypotheses. A screenshot of demo data does not establish worst-case behavior.
- Honor the requested scope: report findings for an audit, or fix and recheck when fixes are requested. Do not impose the upstream greeting, stop-and-wait ritual, or requirement to retain fixtures.

For visual polish use `polishing-gpui-interactions`; for motion use `reviewing-gpui-motion`. Other upstream skill names are references, not installed dependencies. Host-platform conventions, Luft guidance, and `designing-gpui-interfaces` govern design choices.
