---
{
  "title": "Xcode",
  "titleTemplate": ":title · Snapshots · 功能 · 指南 · Tuist",
  "description": "為 Xcode 專案嘅每個 SwiftUI 預覽擷取快照，並喺 Tuist 入面檢視變更。"
}
---
# Xcode 快照 {#xcode-snapshots}

> [!IMPORTANT]
> **要求**
>
> - 你嘅帳戶已啟用 Snapshots。目前只接受邀請： [聯絡我哋](mailto:contact@tuist.dev) 或者喺 [Discord 社群](https://discord.gg/VDX5Tq8x99) 申請使用權限。
> - 已<.localized_link href="/guides/get-started/existing-xcode-project">連接至 Tuist</.localized_link>嘅專案.
> - iOS 17 或 macOS 14 以渲染預覽。

嗰個 [tuist/snapshots](https://github.com/tuist/snapshots) 程式庫會將你 app 入面嘅每個 SwiftUI 預覽渲染成圖片，等你唔使手動撰寫快照測試。`tuist xcodebuild test` 會喺執行後上傳呢啲圖片，然後 Tuist 會將佢哋同<.localized_link href="/guides/features/snapshots#how-it-works">基準</.localized_link>進行比較.

## 設定 {#set-up}

1. 喺 Xcode 入面，加入 `https://github.com/tuist/snapshots` 套件，版本為 `0.1.0`.
2. 建立一個由你個 app 託管嘅單元測試 target，例如 `AppSnapshotTests`，並將套件嘅 `TuistSnapshotsTesting` 產品連結至該 target。
3. 喺該 target 加入測試類別。每個預覽都會變成獨立測試：

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

4. 加入執行該 target 嘅 scheme，例如 `AppSnapshots`。scheme 會為快照集命名。

## 執行 {#run}

透過 `tuist xcodebuild test` 執行測試，並永遠使用同一個模擬器，因為唔同嘅裝置會渲染出唔同尺寸嘅圖片：

```bash
tuist xcodebuild test -scheme AppSnapshots -destination 'platform=iOS Simulator,name=iPhone 17'
```

喺 CI 入面，測試渲染嘅圖片會喺執行後上傳，如果圖片有變更且冇人批准變更，指令就會失敗。本機執行唔會上傳任何內容，因為咁樣會上傳未提交嘅變更。

<!-- @snippet: ./_previews-library -->
