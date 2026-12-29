---
{
  "title": "iPhone 앱으로 프리뷰 실행",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "Tuist iOS 앱으로 Apple 프리뷰를 찾고, 필터링하고, 액세스하세요."
}
---
# iPhone 앱으로 프리뷰 실행

설치하기 [App Store에서 Tuist iOS 앱을](https://apps.apple.com/us/app/tuist/id6748460335) 설치하여 Apple 프리뷰를 찾고 액세스하세요. 배포 워크플로의 서명 및 디바이스 적격 요건은 그대로 적용됩니다.

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/images/guides/features/ios-icon.png" style="height: 100px;" />
    <img src="/images/guides/features/tuist-app.png" style="width: 220px; padding-top: 8px;" />
    <a href="https://apps.apple.com/us/app/tuist/id6748460335" target="_blank" style="padding-top: 10px;">
        <img src="https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg" alt="Download on the App Store" style="height: 40px;">
    </a>
</div>

앱 이름이나 릴리스 노트로 검색한 후 트랙을 선택해 프리뷰를 필터링하세요. 다음 중 **전체** 를 선택하면 트랙이 없는 프리뷰를 포함한 모든 트랙을 탐색할 수 있습니다. 프리뷰를 열어 전체 릴리스 노트를 확인하세요.

## 클라이언트 및 서버 호환성 {#client-and-server-compatibility}

Tuist 앱을 최신 상태로 유지하세요. Tuist를 자체 호스팅하는 경우, 트랙 필터링 및 릴리스 노트를 사용하려면 서버를 업데이트해야 합니다. 이전 서버에서는 필터링 없이 프리뷰를 탐색할 수 있습니다.

## 앱 내 업데이트 알림 {#in-app-update-notifications}

이 [Tuist SDK](https://github.com/tuist/sdk) 를 사용하면 Apple 앱에서 최신 프리뷰를 감지하고 테스터에게 알릴 수 있습니다. 동일한 **프리뷰 트랙에서 업데이트를 확인합니다.**. `tuist share --track`으로 게시된 프리뷰의 경우 해당 명시적 트랙을 사용합니다. 명시적 트랙이 없는 경우 git 브랜치가 사용되므로, `main`에서 빌드된 프리뷰는 `main`의 최신 프리뷰에 대해서만 알립니다..

### 설치 {#sdk-installation}

Tuist SDK를 Swift Package 종속성으로 추가하세요:

```swift
.package(url: "https://github.com/tuist/sdk", .upToNextMajor(from: "0.1.0"))
```

### 업데이트 모니터링 {#sdk-monitor-updates}

`monitorPreviewUpdates`를 사용하여 새 프리뷰 버전을 주기적으로 확인하세요:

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

### 단일 업데이트 확인 {#sdk-single-check}

수동으로 업데이트를 확인하려면:

```swift
let sdk = TuistSDK(
    fullHandle: "myorg/myapp",
    apiKey: "your-api-key"
)

if let preview = try await sdk.checkForUpdate() {
    print("New version available: \(preview.version ?? "unknown")")
}
```

### 업데이트 모니터링 중지 {#sdk-stop-monitoring}

`monitorPreviewUpdates`는 취소할 수 있는 `Task`를 반환합니다:

```swift
let task = sdk.monitorPreviewUpdates { preview in
    // Handle update
}

// Later, to stop monitoring:
task.cancel()
```

> [!NOTE]
> 업데이트 확인은 시뮬레이터 및 App Store 빌드에서 자동으로 비활성화됩니다.
