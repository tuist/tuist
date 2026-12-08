---
name: reviewing-gpui-motion
description: "Reviews Luft's GPUI animations for purpose, frequency, timing, origin, interruption, reduced-motion behavior, and responsiveness. Use when reviewing or fixing native motion that feels slow, distracting, disconnected, or inconsistent. Not for general code review or CSS/React performance audits."
license: MIT
---

# Reviewing GPUI motion

Adapted from Emil Kowalski's [review-animations](https://github.com/emilkowalski/skills/tree/f2a50de0df80919bea4a498af1c7d2b38bce5ebf/skills/review-animations), revision `f2a50de0df80919bea4a498af1c7d2b38bce5ebf`. Copyright (c) 2026 Emil Kowalski; see `LICENSE`. The upstream guide is preserved in `UPSTREAM.md`; this entry point adapts its scope and execution to Luft.

Read [UPSTREAM.md](UPSTREAM.md) and [STANDARDS.md](STANDARDS.md) before reviewing motion. Apply them with these GPUI-specific adaptations:

- Review only motion in the requested scope. No animation is a valid result; do not add movement just to satisfy the catalog. Prefer immediate behavior for frequent menu and keyboard actions.
- Evaluate purpose, duration, easing, anchoring, interruption, and platform reduced-motion behavior in the actual GPUI implementation. Check APIs against Luft's pinned Zed revision; CSS media queries, Motion versions, WAAPI, and browser compositor rules are not GPUI requirements or performance evidence.
- Treat numerical budgets and aesthetic prescriptions as review references, not reasons to override host-platform conventions, accessibility needs, or the existing Luft design system. Do not require scale, blur, or stagger on native menus. Reduced motion may legitimately remove animation entirely.
- Verify native interactions at ordinary and rapid repeated input speeds. Inspect recordings when timing matters; separate measured behavior from code-only risks. Report missing platform support rather than claiming reduced motion was tested when it was not.
- Skip the upstream greeting and automatic aggressive blocking posture. Report substantiated findings with locations, the smallest fix, and a clear verdict for the requested motion. Implement fixes only when requested.

Use `polishing-gpui-interactions` for broader UI polish. Other upstream skill names and relative links to sibling skills are references, not installed dependencies. Host-platform conventions, Luft guidance, and `designing-gpui-interfaces` govern design choices.
