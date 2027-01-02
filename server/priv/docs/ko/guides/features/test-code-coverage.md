---
{
  "title": "코드 커버리지",
  "titleTemplate": ":title · 기능 · 가이드 · Tuist",
  "description": "테스트 실행을 통해 모든 파일과 커밋의 라인 커버리지를 추적합니다."
}
---
# 코드 커버리지 {#code-coverage}

코드 커버리지는 테스트가 코드의 어느 부분을 실행했는지 보여줍니다. Tuist는 모든 테스트 실행의 커버리지를 업로드하고, 커밋별 실행 결과를 파일 단위와 프로젝트 전체 단위의 단일 수치로 통합하여, 대시보드에서 커밋별로 추적할 수 있도록 합니다.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Upload the code coverage of Xcode projects tested with tuist xcodebuild test."
    link="/guides/features/test-code-coverage/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Measure code coverage in Tuist generated projects with tuist test, the binary cache, and selective testing."
    link="/guides/features/test-code-coverage/generated-xcode-project"
/>
  <.home_card
    title="Elixir"
    details="Upload the line coverage of Elixir projects tested with mix test --cover."
    link="/guides/features/test-code-coverage/elixir"
/>
  <.home_card
    title="Rust"
    details="Upload the line coverage of Rust projects tested with cargo test."
    link="/guides/features/test-code-coverage/rust"
/>
  <.home_card
    title="Gradle"
    details="Upload the code coverage of Gradle projects, with which files each test executed."
    link="/guides/features/test-code-coverage/gradle"
/>
  <.home_card
    title="Struo"
    details="Upload the per-test line coverage of Struo test targets with struo test --coverage-report."
    link="/guides/features/test-code-coverage/struo"
/>
</.home_cards>

## 브랜치 {#branches}

이 **코드 커버리지** 페이지는 기본 브랜치에서 열립니다. 브랜치 드롭다운에는 커버리지가 수집되었지만 풀 리퀘스트가 없었던 브랜치와, 풀 리퀘스트 여부와 관계없이 프로젝트의 장기 유지 브랜치도 표시됩니다.

풀 리퀘스트를 생성하는 릴리스 브랜치 등 목록에 브랜치를 유지하려면 다음에서 추가하세요. **프로젝트 설정 → 테스트 선택 → 장기 유지 브랜치**, 이름(`develop`) 또는 패턴(`release/**`)으로 추가할 수 있습니다. 패턴은 <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>과 동일하게 브랜치와 매칭됩니다. `*`와 `?`는 슬래시 사이에서 유지되고 `**`는 슬래시를 가로질러 매칭됩니다.

드롭다운에는 최대 100개의 브랜치가 표시됩니다. 기본 브랜치, 장기 유지 브랜치, 기타 브랜치 순이며 각 그룹 내에서 가장 최근에 측정된 브랜치가 먼저 표시됩니다. 다른 모든 브랜치의 커버리지도 계속 수집되며 해당 커밋과 풀 리퀘스트에 표시됩니다.

## 풀 리퀘스트 댓글 {#pull-request-comments}

프로젝트가 <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>에 연결되면, 풀 리퀘스트에 남는 Tuist 실행 보고서 댓글에 Coverage 섹션이 추가됩니다. 풀 리퀘스트의 최신 커밋에 대한 모든 테스트 실행이 보고되고, 각 빌드 시스템 가이드에 설명된 대로 `tuist coverage complete` 또는 `mix tuist.coverage.complete` 등을 통해 파이프라인 완료가 신호되면 이 섹션이 나타납니다. 그전까지는 커버리지가 아직 수집 중이라는 메시지가 표시됩니다.

![전체 및 패치 커버리지와 테스트로 커버되지 않은 변경 라인을 보여주는 풀 리퀘스트 댓글의 Coverage 섹션](/images/guides/features/test-code-coverage/pull-request-patch-coverage.png)

이 섹션에는 다음이 표시됩니다:

- **전체**: 해당 커밋의 프로젝트 커버리지와 풀 리퀘스트의 베이스 커밋 대비 변경량입니다. 베이스 커밋에 완전한 커버리지 데이터가 없으면, Tuist는 베이스 브랜치에서 해당 커밋보다 이전이면서 완전한 커버리지를 갖춘 가장 가까운 커밋과 비교하고 어떤 커밋인지 명시합니다.
- **패치**: 풀 리퀘스트에서 추가하거나 수정한 라인의 커버리지입니다. 실행 가능한 코드만 계산에 포함되며, 주석, 빈 줄, 삭제된 줄은 제외됩니다. 변경된 줄 중 실행 가능한 코드가 하나도 없으면 해당 행에 그에 대한 안내가 표시됩니다.
- **모듈**: 모듈이 두 개 이상인 프로젝트에서 각 모듈의 커버리지, 변경량, 변경 라인 대비 점유율입니다. 여러 모듈로 컴파일되는 파일은 각 모듈의 점유율에 모두 포함됩니다.
- **테스트되지 않은 변경 라인**: 테스트되지 않은 변경 라인이 포함된 각 변경 파일과 확인해야 할 라인 번호입니다.
- **커버리지가 가장 많이 변경된 파일**: 풀 리퀘스트에서 수정하지 않은 파일을 포함해 커버리지가 변경된 파일입니다.

