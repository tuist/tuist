---
{
  "title": "Gemini",
  "titleTemplate": ":title · 샌드박스 · 기능 · 가이드 · Tuist",
  "description": "Linux 또는 macOS에서 Xcode 및 iOS 시뮬레이터를 사용하여 Tuist Sandbox에서 Google의 Gemini Managed Agents를 실행합니다."
}
---
# Gemini {#gemini}

Google은 Gemini Managed Agents의 추론 루프와 모델을 실행하며, [자체 호스팅 환경](https://aistudio.google.com/docs/agent-environment#self-hosted-environments) 에서 에이전트의 셸 및 파일 도구가 실행될 위치를 결정합니다. 자체 호스팅 환경을 Tuist에 연결하면, 이를 대상으로 하는 모든 상호 작용은 Linux 또는 macOS의 영구적인 Tuist <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link> 내부에서 실행되며, 여기에는 Xcode 및 iOS 시뮬레이터가 포함됩니다.

Tuist는 컨트롤 플레인 폴러 및 게스트 내부 워커를 대신 실행합니다:

- **상호 작용 간 자동 일시 중지.** Tuist는 컨트롤 플레인에서 Google의 `environments:leaseInteractions` 엔드포인트를 폴링하고, 상호 작용이 도착하면 환경의 샌드박스를 재개하며, 턴이 종료되면 다시 일시 중지합니다. 폴러를 계속 활성화하기 위해 유휴 VM에 비용을 지불할 필요가 없습니다.
- **샌드박스 내부에 장기 유효 키 없음.** Tuist는 `environment_key`를 컨트롤 플레인에 암호화하여 저장하고, 게스트 워커에는 단기적이고 상호 작용 범위의 `lease_token`만 전달합니다. `GEMINI_API_KEY`나 `GEMINI_ENVIRONMENT_KEY`는 VM에 절대 입력되지 않습니다.
- **Linux 및 macOS.** Firecracker microVM에서 표준 Linux 워크로드를 실행하거나, Apple 플랫폼 빌드 및 테스트를 위해 Xcode 및 iOS 시뮬레이터가 포함된 macOS 샌드박스를 연결합니다.

## 환경 연결 {#connect}

계정의 **설정 → 통합 → Gemini**:

1. 클릭 **연결** 을 클릭하여 Gemini 대화 상자를 엽니다.
2. 다음 [Gemini API 키](https://aistudio.google.com/apikey),  **샌드박스 규격** (Linux 또는 macOS)을 선택한 후 **연결**. 을 클릭합니다. Tuist는 API 키를 한 번만 사용하여 Google API에 `self_hosted` 환경을 생성하고, 반환된 `environment_key`만 암호화하여 저장하며, 즉시 폴링을 시작하고 API 키를 영구 저장하지 않습니다.
3. 다음 **환경 ID** Gemini 카드에 표시된

Gemini API 키를 Tuist로 전송하지 않으려면 대화 상자를 **기존 환경**, 으로 전환하고, Google에서 직접 환경을 생성한 후(`POST https://generativelanguage.googleapis.com/v1beta/environments` with `{"mode": "self_hosted"}`), 해당 **환경 ID** 및 **환경 키**.

### API와 함께 {#connect-api}

자동화에서 연결하려면 계정 관리자로 인증하고(`export TUIST_TOKEN=$(tuist auth token)`) agent-environments 엔드포인트를 호출합니다:

```bash
curl -fsSL -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
  -H "Authorization: Bearer $TUIST_TOKEN" \
  -H "Content-Type: application/json" \
  -d "{
    \"kind\": \"gemini_managed_agents\",
    \"gemini_api_key\": \"$GEMINI_API_KEY\",
    \"name\": \"Gemini macOS\",
    \"platform\": \"darwin\",
    \"xcode_version\": \"26.1.1\"
  }"
```

`vcpus`, `memory_mb` 및 `workspace_gb`는 샌드박스 규격을 구성하고, `pause_grace_seconds`는 상호 작용이 종료된 후 샌드박스가 일시 중지되기 전까지 깨어 있는 시간을 제어합니다. 지원되는 규격 및 Xcode 버전은 <.localized_link href="/guides/features/sandboxes#platforms">Linux 및 macOS</.localized_link>를 참조하세요.

## 상호 작용 실행 {#run-interactions}

환경 ID를 `environment` 매개변수로 전달합니다. [Google GenAI SDK](https://aistudio.google.com/docs/agent-environment) 또는 `gemini-api` CLI.

### Python SDK {#python-sdk}

```python
from google import genai

client = genai.Client(http_options={"api_version": "v1beta"})

# First interaction boots the sandbox and runs tools inside it
interaction = client.interactions.create(
    agent="antigravity-preview-09-2026",
    input="Clone https://github.com/my-org/my-app into the workspace and run the test suite.",
    environment="YOUR_GEMINI_ENVIRONMENT_ID",
)
print(interaction.output_text)

# Follow-up interaction resumes the same sandbox with all files and build caches intact
follow_up = client.interactions.create(
    agent="antigravity-preview-09-2026",
    input="Fix the failing test and re-run it.",
    environment="YOUR_GEMINI_ENVIRONMENT_ID",
    previous_interaction_id=interaction.id,
)
print(follow_up.output_text)
```

### Gemini API CLI {#gemini-cli}

```bash
gemini-api agent run \
  "Create hello.txt and run uname -a in bash." \
  --agent antigravity-preview-09-2026 \
  --body "{\"environment\": \"$GEMINI_ENVIRONMENT_ID\"}"
```

에이전트의 워크스페이스는 Linux에서 `/workspace`이고 macOS에서 `/Users/runner/work`입니다. 모든 기본 Gemini 환경 도구(`execute_bash`, `view_file`, `write_to_file`, `replace_file_content`, `list_dir`, `grep_search`, `find_by_name`)는 샌드박스 내부에서 실행되며, 파일 도구는 워크스페이스 디렉터리로 제한됩니다.

## 영구 상태 및 라이프사이클 {#lifecycle}

동일한 환경 ID를 대상으로 하는 모든 상호작용은 하나의 영구 샌드박스를 공유합니다.

1. **첫 번째 상호작용:** Tuist는 환경의 플랫폼, Xcode 버전(macOS의 경우), 리소스 셰이프로 샌드박스를 부팅하고, VM이 부팅되는 동안 백그라운드 하트비트로 상호작용 리스를 유지합니다.
2. **활성 턴:** 게스트 내부의 `sbx-worker`는 단기 `lease_token`만 사용하여 아웃바운드 HTTPS/WebSocket을 통해 Gemini에 연결하고, 도구 호출을 실행한 후 턴이 완료되면 종료됩니다.
3. **유휴 일시 중지:** `pause_grace_seconds`(기본값 30초)이 지나면 Tuist는 샌드박스를 일시 중지하여 컴퓨팅 리소스 소비를 중단합니다.
4. **후속 상호작용:** 다음 상호작용은 디스크, 복제된 리포지토리, 설치된 패키지, DerivedData가 보존된 상태에서 일시 중지된 샌드박스를 재개합니다.

## 환경 연결 해제 {#disconnect}

클릭 **연결 해제** 다음 경로 내 환경 옆에 있는 **설정 → 통합 → Gemini** (또는 `DELETE /api/accounts/{account_handle}/sandboxes/agent-environments/{id}`)를 사용하여 폴링을 중지하고 저장된 키를 제거합니다.
