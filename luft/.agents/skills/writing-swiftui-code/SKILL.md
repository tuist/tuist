---
name: writing-swiftui-code
description: "Applies Antoine van der Lee's SwiftUI practices to Luft's Apple edge: state and data flow, view composition, lists, navigation and sheets, macOS scenes and windows, accessibility, animation, performance, API availability and deprecations, and Instruments traces. Use when writing, reviewing or refactoring SwiftUI code in luft/apple. Not for HIG design review (designing-apple-interfaces), Rust core logic, GPUI or Android."
license: MIT
---

# Writing SwiftUI code

Adapted from [AvdLee/SwiftUI-Agent-Skill](https://github.com/AvdLee/SwiftUI-Agent-Skill/tree/62bd760f005093d1e2e4de5db156e456a5f96400/skills/swiftui-expert-skill) at `62bd760f`, Copyright (c) 2026 Antoine van der Lee, MIT (see `LICENSE`). The upstream skill is preserved in `UPSTREAM.md`; this entry point scopes it to Luft.

## Use it

Follow `UPSTREAM.md` and its topic router. Its paths (`references/…`, `scripts/…`, `${SKILL_DIR}`) are relative to this directory. Apply the Luft notes below where they differ from upstream.

## Luft notes

- **Deployment targets.** Luft supports iOS and iPadOS 17+ and macOS 14+ (`luft/struo.toml`). Check every API in `references/latest-apis.md` against those minimums; anything newer needs `#available` with a working fallback. Upstream's iOS 26 and 27 material (Liquid Glass, SDK 27, iPhone Duo) applies only when the task asks for it.
- **Logic lives in Rust.** Luft's SwiftUI is a thin edge over `crates/core` (see `luft/AGENTS.md`). Where upstream suggests separating business logic from views, move it into the Rust core, not into Swift view models.
- **Platform conventions.** Shared sources do not mean shared patterns: use the macOS scene, window, settings and toolbar guidance in `references/macos-*.md` on macOS, and iOS patterns on iOS. Design questions go to `designing-apple-interfaces`.
- **Colors and copy.** Use Noora colors (`Noora.*`) or system semantic colors, and put new copy in `apple/Resources/en.lproj/Localizable.strings`.
- **Building and tracing.** Build with Struo (`mise run build:macos` and the iOS tasks in `luft/README.md`), not an Xcode project. The trace scripts need Xcode's `xctrace` and a running Luft (bundle ID `dev.tuist.code`).
