---
{
  "title": "선택적 테스팅",
  "titleTemplate": ":title · 기능 · 가이드 · Tuist",
  "description": "Tuist 선택적 테스팅으로 최신 변경 사항의 영향을 받는 테스트만 실행하여, 지속적 통합에서 몇 초 만에 피드백을 받아보세요."
}
---
# 선택적 테스팅 {#selective-testing}

프로젝트가 커질수록 매 푸시마다 모든 테스트를 실행하는 것은 현실적이지 않습니다. Tuist 선택적 테스팅은 변경 사항의 영향을 받는 테스트만 실행하여 지속적 통합에서 몇 초 만에 피드백을 제공합니다. 샤딩 및 느린 테스트 수정과 같이 테스트 시간을 단축하는 다른 방법은 [느린 테스트](https://tuist.dev/solutions/slow-tests).

Tuist는 다음 두 가지 방법 중 하나로 변경 사항이 영향을 줄 수 있는 대상을 결정합니다.

- **해싱으로.** 생성된 Xcode 프로젝트에서 Tuist는 <.localized_link href="/guides/features/projects/hashing">해싱 알고리즘</.localized_link>을 사용하여 각 테스트 타겟과 해당 의존성을 해시하고, 이미 통과한 해시를 가진 타겟은 건너뜁니다.
- **커버리지로.** Tuist는 이전 실행에서 각 테스트가 실행한 파일을 기록하고, 최근 전체 실행 이후 변경 사항이 적용된 코드를 포함하는 테스트만 실행합니다. 어떤 테스트도 실행하지 않은 README와 같이 변경된 파일은 테스트 대상으로 선택되지 않습니다.

<.home_cards>
  <.home_card
    title="Xcode projects"
    details="Select tests by coverage in Xcode projects Tuist doesn't generate, with tuist xcodebuild test."
    link="/guides/features/selective-testing/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Skip test targets whose hash already passed, or select tests by coverage, in Tuist generated projects with tuist test."
    link="/guides/features/selective-testing/generated-xcode-project"
/>
  <.home_card
    title="Elixir"
    details="Run only the tests a change can affect in Elixir projects tested with mix test --cover."
    link="/guides/features/selective-testing/elixir"
/>
  <.home_card
    title="Gradle"
    details="Skip the tests a change can't affect in Gradle projects, with the coverage each test recorded."
    link="/guides/features/selective-testing/gradle"
/>
  <.home_card
    title="Rust"
    details="Skip the Cargo tests a change can't affect, with the coverage each test recorded under tuist cargo test."
    link="/guides/features/selective-testing/rust"
/>
  <.home_card
    title="Struo"
    details="Narrow Struo's graph-selected tests to the ones a change can affect, with struo test --coverage-selection."
    link="/guides/features/selective-testing/struo"
/>
</.home_cards>

## 브랜치 규칙 {#branch-rules}

커버리지 기반 선택에는 전체 실행이 필요합니다. 모든 테스트를 실행한 결과가 이후 실행이 비교하는 기준선이 되며, 각 테스트가 실행한 내용을 기록합니다. 브랜치 규칙을 통해 Tuist는 매 CI 실행마다 테스트를 선택할지, 모두 실행하여 해당 증거를 기록할지 결정합니다. 프로젝트당 한 번만 설정하면 되며, 설정 위치는 **프로젝트 설정 → 테스트 선택** 대시보드이며, 이후 CI는 모든 브랜치에서 동일한 명령을 실행합니다.

> [!IMPORTANT]
> **브랜치 규칙에는 최신 클라이언트가 필요합니다**
>
> 다음 버전부터 실행 시 프로젝트의 브랜치 규칙이 적용됩니다.
>
> | 클라이언트 | 버전 |
> | --- | --- |
> | Tuist CLI(`tuist test`, `tuist xcodebuild test`, `tuist cargo test`) | 4.221.0-rc.1 이상 |
> | Hex 패키지(`tuist_ex`) | 1.8.0 이상 |
> | Gradle 플러그인 | 0.33.0 이상 |
> | Struo | 4.1.0 이상 |
>
> Xcode 프로젝트에서 Swift Testing 스위트는 TestCoverageAttribution 0.6.0 이상의 `.coverageAttribution` 트레이트로 각 테스트의 실행 내용을 기록합니다. 이전 버전 클라이언트는 규칙을 완전히 따르지 않아 선택한 커버리지 수준을 무시하고, 생성된 Xcode 프로젝트에서는 규칙이 전체 실행을 요구하더라도 해시가 이미 통과된 타겟을 계속 건너뜁니다. 이러한 실행의 **선택적 테스팅** 탭에는 "모든 테스트를 실행하도록 설정되었으나 변경되지 않은 모듈은 건너뜀"이라고 표시됩니다. 클라이언트를 업데이트하거나, 각 프로젝트 유형별 가이드의 수동 설정 항목에 설명된 대로 전체 실행을 직접 설정하세요.

### 규칙 결정 방식 {#how-rules-decide}

각 규칙은 패턴으로 브랜치를 매칭하여 하나의 모드를 선택합니다. 실행 브랜치와 매칭되는 첫 번째 규칙이 결정합니다. 마지막 규칙인 **다른 모든 브랜치**, 는 모든 브랜치와 매칭되며, 항상 마지막에 위치하고 삭제할 수 없습니다.

| 모드 | 실행 동작 |
| --- | --- |
| **모든 테스트 실행** | 모든 테스트가 실행되며, 소스 파일당 기본 커버리지가 측정됩니다. 테스트별 기록은 남지 않습니다. |
| **모든 테스트 실행, 필요 시 증거 기록** | 모든 테스트가 실행됩니다. 증거를 새로고침해야 할 때, 실행은 각 테스트가 실행한 내용도 함께 기록합니다. |
| **테스트 선택** | 변경 사항이 영향을 줄 수 있는 테스트만 실행되며, 소스 파일당 기본 커버리지가 측정됩니다. |
| **Tuist가 결정하도록 설정** | 증거를 새로고침해야 할 때는 모든 테스트가 실행되어 실행 내용을 기록합니다. 그렇지 않은 경우 영향을 받는 테스트만 실행됩니다. |

Tuist는 실행이 포함하는 테스트(예: 단일 플랫폼의 Xcode 스키마)에 대해 다음 조건 중 하나라도 충족되면 증거를 새로고침합니다.

- 아직 기준선이 없습니다.
- 기준선 이후 추적 중인 파일이 변경되었습니다.
- 기준선이 측정했던 파일 중 10% 이상이 기준선 이후 변경되었습니다. 모노레포 내 다른 프로젝트 파일 등 해당 범위를 벗어난 파일은 포함되지 않습니다.
- 지난 24시간 동안 각 테스트의 실행 내용을 기록한 실행이 없습니다.
- 변경된 파일 하나가 기준선 테스트의 25% 이상에서 실행되었으므로, 매 선택적 실행마다 해당 테스트가 다시 실행됩니다.

이 임계값은 Tuist에서 정한 것으로, 구성할 수 없으며 변경될 수 있습니다. 커버리지 자체는 프로젝트 구성을 따릅니다. 규칙은 커버리지가 켜진 실행이 테스트별 또는 소스 파일별로 기록할지 결정하고, 커버리지가 꺼진 실행은 아무것도 기록하지 않습니다.

패턴은 글롭입니다. `**`는 슬래시를 가로질러 매칭되고, `*`와 `?`는 브랜치 이름의 한 세그먼트 내에서만 매칭됩니다. Tuist가 인식하는 브랜치를 나타내는 두 개의 토큰은 다음과 같습니다.

- `{default_branch}`는 프로젝트의 기본 브랜치입니다.
- `{long_lived_branches}`는 프로젝트의 장기 유지 브랜치 중 하나입니다.

**장기 브랜치** Git 히스토리, 코드 커버리지, 테스트 선택에서 기본 브랜치처럼 동작합니다. 이들의 실행은 베이스라인이 되며, 다른 브랜치는 이를 기준으로 선택할 수 있습니다. 기본 브랜치는 항상 이 중 하나입니다.

브랜치 이름을 입력하세요 **브랜치 확인** 에서 어떤 규칙이 실행을 결정하고 어떤 작업을 수행하는지 확인하세요.

### 기본 설정 {#default-setup}

변경 없이 기본 브랜치는 모든 테스트를 실행하고 필요할 때 증거를 기록하며, 다른 모든 브랜치는 선택적 테스팅을 수행합니다. 이는 풀 리퀘스트를 하나의 기본 브랜치로 병합하는 팀에 적합합니다.

![기본 브랜치는 모든 테스트 실행 및 필요 시 증거 기록으로 설정되고, 다른 모든 브랜치는 테스트 선택으로 설정된 브랜치 규칙](/images/guides/features/selective-testing/branch-rules-default.png)

### 기본 브랜치로 바로 푸시하는 팀 {#push-to-default-branch-setup}

풀 리퀘스트 없이 커밋을 기본 브랜치로 바로 푸시하는 팀도 다음을 통해 빠른 피드백을 받을 수 있습니다 **Tuist가 결정하도록 설정**. 대부분의 푸시는 선택적 테스팅을 수행하며, Tuist는 모든 테스트를 실행하고 증거를 새로 고쳐야 할 때 기록합니다. 모노레포에서 저장소의 다른 프로젝트에 대한 커밋은 10% 임계값에 포함되지 않으므로 전체 실행을 트리거하지 않습니다.

![기본 브랜치는 Tuist가 결정하도록 설정되고, 다른 모든 브랜치는 테스트 선택으로 설정된 브랜치 규칙](/images/guides/features/selective-testing/branch-rules-push-to-default.png)

### 릴리스 브랜치 {#release-branches-setup}

릴리스 브랜치가 자체 베이스라인을 유지할 수 있도록 `release/**`를 장기 브랜치로 추가한 다음, 규칙을 `{long_lived_branches}`로 지정합니다. 하나의 규칙으로 기본 브랜치와 모든 릴리스 브랜치를 커버합니다.

![release/가 포함된 브랜치 규칙** 를 장기 브랜치로 설정하고, 하나의 규칙으로 모든 장기 브랜치에서 모든 테스트를 실행하며 증거를 기록하고, 브랜치 확인에서 release/6.2가 이와 일치함을 보여줌](/images/guides/features/selective-testing/branch-rules-release-branches.png)

### 병합 대기열 {#merge-queue-setup}

병합 대기열은 변경 사항이 병합되기 전에 각 변경 사항을 테스트하므로 모든 테스트를 실행해야 합니다. 브랜치가 단기적이므로 증거를 기록하거나 장기 브랜치가 될 필요가 없습니다. GitHub의 병합 대기열의 경우, `gh-readonly-queue/**`에 대한 규칙을 다음으로 설정하여 추가합니다 **모든 테스트 실행**:

![gh-readonly-queue/ 규칙이 포함된 브랜치 규칙** 규칙을 모든 테스트 실행으로 설정하고, 브랜치 확인에서 병합 대기열 브랜치가 이와 일치함을 보여줌](/images/guides/features/selective-testing/branch-rules-merge-queue.png)

### 실행이 결정한 내용 {#what-a-run-decided}

실행은 규칙에 따라 결정될 때 출력에 이를 표시합니다. 예를 들어 "모든 테스트가 실행됩니다. 이 브랜치에 대한 프로젝트의 브랜치 규칙에 따라 결정되었습니다."와 같습니다. 대시보드에서 테스트 실행의 **선택적 테스팅** 탭은 실행의 선택 수치 아래에 규칙이 결정한 내용과 그 이유를 표시합니다.

![추적된 파일이 베이스라인 이후 변경되었기 때문에 실행이 모든 테스트를 실행하고 각 테스트가 실행한 내용을 기록했다고 표시하는 테스트 실행의 선택적 테스팅 탭. 브랜치 규칙 보기 버튼 포함](/images/guides/features/selective-testing/run-decision.png)

**브랜치 규칙 보기** 를 클릭하면 탭의 **Config** 섹션이 열리며, 실행이 요청했을 당시의 규칙이 나열되고 해당 브랜치와 일치하는 규칙이 표시됩니다.

![기본 브랜치 규칙이 일치하는 것으로 표시된 브랜치 규칙을 나열하는 테스트 실행의 선택적 테스팅 탭의 Config 섹션](/images/guides/features/selective-testing/run-config.png)

### 규칙 재정의 {#overriding-the-rules}

> [!WARNING]
> **명시적 설정이 브랜치 규칙보다 우선합니다**
>
> 실행에 대해 선택적 테스팅을 끄면(`--no-selective-testing` 또는 `TUIST_TEST_SELECTIVE_TESTING=0`) 규칙과 관계없이 모든 테스트가 실행됩니다. `TUIST_TEST_COVERAGE_SCOPE` 또는 프로젝트 구성의 `scope`를 사용하여 커버리지 범위를 직접 설정하면 해당 범위가 유지됩니다. 규칙이 결정하도록 하려면 둘 다 설정하지 않은 상태로 두세요.

각 프로젝트 유형별 가이드에서는 이러한 설정에 대해 설명하며, 이 설정은 위 버전보다 이전 클라이언트에서 전체 실행을 설정하는 방법이기도 합니다.
