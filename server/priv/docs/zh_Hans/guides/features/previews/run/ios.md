---
{
  "title": "使用 iPhone App 运行预览",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "通过 Tuist iOS App 查找、筛选和访问 Apple 预览。"
}
---
# 使用 iPhone App 运行预览

安装 [App Store 中的 Tuist iOS App](https://apps.apple.com/us/app/tuist/id6748460335) 以查找和访问你的 Apple 预览。发布工作流的签名和设备资格要求仍然适用。

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/images/guides/features/ios-icon.png" style="height: 100px;" />
    <img src="/images/guides/features/tuist-app.png" style="width: 220px; padding-top: 8px;" />
    <a href="https://apps.apple.com/us/app/tuist/id6748460335" target="_blank" style="padding-top: 10px;">
        <img src="https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg" alt="Download on the App Store" style="height: 40px;">
    </a>
</div>

按应用名称或发布说明搜索，然后选择一个轨道来筛选预览。选择 **全部** 以浏览所有轨道，包括没有轨道的预览。打开预览可阅读完整的发布说明。

## 客户端与服务端兼容性 {#client-and-server-compatibility}

请保持 Tuist App 为最新版本。如果你自托管 Tuist，请更新服务端以使用轨道筛选和发布说明。在较旧的服务端上，你仍然可以浏览不进行筛选的预览。

## 应用内更新通知 {#in-app-update-notifications}

通过 [Tuist SDK](https://github.com/tuist/sdk) ，你的 Apple App 能够检测到更新的预览并通知测试人员。它会在同一个 **预览轨道**. 内检查更新。对于使用 `tuist share --track` 发布的预览，它会使用该显式轨道。如果没有显式轨道，则使用 git 分支，因此从 `main` 构建的预览只会通知来自 `main` 的更新预览。.

### 安装 {#sdk-installation}

将 Tuist SDK 添加为 Swift Package 依赖：

```swift
.package(url: "https://github.com/tuist/sdk", .upToNextMajor(from: "0.1.0"))
```

### 监听更新 {#sdk-monitor-updates}

使用 `monitorPreviewUpdates` 定期检查新的预览版本：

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

### 单次更新检查 {#sdk-single-check}

如需手动检查更新：

```swift
let sdk = TuistSDK(
    fullHandle: "myorg/myapp",
    apiKey: "your-api-key"
)

if let preview = try await sdk.checkForUpdate() {
    print("New version available: \(preview.version ?? "unknown")")
}
```

### 停止更新监听 {#sdk-stop-monitoring}

`monitorPreviewUpdates` 返回一个可取消的 `Task`：

```swift
let task = sdk.monitorPreviewUpdates { preview in
    // Handle update
}

// Later, to stop monitoring:
task.cancel()
```

> [注意]
> 在模拟器和 App Store 构建版本中，更新检查会自动禁用。
