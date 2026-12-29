---
{
  "title": "Amp",
  "titleTemplate": ":title | 통합 | 가이드 | Tuist",
  "description": "테스트가 불안정해지는 것과 같은 Tuist 자동화 이벤트를 조사하고 조치를 취하는 장기 실행 Amp 스레드로 전송합니다."
}
---
# Amp {#amp}

[Amp](https://ampcode.com) 스레드는 웹훅을 수신할 수 있습니다. Tuist 자동화를 스레드 중 하나로 지정하면, 자동화가 실행될 때마다(예: 테스트가 불안정해질 때) 장기 실행 스레드가 깨어나 테스트, 프로젝트 및 대시보드 링크를 전달받습니다. 각 이벤트에 대해 스레드가 수행할 작업을 지정할 수 있습니다. 테스트 기록을 조사하거나, 새 스레드에서 수정 작업을 열거나, 팀의 [Space](https://ampcode.com/docs/spaces) 나 Slack에 게시하거나, 단순히 실행 목록을 유지할 수 있습니다.

다른 수신기와 동일한 서명된 <.localized_link href="/guides/integrations/webhooks">웹훅</.localized_link>을 사용하며, 서명을 확인하고 각 이벤트를 스레드의 메시지로 변환하는 작은 Amp 플러그인이 추가됩니다.

## 설정하기 {#setup}

다음을 갖춘 Amp 워크스페이스가 필요합니다: [orbs](https://ampcode.com/docs/orbs) 및 Tuist 계정에서 웹훅과 <.localized_link href="/guides/features/automations">자동화</.localized_link>를 관리할 수 있는 권한.

1. **플러그인을 설치합니다.** 단일 파일이며, [`tuist-webhooks.ts`](https://github.com/tuist/tuist/blob/main/.amp/plugins/tuist-webhooks.ts). 스레드에서 Amp에 다음을 요청합니다:

   > 워크스페이스 플러그인에 <https://raw.githubusercontent.com/tuist/tuist/main/.amp/plugins/tuist-webhooks.ts>를 추가해 주세요.

   개인용으로만 설치하려면 "my personal plugins"를 요청하거나, 해당 저장소에서만 사용하려면 파일을 저장소의 `.amp/plugins/tuist-webhooks.ts`로 저장합니다. 플러그인은 스레드가 수신 대기하도록 요청할 때까지 아무 작업도 수행하지 않습니다.

2. **스레드에 Tuist MCP 서버를 연결합니다.** 추가 [Tuist MCP 서버](/guides/features/agentic-coding/mcp) 를 Amp에 추가하고 Tuist 계정과 프로젝트를 관리하는 권한으로 로그인하세요. 스레드는 이를 활용해 Tuist를 설정하고, 이후 각 테스트를 분석합니다.

3. **스레드에 수신 대기를 요청하세요.** Space를 사용한다면 해당 Space에서 orb 스레드를 시작하고, 어떤 계정과 프로젝트를 감시할지, 각 이벤트에 대해 어떤 작업을 수행할지 지시합니다. 예를 들어:

   > acme/app의 불안정한 테스트를 수신 대기합니다. 불안정해진 각 테스트에 대해 Tuist MCP 서버로 최근 실행 내역을 확인하고, 원인이 코드에 있다면 수정을 위한 스레드를 시작합니다. Space에 한 줄 요약을 게시합니다.

   스레드는 여러분의 계정으로 플러그인의 `tuist_webhooks_listen` 도구를 호출합니다. 플러그인은 해당 스레드의 웹훅 URL을 등록하고 서명 비밀키를 생성한 다음, Tuist MCP 서버를 통해 이 둘을 사용해 Tuist 웹훅 엔드포인트를 생성하고 다음에 구독합니다. **automation.triggered** 및 **automation.recovered**. URL과 비밀키는 스레드에 표시되지 않습니다. 그런 다음 스레드는 다음을 포함한 자동화를 생성합니다. **웹훅 보내기** 해당 엔드포인트에 대한 작업(`create_automation_alert`)을 추가하거나, 확인 후 기존 자동화에 해당 작업을 추가합니다. 테스트를 음소거하거나 건너뛰는 작업을 추가하기 전에 반드시 확인을 거칩니다.

대신 Tuist를 수동으로 설정하려면 계정 이름 없이 스레드에 수신 대기를 요청하세요. 그러면 다음이 표시됩니다. **Tuist 웹훅 URL 복사** 메시지 상자 위의 버튼이 표시됩니다. URL은 비밀번호처럼 취급하세요. 계정에서 다음을 엽니다. **Webhooks**, 를 클릭하고, **Add endpoint**, 를 클릭해 URL을 붙여넣고 다음을 구독합니다: **automation.triggered** 및 **automation.recovered**. Tuist가 한 번만 표시하는 서명 비밀키를 프로젝트 또는 개인 설정의 `TUIST_WEBHOOK_SECRET`이라는 Amp 비밀키로 저장합니다. [settings](https://ampcode.com/docs/orbs/handling-secrets)스레드에는 절대 포함되지 않습니다. 그런 다음 Tuist 계정에서 **자동화**, 다음에서 프로젝트를 확인하세요 **위치**, 를 클릭하고, **동작 추가 → 웹훅 전송** 자동화에서 엔드포인트를 선택하고, 다음 아래에도 추가합니다. **Recovery** 테스트가 복구될 때도 수신할 수 있도록 합니다. 플러그인은 서명이 유효하지 않은 모든 요청을 차단합니다.

이후부터는 테스트에 대한 자동화가 트리거되거나 복구될 때마다 스레드에 다음과 같은 메시지가 전송됩니다.

```text
Tuist automation "Flaky test detection" triggered for AppTests/LoginTests/testRetry in acme/app.
```

이어서 이벤트의 상세 정보가 JSON 형식으로 표시됩니다. 여기에는 타입과 `id`, 자동화, 테스트 케이스 ID, 그리고 테스트 케이스의 대시보드 `url`이 포함됩니다..

대신 계정 내의 모든 불안정한 테스트에 반응하려면(표시한 주체와 무관하게), 엔드포인트를 다음에 구독하세요. **test_case.updated**. 플러그인은 테스트를 불안정한 상태로 표시하는 업데이트만 전달합니다. 둘 중 하나만 구독하세요. 둘 다 구독할 경우, 웹훅 전송 동작이 포함된 자동화로 감지된 테스트가 두 번 수신됩니다.

## 참고 사항 {#good-to-know}

- **스레드를 유지하세요.** 수신 중인 스레드를 보관하면 전달이 일시 중지되며, 복원할 때까지 해당 URL에서 이벤트 수신이 중단됩니다. Space 내 스레드는 일시 중지할 수 없으므로 스레드가 계속 표시됩니다.
- **각 스레드에는 고유한 URL이 있습니다.** 다른 스레드에서 수신하도록 설정하면 새 URL이 부여됩니다. Tuist 엔드포인트를 업데이트하여 이벤트를 새 URL로 전달되도록 하세요. Amp의 트리거 설정에서 이전 스레드의 웹훅을 삭제하세요.
- **처리량.** Amp 웹훅은 한 번에 최대 10개의 이벤트를 처리할 수 있으며, 이후에는 분당 10개의 이벤트를 처리합니다. 처리 중일 때는 `Retry-After`와 함께 `429` 응답을 반환하며, Tuist는 해당 시간만큼 기다린 후 재시도합니다. 이 과정에서 전달 재시도 횟수는 소모되지 않습니다. **기존 일치 항목에 적용** 옵션을 활성화하면 사용량이 많은 프로젝트에서 많은 이벤트가 한꺼번에 대기열에 추가될 수 있으며, 이후 몇 분 동안에 걸쳐 도착합니다.
- **이벤트 전달은 최소 한 번 이상 보장됩니다.** Tuist는 재시도할 때 이벤트 `id`를 재사용하며, 플러그인은 이미 처리한 ID는 건너뜁니다.
- **이벤트 상세 정보.** 스레드에는 테스트 로그가 아닌 식별자와 링크가 전달됩니다. <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP 서버</.localized_link>를 스레드에 연결하여 실행, 실패 및 기록을 확인할 수 있도록 하세요.
