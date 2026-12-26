---
{
  "title": "Xcode",
  "titleTemplate": ":title · 선택적 테스팅 · 기능 · 가이드 · Tuist",
  "description": "Tuist가 생성하지 않는 Xcode 프로젝트에서 변경 사항이 영향을 미칠 수 없는 테스트는 건너뛰며, tuist xcodebuild test 실행 시 각 테스트의 커버리지가 기록됩니다."
}
---
# Xcode 선택적 테스팅 {#selective-testing-for-xcode}

Tuist가 생성하지 않는 Xcode 프로젝트에서 `tuist xcodebuild test`는 이전 실행 시 각 테스트가 실행한 파일을 기록하고, 이후 실행 시 변경 사항이 영향을 주지 않은 코드의 테스트는 건너뜁니다. XCTest 및 XCUITest 테스트와 함께 작동합니다.

> [!TIP]
> Tuist로 프로젝트를 생성하는 경우 대신 <.localized_link href="/guides/features/selective-testing/generated-xcode-project">생성된 프로젝트 가이드</.localized_link>를 따르세요. 이 가이드는 빌드 전에 해시가 이미 통과된 전체 테스트 타겟도 건너뜁니다.

## 필수 조건 {#requirements}

- CI 실행에서 업로드된 <.localized_link href="/guides/features/test-code-coverage/xcode">코드 커버리지</.localized_link>. 모든 테스트를 실행하는 런은 각 테스트가 실행한 파일을 기록합니다.
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 이상** 테스트 타겟에 연결됩니다. Xcode에서 패키지를 추가한 후 각 테스트 타겟의 `TestCoverageAttribution`에 추가하세요. *Link Binary With Libraries* 단계에 추가합니다. 앱 타겟에는 절대 연결하지 마세요. 이 라이브러리가 없는 타겟은 항상 실행됩니다.
- **macOS 또는 시뮬레이터.** Tuist는 macOS 및 iOS, tvOS, watchOS, visionOS 시뮬레이터에서 실행된 각 테스트를 기록하며, 실기에서는 기록하지 않습니다. tvOS, watchOS, visionOS 시뮬레이터를 사용하려면 Tuist CLI 4.221.0-rc.4 이상이 필요합니다.
- **충분히 자주 전체 테스트를 실행해야 합니다.** 모든 테스트를 실행하는 런은 베이스라인이 되며, 선택적 런은 동일한 스키마 및 플랫폼에서 커밋 기록의 최근 런과 비교합니다. Tuist CLI 4.221.0-rc.1 이상에서는 프로젝트의 <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>에 따라 해당 CI 런이 결정됩니다. 기본적으로는 기본 브랜치의 모든 런이 이에 해당합니다. 이전 버전에서는 아래 설명대로 `--no-selective-testing`을 사용하여 직접 실행해야 합니다.

## 설정 {#setup}

`Tuist.swift`의 커버리지 업로드 옆에 커버리지 전략을 설정합니다.

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

그런 다음 스키마를 사용하여 `tuist xcodebuild`로 테스트를 실행합니다. 모든 브랜치에서 동일한 명령어를 사용합니다.

