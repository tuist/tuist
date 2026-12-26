---
{
  "title": "Xcode 코드 커버리지",
  "titleTemplate": ":title · 코드 커버리지 · 기능 · 가이드 · Tuist",
  "description": "Xcode 프로젝트의 코드 커버리지를 Tuist에 업로드하고 파일별, 커밋별로 추적하세요."
}
---
# Xcode 코드 커버리지 {#xcode-code-coverage}

코드 커버리지는 테스트가 실행한 코드 라인을 보여줍니다. Tuist는 모든 테스트 실행의 라인 커버리지를 업로드하고, 프로젝트, 각 타겟, 각 파일에 대해 커밋의 실행 결과를 하나의 수치로 통합합니다. 대시보드의 **코드 커버리지** 페이지에서는 커밋별 커버리지와 각 브랜치의 추이를 확인할 수 있습니다.

<!-- @snippet: ./_xcode-requirements -->

> [!TIP]
> Tuist로 프로젝트를 생성하는 경우, 대신 <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">생성된 프로젝트 가이드</.localized_link>를 따르세요. 이 가이드는 바이너리 캐시에서 제공되는 코드를 측정하고 선택적 테스팅이 건너뛴 테스트 타겟의 커버리지를 이월합니다.

## 설정 {#setup}

### 커버리지 수집 {#collect-coverage}

`Tuist.swift`에서 커버리지 업로드를 켭니다. 기본적으로 비활성화되어 있습니다.

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "my-account/my-project",
    testInsights: .testInsights(coverage: .coverage(upload: true)),
    project: .xcode()
)
```

`TUIST_COVERAGE_UPLOAD` 환경 변수(`1` 또는 `0`)가 옵션보다 우선합니다. 예를 들어 포크에서 온 Pull Request를 실행하는 작업에서 업로드를 끌 때 사용합니다.

그런 다음 **코드 커버리지** 를 스키마의 테스트 액션에서 활성화하거나 (**Edit Scheme › Test › Options**), 실행 시 `-enableCodeCoverage YES`를 전달하거나, `tuist xcodebuild test`를 통해 테스트를 실행합니다.:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -enableCodeCoverage YES
```

Tuist는 테스트 결과와 함께 실행 중 수집된 커버리지를 업로드합니다.

### CI에서 각 커밋 완료 처리 {#complete-each-commit}

커밋의 커버리지는 여러 작업(스키마별, 샤드별 또는 플랫폼별 작업)에서 수집되는 경우가 많습니다. Tuist는 마지막 작업이 보고되는 시점을 알 수 없으므로 직접 알려주어야 합니다. 커밋의 모든 테스트 작업이 완료되면, 이들에 의존하는 작업에서 다음 명령을 실행합니다.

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

기본적으로 의존하는 작업이 실패하거나 건너뛰어지면 해당 작업도 건너뛰어집니다. `!cancelled()`를 사용하면 어쨌든 실행되어 실패한 테스트도 여전히 커버리지를 보고합니다. 모든 테스트가 실행되기 전에 취소된 워크플로의 커밋을 완료해 버리는 `always()`보다 이를 사용하는 것이 좋습니다. 다른 CI 제공업체를 사용하는 경우, 테스트 작업의 결과와 관계없이 작업이 실행되도록 설정하세요.

이 명령은 체크아웃의 `HEAD`, 즉 테스트가 실행된 커밋을 읽습니다. 다른 커밋을 지정하려면 `--commit <sha>`를 전달합니다. 커밋이 완료될 때까지 해당 커버리지는 **진행 중** 으로 표시되며 브랜치 추이에는 포함되지 않습니다. <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#commit-status">생성된 프로젝트 가이드</.localized_link>에서 각 상태에 대해 설명합니다.

테스트가 실행된 커밋을 완료하세요. GitHub의 `pull_request` 이벤트에서 이는 `actions/checkout`이 체크아웃하는 병합 커밋을 의미하며 PR의 헤드가 아니므로, 테스트 작업에서 이를 체크아웃하지 않는 한 `--commit`에 `github.event.pull_request.head.sha`를 전달하지 마세요.

아무것도 커밋을 완료하지 않으면 Tuist는 마지막 업로드 후 2시간이 지나면 커밋을 완료합니다. 이후에 도착하는 커버리지도 여전히 집계됩니다. 그 시점에 최근 커밋들이 모두 포함하고 있던 스킴이 누락되면 해당 커밋은 **불완전**.

