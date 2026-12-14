---
name: stabilizing-gpui-layout
description: "Finds and fixes unwanted movement in Luft's GPUI layout as data loads, labels update, or menus open. Use for jumping content, shifting navigation, moving click targets, loading geometry, or before/after layout stability checks. Not for browser CLS audits, SwiftUI, or Android."
license: MIT
---

# Stabilizing GPUI layout

Adapted from Emil Kowalski's [fix-layout-shift](https://github.com/emilkowalski/skills/tree/f2a50de0df80919bea4a498af1c7d2b38bce5ebf/skills/fix-layout-shift), revision `f2a50de0df80919bea4a498af1c7d2b38bce5ebf`. Copyright (c) 2026 Emil Kowalski; see `LICENSE`. The upstream guide is preserved in `UPSTREAM.md`; this entry point adapts its scope and execution to Luft.

Read [UPSTREAM.md](UPSTREAM.md) and the applicable causes in [CATALOG.md](CATALOG.md). Apply them with these GPUI-specific adaptations:

- GPUI is not a DOM layout engine. Browser CLS, PerformanceObserver, DevTools throttling, CSS fixes, and Playwright are not native measurements or tools. The upstream browser recording script and empty `Untitled` file are intentionally omitted. Do not install browser packages or save browser authentication state for a native audit.
- Exercise the affected native destinations and flows, not every unrelated screen. Use controlled delayed results through existing test seams to check pending, success, empty, and failure geometry. Check supported compact and normal window sizes rather than imposing phone-width windows.
- Compare resolved GPUI bounds and native captures before and after the same interaction. Record video when practical for temporal movement; report limitations instead of inventing CLS scores or claiming screenshots measure timing.
- Keep navigation and click targets stable. Size avatar fallbacks and loaded images consistently, preserve useful content during refetching, and use anchored overlays for menus. Do not mask movement with fades or arbitrary delays.
- Distinguish an intended disclosure from an incorrectly chosen interaction: an accordion may reflow content, but a workspace menu should not push navigation down. Fix the owning layout or component with existing tokens, not per-screen offsets.
- Honor audit-only versus fix requests. Skip the upstream greeting and browser setup instructions. Report the verified movement, cause, fix, and evidence.

For worst-case data use `breaking-gpui-layouts`; for motion use `reviewing-gpui-motion`. Other upstream skill names are references, not installed dependencies. Host-platform conventions, Luft guidance, and `designing-gpui-interfaces` govern design choices.
