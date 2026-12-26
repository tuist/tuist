---
{
  "title": "생성된 Xcode 프로젝트",
  "titleTemplate": ":title · 선택적 테스팅 · 기능 · 가이드 · Tuist",
  "description": "Tuist 선택적 테스팅으로 최신 변경 사항의 영향을 받는 Xcode 및 생성된 프로젝트 테스트만 실행해, CI에서 수 초 만에 피드백을 확인하세요."
}
---
# 생성된 Xcode 프로젝트 {#generated-xcode-project}

프로젝트가 커질수록 모든 푸시에서 모든 테스트를 실행하는 것은 확장성이 떨어집니다. Tuist의 선택적 테스팅은 Tuist의 <.localized_link href="/guides/features/projects/hashing">해싱 알고리즘</.localized_link>을 기반으로, 마지막 성공적인 테스트 실행 이후 타겟이 변경된 테스트만 실행합니다..

<.localized_link href="/guides/features/projects">생성한 프로젝트</.localized_link>에서 선택적으로 테스트를 실행하려면 `tuist test` 명령어를 사용하세요. 이 명령어는 프로젝트를 <.localized_link href="/guides/features/projects/hashing">해시</.localized_link>할 때 <.localized_link href="/guides/features/cache/module-cache">모듈 캐시</.localized_link>와 동일한 방식을 따르며, 성공 시 향후 실행에서 변경된 사항을 파악할 수 있도록 해시 값을 저장합니다. 이후 실행에서는 `tuist test`가 해시 값을 활용해 테스트를 필터링하여, 마지막 성공적인 테스트 실행 이후 변경된 테스트만 실행합니다.

`tuist test`는 <.localized_link href="/guides/features/cache/module-cache">모듈 캐시</.localized_link>와 직접 통합되어 로컬 또는 원격 저장소에서 가능한 한 많은 바이너리를 활용하여 테스트 스위트 실행 시 빌드 시간을 단축합니다. 선택적 테스팅과 모듈 캐싱을 결합하면 CI에서 테스트를 실행하는 데 걸리는 시간을 대폭 줄일 수 있습니다.

테스트 실행이 시뮬레이터만 타겟으로 하는 경우, `--destination simulator`를 전달하여 `tuist test`가 캐시된 바이너리의 시뮬레이터 슬라이스만 사용하고 다운로드하도록 하세요. <.localized_link href="/guides/features/cache/module-cache#destination-selection">대상 선택</.localized_link>을 참조하세요. 선택적 테스팅 해시는 모든 `--destination` 값에 대해 동일합니다.

## 빌드 및 테스트 작업 분리 {#separate-build-and-test-jobs}

선택적 테스팅은 빌드와 테스트 작업을 분리하는 것을 지원합니다. 빌드 작업에서 `tuist test --build-only`를 실행하면 Tuist가 빌드 결과물과 함께 `selective-testing-graph.json` 파일을 저장할 수 있습니다. 이 그래프에는 선택적 테스팅에 필요한 해시가 포함되어 있어, 테스트 작업에서 실행할 타겟을 파악하기 위해 프로젝트를 다시 생성하거나 Swift Package 의존성을 해결할 필요가 없습니다.

Tuist는 `--build-only` 실행 시 그래프를 두 곳에 기록합니다:

- `-testProductsPath`를 전달할 경우 `.xctestproducts` 번들 내부.
- 파생 데이터의 `Build/Products/` 디렉터리 내 모든 `.xctestrun` 파일 옆

두 출력 중 하나를 빌드 결과물과 함께 캐시하고, 테스트 작업에서 동일한 경로를 `--without-building`에 전달하세요. 두 형태 모두 작동합니다:

```sh
# Build job — writes an .xctestproducts bundle with the graph inside it.
tuist test MyScheme \
  --build-only \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'

# Test job — restores the same bundle.
tuist test MyScheme \
  --without-building \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'
```

```sh
# Build job — writes the graph as a sibling of each xctestrun in derived data.
tuist test MyScheme \
  --build-only \
  -- \
  -derivedDataPath artifacts/derived-data

# Test job — points --without-building at any of those xctestrun files.
tuist test MyScheme \
  --without-building \
  -- \
  -derivedDataPath artifacts/derived-data \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER' \
  -xctestrun artifacts/derived-data/Build/Products/MyScheme_iphonesimulator.xctestrun
```

