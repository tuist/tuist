---
{
  "title": "생성된 프로젝트 만들기",
  "titleTemplate": ":title · Xcode · 튜토리얼 · Tuist",
  "description": "첫 Tuist 생성 Xcode 프로젝트를 만들고 의존성을 추가하는 방법 알아보기"
}
---
# 생성된 프로젝트 만들기 {#create-a-generated-project}

빈 디렉터리나 기존 프로젝트 디렉터리에서 `tuist init`을 실행하세요:

::: code-group

```bash [Mise]
mise x tuist@latest -- tuist init
```

```bash [Global Tuist (Homebrew)]
tuist init
```
<!-- -->
:::

명령을 실행하면 <.localized_link href="/guides/features/projects">생성된 프로젝트를 만들고</.localized_link> 기존 Xcode 프로젝트 또는 워크스페이스를 통합하는 단계를 안내합니다. 원격 서버에 설정을 연결하여 <.localized_link href="/guides/features/selective-testing">선택적 테스팅</.localized_link>, , <.localized_link href="/guides/features/previews">미리보기</.localized_link>, <.localized_link href="/guides/features/package-registries/swift">레지스트리</.localized_link>과 같은 기능에 액세스할 수 있습니다..

> [!NOTE]
> **기존 프로젝트 마이그레이션**
>
> 개발자 경험을 개선하고 <.localized_link href="/guides/features/cache">캐시</.localized_link>를 활용하기 위해 기존 프로젝트를 생성된 프로젝트로 마이그레이션하려면 <.localized_link href="/guides/features/projects/adoption/migrate/xcode-project">마이그레이션 가이드</.localized_link>를 확인하세요..


## 의존성 추가 {#add-dependencies}

프로젝트는 추가 기능을 제공하기 위해 서드파티 라이브러리에 의존하는 경우가 많습니다. 프로젝트 편집 시 최적의 경험을 위해 다음 명령을 실행하세요:

```bash
tuist edit
```

프로젝트 파일이 포함된 Xcode 프로젝트가 열립니다. `Tuist/Package.swift`를 편집하고 Kingfisher를 추가하세요:

```swift
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        // Customize the product types for specific package product
        // Default is .staticFramework
        // productTypes: ["Alamofire": .framework,]
        productTypes: [:]
    )
#endif

let package = Package(
    name: "MyApp",
    dependencies: [
        // Add your own dependencies here:
        // .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
        // You can read more about dependencies here: https://tuist.dev/en/docs/guides/features/projects/dependencies
        .package(url: "https://github.com/onevcat/Kingfisher", .upToNextMajor(from: "7.12.0"))
    ]
)
```

그런 다음 프로젝트의 애플리케이션 타겟을 편집하여 `Kingfisher`를 의존성으로 선언하세요:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "MyApp",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.MyApp",
            infoPlist: .extendingDefault(
                with: [
                    "UILaunchStoryboardName": "LaunchScreen.storyboard",
                ]
            ),
            buildableFolders: [
                "MyApp/Sources",
                "MyApp/Resources",
            ],
            dependencies: [
                .external(name: "Kingfisher")
            ]
        ),
        .target(
            name: "MyAppTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.MyAppTests",
            infoPlist: .default,
            sources: ["MyApp/Tests/**"],
            resources: [],
            dependencies: [.target(name: "MyApp")]
        ),
    ]
)
```

그런 다음 `tuist install`을 실행하여 [Swift Package Manager를 통해 의존성을 해결하고 가져옵니다.](https://www.swift.org/documentation/package-manager/).

> [!NOTE]
> **의존성 해결 도구로서의 SwiftPM**
>
> Tuist의 권장 의존성 관리 방식은 Swift Package Manager(SPM)를 의존성 해결에만 사용합니다. 그런 다음 Tuist는 이를 Xcode 프로젝트와 타겟으로 변환하여 최대한의 구성 가능성과 제어권을 제공합니다.


## 프로젝트 시각화 {#visualize-the-project}

다음 명령을 실행하여 프로젝트 구조를 시각화할 수 있습니다:

```bash
tuist graph
```

명령을 실행하면 프로젝트 디렉터리에 `graph.png` 파일이 생성되고 열립니다:

![프로젝트 그래프](/images/guides/quick-start/graph.png)

## 의존성 사용 {#use-the-dependency}

Xcode에서 프로젝트를 열려면 `tuist generate`를 실행하고, `ContentView.swift` 파일에 다음 변경 사항을 적용하세요:

```swift
import SwiftUI
import Kingfisher

public struct ContentView: View {
    public init() {}

    public var body: some View {
        KFImage(URL(string: "https://tuist.dev/images/tuist_logo_32x32@2x.png")!)
    }
}


struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
```

Xcode에서 앱을 실행하면 URL에서 로드된 이미지가 표시됩니다.
