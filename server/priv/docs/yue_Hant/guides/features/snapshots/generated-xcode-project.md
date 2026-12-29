---
{
  "title": "生成的 Xcode 專案",
  "titleTemplate": ":title · 快照 · 功能 · 指南 · Tuist",
  "description": "為 Tuist 生成的專案擷取每個 SwiftUI 預覽的快照，並在 Tuist 中檢視變更。"
}
---
# 生成的 Xcode 專案快照 {#generated-xcode-project-snapshots}

> [!重要]
> **先決條件**
>
> - 你嘅帳戶已啟用快照功能。目前只接受邀請使用： [聯絡我們](mailto:contact@tuist.dev) 或者喺 [Discord 社群](https://discord.gg/VDX5Tq8x99) 入面聯絡我哋申請權限。
> - 已<.localized_link href="/guides/get-started/generated-xcode-project">連接至 Tuist</.localized_link>的專案.
> - 需要 iOS 17 或 macOS 14 才能算繪預覽。

此 [tuist/snapshots](https://github.com/tuist/snapshots) 程式庫會將你 App 入面嘅每個 SwiftUI 預覽算繪成圖片，等你唔使手動寫快照測試。`tuist test` 會喺執行後上傳呢啲圖片，而 Tuist 會將佢哋同<.localized_link href="/guides/features/snapshots#how-it-works">基準</.localized_link>作比較.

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

然後新增一個依賴你嘅 App 同 `TuistSnapshotsTesting` 嘅單元測試 target，以及執行佢嘅 scheme。Scheme 會為快照集命名：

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

喺 target 加入測試類別。每個預覽都會成為獨立嘅測試：

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

執行 `tuist install` 嚟獲取套件。

## 執行 {#run}

使用 `tuist test` 執行 scheme，並務必使用同一個模擬器，因為唔同嘅裝置會算繪出唔同尺寸嘅圖片：

```bash
tuist test AppSnapshots --device "iPhone 17"
```

喺 CI 入面，測試算繪嘅圖片會喺執行後上傳，如果圖片有變更且冇人批准，指令就會失敗。本機執行唔會上傳任何內容，因為咁會上傳未提交嘅變更。

> [!提示]
> 透過<.localized_link href="/guides/features/selective-testing">選擇性測試</.localized_link>，快照測試 target 只喺其圖片通過或獲批准時先會被跳過，因此重新執行唔會跳過冇人檢視過變更嘅 target。當執行跳過 target 時，佢冇算繪嘅圖片會計為已跳過，而唔係已移除。

<!-- @snippet: ./_previews-library -->