Tuist가 입력 파일 옆에서 해당 그래프를 찾지 못하면(예: 빌드 작업에서 `tuist test --build-only` 대신 일반 `xcodebuild build-for-testing`를 사용한 경우), 영향을 받는 타겟을 계속 계산할 수 있도록 프로젝트를 다시 생성하는 폴백을 수행합니다. 이 폴백은 테스트 작업에서 Swift Package 의존성이 해결되어야 하므로, 먼저 `tuist install`을 실행하거나 작업 간에 `Tuist/.build`를 캐시하세요.

그래프는 빌드 시점의 소스 트리를 반영합니다. 테스트 작업은 빌드 작업과 동일한 커밋에 대해 실행해야 합니다. 두 시점 사이에 소스가 변경되면 해시가 더 이상 소스와 일치하지 않게 되어, 선택적 테스팅이 실제 최신 소스에서는 실패할 테스트를 건너뛸 수 있습니다.

### 어떤 플래그를 사용해야 하나요? {#which-flag-should-i-use}

`.xctestrun`과 `.xctestproducts`는 두 가지 서로 다른 Xcode 출력 형식이며, 이식성과 파이프라인 편의성 간의 절충 관계에 있습니다:

- **`-testProductsPath` (`.xctestproducts` — 새 파이프라인에 권장됩니다.** 자체 완결형 디렉터리입니다. 빌드된 `.xctest` 바이너리와 해당 `.xctestrun` 파일이 내부에 있으며, 경로가 번들 루트를 기준으로 상대화되어 어디로 이동하든 유효하게 유지됩니다.
- **`-xctestrun`(원시 `.xctestrun`) — 이미 파생 데이터를 중심으로 구축된 파이프라인이 있는 경우 사용하세요.** `xcodebuild build-for-testing`는 기본적으로 `<derivedData>/Build/Products/` 최상위에 `.xctestrun`을 작성하고, 해당 트리의 다른 곳에 있는 테스트 번들을 가리킵니다. 다른 작업에서 이를 재사용하려면 `Build/Products/`의 경로를 그대로 유지해야 합니다.

새로 시작하는 경우 `-testProductsPath`를 선호합니다. 이미 파생 데이터를 캐시하는 기존 파이프라인에 Tuist를 연동하는 경우, 빌드 작업이 `tuist test --build-only`를 통해 실행되는 한 `-xctestrun`도 동일한 빠른 경로를 제공합니다..

두 입력 모드 모두 `-workspace`와 상호 배타적입니다/`-project`/`-scheme`이므로, 전달 인자에 `-xctestrun` 또는 `-testProductsPath`가 포함되어 있으면 Tuist는 해당 플래그를 건너뛰고 선택한 타겟을 `-only-testing`을 통해 전달합니다..

> [!WARNING]
> **모듈 vs 파일 수준 세분화**
>
> 테스트와 소스 간의 코드 내 의존성을 감지할 수 없기 때문에, 기본 선택적 테스팅의 최대 세분화는 타겟 수준입니다. [커버리지 전략](#coverage-based-test-selection) 커버리지 전략을 사용하면 단일 테스트 수준으로 좁힐 수 있습니다. 따라서 선택적 테스팅의 이점을 극대화하려면 타겟을 작고 집중적으로 유지하는 것이 좋습니다.


## 커버리지 기반 테스트 선택 {#coverage-based-test-selection}

기본적으로 선택적 테스팅은 해시가 이미 통과한 전체 테스트 타겟을 건너뜁니다. `.coverage()` 전략은 여기서 한 걸음 더 나아갑니다. 남은 테스트 타겟 내에서, 이전 실행의 코드 커버리지가 변경한 파일을 전혀 포함하지 않는 테스트도 건너뜁니다. 이 전략은 XCTest 및 XCUITest 테스트와 [Swift Testing](#swift-testing) 테스트에서 작동하며, 해당 설정이 된 스위트에서 사용할 수 있습니다. `Tuist.swift`에서 활성화하세요.:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

로컬 `tuist test`는 기본 전략과 마찬가지로 범위 내의 모든 테스트를 실행합니다. 로컬에서도 선택적으로 실행하려면 `local: true`를 전달하세요.:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(local: true))
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) 매니페스트 설정과 무관하게 단일 실행에 대한 로컬 선택을 켜거나 끕니다.

이 전략에는 다음이 필요합니다:

- **CI 실행 시 커버리지 업로드** Tuist는 각 테스트 실행에서 업로드된 테스트별 커버리지를 기준으로 테스트를 선택합니다. 커버리지를 업로드하지 않는 실행을 포함해 모든 실행에서 선택이 이루어집니다. 자세한 내용은 다음을 참조하세요. [각 테스트가 실행한 내용 기록](#recording-what-each-test-executed).
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 이상** [테스트 타겟에 링크된](#linking-testcoverageattribution). 각 테스트가 실행하는 파일을 기록하고 Tuist가 선택하지 않은 테스트는 건너뜁니다. 이 기능이 없는 타겟은 기본값과 마찬가지로 전체가 건너뛰어집니다.
- **macOS 또는 시뮬레이터.** Tuist는 디바이스가 아닌 macOS 및 iOS, tvOS, watchOS, visionOS 시뮬레이터에서 실행된 각 테스트의 내역을 기록합니다. tvOS, watchOS 및 visionOS 시뮬레이터에는 Tuist CLI 4.221.0-rc.4 이상이 필요합니다.
- **전체 테스트 실행을 충분히 자주 수행하기** 모든 테스트 실행은 베이스라인이 되어 각 테스트가 실행한 내용을 기록합니다. 선택적 실행은 동일한 플랫폼의 커밋 기록 중 최근 실행과 비교하며, 최근 실행이 없으면 커버리지를 적용하지 않습니다. Tuist CLI 4.221.0-rc.1 이상에서는 프로젝트의 <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>에 따라 어떤 CI 실행이 이에 해당하는지 결정됩니다. 기본적으로는 기본 브랜치의 모든 실행이 대상입니다. 규칙에 의해 결정된 전체 실행은 `--no-selective-testing`과 같이 이미 해시가 통과된 타겟도 실행합니다. 이전 버전을 사용하는 경우, 다음 방법과 같이 직접 실행해야 합니다. [각 테스트가 실행한 내용 기록](#recording-what-each-test-executed) 에서 설명합니다.

전략이 활성화되면 `tuist test`는 이미 해시를 통과한 타겟을 건너뛴 다음, Tuist에게 남은 타겟 중 변경 사항이 영향을 줄 수 있는 테스트를 문의합니다. 영향을 받는 테스트가 없는 타겟은 빌드되지 않습니다. 새 테스트, 마지막에 실패한 테스트, 변경된 테스트 파일의 테스트, 그리고 기록된 커버리지가 없는 테스트는 항상 실행됩니다.

때로는 커버리지가 적용되지 않으며, 출력에 그 이유가 표시됩니다. 해시를 통과하지 못한 타겟의 모든 테스트가 기본 선택적 테스팅과 마찬가지로 실행됩니다. 이는 동일한 플랫폼에 최근 베이스라인이 없거나, 변경 사항이 5,000개 이상의 파일에 영향을 미치거나, 테스트에 영향을 줄 수 있는 파일이 변경된 경우 발생합니다. 예: `Package.resolved`, `Project.swift` 또는 `.xcconfig`입니다. 모든 테스트를 실행하려면 `--no-selective-testing`을 전달하세요..

### CI의 브랜치 규칙 {#branch-rules-on-ci}

CI에서 프로젝트의 <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>은 각 실행이 테스트를 선택할지 모든 테스트를 실행할지, 그리고 각 테스트의 실행 내용을 기록할지 결정하므로 모든 브랜치에서 동일한 `tuist test`가 작동합니다. 기본적으로 기본 브랜치의 실행은 증거를 새로 고쳐야 할 때 모든 테스트를 실행하고 각 테스트의 실행 내용을 기록하며, 다른 모든 브랜치는 선택적으로 실행합니다. 다음 위치에서 규칙을 변경하세요. **프로젝트 설정 → 테스트 선택** 대시보드에서. <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>에는 기본 브랜치에 직접 푸시하는 팀, 릴리스 브랜치 및 병합 큐에 대한 예제가 포함되어 있습니다.

이 규칙에는 Tuist CLI 4.221.0-rc.1 이상이 필요합니다. 이전 버전에서는 CI의 모든 실행이 선택적으로 동작하므로, 다음 방법과 같이 모든 테스트를 직접 실행해야 합니다. [모든 테스트 직접 실행](#recording-what-each-test-executed) 에서 설명합니다.

### 추적 파일 {#tracked-files}

README와 같이 테스트 커버리지에 포함되지 않는 변경된 파일은 테스트를 선택하지 않습니다. 일부 파일은 커버리지에 표시되지 않아도 테스트에 영향을 줄 수 있습니다. 테스트가 읽는 픽스처, 런타임에 로드되는 리소스, 또는 생성된 파일이 이에 해당합니다. 이러한 파일을 `Tuist.swift` 디렉터리 기준의 글롭 패턴인 추적 파일로 목록화하면, 이 중 하나라도 변경될 때 해시를 통과하지 못한 타겟의 모든 테스트가 실행됩니다.

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
    "!**/project.pbxproj",
]))
```

여러분의 패턴은 Tuist의 기본값에 추가됩니다: `Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved` 및 `.xcode-version`. `!`로 시작하는 패턴은 일치하는 파일을 제외하며, Tuist의 기본값도 포함됩니다.

> [!NOTE]
> **기본값은 어디에서나 일치하며, 여러분의 패턴은 프로젝트 내에서 일치합니다.**
>
> - **Tuist의 기본값** 은 저장소의 모든 깊이에서 일치하므로, `Package.resolved`는 여러분의 프로젝트, 그 위의 모든 디렉터리, 그리고 저장소의 다른 모든 프로젝트에서 추적됩니다. 예외는 `.xcode-version`로, 저장소 루트에서만 추적됩니다.
> - **여러분의 패턴**, 을 포함한 제외 사항은 `Tuist.swift` 디렉터리를 기준으로 합니다. `Tuist.swift`가 `ios/`에 있는 경우, `Tests/Fixtures/**`는 `ios/Tests/Fixtures/**`를 추적하고, `!**/project.pbxproj`는 `ios/` 아래의 `project.pbxproj` 파일 추적만 중지합니다.

실행의 Selective Testing 탭의 Config 탭은 Tuist의 기본값을 포함하여 실행에 사용된 모든 패턴을 나열하며, 변경된 파일이 일치한 패턴을 표시합니다.

> [!NOTE]
> **테스트 커버리지**
>
> 단일 실행의 보고서를 읽는 커버리지 도구는 Xcode의 도구를 포함하여 전체 테스트 스위트가 실행되었다고 가정하므로, 선택적 실행의 보고서는 건너뛴 테스트를 제외합니다. Tuist의 <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">코드 커버리지</.localized_link>는 대신 매 실행마다 기록하는 <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#target-level-coverage">타겟 수준 커버리지</.localized_link>를 사용하여 건너뛴 테스트 타겟의 커버리지를 이전 실행에서 가져옵니다.

### 모노레포 {#monorepos}

기본 추적 파일은 모든 깊이에서 일치하므로, 다른 프로젝트를 포함하는 저장소에서는 다른 프로젝트의 `Package.resolved` 또는 `.xcconfig` 변경 시 여러분의 모든 테스트가 실행됩니다. <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">커버리지 경로</.localized_link>로 여러분의 프로젝트에 속한 파일을 지정하세요.:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

Tuist는 이를 두 단계로 적용합니다.

1. **먼저 경로 적용.** 경로 외부의 변경된 파일은 삭제됩니다. 이러한 파일은 테스트를 선택하지 않으며 모든 테스트를 실행하지도 않습니다.
2. **남은 파일에 대한 추적 파일 적용.** Tuist의 기본값을 포함한 추적 파일 패턴은 남은 변경된 파일에 대해 일치됩니다.

`paths`는 어떤 기본값도 끄지 않으며, 기본값이 참조하는 파일을 결정합니다. `paths: ["**"]`로 설정된 `ios/`의 프로젝트에서 `backend/Package.resolved` 변경은 첫 번째 단계에서 제외되지만, `ios/Package.resolved` 변경은 여전히 기본값과 일치하여 모든 테스트를 실행합니다. 자체 파일 중 하나에 대한 추적을 중지하려면 `!` 패턴을 추가하세요. [`trackedFiles`](#tracked-files).

프로젝트가 저장소 내부에서 빌드하는 로컬 Swift 패키지는 자동으로 경로에 추가됩니다. 경로 외부의 코드를 실행하는 테스트는 해당 코드가 변경될 때 선택되지 않으므로, 테스트가 실행하는 공유 코드를 목록화하세요. `paths`가 없으면 전체 저장소가 대상으로 간주됩니다.

### TestCoverageAttribution 링크하기 {#linking-testcoverageattribution}

0.x 마이너 릴리스는 기록하는 내용을 변경할 수 있으므로, 패키지를 `Tuist/Package.swift`에 마이너 버전으로 고정하여 추가하세요.

```swift
import PackageDescription

let package = Package(
    name: "MyApp",
    dependencies: [
        .package(
            url: "https://github.com/tuist/TestCoverageAttribution",
            .upToNextMinor(from: "0.6.0")
        ),
    ]
)
```

그런 다음 테스트 타겟에 추가하고, 앱 타겟에는 절대 추가하지 마세요.

```swift
.target(
    name: "CheckoutTests",
    destinations: .iOS,
    product: .unitTests,
    bundleId: "dev.tuist.CheckoutTests",
    sources: ["CheckoutTests/**"],
    dependencies: [
        .target(name: "Checkout"),
        .external(name: "TestCoverageAttribution"),
    ]
)
```

Tuist는 기본적으로 패키지를 정적 프레임워크로 링크합니다. XCTest 전용 타겟은 패키지 내의 아무것도 참조하지 않으므로 링커가 이를 제거하며, 기록 및 건너뛰기 기능도 함께 제거됩니다. 테스트 타겟의 `OTHER_LDFLAGS`에 `-ObjC`를 추가하거나, `Tuist/Package.swift`에서 패키지를 동적으로 링크하세요.:

```swift
#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        productTypes: ["TestCoverageAttribution": .framework]
    )
#endif
```

### Swift Testing {#swift-testing}

Swift Testing에는 라이브러리가 참여할 수 있는 관찰 API가 없으므로, 해당 테스트는 스위트에 TestCoverageAttribution의 `.coverageAttribution` 트레이트가 필요합니다. 이 트레이트는 이를 가진 스위트에 중첩된 스위트에도 적용됩니다. 이 트레이트가 없는 스위트의 테스트는 테스트별 커버리지를 기록하지 않으므로, 타겟이 실행될 때마다 함께 실행됩니다.

```swift
import TestCoverageAttribution
import Testing

@Suite(.coverageAttribution)
struct DiscountTests {
    @Test func appliesDiscount() { … }
}
```

- **테스트는 겹치면 안 됩니다.** Swift Testing은 기본적으로 프로세스의 테스트를 병렬로 실행하며, 커버리지 카운터는 동시에 실행되는 테스트를 구분할 수 없으므로 해당 테스트는 자체 커버리지를 기록하지 않고 항상 실행됩니다. `.serialized`는 스위트 자체의 테스트 순서만 지정하므로 대상에 스위트가 하나만 있을 때만 충분합니다. XCTest는 별도의 설정이 필요 없습니다. 병렬 테스팅은 각 테스트 복제본을 자체 프로세스에서 실행합니다.
- **테스트 대상별로 병렬 처리를 해제합니다.** Xcode는 각 테스트 대상에 설정을 적용하므로, 선택한 테스트별로 필요한 대상에만 병렬 처리를 해제할 수 있으며 스키마의 다른 대상은 계속 병렬로 실행됩니다. 별도의 스키마는 필요 없습니다. 테스트 가능한 대상에 `.testableTarget(target: "CheckoutTests", parallelization: .disabled)`를 설정하면 해당 대상의 XCTest 테스트도 복제본 없이 실행됩니다. Tuist가 생성하는 스키마는 프로젝트의 `testingOptions`에서 이 설정을 가져오며, `.parallelizable` 또는 `.swiftTestingOnlyParallelizable`을 포함하지 않는 한 기본적으로 해제됩니다. `tuist test`에 `-parallel-testing-enabled YES` 또는 `NO`를 전달하면 해당 실행에 대해 모든 대상의 설정을 재정의합니다.
- **건너뛰기 기능은 Swift 6.3(Xcode 26.4) 이상이 필요합니다.** 이 특성은 Tuist가 선택하지 않은 테스트를 취소하고 건너뛰어진 것으로 보고합니다. 이전 버전에서는 테스트가 여전히 커버리지를 기록하지만, Tuist가 선택하지 않은 테스트도 어쨌든 실행됩니다.

### 항상 실행되는 테스트 {#tests-that-always-run}

커버리지는 테스트가 실행하는 코드만 확인합니다. 실제 입력이 픽스처, 리소스, 네트워크 또는 환경인 테스트는 커버리지 대상 코드가 변경되지 않아도 실패할 수 있습니다. 건너뛸 수 없음으로 표시하면 Tuist가 선택하지 않더라도 실행됩니다.

```swift
// Swift Testing: on a test or a suite.
// `.skippable` opts a nested test or suite back in.
@Suite(.coverageAttribution, .unskippable)
struct FixtureTests {
    @Test func parsesTheFixtures() { … }
}

// XCTest: list the class's tests, or set `isUnskippable` for all of them.
final class NetworkTests: XCTestCase {
    @objc static let unskippableTests = ["testParsesTheFixtures"]
}
```

이 설정은 실행되는 테스트 대상에만 적용됩니다. 이미 해시가 통과된 대상이나 Tuist가 테스트를 하나도 선택하지 않은 대상은 전체가 건너뛰어지고 시작조차 되지 않으므로, 건너뛸 수 없는 테스트도 실행되지 않습니다.

자세한 내용은 [TestCoverageAttribution README](https://github.com/tuist/TestCoverageAttribution#unskippable-tests) 에서 모든 옵션을 확인하세요.

### 선택 항목 검사 {#inspecting-a-selection}

테스트 실행의 선택적 테스팅 탭에는 커버리지가 무엇을 선택했는지와 그 이유가 표시됩니다. 동일한 데이터는 CLI에서 `--json`을 사용하여 스크립팅용으로 사용할 수 있으며, <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 서버</.localized_link>를 통해 에이전트에서도 확인할 수 있습니다.:

```sh
tuist test list --selective-testing coverage           # the runs coverage-based selection decided
tuist test show <test-run-id>                          # a run's strategy, baseline and test counts
tuist test selective-testing list <test-run-id>        # each test selected or skipped, with its reason and the file that matched
tuist test selective-testing changed-files <test-run-id>  # the files that changed since the baseline
tuist test case run show <test-case-run-id>            # why a test ran
```

커버리지가 적용되지 않은 경우에도 테스트는 여전히 커버리지 기반 선택으로 간주됩니다. 그 이유는 커버리지가 결정할 수 없었던 이유를 설명하며, 예를 들어 `tracked_file_changed`와 같습니다..

### 각 테스트가 실행한 내용 기록 {#recording-what-each-test-executed}

> [!WARNING]
> **브랜치 규칙을 재정의하는 설정**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE`와 `Tuist.swift`의 `scope`는 프로젝트의 브랜치 규칙보다 우선합니다. 규칙을 무시하는 4.221.0-rc.1 이전의 Tuist CLI를 사용하거나, 특정 작업이 의도적으로 다르게 동작하도록 만들 때 사용하세요.

Tuist는 각 테스트가 실행된 파일을 기준으로 선택하며, 이는 테스트 범위로 지정된 커버리지를 업로드하는 실행만 기록합니다. 자체 범위를 지정하지 않으면 브랜치 규칙이 범위를 선택합니다. 이전 CLI에서는 커버리지 전략이 설정된 경우 선택을 끄는 실행에서도 기본적으로 커버리지가 테스트 범위로 지정됩니다. 해당 실행의 커버리지만 업로드하려면 범위를 실행으로 지정하세요.

```swift
coverage: .coverage(upload: true, scope: .run)
```

기록에는 테스트 프로세스에 TestCoverageAttribution이 필요하며, Swift Testing의 경우 [서로 겹치지 않는](#swift-testing)테스트가 필요합니다. 실행 범위로 지정된 실행은 이 둘 다 필요하지 않으므로 Swift Testing의 병렬 처리를 유지할 수 있습니다. `TUIST_TEST_COVERAGE` (`1`/`0`)는 커버리지 업로드를 켜거나 끄고, `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`)은 `Tuist.swift`의 설정과 관계없이 단일 실행에 대한 범위를 설정하므로, CI가 기본 브랜치에서만 기록하도록 할 수 있습니다.

| 실행 동작 | 명령어 |
| --- | --- |
| 모든 테스트를 실행하고 각 테스트가 실행한 내용을 기록합니다(기본 브랜치) | `TUIST_TEST_COVERAGE_SCOPE=test tuist test --no-selective-testing` |
| 모든 테스트를 실행하고 커버리지를 업로드합니다 | `TUIST_TEST_COVERAGE_SCOPE=run tuist test --no-selective-testing` |
| 선택 후 커버리지를 업로드하고 각 테스트가 실행한 내용을 기록합니다 | `TUIST_TEST_COVERAGE_SCOPE=test tuist test` |
| 선택 후 커버리지를 업로드합니다 | `TUIST_TEST_COVERAGE_SCOPE=run tuist test` |
| 커버리지 없이 선택합니다 | `TUIST_TEST_COVERAGE=0 tuist test` |

명령어는 `Tuist.swift`에 `upload: true`가 설정되어 있다고 가정합니다. `TUIST_COVERAGE_UPLOAD`도 여전히 작동하며 `TUIST_TEST_COVERAGE`보다 우선하고, `TUIST_TEST_SELECTIVE_TESTING=0`은 `--no-selective-testing`과 마찬가지로 선택을 끕니다.

기록 없이 선택만 하는 실행은 출력에 이를 명시합니다. 이러한 실행은 Tuist의 선택 기준을 갱신하지 않습니다. 즉, 통과한 테스트는 다음에도 동일한 기록에 따라 다시 결정되며, 마지막 기록 실행 이후 추가된 테스트는 항상 실행됩니다. 또한 커버리지 없이 실행하면 테스트가 실패했을 때 이후 선택을 위한 기록이 남지 않습니다. 기본 브랜치에서 기록 실행을 유지하세요. 이를 통해 기록이 갱신되고 선택 과정에서 놓친 부분을 포착할 수 있습니다.

## Pull/merge request 댓글 {#pullmerge-request-comments}

> [!WARNING]
> **Git 포지 통합 필요**
>
> 자동 pull/merge request 댓글을 받으려면 <.localized_link href="/guides/server/accounts-and-projects">Tuist 프로젝트</.localized_link>를 Git 포지와 통합하세요. <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link> 또는 <.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.


Tuist 프로젝트가 다음과 같은 Git 플랫폼에 연결되고 [GitHub](https://github.com), CI 워크플로의 일부로 `tuist test`를 사용하기 시작하면 Tuist는 실행된 테스트와 건너뛴 테스트를 포함하여 pull/merge request에 직접 댓글을 게시합니다.
![Tuist Preview 링크가 포함된 GitHub 앱 댓글](/images/guides/features/selective-testing/github-app-comment.png)


## 대시보드에서 캐시 미스 조사 {#investigating-misses-on-the-dashboard}

이전에 캐시된 테스트 대상이 캐시 미스로 표시되면 **선택적 테스팅** 탭을 통해 테스트 실행 페이지에서 해시를 생성한 입력을 자세히 확인할 수 있습니다. 행을 확장하면 소스, 종속성, 환경 변수, 프로젝트 및 대상 설정, Info.plist, 권한, 헤더 등 구성 요소별 하위 해시가 표시되어 실행 간 변경된 입력을 정확히 파악할 수 있습니다.

선택적 테스팅 카드 상단의 **JSON으로 복사** 버튼을 사용하여 모든 선택적 테스팅 대상과 해당 해시 및 하위 해시를 내보냅니다. 두 실행 간 JSON을 비교하는 것은 테스트 대상의 해시가 변경될 때 어떤 입력이 변경되었는지 확인하는 가장 빠른 방법입니다.
