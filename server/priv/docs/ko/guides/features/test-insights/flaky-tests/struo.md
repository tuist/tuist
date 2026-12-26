---
{
  "title": "Struo 불안정한 테스트",
  "titleTemplate": ":title · 불안정한 테스트 · 테스트 인사이트 · 기능 · 가이드 · Tuist",
  "description": "보고된 재시도 횟수와 CI 기록을 활용해 Struo 불안정한 테스트를 감지하고 조사합니다."
}
---
# Struo 불안정한 테스트 {#struo-flaky-tests}

<a id="once-flaky-tests"></a>

> [!중요]
> **필수 조건**
>
> - 구조화된 개별 테스트 결과와 함께 <.localized_link href="/guides/features/test-insights/struo">Struo 테스트 인사이트</.localized_link>를 구성하세요.

<!-- @snippet: ./_intro -->

## 불안정한 테스트 감지 작동 방식 {#how-it-works}

### 테스트 재시도 {#test-retries}

러너가 동일한 테스트에 대한 여러 시도를 보고하면 Tuist는 이를 보존합니다. 실패했다가 통과한 테스트는 불안정한 테스트로 보고되며, 계속 실패하는 테스트는 실패로 유지됩니다. 지원되는 경우 기본 러너에서 재시도를 활성화하세요. Struo를 Tuist에 연결한다고 해서 모든 테스트 타겟에 재시도가 자동으로 추가되지는 않습니다.

### 교차 실행 감지 {#cross-run-detection}

공유 테스트 기록을 통해 Tuist는 CI에서 동일한 테스트 및 커밋에 대한 통과 및 실패 결과를 비교할 수도 있습니다. 이 비교를 위해 Struo는 커밋 및 CI 컨텍스트를 보고해야 합니다. 로컬 실행은 자동 교차 실행 불안정성 증거가 되지 않고 계속 표시됩니다.

케이스는 기본 타겟, 스위트 및 케이스 이름으로 식별됩니다. 기록을 보존하려면 이러한 식별자를 안정적으로 유지하고, 타겟의 전체 결과에서 안정성을 추론하기보다 완전한 케이스별 보고서를 사용하세요.

## 불안정한 테스트 조사 {#investigate-flaky-tests}

Tuist에서 테스트 케이스 기록을 열어 시도, 실패 및 영향받은 CI 커밋을 비교하세요. 공유 테스트 쿼리는 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 도구</.localized_link>를 통해서도 사용할 수 있으므로, 코딩 에이전트가 동일한 보고 결과를 조사할 수 있습니다.

## 불안정한 테스트 관리 {#managing-flaky-tests}

실패를 조사하는 동안 세부 정보 페이지에서 테스트를 불안정한 테스트로 표시하거나 표시를 해제할 수 있습니다. 기본 불안정한 테스트 감지 자동화는 또한 복구 창(일반적으로 다른 트리거 없이 14일)이 지난 후 플래그를 해제합니다.

조직 사이드바에서 <.localized_link href="/guides/features/automations#individual-tests">자동화</.localized_link>를 열고 Struo 프로젝트로 필터링하여 감지 설정을 수정하거나 알림을 전송하세요.

## 격리 {#quarantining}

Tuist는 보고된 케이스를 저장된 격리 상태에 귀속할 수 있지만, 기본 Struo 클라이언트는 현재 Tuist의 **뮤트** 또는 **건너뜀** 정책을 가져와 적용하지 않습니다. Tuist에서 해당 상태를 변경해도 Struo가 테스트 실행을 중단하거나 실패가 CI를 차단하는 것을 중단시키지는 않습니다.

실행 시점 격리가 필요한 경우 러너 자체의 필터링 또는 실패 정책을 사용하세요. 명령어의 종료 코드를 변경하기 위해 대시보드 상태에만 의존하지 마세요.

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
