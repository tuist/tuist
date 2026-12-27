---
{
  "title": "用 iPhone App 執行 Previews",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "用 Tuist iOS App 搵、篩選同存取 Apple Previews。"
}
---
# 用 iPhone App 執行 Previews

安裝 [App Store 上嘅 Tuist iOS App](https://apps.apple.com/us/app/tuist/id6748460335) 嚟搵同存取你嘅 Apple Previews。發佈流程嘅簽署同裝置資格要求仍然適用。

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/images/guides/features/ios-icon.png" style="height: 100px;" />
    <img src="/images/guides/features/tuist-app.png" style="width: 220px; padding-top: 8px;" />
    <a href="https://apps.apple.com/us/app/tuist/id6748460335" target="_blank" style="padding-top: 10px;">
        <img src="https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg" alt="Download on the App Store" style="height: 40px;">
    </a>
</div>

按 App 名稱或發佈說明搜尋，然後選擇 track 嚟篩選 Previews。選擇 **全部** 嚟瀏覽每個 track，包括冇 track 嘅 Previews。打開一個 Previews 嚟閱讀完整嘅發佈說明。

## 客戶端同伺服器相容性 {#client-and-server-compatibility}

保持 Tuist App 為最新版本。如果你自行託管 Tuist，請更新伺服器以使用 track 篩選同發佈說明。你仍然可以喺舊版伺服器上瀏覽 Previews 而唔篩選。

## App 內更新通知 {#in-app-update-notifications}

「 [Tuist SDK](https://github.com/tuist/sdk) 令你嘅 Apple App 能夠偵測到較新嘅 Previews 並通知測試人員。佢會喺同一個 **Previews track**. 對於用 `tuist share --track` 發佈嘅 Previews，佢會使用該明確嘅 track。如果冇明確嘅 track，就會使用 git branch，所以從 `main` 構建嘅 Previews 只會通知 `main` 嘅較新 Previews。.

### 安裝 {#sdk-installation}

將 Tuist SDK 設為 Swift Package 依賴：

```swift
.package(url: "https://github.com/tuist/sdk", .upToNextMajor(from: "0.1.0"))
```

### 監控更新 {#sdk-monitor-updates}

使用 `monitorPreviewUpdates` 定期檢查新嘅 Previews 版本：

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

`monitorPreviewUpdates` 會返回一個可以取消嘅 `Task`：

```swift
let task = sdk.monitorPreviewUpdates { preview in
    // Handle update
}

// Later, to stop monitoring:
task.cancel()
```

> [!NOTE]
> 更新檢查會喺模擬器同 App Store 構建版本上自動停用。
