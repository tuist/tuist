---
{
  "title": "Xcode",
  "titleTemplate": ":title · 快照 · 功能 · 指南 · Tuist",
  "description": "对 Xcode 项目中的每个 SwiftUI 预览进行快照，并在 Tuist 中查看更改。"
}
---
# Xcode 快照 {#xcode-snapshots}

> [重要]
> **要求**
>
> - 为你的账户启用快照功能。目前该功能仅通过邀请开放： [联系我们](mailto:contact@tuist.dev) 或在 [Discord 社区](https://discord.gg/VDX5Tq8x99) 中请求访问权限。
> - 一个<.localized_link href="/guides/get-started/existing-xcode-project">已连接到 Tuist</.localized_link>的项目.
> - iOS 17 或 macOS 14，用于渲染预览。

该 [tuist/snapshots](https://github.com/tuist/snapshots) 库将应用中的每个 SwiftUI 预览渲染为图像，因此你无需手动编写快照测试。`tuist xcodebuild test` 会在运行后上传这些图像，Tuist 会将它们与<.localized_link href="/guides/features/snapshots#how-it-works">基线</.localized_link>进行比较.

## 设置 {#set-up}

1. 在 Xcode 中，添加 `https://github.com/tuist/snapshots` 包，版本为 `0.1.0`.
2. 创建一个由你的应用托管的单元测试目标，例如 `AppSnapshotTests`，并将该包的 `TuistSnapshotsTesting` 产品链接到它。
3. 向该目标添加一个测试类。每个预览都会成为独立的测试：

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

4. 添加一个运行该目标的 scheme，例如 `AppSnapshots`。该 scheme 用于命名快照集。

## 运行 {#run}

通过 `tuist xcodebuild test` 运行测试，始终使用同一个模拟器，因为不同的设备会渲染出不同尺寸的图像：

```bash
tuist xcodebuild test -scheme AppSnapshots -destination 'platform=iOS Simulator,name=iPhone 17'
```

在 CI 中，测试渲染的图像会在运行后上传，如果图像发生变化且无人批准更改，命令将失败。本地运行不会上传任何内容，因为它们会上传未提交的更改。

<!-- @snippet: ./_previews-library -->
