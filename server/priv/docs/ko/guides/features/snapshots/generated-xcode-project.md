---
{
  "title": "생성된 Xcode 프로젝트",
  "titleTemplate": ":title · Snapshots · Features · Guides · Tuist",
  "description": "Tuist가 생성한 프로젝트의 모든 SwiftUI 미리보기를 스냅샷으로 저장하고 Tuist에서 변경 사항을 검토하세요."
}
---
# 생성된 Xcode 프로젝트 스냅샷 {#generated-xcode-project-snapshots}

> [!중요]
> **요구 사항**
>
> - 계정에 스냅샷 기능이 활성화되어 있어야 합니다. 현재는 초대 전용입니다: [연락해 주시거나](mailto:contact@tuist.dev) 또는  [디스코드 커뮤니티](https://discord.gg/VDX5Tq8x99) 에서 액세스를 요청하세요.
> - Tuist에 <.localized_link href="/guides/get-started/generated-xcode-project">연결된 프로젝트</.localized_link>.
> - 미리보기를 렌더링하려면 iOS 17 또는 macOS 14가 필요합니다.

이  [tuist/snapshots](https://github.com/tuist/snapshots) 라이브러리는 앱의 모든 SwiftUI 미리보기를 이미지로 렌더링하므로 스냅샷 테스트를 수동으로 작성할 필요가 없습니다. `tuist test`는 실행 후 이미지를 업로드하며, Tuist는 이를 <.localized_link href="/guides/features/snapshots#how-it-works">베이스라인</.localized_link>과 비교합니다..

## 설정 {#set-up}

`Tuist/Package.swift`에 패키지 추가:

```swift
let package = Package(
    name: "App",
    dependencies: [
        .package(url: "https://github.com/tuist/snapshots", .upToNextMinor(from: "0.1.0")),
    ]
)
```

그런 다음 앱과 `TuistSnapshotsTesting`에 의존하는 유닛 테스트 타겟과 이를 실행하는 스킴을 추가합니다. 스킴은 스냅샷 세트의 이름을 지정합니다:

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

타겟에 테스트 클래스를 추가합니다. 모든 미리보기는 자체 테스트가 됩니다:

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

`tuist install`를 실행하여 패키지를 가져옵니다.

## 실행 {#run}

다른 기기는 크기가 다른 이미지를 렌더링하므로 항상 동일한 시뮬레이터에서 `tuist test`를 사용하여 스킴을 실행하세요:

```bash
tuist test AppSnapshots --device "iPhone 17"
```

CI에서는 테스트가 렌더링한 이미지가 실행 후 업로드되며, 이미지가 변경되었고 아무도 변경 사항을 승인하지 않으면 명령이 실패합니다. 로컬 실행은 커밋되지 않은 변경 사항을 업로드하게 되므로 아무것도 업로드하지 않습니다.

> [!팁]
> <.localized_link href="/guides/features/selective-testing">선택적 테스팅</.localized_link>을 사용하면 스냅샷 테스트 타겟은 이미지가 통과되거나 승인된 경우에만 건너뛰어지므로, 아무도 변경 사항을 검토하지 않은 타겟은 다시 실행해도 건너뛸 수 없습니다. 실행에서 타겟을 건너뛰면 렌더링하지 않은 이미지는 제거된 것이 아닌 건너뛴 것으로 처리됩니다.

<!-- @snippet: ./_previews-library -->
