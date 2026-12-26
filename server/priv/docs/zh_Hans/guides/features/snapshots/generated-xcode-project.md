---
{
  "title": "生成的 Xcode 项目",
  "titleTemplate": ":title · 快照 · 功能 · 指南 · Tuist",
  "description": "为 Tuist 生成的项目中的每个 SwiftUI 预览生成快照，并在 Tuist 中审查更改。"
}
---
# 生成的 Xcode 项目快照 {#generated-xcode-project-snapshots}

> [!IMPORTANT]
> **前提条件**
>
> - 为你的账户启用快照功能。目前该功能仅受邀可用： [联系我们](mailto:contact@tuist.dev) 或在 [Discord 社区](https://discord.gg/VDX5Tq8x99) 中申请访问权限。
> - 一个<.localized_link href="/guides/get-started/generated-xcode-project">已连接到 Tuist</.localized_link>的项目.
> - 用于渲染预览的 iOS 17 或 macOS 14。

该 [设置](https://github.com/tuist/snapshots) 库会将应用中的每个 SwiftUI 预览渲染为图像，因此你无需手动编写快照测试。`tuist test` 会在运行后上传这些图像，Tuist 会将它们与<.localized_link href="/guides/features/snapshots#how-it-works">基线</.localized_link>.

## 设置 {#set-up}

将包添加到 `Tuist/Package.swift`:

```swift
let package = Package(
    name: "App",
    dependencies: [
        .package(url: "https://github.com/tuist/snapshots", .upToNextMinor(from: "0.1.0")),
    ]
)
```

然后添加一个依赖于你的应用和 `TuistSnapshotsTesting` 的单元测试 target，以及一个运行它的 scheme。该 scheme 用于命名快照集：

```swift
import ProjectDescription

let project = Project(
    name: "App",
    targets: [
        // Your app target, named "App".
        .target(
            name: "AppSnapshotTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.app-snapshot-tests",
            deploymentTargets: .iOS("17.0"),
            sources: ["Tests/AppSnapshotTests/**"],
            dependencies: [
                .target(name: "App"),
                .external(name: "TuistSnapshotsTesting"),
            ]
        ),
    ],
    schemes: [
        .scheme(
            name: "AppSnapshots",
            buildAction: .buildAction(targets: [.target("App")]),
            testAction: .targets([.testableTarget(target: "AppSnapshotTests")])
        ),
    ]
)
```

运行

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

运行 `tuist install` 来获取包。

## 在 CI 中，测试渲染的图像会在运行后上传，如果图像发生变化且无人批准更改，命令将失败。本地运行不会上传任何内容，因为它们会上传未提交的更改。 {#run}

使用 `tuist test` 运行该 scheme，始终在同一个模拟器上运行，因为不同的设备会渲染出不同尺寸的图像：

```bash
tuist test AppSnapshots --device "iPhone 17"
```

在 CI 中，测试渲染的图像会在运行后上传，如果图像发生变化且无人批准更改，命令将失败。本地运行不会上传任何内容，因为它们会上传未提交的更改。

> [!TIP]
> 通过<.localized_link href="/guides/features/selective-testing">选择性测试</.localized_link>，快照测试 target 仅在其图像通过或被批准后才会被跳过，因此重新运行不会跳过无人审查更改的 target。当运行跳过某些 target 时，未渲染的图像将被计为已跳过，而非已移除。

<!-- @snippet: ./_previews-library -->
