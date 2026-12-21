# Apple Design Context

Read by the `designing-apple-interfaces` skill in `luft/.agents/skills/`. Update it when platforms, targets or the design system change.

## Product
- **Name**: Luft
- **Description**: A client for Luft threads, lounges and workspaces, with a headless Rust core and thin native edges (see `../AGENTS.md`).
- **Category**: Productivity / developer tools
- **Stage**: Development (internal preview only; no store releases)

## Platforms
| Platform | Supported | Min OS | Notes |
|----------|-----------|--------|-------|
| iOS      | Yes       | 17.0   | Live Activity widget extension |
| iPadOS   | Yes       | 17.0   | Same app as iOS (`families = ["iphone", "ipad"]`) |
| macOS    | Yes       | 14.0   | Separate macOS conventions; shares SwiftUI sources with iOS |
| tvOS     | No        |        |       |
| watchOS  | No        |        |       |
| visionOS | No        |        |       |

Minimum versions come from `../struo.toml`.

## Technology
- **UI Framework**: SwiftUI (`apple/Sources/`), shared between iOS and macOS with `#if os(...)` where conventions differ
- **Architecture**: Multi-window on macOS (`WindowGroup` plus a `Settings` scene); single window on iOS
- **Apple Technologies**: ActivityKit and WidgetKit (Live Activities), App Intents (shortcuts), push notifications, Keychain, web authentication for OAuth

## Design System
- **Base**: Custom design system (Noora) on top of system controls
- **Brand Colors**: Noora semantic colors in `apple/Sources/NooraTheme.swift` (`Noora.*`); never hardcode colors
- **Typography**: System fonts
- **Dark Mode**: Supported; every Noora color has light and dark values
- **Dynamic Type**: Supported in parts of the UI (`dynamicTypeSize` handling); check each screen

## Accessibility
- **Target Level**: Baseline: platform accessibility correctness from the start (see `../AGENTS.md`)
- **Key Considerations**: VoiceOver labels and identifiers, reduced motion, Dynamic Type

## Users
- **Primary Persona**: Developers and teams running agent threads in their Tuist organizations
- **Key Use Cases**: Starting and following threads, reviewing and shipping changes, organization settings, saved prompts and MCP servers
- **Known Challenges**: Shared SwiftUI code must not make macOS and iOS share the same navigation, settings or presentation patterns