```sh
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

로컬 실행은 `.coverage(local: true)`을(를) 전달하거나 `TUIST_TEST_SELECTIVE_TESTING_LOCAL=1`을(를) 설정하지 않는 한 모든 테스트를 실행합니다..

Tuist는 스키마의 테스트 플랜(`-testPlan`, 없으면 기본값) 또는 테스트 플랜이 없는 경우 테스트 액션 중에서 `-only-testing` 및 `-skip-testing`으로 좁혀진 테스트 타겟을 선택합니다. 선택된 테스트가 없는 테스트 타겟은 `-skip-testing`으로 건너뛰어지므로 xcodebuild는 여전히 이를 빌드합니다. 개별 테스트는 테스트 프로세스에서 TestCoverageAttribution에 의해 건너뛰어집니다. 출력에는 선택된 테스트 수 또는 모든 테스트가 실행되는 이유가 표시됩니다. 모든 테스트가 건너뛰어지면 xcodebuild는 실행되지 않으며 Tuist는 빈 통과 실행을 보고합니다.

### CI의 브랜치 규칙 {#branch-rules-on-ci}

CI에서 프로젝트의 <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>은 각 런이 테스트를 선택할지 모든 테스트를 실행할지, 그리고 각 테스트가 실행한 내용을 기록할지 결정하므로, 모든 브랜치에서 동일한 `tuist xcodebuild test`를 사용할 수 있습니다. 기본적으로 기본 브랜치의 런은 해당 증거를 새로 고쳐야 할 때 모든 테스트를 실행하고 각 테스트가 실행한 내용을 기록하며, 다른 모든 브랜치는 테스트를 선택합니다. 다음 위치에서 규칙을 변경할 수 있습니다. **프로젝트 설정 → 테스트 선택** 대시보드에서 변경할 수 있습니다. <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>에는 기본 브랜치에 직접 푸시하는 팀, 릴리스 브랜치 및 병합 큐에 대한 예제가 있습니다.

이 규칙에는 Tuist CLI 4.221.0-rc.1 이상이 필요합니다. 이전 버전에서는 CI의 모든 런이 테스트를 선택하므로, 다음 설명에 따라 모든 테스트를 직접 실행해야 합니다. [모든 테스트 직접 실행하기](#running-every-test-yourself) 설명합니다.

### 추적 파일 {#tracked-files}

README와 같이 어떤 테스트의 커버리지에도 포함되지 않는 변경된 파일은 테스트를 선택하지 않습니다. 일부 파일은 커버리지에 표시되지 않으면서 테스트에 영향을 줄 수 있습니다. 테스트가 읽는 픽스처, 런타임에 로드되는 리소스, 또는 생성된 파일이 이에 해당합니다. 이러한 파일을 추적 파일로 지정합니다. `Tuist.swift` 디렉터리를 기준으로 하는 글롭 패턴을 사용하며, 이 중 하나라도 변경되면 모든 테스트를 실행합니다.

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
]))
```

사용자 패턴은 Tuist의 기본값에 추가됩니다. `Package.resolved`,, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved` 및 `.xcode-version`. `!`로 시작하는 패턴은 Tuist의 기본값을 포함하여 일치하는 파일을 제외합니다.

> [!NOTE]
> **`project.pbxproj`는 추적 파일입니다.**
>
> 빌드 설정이 이 파일에 저장되어 있으므로 이 파일이 변경되면 모든 테스트가 실행됩니다. 파일 참조가 있는 프로젝트에서는 파일이 추가, 제거 또는 이름 변경될 때마다 이 파일이 변경됩니다. 동기화된 폴더를 사용하는 프로젝트, 즉 Xcode 16 이상에서 생성하는 레이아웃은 이 파일이 변경되는 빈도가 훨씬 적습니다.

> [!NOTE]
> **기본값은 어디서든 일치하며, 사용자 패턴은 프로젝트 내에서 일치합니다.**
>
> - **Tuist의 기본값** 은 저장소의 모든 깊이에서 일치하므로, `Package.resolved`는 프로젝트, 그 위의 모든 디렉터리, 그리고 저장소의 다른 모든 프로젝트에서 추적됩니다. 예외적으로 `.xcode-version`은 저장소 루트에서만 추적됩니다.
> - **사용자 패턴**, 은 제외 패턴을 포함하여 `Tuist.swift` 디렉터리를 기준으로 합니다. `Tuist.swift`가 `ios/`에 있는 경우,, `Tests/Fixtures/**`는 `ios/Tests/Fixtures/**`를 추적하고, `!**/project.pbxproj`는 `ios/` 아래의 `project.pbxproj` 파일만 추적을 중단합니다.

런의 Selective Testing 탭에 있는 Config 탭에는 Tuist의 기본값을 포함하여 런에 사용된 모든 패턴이 나열되며, 변경된 파일이 일치한 패턴이 표시됩니다.

### 모노레포 {#monorepos}

기본 추적 파일은 모든 깊이에서 일치하므로, 다른 프로젝트를 포함하는 저장소에서는 다른 프로젝트의 `Package.resolved` 또는 `.xcconfig` 변경 시 모든 테스트가 실행됩니다. <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">커버리지 경로</.localized_link>를 사용하여 프로젝트에 속한 파일을 지정합니다.:

```swift
let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

