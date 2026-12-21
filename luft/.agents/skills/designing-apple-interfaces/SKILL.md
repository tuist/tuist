---
name: designing-apple-interfaces
description: "Reviews and improves Luft's SwiftUI screens on iOS, iPadOS and macOS against Apple's Human Interface Guidelines: layout, navigation, settings, sheets, controls, accessibility, typography, color, dark mode and copy. Use when designing, changing or reviewing a SwiftUI screen, or when asked whether a Luft UI is standard on Apple platforms. Not for SwiftUI API correctness (writing-swiftui-code), GPUI, Android or web UI."
license: MIT
---

# Designing Apple interfaces

Adapted from [dickwu/apple-design-skill](https://github.com/dickwu/apple-design-skill/tree/244c4464ceac61de5aedbf5e406fe4734bade999) at `244c4464`, Copyright (c) 2026 Peilin Wu, MIT (see `LICENSE` and `NOTICE.md`). The guideline pages in `references/hig/` are Apple's text, © Apple Inc.; the MIT license does not cover them. The upstream skill is preserved in `UPSTREAM.md`; this entry point scopes it to Luft.

## Use it

1. Read `../../apple-design-context.md` for Luft's platforms, minimum OS versions and design system.
2. Follow `UPSTREAM.md`: its modes, reference routing, five review lenses, severity scale and report format. Its paths (`references/…`, `scripts/…`) are relative to this directory.
3. Apply the Luft notes below where they differ from upstream.

## Luft notes

- **Platforms.** Luft ships iOS and iPadOS 17+ and macOS 14+ from shared SwiftUI sources. Review each platform with its own conventions: a macOS Settings window, sheet or menu is not an iOS one in a bigger frame. Use the "Load by what is on screen" table for both platforms the screen runs on.
- **Liquid Glass and newer designs** need iOS or macOS 26. Recommend them only behind `#available` with a fallback that already follows the HIG for the minimum OS, and only when asked.
- **Colors and type.** Luft colors come from Noora (`Noora.*` in `apple/Sources/NooraTheme.swift`), each with light and dark values. Recommend the matching Noora token or a system semantic color, never a raw value; `references/tokens.md` gives Apple's numbers for checks such as contrast and control size, not Luft's palette. Use `scripts/contrast.mjs` (Node, no dependencies) for contrast questions.
- **Copy.** New Apple copy belongs in `apple/Resources/en.lproj/Localizable.strings`. Upstream's Brazilian Portuguese notes are not vendored.
- **No web build track.** Upstream's Build mode makes HTML and CSS; its `web-build.md`, `pt-br-copy.md` and `assets/` are not vendored. Fixes are SwiftUI changes, following `writing-swiftui-code` for API usage.
- **Evidence.** Inspect the rendered app, not only the code. Build with `mise run build:macos` (see `luft/README.md`), use the `-LuftSettingsPreview`, `-LuftHomePreview` and related launch arguments for fixture screens, and say which findings you saw on screen and which you inferred from code.
- **Refreshing references.** `scripts/pull-hig.mjs` regenerates `references/hig/` from Apple's site. Refresh by updating the pinned upstream revision instead, so this copy stays comparable with upstream.
