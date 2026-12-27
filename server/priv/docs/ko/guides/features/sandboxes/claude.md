---
{
  "title": "Claude",
  "titleTemplate": ":title · 샌드박스 · 기능 · 가이드 · Tuist",
  "description": "Tuist 샌드박스에서 Linux 또는 macOS로 Claude Managed Agents 세션과 Claude Code 클라우드 세션(claude.ai, 데스크톱 및 모바일 앱, claude --cloud)을 실행하세요."
}
---
# Claude {#claude}

Anthropic이 Claude의 에이전트 루프를 실행하고, *셀프 호스팅 환경이* Claude의 도구가 실행될 위치를 결정합니다. 이를 Tuist에 연결하면, 해당 환경의 모든 세션은 Linux 또는 macOS에서 자체 Tuist <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>를 할당받습니다. Tuist는 해당 환경에 필요한 워커와 러너를 실행하므로 별도로 호스팅할 필요가 없습니다.

Claude 제품별로 두 가지 종류의 환경이 있습니다.

- **[Claude Managed Agents](#managed-agents)**: 세션은 Claude API 또는 Tuist의 agent-sessions API로 시작합니다. 환경(`env_…`)은 [Claude Console](https://platform.claude.com/environments)생성하며, 각 세션에서 Linux 또는 macOS를 선택할 수 있습니다.
- **[Claude Code](#claude-code)**: 클라우드 세션은 개발자가 claude.ai, Claude 데스크톱 및 모바일 앱, `claude --cloud`에서 시작합니다. Claude Team 또는 Enterprise Owner는 claude.ai 관리자 설정에서 각 플랫폼별로 환경(`ccpool_…`)을 생성하며, 개발자는 환경을 선택하여 Linux 또는 macOS를 지정합니다.

두 환경 모두 계정 관리자가 Tuist API를 통해 연결합니다. `tuist auth login`으로 인증한 후 다음을 수행하세요.

```bash
export TUIST_TOKEN=$(tuist auth token)
```

## Claude Managed Agents {#managed-agents}

### 환경 연결 {#managed-agents-connect}

계정의 **설정 → 통합 → Claude**. 양식에서는 셀프 호스팅 환경과 Tuist가 세션을 시작하는 데 사용할 자격 증명을 요청합니다.

1. **환경을 생성합니다.** Claude Console의 [환경](https://platform.claude.com/environments) 페이지에서 셀프 호스팅 환경을 생성하고 열어 **환경 키 생성**. Anthropic은 Console에서만 환경 키를 생성합니다.
2. **자격 증명을** 양식 상단의 선택기로 선택하세요(아래 참조).
3. **환경 ID 및 키를 붙여넣고** 환경 샌드박스의 플랫폼과 셰이프를 선택합니다.

Tuist는 저장 전에 자격 증명을 사용하여 환경을 가져오므로, 잘못된 자격 증명, ID 또는 워크스페이스를 입력하면 양식에서 오류가 발생합니다. 키는 암호화되어 저장되며 다시 표시되지 않습니다. 1분 이내에 Tuist가 환경의 세션 제공을 시작합니다. 셰이프에 대한 자세한 내용은 <.localized_link href="/guides/features/sandboxes#platforms">Linux 및 macOS</.localized_link>를 참조하세요.

#### API 키 사용 {#managed-agents-connect-api-key}

기본값이며 샌드박스를 가장 빠르게 사용해 볼 수 있는 방법입니다. 환경 워크스페이스에서 개발자 역할이 있는 API 키를 붙여넣으세요. 통합 기능은 API 키를 사용하는 환경을 표시합니다. 이 방식에 의존하기 전에, Tuist가 장기 실행 키를 보유하지 않도록 페더레이션 ID로 연결하는 것이 좋습니다.

#### 페더레이션 ID 사용 {#managed-agents-connect-federated}

Tuist는 Anthropic의 [워크로드 ID 페더레이션](https://platform.claude.com/docs/en/manage-claude/workload-identity-federation), 따라서 Anthropic API 키를 절대 제공할 필요가 없습니다. Anthropic 조직에서 관리자 역할이 필요합니다.

1. **Tuist 신뢰** 양식에 계정의 발급자 URL 및 주제 접두사가 표시됩니다. Claude Console에서 다음을 엽니다. [워크로드 ID](https://platform.claude.com/settings/workload-identity-federation), 클릭 **워크로드 연결**, 선택 **사용자 정의 OIDC**, 하고 범위를 `workspace:developer`로 설정하여 입력합니다. 마법사에서 생성한 서비스 계정을 환경의 워크스페이스에 추가합니다.
2. **ID 입력** 조직 ID는 다음 위치에 있습니다. **설정 → 조직** 이고, 워크스페이스 ID는 다음 위치에 있습니다. **설정 → 워크스페이스**. 워크로드 연결이 완료되면 서비스 계정 및 페더레이션 규칙 ID가 표시되며, 워크로드 ID의 규칙 페이지에서도 다시 확인할 수 있습니다. 이 중 어느 것도 비밀이 아닙니다. Anthropic이 Tuist의 토큰을 거부하면 Console의 [인증 기록](https://platform.claude.com/settings/workload-identity-federation?tab=history) 에서 이유를 확인할 수 있습니다.

#### API 사용 {#managed-agents-connect-api}

자동화에서 연결하려면 다음에서 자체 호스팅 환경을 생성하고 [Claude Console](https://platform.claude.com/environments), 키를 생성한 다음 둘 다 Tuist로 전송합니다.

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "anthropic_environment_id": "env_...",
    "environment_key": "<environment key>"
  }'
```

Tuist API를 통해 세션을 시작하려면 네 개의 페더레이션 ID( [API 키 없이 연결](#managed-agents-federation)) 또는 `anthropic_api_key`를 함께 전송합니다. `"platform": "darwin"`을 전달하지 않는 한 환경은 Linux에서 실행됩니다.; `vcpus`, `memory_mb` 및 `workspace_gb`는 샌드박스의 리소스 크기를 변경하며, `xcode_version`은 [Xcode](#xcode) 의 macOS 샌드박스 버전을 변경합니다.

### 세션 시작 {#managed-agents-sessions}

각 세션은 세션에서 다른 플랫폼을 요청하지 않는 한 환경의 플랫폼에서 실행됩니다.

**Claude API 사용**, 환경 ID를 사용하여 평소와 같이 세션을 생성하고, 세션 메타데이터의 `tuist_platform`을 `macos` 또는 `linux`로 설정합니다.:

```bash
curl https://api.anthropic.com/v1/sessions \
  -H "x-api-key: $ANTHROPIC_API_KEY" \
  -H "anthropic-version: 2023-06-01" \
  -H "anthropic-beta: managed-agents-2026-04-01" \
  -H "content-type: application/json" \
  -d '{
    "agent": "agent_...",
    "environment_id": "env_...",
    "metadata": {
      "tuist_platform": "macos",
      "repository_url": "https://github.com/my-org/my-app"
    }
  }'
```

`repository_url`과 선택적으로 `repository_ref`(브랜치 또는 커밋)를 지정하면 에이전트의 첫 번째 턴 전에 Tuist가 샌드박스로 공개 저장소를 복제합니다.

**Tuist의 agent-sessions API 사용**, Tuist가 에이전트와 세션을 대신 생성하며, Tuist 계정에 연결된 비공개 GitHub 저장소를 복제합니다.

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-sessions" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "prompt": "Fix the failing snapshot tests",
    "platform": "darwin",
    "repository_url": "https://github.com/my-org/my-app",
    "repository_ref": "main"
  }'
```

계정에 둘 이상의 환경이 있는 경우 `agent_environment_id`를 전달합니다. `GET /agent-sessions/{id}/events`로 세션을 추적하고, `POST /agent-sessions/{id}/messages`로 응답하며, `POST /agent-sessions/{id}/archive`로 세션을 종료할 수 있습니다..

저장소는 Linux에서는 `/workspace`에, macOS에서는 `/Users/runner/work`에 체크아웃됩니다. 세션의 샌드박스는 에이전트가 턴을 마친 후 일시 중지되고 다음 메시지에서 재개됩니다.

### 세션의 Xcode 선택 {#managed-agents-xcode}

세션의 Mac은 Claude가 도구를 실행하기 전에 부팅되므로 Claude가 자체 Xcode를 선택할 수 없습니다. 세션을 생성한 사람이 macOS를 선택하는 것과 같은 방식으로 Xcode를 선택합니다. Tuist는 설정된 다음 항목 중 첫 번째를 사용합니다.

1. `xcode_version`은 Tuist의 agent-sessions API에서 `platform` 옆에 위치합니다. Tuist가 제공하지 않는 버전은 세션 생성 시 거부되며, 이때 선택할 수 있는 버전 목록이 표시됩니다.
2. Claude API로 세션을 생성할 때 세션 메타데이터의 `tuist_xcode_version`:

   ```json
   "metadata": { "tuist_platform": "macos", "tuist_xcode_version": "26.1.1" }
   ```

3. 세션이 환경의 플랫폼에서 실행될 때 환경의 `xcode_version`입니다.
4. 기본 Xcode입니다.

플랫폼이 없는 Xcode는 macOS를 요청합니다. 알아두어야 할 사항:

- **세션은 할당된 Xcode를 유지합니다.** 샌드박스는 한 번 부팅되며, 이후 메시지나 변경된 메타데이터로는 이동하지 않습니다. 다른 Xcode를 사용하려면 새 세션을 사용하세요.
- **Tuist는 첫 번째 턴이 도착할 때 메타데이터를 확인합니다.** `tuist_xcode_version`이 Tuist에서 제공하지 않는 Xcode를 가리키면, Tuist는 샌드박스 시작 없이 해당 턴을 중단하고 선택 가능한 버전을 로그에 기록합니다. 세션 생성 시 Tuist의 agent-sessions API를 사용하여 오류를 확인하세요.
- **macOS 환경에서 Tuist는 추측하기보다 대기합니다.** Tuist가 새 세션의 메타데이터를 읽을 수 없는 경우, 환경의 Xcode를 부팅하는 대신 턴을 보류하고 다시 시도합니다.

> [!WARNING]
> 환경을 소유한 Claude 워크스페이스에서 세션을 생성할 수 있는 모든 사용자는 여러분의 Tuist 계정에서 세션을 실행할 수 있으며, 세션 메타데이터를 통해 macOS 및 해당 Xcode를 요청할 수 있습니다. 해당 워크스페이스에 대한 액세스를 적절히 제한하세요.

### API 키 없이 연결 {#managed-agents-federation}

대시보드에서 이를 대신 설정해 줍니다. API를 통해서도 Tuist는 동일하게 작동합니다. 모든 계정은 Tuist에 자체 OpenID Connect 발급자를 가지며(`https://tuist.dev/oidc/accounts/<account id>`), Anthropic을 호출할 때마다 단기 토큰에 서명하여 몇 분 동안 유효한 Anthropic 액세스 토큰으로 교환합니다. 여러분의 발급자를 신뢰하는 페더레이션 규칙은 Tuist가 다른 계정에 대해 서명한 토큰을 절대 수락하지 않습니다.

- 모든 에이전트 환경 응답에는 `federation_issuer_url` 및 `federation_subject`가 포함됩니다. (`account:123:agent-environment:456`). Console의 Custom OIDC 마법사에서 발급자 URL과 해당 환경만 허용하려면 정확한 subject를, 계정의 모든 환경을 허용하려면 `account:123:*`를 사용하세요. 대시보드의 설정 확인은 접두사만 허용하는 `account:123:setup` subject를 사용합니다. `workspace:developer` 스코프를 사용하세요..
- 조직, 워크스페이스, 서비스 계정 및 규칙 ID를 `anthropic_organization_id`로 전송, `anthropic_workspace_id`, `anthropic_service_account_id` 및 `anthropic_federation_rule_id`를 생성 시 또는 `PATCH /agent-environments/{id}`와 함께 전송합니다. 환경에 ID와 API 키가 모두 있으면 Tuist는 페더레이션을 사용합니다.

> [!NOTE]
> Anthropic은 공용 호스트네임의 443 포트에서 HTTPS를 통해 발급자의 키를 가져옵니다. 자체 호스팅된 Tuist 서버가 인터넷에서 도달할 수 없는 경우, **inline** JWKS 소스를 Console에서 선택하고 서버가 `<issuer>/jwks.json`에서 제공하는 키 세트를 붙여넣으세요. Tuist의 서명 키가 변경될 때마다 다시 붙여넣어야 합니다. 이는 서버의 `TUIST_SECRET_KEY_TOKENS`(설정되지 않은 경우 `TUIST_SECRET_KEY_BASE`)가 변경될 때 발생합니다.

## Claude Code {#claude-code}

Claude Code 클라우드 세션은 개발자가 다음에서 시작하는 세션입니다: [claude.ai/code](https://claude.ai/code), Claude 데스크톱 및 모바일 앱, `claude --cloud`입니다. 세션이 실행될 위치는 환경에 따라 결정되므로, 제공하려는 각 플랫폼에 대해 하나의 환경을 연결하세요.

### 환경 연결 {#claude-code-connect}

1. Claude 조직 Owner는 **자체 호스팅 환경 허용** 을 [Cloud environments](https://claude.ai/admin-settings/cloud-environments) 관리 페이지에서 켭니다. Team 또는 Enterprise 플랜이 필요합니다. Anthropic의 [self-hosted environments](https://code.claude.com/docs/en/self-hosted-environments) 가이드를 참조하세요.
2. 동일한 페이지에서 각 플랫폼에 대해 개발자에게 표시될 이름으로 자체 호스팅 환경을 생성합니다. 예를 들어 **Tuist Linux** 및 **Tuist macOS**. 각 환경의 `ccpool_…` ID와 한 번만 표시되는 환경 키를 복사합니다.
3. 각 환경을 `kind`를 `claude_code`로, 플랫폼을 해당 값으로 설정하여 여러분의 Tuist 계정에 연결합니다.

   ```bash
   curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
     -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
     -d '{
       "kind": "claude_code",
       "platform": "darwin",
       "name": "Tuist macOS",
       "anthropic_environment_id": "ccpool_...",
       "environment_key": "<environment key>"
     }'
   ```

   `"platform": "linux"`와 다른 환경의 ID 및 키를 사용하여 반복합니다.

1분 이내에 환경이 세션을 받을 준비가 됩니다. 유휴 세션은 샌드박스를 30분 동안 실행 상태로 유지한 후 일시 중지하며, 세션의 다음 메시지가 동일한 샌드박스를 재개합니다. `max_idle_seconds`(최대 3600)로 대기 시간을 변경할 수 있습니다.

### Linux 또는 macOS 선택 {#claude-code-choose}

개발자는 클라우드 세션을 시작할 때 환경과 함께 플랫폼을 선택합니다.

- **claude.ai, 데스크톱 및 모바일 앱:** 선택 **Tuist Linux** 또는 **Tuist macOS** 새 세션의 환경 선택기에서 선택합니다.
- **Claude Code CLI:** `claude`에서 `/remote-env`를 실행하고 이름으로 환경을 선택합니다. 그러면 `claude --cloud "<task>"`가 해당 환경에서 실행됩니다. 단일 세션에 대해 하나를 선택하려면 ID를 전달합니다: `claude --cloud "<task>" --environment ccpool_...`.
- **전체 팀 또는 저장소:** Claude Code의 기본 환경 ID 설정 [설정](https://code.claude.com/docs/en/settings), 예를 들어 저장소의 `.claude/settings.json`에서 설정합니다.:

  ```json
  { "remote": { "defaultEnvironmentId": "ccpool_..." } }
  ```

이러한 환경의 세션은 평소와 같이 조직의 Claude Code 사용량을 소비하며, 해당 샌드박스는 Tuist 계정에 포함됩니다.

### Xcode 선택 {#xcode}

각 macOS 환경은 하나의 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>를 부팅하며, `xcode_version`(예: `"xcode_version": "26.1.1"`)로 연결하지 않는 한 기본값이 사용됩니다. 둘 이상을 제공하려면 각 환경에 대해 환경을 연결하고 그에 따라 이름을 지정합니다. 예를 들어 **Tuist macOS · Xcode 26.1.1**. 그러면 개발자는 환경을 선택하여 Xcode를 선택하게 됩니다.

환경을 다른 Xcode로 이동하려면 업데이트합니다.

```bash
curl -X PATCH "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments/<id>" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "xcode_version": "27.0" }'
```

새 세션은 새 Xcode를 받으며, 이미 샌드박스가 있는 세션은 기존 샌드박스를 유지합니다. `null`로 설정하면 기본값으로 돌아갑니다. 이는 Managed Agents 환경에도 동일하게 적용되며, 해당 세션은 다음을 수행할 수도 있습니다. [직접 선택](#managed-agents-xcode).

### 더 빠른 세션 시작 및 빌드 {#claude-code-caching}

- **Tuist 캐시:** 세션은 `TUIST_URL`을 받으며, 계정에 동일한 랙에 캐시가 있는 경우 `TUIST_CACHE_ENDPOINT`도 받습니다. 세션 내의 Tuist CLI와 `tuist_ex` Mix 작업은 세션의 ID 토큰으로 자동으로 인증됩니다. 인증 가이드의 <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code 세션</.localized_link>을 참조하세요.
- **캐시된 체크아웃:** 계정의 Tuist GitHub 앱이 세션의 저장소를 읽을 수 있으면, 새 세션은 Tuist 러너가 사용하는 동일한 캐시된 체크아웃에서 시작되므로 복제 대신 누락된 커밋만 가져옵니다. 세션이 종료되면 기본 브랜치의 최신 커밋 객체를 반환하여 Tuist에서 CI를 실행하지 않는 저장소에 대해서도 캐시된 체크아웃을 최신 상태로 유지합니다. GitHub가 기본 브랜치에 대해 보고하는 커밋만 이를 업데이트하며, 세션 자체의 브랜치는 업데이트하지 않습니다. 이 기능을 중지하려면 샌드박스를 비활성화하거나 앱을 제거하세요.
- **macOS:** Mac은 각 VM과 Claude Code 빌드 세션을 공유하므로 새 세션에서는 다운로드하지 않습니다.

## 모든 Claude Code 세션에서 Mac 사이드카 사용 {#remote-mac}

Anthropic 호스팅 환경의 클라우드 세션과 같이 Linux에서 실행되는 Claude Code 세션도 Mac 사이드카로 사용되는 Tuist macOS 샌드박스에서 Apple 플랫폼 코드를 빌드하고 테스트할 수 있습니다. 자세한 내용은 <.localized_link href="/guides/features/sandboxes#coding-agents">코딩 에이전트를 위한 Mac 사이드카</.localized_link>를 참조하세요. 일반적인 **Tuist macOS** 환경과 달리, 세션은 자체 환경을 유지합니다.

다음 **Tuist Linux** 환경에서는 설정할 것이 없습니다: Tuist CLI와 Tuist MCP 서버가 이미 설치되어 있으며 세션의 ID로 인증됩니다.

Anthropic 호스팅 환경의 클라우드 세션의 경우:

1. 세션에서 Tuist <.localized_link href="/guides/features/agentic-coding/mcp">MCP 서버</.localized_link>를 사용할 수 있도록 설정합니다. claude.ai에 `https://tuist.dev/mcp`를 커넥터로 추가하고 세션에 대해 활성화하거나, 저장소에 커밋된 `.mcp.json`에 선언합니다..
2. 환경의  [설정 스크립트](https://code.claude.com/docs/en/cloud-environments#setup-scripts), 예를 들어 `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist`를 사용해.
3. <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 `account:sandboxes:write` 스코프로 생성하고, 환경의  [환경 변수](https://code.claude.com/docs/en/cloud-environments#set-environment-variables) 에 `TUIST_TOKEN`으로 추가합니다. 환경을 사용하는 모든 사람이 이를 읽을 수 있으므로, 캐시를 함께 사용해야 하는 경우가 아니라면 다른 스코프를 부여하지 마세요. Mac의 명령어는 토큰이 가진 권한만큼만 <.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">캐시에 접근</.localized_link>할 수 있으므로, Mac에서 빌드 시 캐시를 읽고 쓸 수 있도록 `ci`를 추가합니다.
4. 환경이 Tuist에 접근할 수 있도록 합니다. Anthropic의 기본  **신뢰**  네트워크 접근에는 `tuist.dev`가 포함되지 않으므로,  **사용자 정의**, 기본 도메인을 유지하고, `tuist.dev`를 추가 **허용된 도메인**. CLI는 `tuist.dev`를 통해 세션 파일을 Mac으로 업로드하므로 다른 도메인이 필요하지 않습니다.

Mac에는 Tuist CLI가 설치되어 있으며, mise를 통해 특정 버전을 고정하면 프로젝트 자체 버전을 실행합니다. Tuist 4.218.0 이상은 각 명령어에서 자동으로 계정 캐시에 로그인합니다.

### 준비된 Mac {#remote-mac-snapshots}

모든 에이전트에 작동하며 우선순위가 높은 <.localized_link href="/guides/features/sandboxes#ready-macs">준비된 Mac</.localized_link>을 위해 `[sandbox.macos]` 설정을 저장소에 커밋합니다. 또는,  **Tuist Linux**  환경에서 이러한 Mac을 미리 준비할 수 있습니다. API(`PATCH /api/accounts/{account}/sandboxes/agent-environments/{id}`의 `macos_setup_script`)를 사용하여 macOS 설정 스크립트를 설정합니다. 예:

```bash
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App -destination 'platform=iOS Simulator,name=iPhone 17'
```

Claude가 Tuist 프로젝트 중 하나에 연결된 저장소의 Mac을 생성하면, `create_sandbox`가 저장소를 가져오고 Mac은 해당 저장소의 스냅샷에서 Xcode를 부팅합니다. 기본 브랜치는 `~/work/<name>`으로 클론되고, 스크립트가 해당 위치에서 실행되며, 빌드 산출물이 준비됩니다. 첫 번째 `tuist sandbox sync`는 해당 커밋과 다른 파일만 전송하므로 Xcode는 변경된 부분만 다시 빌드합니다. 저장소의 첫 번째 Mac과 Xcode는 비어 있는 상태로 부팅되며, 유휴 Mac에서 최대 1시간 동안 스냅샷이 빌드되어 이후 Mac들에 적용됩니다. 스크립트, Xcode 또는 이미지를 변경하면 다시 빌드됩니다. 스냅샷은 이미지의 시뮬레이터를 유지하고 스크립트가 생성한 시뮬레이터는 제거하며, 각 Mac은 실행되자마자 이미지의 최신 Pro iPhone(Xcode 27.2의 iPhone 18 Pro) 부팅을 시작하므로 첫 번째 빌드가 끝날 때까지 준비됩니다. 스크립트에서 해당 시뮬레이터를 위한 빌드도 수행하여, 세션의 빌드가 스냅샷을 재사용할 수 있도록 합니다.

작업이 완료되면 Claude가 Mac을 삭제합니다. 남겨진 Mac은 유휴 상태가 되면 일시 중지되며, 30일 동안 일시 중지 상태가 지속되면 삭제됩니다. 이렇게 생성된 Mac은 다른 샌드박스와 마찬가지로 Tuist 계정에 반영됩니다.
