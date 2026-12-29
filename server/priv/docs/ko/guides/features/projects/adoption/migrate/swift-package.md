---
{
  "title": "Swift Package 마이그레이션",
  "titleTemplate": ":title · 마이그레이션 · 도입 · 프로젝트 · 기능 · 가이드 · Tuist",
  "description": "Swift Package Manager 프로젝트 관리에서 Tuist로 마이그레이션하세요."
}
---
# Swift Package 마이그레이션 {#migrate-a-swift-package}

Swift Package Manager는 Swift 코드용 의존성 관리자로 등장했지만, 의도치 않게 프로젝트 관리와 Objective-C 같은 다른 프로그래밍 언어 지원 문제까지 해결하게 되었습니다. 이 도구는 다른 목적을 위해 설계되었기 때문에 Tuist가 제공하는 유연성, 성능, 강력한 기능이 부족하여 대규모 프로젝트 관리에는 한계가 있습니다. 이러한 상황은  [Bumble에서의 iOS 확장](https://medium.com/bumble-tech/scaling-ios-at-bumble-239e0fa009f2)  기사에서 잘 설명되어 있으며, Swift Package Manager와 네이티브 Xcode 프로젝트의 성능을 비교한 다음 표가 포함되어 있습니다.

<img style="max-width: 400px;" alt="A table that compares the regression in performance when using SPM over native Xcode projects" src="/images/guides/start/migrate/performance-table.webp">

Swift Package Manager가 비슷한 프로젝트 관리 역할을 수행할 수 있다고 생각하여 Tuist의 필요성에 의문을 품는 개발자나 조직을 종종 접합니다. 일부는 마이그레이션을 진행했다가 개발자 경험이 크게 저하되었다는 사실을 나중에야 깨닫기도 합니다. 예를 들어, 파일 이름 변경 시 재인덱싱에 최대 15초가 걸릴 수 있습니다. 15초나 말이죠!

**Apple이 Swift Package Manager를 대규모 확장에 맞게 설계된 프로젝트 관리자로 만들지는 미지수입니다.** 하지만 현재로서는 그러한 변화의 조짐이 보이지 않습니다. 오히려 정반대의 방향으로 나아가고 있습니다. 암시적 구성을 통해 편의성을 달성하는 등 Xcode에서 영감을 받은 결정을 내리고 있는데, 이는 <.localized_link href="/guides/features/projects/cost-of-convenience">아시다시피</.localized_link> 대규모 환경에서 복잡성을 초래하는 원인이 됩니다. Apple이 근본 원칙으로 돌아가서 의존성 관리자로서는 타당했지만 프로젝트 관리자로서는 적합하지 않았던 일부 결정, 예를 들어 프로젝트를 정의하는 인터페이스로 컴파일된 언어를 사용하는 것과 같은 결정을 재검토해야 할 것입니다.

> [!TIP]
> **의존성 관리자로만 활용하는 SwiftPM**
>
> Tuist는 Swift Package Manager를 의존성 관리자로 취급하며, 이는 매우 훌륭한 도구입니다. 의존성을 해결하고 빌드하는 데 사용하지만, 프로젝트 정의 용도로 설계되지 않았기 때문에 프로젝트 정의에는 사용하지 않습니다. 두 도구의 자세한 비교는 다음을 참조하세요. [Swift Package Manager vs Tuist](https://tuist.dev/compare/swift-package-manager).


## Swift Package Manager에서 Tuist로 마이그레이션 {#migrating-from-swift-package-manager-to-tuist}

Swift Package Manager와 Tuist의 유사성 덕분에 마이그레이션 과정은 간단합니다. 주요 차이점은 `Package.swift` 대신 Tuist의 DSL을 사용하여 프로젝트를 정의하게 된다는 점입니다..

먼저, `Package.swift` 파일과 같은 위치에 `Project.swift` 파일을 생성합니다. `Project.swift` 파일에는 프로젝트에 대한 정의가 포함됩니다. 다음은 단일 타겟을 가진 프로젝트를 정의하는 `Project.swift` 파일의 예시입니다.

```swift
import ProjectDescription

let project = Project(
    name: "App",
    targets: [
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.App",
            sources: ["Sources/**/*.swift"]*
        ),
    ]
)
```

주의할 사항:

- **ProjectDescription**: `PackageDescription`를 사용하는 대신 `ProjectDescription`를 사용합니다..
- **Project:** `package` 인스턴스를 내보내는 대신 `project` 인스턴스를 내보냅니다.
- **Xcode 언어:** 프로젝트를 정의하는 데 사용하는 기본 요소는 Xcode의 언어를 모방하므로, scheme, target, build phase 등을 찾을 수 있습니다.

그런 다음 다음 내용을 포함하는 `Tuist.swift` 파일을 생성합니다.

```swift
import ProjectDescription

let tuist = Tuist()
```

`Tuist.swift`에는 프로젝트 설정이 포함되어 있으며, 해당 파일의 경로는 프로젝트 루트를 결정하는 기준이 됩니다. Tuist 프로젝트 구조에 대해 더 자세히 알아보려면 <.localized_link href="/guides/features/projects/directory-structure">디렉터리 구조</.localized_link> 문서를 확인해 보세요.

## 프로젝트 편집 {#editing-the-project}

다음을 사용하여  <.localized_link href="/guides/features/projects/editing">`tuist edit`</.localized_link> Xcode에서 프로젝트를 편집할 수 있습니다. 이 명령어를 실행하면 Xcode 프로젝트가 생성되며, 이를 열고 작업을 시작할 수 있습니다.

```bash
tuist edit
```

프로젝트 크기에 따라 한 번에 마이그레이션하거나 점진적으로 진행할 수 있습니다. DSL과 워크플로에 익숙해지기 위해 작은 프로젝트부터 시작하는 것을 권장합니다. 항상 가장 많이 의존되는 타겟부터 시작하여 최상위 타겟까지 단계적으로 확장해 나가는 것이 좋습니다.
