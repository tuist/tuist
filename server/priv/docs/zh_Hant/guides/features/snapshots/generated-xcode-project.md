---
{
  "title": "生成的 Xcode 專案",
  "titleTemplate": ":title · 快照 · 功能 · 指南 · Tuist",
  "description": "為 Tuist 生成的專案中的每個 SwiftUI 預覽建立快照，並在 Tuist 中檢視變更。"
}
---
# 生成的 Xcode 專案快照 {#generated-xcode-project-snapshots}

> [!IMPORTANT]
> **前提條件**
>
> - 為你的帳號啟用快照功能。目前僅限邀請使用： [聯絡我們](mailto:contact@tuist.dev)  或在  [Discord 社群](https://discord.gg/VDX5Tq8x99)  中請求存取權限。
> - 已<.localized_link href="/guides/get-started/generated-xcode-project">連線至 Tuist</.localized_link>的專案.
> - iOS 17 或 macOS 14 以算繪預覽。

這個 [tuist/snapshots](https://github.com/tuist/snapshots)  函式庫會將你 App 中的每個 SwiftUI 預覽算繪為圖片，因此你無需手動編寫快照測試。`tuist test` 會在執行後上傳這些圖片，而 Tuist 會將它們與<.localized_link href="/guides/features/snapshots#how-it-works">基準</.localized_link>進行比較。.

## 設定 {#set-up}

將套件加入 `Tuist/Package.swift`:

```swift
let package = Package(
    name: "App",
    dependencies: [
        .package(url: "https://github.com/tuist/snapshots", .upToNextMinor(from: "0.1.0")),
    ]
)
```

接著新增一個相依於你的 App 和 `TuistSnapshotsTesting` 的單元測試 target，以及一個執行它的 scheme。該 scheme 會命名快照集：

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

將測試類別加入 target。每個預覽都會成為獨立的測試：

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

執行 `tuist install` 來取得套件。

## 執行 {#run}

使用 `tuist test` 執行 scheme，並始終在同一個模擬器上執行，因為不同的裝置會算繪出不同尺寸的圖片：

```bash
tuist test AppSnapshots --device "iPhone 17"
```

在 CI 中，測試算繪的圖片會在執行後上傳，如果圖片發生變更且沒有人核准變更，指令就會失敗。本機執行不會上傳任何內容，因為這會上傳未提交的變更。

> [!TIP]
> 透過<.localized_link href="/guides/features/selective-testing">選擇性測試</.localized_link>，快照測試 target 只有在其圖片通過或被核准後才會被跳過，因此重新執行不會跳過沒有人檢視過變更的 target。當執行跳過 target 時，它未算繪的圖片會被計為已跳過，而不是已移除。

<!-- @snippet: ./_previews-library -->
