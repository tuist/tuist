---
{
  "title": "Xcode",
  "titleTemplate": ":title · 快照 · 功能 · 指南 · Tuist",
  "description": "擷取 Xcode 專案中每個 SwiftUI 預覽的快照，並在 Tuist 中檢視變更。"
}
---
# Xcode 快照 {#xcode-snapshots}

> [!IMPORTANT]
> **必要條件**
>
> - 你的帳號已啟用快照功能。目前僅開放邀請制： [聯絡我們](mailto:contact@tuist.dev) 或在 [Discord 社群](https://discord.gg/VDX5Tq8x99) 中通知我們以申請存取權限。
> - 已<.localized_link href="/guides/get-started/existing-xcode-project">連線至 Tuist</.localized_link>的專案.
> - iOS 17 或 macOS 14 以算繪預覽。

該 [tuist/snapshots](https://github.com/tuist/snapshots) 程式庫會將 App 中的每個 SwiftUI 預覽算繪為圖片，因此你無需手動撰寫快照測試。`tuist xcodebuild test` 會在執行後上傳這些圖片，而 Tuist 會將它們與<.localized_link href="/guides/features/snapshots#how-it-works">基準</.localized_link>進行比較.

## 設定 {#set-up}

1. 在 Xcode 中新增 `https://github.com/tuist/snapshots` 套件，版本為 `0.1.0` 以上.
2. 建立一個由 App 託管的單元測試 target，例如 `AppSnapshotTests`，並將套件的 `TuistSnapshotsTesting` 產品連結至該 target。
3. 在該 target 中新增測試類別。每個預覽都會成為獨立的測試：

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

4. 新增一個執行該 target 的 scheme，例如 `AppSnapshots`。scheme 的名稱即代表快照集。

## 執行 {#run}

透過 `tuist xcodebuild test` 執行測試，請務必使用同一個模擬器，因為不同的裝置會算繪出不同尺寸的圖片：

```bash
tuist xcodebuild test -scheme AppSnapshots -destination 'platform=iOS Simulator,name=iPhone 17'
```

在 CI 中，測試算繪的圖片會在執行後上傳，如果圖片發生變更且無人核准變更，指令就會失敗。本機執行不會上傳任何內容，因為這會上傳未提交的變更。

<!-- @snippet: ./_previews-library -->