패치 커버리지는 추가 설정이 필요 없습니다. Tuist는 이미 알고 있는 커밋과 GitHub의 두 커밋 비교를 통해 변경된 라인을 파악합니다. 풀 리퀘스트가 분기된 기준 커밋을 바탕으로 측정되므로, 이후 기본 브랜치에 병합된 커밋은 변경 사항으로 간주되지 않습니다. 선택적 테스팅으로 풀 리퀘스트의 이전 푸시에서 실행했던 테스트를 건너뛰더라도, 해당 테스트가 다루는 변경된 라인은 여전히 커버된 것으로 처리됩니다.

## 커버리지 게이트 규칙 {#coverage-gate-rules}

커버리지 게이트 규칙은 이러한 수치를 각 풀 리퀘스트의 `tuist/coverage` 체크로 변환하며, 이를  [필수 상태 체크](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches#require-status-checks-before-merging) GitHub에서  **코드 커버리지 게이트** 를  **프로젝트 설정 → 코드 커버리지**, 그런 다음 규칙을 설정하세요. 기능을 끄거나 규칙이 없는 프로젝트는 검사를 받지 않습니다. 검사는 GitHub 저장소에서만 사용할 수 있습니다.

각 규칙은  **프로젝트** 또는  **하나의 모듈**, 에 적용되며, 코드 커버리지에 표시된 이름과 대소문자를 구분하지 않고 일치합니다. Xcode 모듈의 이름은 확장자 유무와 관계없이 작동하므로 `Core`에 대한 규칙은 `Core.framework`에도 적용됩니다. 프로젝트와 각 모듈에는 하나의 규칙을 가질 수 있습니다. 규칙은 다음 중 하나를 확인합니다:

| 체크 항목 | 비교 대상 |
| --- | --- |
| **최소 커버리지** | 프로젝트 또는 모듈의 커버리지 |
| **커버리지 감소** | 기본 커밋 대비 프로젝트 또는 모듈이 손실한 백분율 포인트 |
| **최소 패치 커버리지** | 풀 리퀘스트가 변경한 라인의 커버리지 |

패치 커버리지는 풀 리퀘스트가 설정한 최소 크기보다 적은 실행 가능한 라인을 변경하는 경우 건너뛰어지므로, 작은 변경에서 커버리지 없는 라인 하나로 인해 실패하지 않습니다.

각 체크에는 풀 리퀘스트를 실패시키는 값과 경고만 표시하는 값이 있으며, 둘 다 비워둘 수 있습니다. 경고는 병합을 차단하지 않습니다. 예를 들어, 최소값이 75% 미만이면 실패하고 90% 미만이면 경고하며, 감소값이 0포인트 초과 시 경고하는 프로젝트 규칙은 프로젝트 커버리지가 75% 미만이 되는 풀 리퀘스트만 차단합니다.

모듈의 규칙은 풀 리퀘스트가 해당 모듈의 파일 중 하나를 변경하여 모듈을 건드릴 때 적용됩니다. 풀 리퀘스트가 테스트를 변경하면 커버리지가 변경된 모듈도 건드린 것으로 간주되므로 테스트 삭제도 체크됩니다. 규칙이 없는 모듈은 자체적으로 체크되지 않습니다. 만약 체크 결과 커밋에 특정 모듈의 커버리지가 없다고 표시되면, 규칙의 이름과 코드 커버리지의 이름을 비교해 보세요.

끄기 **코드 커버리지 게이트** 를 끄면 규칙이 나중에 사용할 수 있도록 유지됩니다. GitHub에서 이 체크가 필수로 설정되어 있다면 먼저 해당 필수 조건을 제거하세요. 보고하지 않는 필수 체크는 병합을 차단합니다.

체크는 파이프라인이 완료 신호를 보내면 주석과 함께 보고되거나, 새로운 보고가 없으면 2시간 후에 보고됩니다. 커밋의 커버리지가 불완전하거나 완전한 커버리지를 가진 기본 커밋이 없는 등 규칙을 결정할 수 없는 경우, 체크는 이를 알리고 병합을 차단하지 않습니다. 파이프라인이 완료 신호를 보냈지만 테스트 실행이 커버리지를 보고하지 않은 경우에도 동일하게 적용됩니다.

실패한 규칙에도 불구하고 병합하려면 GitHub의 체크에서  **수락** 을 누르세요. 저장소에 쓰기 권한이 있는 누구나 누를 수 있으며, 설정에서 선택한 GitHub 사용자만 누를 수도 있습니다. 이는 해당 커밋에만 적용되며, 다음 푸시는 다시 체크됩니다.

여러 Tuist 프로젝트가 하나의 저장소에 연결된 경우, 게이트를 처음 설정한 프로젝트는 `tuist/coverage`로 보고하고 나머지는 `tuist/coverage (project)`로 보고합니다. 설정 페이지에는 필수로 설정할 이름을 표시합니다.

비공개 저장소에서는 검사와 패치 커버리지 확인을 위해 Tuist GitHub App이 다음에 대한 읽기 전용 접근 권한이 필요합니다 **콘텐츠**. 권한 요청 전에 App이 설치된 경우 GitHub 조직 소유자가 App 설치 설정에서 이를 수락해야 합니다. 게이트가 활성화된 동안 설정 페이지에서 해당 권한이 없으면 경고합니다. 수락되면 다음 커밋부터 검사가 적용됩니다.