Tuist는 두 단계로 이를 적용합니다.

1. **먼저 경로를 적용합니다.** 경로 외부의 변경된 파일은 제외됩니다. 이러한 파일은 테스트를 선택하지 않으며 모든 테스트를 실행하지도 않습니다.
2. **남은 파일에 대해 추적 파일을 적용합니다.** Tuist의 기본값을 포함한 추적 파일 패턴은 남아 있는 변경된 파일과 일치합니다.

`paths`는 기본값을 끄지 않으며, 기본값이 어떤 파일을 보는지 결정합니다. `paths: ["**"]`로 설정된 `ios/`의 프로젝트에서 `backend/Package.resolved` 변경은 첫 번째 단계에서 제외되지만, `ios/Package.resolved` 변경은 여전히 기본값과 일치하여 모든 테스트를 실행합니다. 자체 파일 중 하나에 대한 추적을 중단하려면 `!` 패턴을 추가합니다. [`trackedFiles`](#tracked-files).

프로젝트가 저장소 내부에서 참조하는 로컬 Swift 패키지는 경로에 자동으로 추가됩니다. 경로 외부의 코드를 실행하는 테스트는 해당 코드가 변경될 때 선택되지 않으므로, 테스트가 실행하는 공유 코드를 나열해야 합니다. `paths`가 없으면 저장소 전체가 대상이 됩니다.

### 모든 테스트 직접 실행하기 {#running-every-test-yourself}

4.221.0-rc.1 이전의 Tuist CLI를 사용하는 경우 CI의 모든 런이 테스트를 선택하므로, 기본 브랜치와 같이 베이스라인이 생성되어야 하는 위치에서 모든 테스트를 직접 실행해야 합니다.

```sh
# Default branch: runs every test and records what each executed
tuist xcodebuild test --no-selective-testing -scheme MyScheme -enableCodeCoverage YES

# Pull requests: runs only the tests the change can affect
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

> [!WARNING]
> **이 설정은 브랜치 규칙을 재정의합니다.**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` 및 `Tuist.swift`의 `scope`는 프로젝트의 브랜치 규칙보다 우선합니다. 규칙을 무시하는 4.221.0-rc.1 이전의 Tuist CLI와 함께 사용하거나, 특정 작업이 의도적으로 다르게 동작하도록 만들 때 사용합니다.

`TUIST_TEST_COVERAGE` 및 `TUIST_TEST_COVERAGE_SCOPE`는 <.localized_link href="/guides/features/selective-testing/generated-xcode-project#recording-what-each-test-executed">생성된 프로젝트 가이드</.localized_link>에서와 동일하게 작동합니다..

## 빌드 및 테스트 작업 분리 {#separate-build-and-test-jobs}

`tuist xcodebuild build-for-testing`는 빌드 전에 결정을 내리고 테스트 산출물과 함께 선택 사항을 저장하므로, 동일한 산출물에 대해 `tuist xcodebuild test-without-building`을 실행하면 선택 사항이 적용됩니다.

```sh
tuist xcodebuild build-for-testing -scheme MyScheme -enableCodeCoverage YES -testProductsPath MyScheme.xctestproducts
tuist xcodebuild test-without-building -testProductsPath MyScheme.xctestproducts
```

<.localized_link href="/guides/features/test-sharding">테스트 샤딩</.localized_link>을 사용하면 각 샤드가 선택된 테스트 중 자신의 몫을 건너뜁니다.