### 커버리지 경로 {#coverage-paths}

기본적으로 Tuist는 테스트가 실행되는 리포지토리의 모든 파일을 측정합니다. 모노레포처럼 리포지토리에 다른 프로젝트도 포함되어 있는 경우, `paths`을(를) 사용하여 커버리지와 <.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">커버리지 기반 테스트 선택</.localized_link>을 프로젝트에 속한 파일로 제한하세요.:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**", "!Sources/Generated/**"])
    ),
    project: .xcode()
)
```

- **패턴.** `Tuist.swift` 디렉터리를 기준으로 하는 글롭 패턴이므로 `**`는 전체 프로젝트를, `../Shared/**`는 형제 디렉터리를 나타냅니다. `*`와 `?`는 단일 디렉터리 내에 머무르고, `**`는 모든 깊이의 디렉터리를 매칭합니다.
- **제외.** `!`로 시작하는 패턴은 매칭되는 파일을 제외하며 다른 패턴보다 우선합니다. 제외 패턴만으로 구성된 목록은 나머지 모든 파일을 유지합니다.
- **로컬 Swift 패키지.** Tuist가 생성한 프로젝트에서 `paths`에 제외 패턴이 아닌 패턴이 하나 이상 있으면, 저장소 내부에서 프로젝트가 빌드하는 로컬 Swift 패키지의 디렉터리가 자동으로 추가됩니다. 즉, `Tuist/Package.swift`의 `.package(path:)` 의존성과 프로젝트의 `.local(path:)` 패키지입니다.

`paths` 외부의 파일은 절대 저장되지 않으므로 어떤 수치, 파일 목록 또는 선택 기능이 읽는 테스트별 기록에도 나타나지 않습니다. 선택 기능은 추적 파일을 확인하기 전에 `paths` 외부의 변경된 파일을 제외하므로, Tuist의 기본 추적 파일은 지정한 paths 내부에서만 매칭됩니다(<.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">모노레포</.localized_link> 참조). `paths`를 생략하면 아무것도 필터링되지 않습니다.

`paths`를 변경해도 커밋이 불완전해지거나 전체 실행이 강제되지 않습니다. 추가한 파일은 이를 측정하는 다음 실행부터 카운트되기 시작합니다.

## 건너뛴 테스트 {#skipped-tests}

실행 시 `-skip-testing`로 테스트를 건너뛰면, 해당 실행은 커밋의 테스트가 커버하는 범위보다 적게 측정되며 Tuist는 이전 실행에서 해당 테스트의 커버리지를 이월할 수 없습니다. 이 경우 커밋의 커버리지는 **불완전**, 으로 표시되며, 해당 커밋의 다른 실행에서 이를 실행하지 않는 한 불완전 상태로 유지됩니다. 커밋을 완전한 상태로 유지하려면 커밋당 최소 한 번의 실행에서 모든 테스트를 실행하세요.

격리로 건너뛴 테스트는 커버리지에 전혀 포함되지 않으므로 커밋을 **불완전**.

## 성능 영향 {#performance-impact}

커버리지 수집은 오버헤드를 추가하며, 주로 테스트가 종료된 후 Xcode가 커버리지 리포트를 작성하고 Tuist가 커버리지를 내보내는 동안 발생합니다. 테스트를 빌드하고 실행하는 시간은 커버리지 수집을 사용하지 않을 때와 거의 동일합니다.

## 커버리지 조회 {#querying}

`tuist coverage` 명령은 대시보드에 표시된 내용을 읽어옵니다. `--commit`을 지정하지 않으면 `--branch` 또는 기본 브랜치의 최신 완료된 커밋을 읽어옵니다:

```sh
tuist coverage show                          # the project's coverage and its targets
tuist coverage files --commit <sha>          # files, least covered first
tuist coverage file Sources/Cart.swift --lines  # a file's functions, with per-line counts
tuist coverage targets                       # targets, least covered first, then those taken from the binary cache without coverage
tuist coverage commits --branch main         # a branch's commits with their status and change, newest first
tuist coverage runs --commit <sha>           # the test runs behind a commit, marked full, partial or discarded
tuist coverage branches                      # the branches with coverage
```

테스트 실행의 커버리지는 `tuist test show <test-run-id>`에서 확인할 수 있습니다.

모든 명령은 스크립팅을 위해 `--json`을 지원합니다.
