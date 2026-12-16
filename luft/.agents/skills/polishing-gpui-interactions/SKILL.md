---
name: polishing-gpui-interactions
description: "Applies Emil Kowalski's design-engineering principles to Luft's GPUI interaction polish. Use for controls that feel wrong, press and hover feedback, tooltip timing, popover anchoring, alignment, and deciding whether an interaction needs animation. Not for CSS/React implementation, SwiftUI, or Android UI."
license: MIT
---

# Polishing GPUI interactions

Adapted from Emil Kowalski's [emil-design-eng](https://github.com/emilkowalski/skills/tree/f2a50de0df80919bea4a498af1c7d2b38bce5ebf/skills/emil-design-eng), revision `f2a50de0df80919bea4a498af1c7d2b38bce5ebf`. Copyright (c) 2026 Emil Kowalski; see `LICENSE`. The upstream guide is preserved in `UPSTREAM.md`; this entry point adapts its scope and execution to Luft.

Read [UPSTREAM.md](UPSTREAM.md), focusing on the interaction being changed. Apply it with these GPUI-specific adaptations:

- Use Longbridge's `designing-gpui-interfaces` guidance for desktop structure, Luft's existing controls and Noora tokens for presentation, and the pinned Zed source for implementation APIs. Do not add React, Motion, CSS, or GPUI Kit dependencies to reproduce examples.
- Choose the correct interaction before decorating it. Workspace switching is an application-wide command menu, not a form select or inline accordion. A floating menu must anchor to its trigger without reflowing navigation, indicate selection, dismiss predictably, and restore focus.
- Match host-platform behavior. Do not apply the upstream button-scale effect, stagger, blur, or custom easing to every native control. Immediate hover/pressed feedback and no animation are often the right desktop default, especially for keyboard and frequent actions.
- Map concepts such as interruptibility and transform origin to actual GPUI capabilities; browser compositor claims do not establish GPUI performance. Verify actual rendering and responsiveness rather than assuming a CSS technique transfers.
- Check pointer and keyboard paths, open/selected/disabled states, compact windows, and light/dark appearance. Inspect native captures and report observed evidence and limitations.
- Skip the upstream initial-response ritual. For an audit, explain findings and tradeoffs; when asked to fix, implement and verify within scope rather than stopping at a critique.

Use `breaking-gpui-layouts` for data stress tests, `stabilizing-gpui-layout` for jumping geometry, and `reviewing-gpui-motion` for focused motion reviews. Other upstream skill names and relative links to sibling skills are references, not installed dependencies.
