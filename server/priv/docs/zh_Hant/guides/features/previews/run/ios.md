---
{
  "title": "使用 iPhone 應用程式執行預覽",
  "titleTemplate": ":title · 預覽 · Tuist",
  "description": "使用 Tuist iOS 應用程式尋找、篩選並存取 Apple 預覽。"
}
---
# 使用 iPhone 應用程式執行預覽

安裝 [從 App Store 下載 Tuist iOS 應用程式](https://apps.apple.com/us/app/tuist/id6748460335) 以尋找並存取你的 Apple 預覽。發布工作流程的簽名與裝置資格要求仍然適用。

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/images/guides/features/ios-icon.png" style="height: 100px;" />
    <img src="/images/guides/features/tuist-app.png" style="width: 220px; padding-top: 8px;" />
    <a href="https://apps.apple.com/us/app/tuist/id6748460335" target="_blank" style="padding-top: 10px;">
        <img src="https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg" alt="Download on the App Store" style="height: 40px;">
    </a>
</div>

依應用程式名稱或發布說明進行搜尋，然後選擇一個軌道來篩選預覽。選擇 **全部** 以瀏覽所有軌道，包含沒有軌道的預覽。開啟預覽以閱讀完整的發布說明。

## 用戶端與伺服器相容性 {#client-and-server-compatibility}

請保持 Tuist 應用程式為最新版本。如果你自行託管 Tuist，請更新伺服器以使用軌道篩選和發布說明功能。在較舊的伺服器上，你仍然可以瀏覽未經篩選的預覽。

## 應用程式內更新通知 {#in-app-update-notifications}

該 [Tuist SDK](https://github.com/tuist/sdk) 可讓你的 Apple 應用程式偵測到較新的預覽並通知測試人員。它會在相同的 **預覽軌道**. 對於使用 `tuist share --track` 發布的預覽，它會使用該明確指定的軌道。若未明確指定軌道，則使用 Git 分支，因此從 `main` 建置的預覽只會通知來自 `main` 的較新預覽.

### 安裝 {#sdk-installation}

將 Tuist SDK 新增為 Swift Package 相依性：

```swift
.package(url: "https://github.com/tuist/sdk", .upToNextMajor(from: "0.1.0"))
```

### 監控更新 {#sdk-monitor-updates}

使用 `monitorPreviewUpdates` 定期檢查新的預覽版本：

```swift
import TuistSDK

struct MyApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .task {
                    TuistSDK(
                        fullHandle: "myorg/myapp",
                        apiKey: "your-api-key"
                    )
                    .monitorPreviewUpdates()
                }
        }
    }
}
```

### 單次更新檢查 {#sdk-single-check}

手動檢查更新：

```swift
let sdk = TuistSDK(
    fullHandle: "myorg/myapp",
    apiKey: "your-api-key"
)

if let preview = try await sdk.checkForUpdate() {
    print("New version available: \(preview.version ?? "unknown")")
}
```

### 停止更新監控 {#sdk-stop-monitoring}

`monitorPreviewUpdates` 會回傳一個可取消的 `Task`：

```swift
let task = sdk.monitorPreviewUpdates { preview in
    // Handle update
}

// Later, to stop monitoring:
task.cancel()
```

> [!NOTE]
> 在模擬器和 App Store 建置版本上，更新檢查會自動停用。
