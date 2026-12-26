---
{
  "title": "생성된 Xcode 프로젝트",
  "titleTemplate": ":title · 코드 커버리지 · 기능 · 가이드 · Tuist",
  "description": "바이너리 캐시와 선택적 테스팅이 건너뛴 코드를 포함하여, Tuist가 생성한 Xcode 프로젝트의 파일별, 커밋별 코드 커버리지를 측정합니다."
}
---
# 생성된 Xcode 프로젝트 {#generated-xcode-project-code-coverage}

코드 커버리지는 테스트가 코드의 어떤 줄을 실행했는지 보여줍니다. Tuist는 모든 `tuist test` 실행의 줄별 커버리지를 업로드하고, 프로젝트, 각 타겟, 각 파일에 대해 커밋의 실행 결과를 하나의 수치로 통합합니다. 대시보드의 **코드 커버리지** 페이지에서는 커밋별 수치와 각 브랜치의 추세를 보여줍니다.

<!-- @snippet: ./_xcode-requirements -->

Tuist가 작업을 건너뛸 때도 수치는 정확합니다. <.localized_link href="/guides/features/cache/module-cache">바이너리 캐시</.localized_link>의 타겟은 커버리지 카운터와 함께 빌드되므로 소스에서 빌드된 코드와 동일하게 측정됩니다. 또한 <.localized_link href="/guides/features/selective-testing/generated-xcode-project">선택적 테스팅</.localized_link>이 테스트 타겟을 건너뛰면, 해당 타겟은 이전 실행에서 얻은 커버리지를 매 실행마다 Tuist가 기록하는 [타겟 수준 커버리지](#target-level-coverage) 로 유지합니다.

## 설정 {#setup}

### 커버리지 켜기 {#turn-coverage-on}

`Tuist.swift`의 생성 옵션에서 커버리지를 켜고, 기본적으로 꺼져 있는 커버리지 업로드를 켭니다.

```swift
import ProjectDescription

let tuist = Tuist(
    testInsights: .testInsights(coverage: .coverage(upload: true)),
    project: .tuist(
        generationOptions: .options(
            coverage: .coverage(enabled: true)
        )
    )
)
```

생성 옵션을 켜면:

- Tuist가 생성하는 모든 scheme의 test action은 커버리지를 수집하며, `coverage`가 설정되지 않은 상태로 정의한 모든 scheme의 test action도 마찬가지입니다. `.options(coverage: false)` 또는 `.options(coverage: true)`가 있는 scheme은 해당 값을 유지합니다. 테스트 플랜은 자체적으로 커버리지를 결정합니다. Tuist가 생성하는 테스트 플랜의 경우 `.testPlans(_:coverage:)`에 `coverage: true`를 전달합니다..
- 프로젝트의 자체 타겟은 Debug 구성에서 커버리지 카운터와 함께 바이너리 캐시에 읽고 채워집니다. 다음을 참조하세요. [작동 방식](#instrumented-binaries).

`TUIST_COVERAGE_ENABLED` 및 `TUIST_COVERAGE_UPLOAD` 환경 변수(`1` 또는 `0`)는 `enabled` 및 `upload`보다 우선합니다. 캐시를 채우는 명령과 캐시를 읽는 명령이 일치하도록, 단일 명령이 아닌 CI 워크플로와 같은 전체 환경에 대해 설정합니다.

> [!IMPORTANT] 모든 곳에서 동일한 값 유지
> 생성 옵션은 프로젝트 타겟의 캐시 키와 테스트 타겟의 선택적 테스팅 해시를 변경합니다. 캐시를 공유하는 모든 머신에서 동일한 값을 사용하며, 환경(예: `Environment.isCI`)에서 값을 파생하지 마세요. 커버리지가 꺼진 실행은 커버리지가 켜진 실행의 바이너리나 선택적 테스팅 결과를 재사용하지 않습니다.

### scheme 제외하기 {#leave-schemes-out}

일부 테스트 스위트는 커버리지에 포함되지 않아야 합니다. 예를 들어 다른 프로세스에서 앱이나 CLI를 구동하는 인수 테스트 또는 E2E 테스트는 커버리지가 확인할 수 없는 코드를 실행하며, 이를 수집하면 속도만 느려집니다. 해당 scheme의 test action에서 커버리지를 끕니다.

```swift
.scheme(
    name: "AcceptanceTests",
    testAction: .targets(
        ["AcceptanceTests"],
        options: .options(coverage: false)
    )
)
```

해당 scheme은 `Tuist.swift` 옵션이나 `TUIST_COVERAGE_ENABLED`의 설정과 관계없이 커버리지를 끈 상태로 유지되며, 실행 결과도 커밋의 커버리지에 포함되지 않습니다. 커버리지는 scheme별로 수집되므로, 하나의 테스트 타겟을 제외하려면 해당 타겟을 자체 scheme으로 이동하세요.

### 테스트 실행 {#run-your-tests}

평소와 같이 `tuist test`로 테스트를 실행합니다.

```sh
tuist test
```

Tuist는 테스트 결과와 함께 실행이 수집한 커버리지를 업로드합니다. 여기에는 <.localized_link href="/guides/features/test-sharding/generated-xcode-project">샤딩된 실행</.localized_link> 및 `--without-building`로 다른 작업에서 빌드된 제품을 테스트하는 실행이 포함됩니다. 예를 들어 포크의 PR을 실행하는 작업에서 Tuist로 커버리지가 업로드되지 않도록 하려면 `TUIST_COVERAGE_UPLOAD=0`을 설정합니다..

### CI에서 각 커밋 완료 처리 {#complete-each-commit}

커밋의 커버리지는 종종 여러 작업에서 나옵니다. scheme별, 샤드별 또는 플랫폼별 작업입니다. Tuist는 마지막 작업이 보고되었는지 알 수 없으므로 직접 알려야 합니다. 커밋의 모든 테스트 작업이 완료되면, 이 모든 작업에 종속되는 작업에서 다음을 실행합니다.

```sh
tuist coverage complete
```

예를 들어 GitHub Actions의 경우:

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: macos-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: tuist coverage complete
```

기본적으로 의존하는 작업이 실패하거나 건너뛰어지면 해당 작업도 건너뛰어집니다. `!cancelled()`를 사용하면 실패한 테스트의 커버리지가 여전히 보고되도록 작업을 강제로 실행합니다. 모든 테스트가 실행되기 전에 취소된 워크플로의 커밋을 완료해버리는 `always()`보다 이 방법을 선호합니다. 다른 CI 제공업체의 경우, 테스트 작업의 결과와 상관없이 작업이 실행되도록 설정하세요.

이 명령은 체크아웃의 `HEAD`, 즉 테스트가 실행된 커밋을 읽습니다. 다른 커밋을 지정하려면 `--commit <sha>`를 전달합니다. 커밋이 완료될 때까지 해당 커버리지는 **진행 중** 으로 표시되며 해당 브랜치의 추세에 포함되지 않습니다.

테스트가 실행된 커밋을 완료합니다. GitHub의 `pull_request` 이벤트에서 이는 `actions/checkout`가 체크아웃하는 병합 커밋을 의미하며, 풀 리퀘스트의 헤드 커밋이 아닙니다. 따라서 테스트 작업에서 해당 커밋을 체크아웃하지 않는 한 `--commit`에 `github.event.pull_request.head.sha`를 전달하지 마세요.

아무것도 커밋을 완료하지 않으면, Tuist는 마지막 업로드 후 2시간이 지나면 커밋을 완료합니다. 이후에 도착하는 커버리지도 여전히 집계됩니다. 그때까지 최근 커밋들이 모두 포함했던 스킴이 누락되어 있다면, 해당 커밋은 **불완전**.

### 커버리지 경로 {#coverage-paths}

다른 프로젝트도 포함된 저장소에서, `Tuist.swift` 디렉터리를 기준으로 하는 glob인 `.coverage(upload: true, paths: ["**", "../Shared/**"])`를 사용하여 커버리지 및 커버리지 기반 테스트 선택을 프로젝트에 속한 파일로 제한합니다. 하나 이상의 패턴이 제외 패턴이 아닌 경우, 프로젝트가 저장소 내부에서 빌드하는 로컬 Swift 패키지가 자동으로 추가됩니다. <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">Xcode 가이드</.localized_link>에서 패턴에 대해 설명합니다.

### 기본 브랜치에서 전체 스위트 실행 {#full-runs}

> [!IMPORTANT] 전체 실행 설정
> 선택적 테스팅은 건너뛴 타겟을 이어받을 이전 실행이 있을 때만 커밋의 커버리지를 완전하게 유지합니다. 기본 브랜치에서 선택적 테스팅 없이 모든 테스트를 실행하도록 예약합니다.
>
> ```sh
> tuist test --no-selective-testing
> ```
>
> 머지할 때마다 한 번 실행하는 것이 이상적입니다. 변경 사항이 적은 저장소는 매일 또는 매주 실행해도 충분합니다. 기록된 커버리지는 31일 후에 만료되므로 그보다 더 자주 실행해야 합니다.

이어지는 커버리지는 전체 실행에 의존합니다. 전체 실행은 만료되기 전에 각 타겟의 기록된 커버리지를 새로 고치고, 선택적 실행이 빌드하지 않는 파일의 최신 상태를 Tuist에 제공합니다. 전체 실행 사이에 저장소가 많이 변경될수록, 선택적 실행은 이후 변경된 파일을 더 자주 발견하게 되고 해당 커밋의 커버리지는 **불완전**.

## 타겟 수준 커버리지 {#target-level-coverage}

실행의 커버리지는 각 테스트 타겟이 실행한 내용이 아니라 전체 실행에서 실행한 내용을 나타냅니다. 선택적 테스팅이 타겟을 건너뛸 때, Tuist는 해당 타겟의 커버리지를 이월하기 위해 이전 실행에서 해당 타겟이 무엇을 실행했는지 알아야 합니다.

따라서 매 실행마다 Tuist는 각 테스트 타겟이 실행한 파일과 라인도 기록합니다. Xcode가 각 테스트 프로세스에 대해 생성하는 커버리지 데이터에서 이 정보를 읽어오므로, 별도로 링크하거나 설정할 필요가 없습니다. macOS 및 시뮬레이터 환경에서만 기록되며, 디바이스에서는 기록되지 않습니다. tvOS, watchOS 및 visionOS 시뮬레이터를 사용하려면 Tuist 4.221.0-rc.4 이상이 필요합니다. UI 테스트는 앱 코드가 자체 프로세스에서 실행되므로, 테스트가 구동하는 앱에 대한 정보를 전혀 기록하지 않습니다.

## 작동 방식 {#how-it-works}

### 계측된 바이너리 {#instrumented-binaries}

바이너리 캐시의 타겟은 사전 빌드된 바이너리이며, 테스트 실행은 해당 바이너리가 커버리지 카운터와 함께 빌드된 경우에만 코드를 측정할 수 있습니다. 커버리지가 켜져 있으면, 바이너리 캐시는 프로젝트 자체 타겟의 계측된 변형을 보관하며, 모든 명령은 이 변형을 읽고 워밍합니다.

- **디버그 구성** 계측된 변형을 사용합니다. `tuist cache`가 이를 워밍하고, `tuist generate` 및 `tuist test`가 이를 읽습니다.
- **릴리스 구성** 항상 일반 변형을 사용하므로, 배포되는 결과물에는 커버리지 카운터가 포함되지 않습니다.
- **외부 패키지** 항상 일반 변형을 사용합니다. Tuist는 저장소의 코드만 측정합니다.

`tuist test`가 계측된 바이너리를 찾을 수 있도록 테스트 작업과 동일한 환경에서 커버리지를 켠 상태로 캐시를 워밍하세요. 실행이 커버리지를 수집하지만 캐시에서 일반 바이너리로 타겟을 가져오는 경우, Tuist가 경고를 표시하며 해당 코드는 측정되지 않습니다. <.localized_link href="/guides/features/cache/module-cache#code-coverage">모듈 캐시</.localized_link>에서 변형에 대해 자세히 설명합니다.

### 여러 기기의 경로 {#paths-across-machines}

계측된 바이너리는 빌드된 체크아웃을 기준으로 소스 경로를 기록하므로, CI에서 워밍된 바이너리는 모든 개발자의 기기에서 올바른 파일을 측정합니다.

<.localized_link href="/guides/features/cache/xcode-cache">Xcode 캐시</.localized_link>도 접두사 매핑을 통해 동일한 방식으로 작동합니다. Xcode의 자체 커버리지 보고서가 매핑된 경로를 해결할 수 없으므로, Tuist는 커버리지를 수집하는 빌드에서 기본적으로 이 기능을 끕니다. Xcode 27 이상에서는 `enableCaching`이 켜져 있을 때 `prefixMapping: true`로 유지되므로, 커버리지 빌드도 체크아웃 간에 컴파일 결과를 공유합니다.

```swift
.options(coverage: .coverage(enabled: true, prefixMapping: true))
```

Tuist의 업로드는 매핑된 경로를 해결하지만, Xcode의 커버리지 보고서와 `xccov`는 해당 파일을 누락할 수 있습니다. <.localized_link href="/guides/features/cache/xcode-cache#coverage-with-prefix-mapping">접두사 매핑을 사용한 커버리지</.localized_link>를 참조하세요..

### 건너뛴 테스트 {#skipped-tests}

선택적 테스팅은 이전의 성공한 실행이 동일한 해시로 이미 테스트한 경우 테스트 타겟을 건너뜁니다. 해시는 타겟의 소스, 테스트 및 모든 의존성을 포함하므로, 동일한 해시는 동일한 코드에 대한 동일한 테스트를 의미합니다. Tuist는 해당 타겟에 대해 이전 실행이 기록한 [타겟 수준 커버리지](#target-level-coverage) 를 재사용합니다. 예를 들어 당시 커버리지가 꺼져 있었거나 실행이 31일 이상 지나 아무것도 기록하지 않은 경우, 이월할 내용이 없으며 해당 커밋은 **불완전**.

선택적 실행은 모든 파일을 빌드하지도 않습니다. 컴파일하지 않은 파일에 대해, Tuist는 파일이 변경되지 않은 한 가장 가까운 이전 전체 실행의 줄을 가져옵니다. 이것이 바로 [전체 실행](#full-runs) 이 기본 브랜치에서 중요한 이유입니다.

`--skip-test-targets` 또는 `-skip-testing`으로 직접 건너뛴 테스트는 이월되지 않습니다. 실행에서 이를 제외한 커밋은 **불완전**, 합니다. 단, 해당 커밋의 다른 실행에서 실행한 경우는 예외입니다. 격리로 건너뛴 테스트는 커버리지에 전혀 포함되지 않습니다. Tuist는 이를 이월하지도 않고 해당 커밋을 **불완전** 으로 표시하지도 않습니다.

### 완전 및 불완전 커밋 {#commit-status}

대시보드의 각 커밋에는 상태가 있습니다.

| 상태 | 의미 |
| --- | --- |
| 진행 중 | 실행에서 커버리지가 보고되었지만, 해당 커밋에 대해 `tuist coverage complete`가 아직 실행되지 않았으며 마지막 업로드가 2시간이 채 지나지 않았습니다. |
| 완료 | 커밋의 스키마에 대한 모든 테스트가 실행되었거나 이월되었습니다. |
| 불완전 | 일부 커버리지를 확인할 수 없으므로 수치는 하한선입니다. |
| 측정되지 않음 | 해당 커밋에 대해 커버리지를 보고한 테스트 실행이 없습니다. |

브랜치 동향에는 완전한 커밋만 포함됩니다. 커밋이 불완전한 경우는 다음과 같습니다.

- 선택적 테스팅이 전달할 수 없는 타겟을 건너뛰었습니다. 이전 실행에서 해당 타겟의 커버리지가 기록되지 않았거나, 선택적 실행에서 빌드하지 않은 파일이 마지막 전체 실행 이후 변경되었거나, `Package.resolved`와 같이 모든 타겟에 영향을 미치는 파일이 커밋에서 변경된 경우입니다., `Project.swift` 또는 `.xcconfig`.
- 테스트 실행에서 `--skip-test-targets` 또는 `-skip-testing`을 사용해 테스트를 건너뛰었고, 해당 커밋의 다른 실행에서 이를 실행하지 않은 경우.
- 테스트 실행에서 타겟을 바이너리 캐시에서 일반 바이너리로 가져온 경우.
- 스킴의 모든 실행이 `-only-testing`으로 제한된 경우..
- 스킴의 커버리지가 커밋되지 않은 변경 사항이 포함된 체크아웃의 CI 실행에서만 측정된 경우.

## 성능 영향 {#performance-impact}

커버리지 수집은 주로 테스트가 끝난 후 Xcode가 커버리지 보고서를 작성하고 Tuist가 커버리지를 내보내는 동안 오버헤드를 추가합니다. 테스트를 빌드하고 실행하는 시간은 커버리지 수집이 없을 때와 거의 동일합니다. 계측된 빌드는 DerivedData와 디버그 바이너리 캐시에서 더 많은 디스크 공간을 차지합니다. 릴리스 빌드와 아카이브는 영향을 받지 않습니다.

## 제한 사항 {#limitations}

### 커버리지를 수집하는 스킴의 릴리스 빌드 {#release-builds}

스킴의 테스트 작업이 커버리지를 수집할 때 Xcode는 릴리스를 포함한 모든 구성에서 `xcodebuild build`가 소스에서 컴파일하는 타겟도 계측합니다. `xcodebuild archive`는 이 설정을 무시하므로 아카이브는 절대 계측되지 않습니다. 아카이브를 배포하거나, `.options(coverage: false)`가 설정된 스킴에서 릴리스 제품을 빌드하세요..

### 기타 커버리지 도구 {#other-coverage-tools}

`-enableCodeCoverage YES`는 Xcode에서와 같이 테스트 실행이 커버리지를 수집할지 여부만 결정합니다. Tuist가 캐시에서 계측된 바이너리를 읽게 하지는 않으므로, 대신 `Tuist.swift` 옵션이나 `TUIST_COVERAGE_ENABLED`를 사용하세요.

다른 커버리지 도구에 데이터를 제공하려면 `tuist test`가 각 실행의 커버리지를 LCOV로 작성하게 하세요. 이는 Tuist가 업로드하는 커버리지와 동일하며, 저장소 상대 경로와 바이너리 캐시의 코드가 포함됩니다.

```sh
tuist test --coverage-output-path coverage
```

각 실행은 `coverage/<result bundle name>.lcov`를 작성합니다. 샤딩된 실행의 파일은 `lcov -a`로 병합하세요. 이 옵션을 사용하려면 커버리지 업로드가 켜져 있어야 합니다.

Xcode의 자체 커버리지 보고서와 이를 읽는 도구는 해당 실행에서 Xcode가 빌드한 타겟만 포함하며, 바이너리 캐시에서 가져온 코드는 절대 포함하지 않습니다. Tuist의 업로드는 둘 다 측정합니다. Xcode 보고서에 특정 타겟의 커버리지를 포함하려면 해당 타겟을 소스에서 빌드하도록 프로젝트를 생성하세요. `tuist generate MyTarget`는 `MyTarget`을 소스로 유지하고 나머지는 캐시에서 가져옵니다.

## 커버리지 조회 {#querying}

`tuist coverage` 명령은 대시보드에 표시되는 내용을 읽습니다. `--commit`을 지정하지 않으면 `--branch` 또는 기본 브랜치의 최신 완전한 커밋을 읽습니다.

```sh
tuist coverage show                          # the project's coverage and its targets
tuist coverage files --commit <sha>          # files, least covered first
tuist coverage file Sources/Cart.swift --lines  # a file's functions, with per-line counts
tuist coverage targets                       # targets, least covered first, then those taken from the binary cache without coverage
tuist coverage commits --branch main         # a branch's commits with their status and change, newest first
tuist coverage runs --commit <sha>           # the test runs behind a commit, marked full, partial or discarded
tuist coverage branches                      # the branches with coverage
```

테스트 실행 자체의 커버리지는 `tuist test show <test-run-id>`에서 확인할 수 있습니다..

모든 명령은 스크립팅을 위해 `--json`을 지원합니다. 동일한 데이터는 에이전트가 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 서버</.localized_link>를 통해 사용할 수 있습니다..
