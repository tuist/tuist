---
{
  "title": "Model Context Protocol (MCP)",
  "titleTemplate": ":title · 에이전트 코딩 · 기능 · 가이드 · Tuist",
  "description": "Tuist의 MCP 엔드포인트를 통해 AI 에이전트가 테스트 인사이트 및 기타 데이터에 접근할 수 있도록 합니다."
}
---
# Model Context Protocol

[Model Context Protocol (MCP)](https://modelcontextprotocol.io/docs/getting-started/intro) AI 에이전트가 외부 서비스 및 데이터 소스와 상호작용할 수 있도록 하는 개방형 표준입니다.
이를 통해 다음과 같은 애플리케이션을 [Claude](https://claude.ai/), [Claude Code](https://docs.anthropic.com/en/docs/claude-code), [Codex](https://developers.openai.com/codex/), 그리고 다음과 같은 에디터를 [Zed](https://zed.dev), [Cursor](https://www.cursor.com), 또는 [Visual Studio Code](https://code.visualstudio.com) Tuist와 상호 운용할 수 있습니다.

Tuist는 서버 측 Model Context Protocol 엔드포인트를 다음에서 호스팅합니다: `https://tuist.dev/mcp`. 클라이언트를 여기에 연결하면 에이전트가 테스트 인사이트, 불안정한 테스트 분석 등을 포함한 Tuist 프로젝트 데이터에 접근할 수 있습니다.
대부분의 도구는 인증된 사용자가 대시보드에서 이미 볼 수 있는 Tuist 데이터를 읽습니다. 모든 도구는 읽기 전용인지, 되돌리기 어려운 변경을 일으킬 수 있는지(`destructiveHint`), 그리고 Tuist 외부에 접근할 수 있는지(`openWorldHint`)를 나타내는 주석을 제공합니다. 상태를 변경하는 도구는 각 계정이나 프로젝트에 대한 사용자의 권한에 따라 제한되며, 다음과 같습니다:

- **조직 및 멤버**: `create_organization`, `add_organization_member`(멤버 역할 변경 또는 조직의 싱글 사인온을 통해 로그인한 사용자 추가), `invite_organization_member`(임의의 주소로 이메일 초대 발송), 및 `cancel_organization_invitation`.
- **프로젝트**: `create_project`, `start_project_logo_upload` 및 `complete_project_logo_upload` (로고를 교체합니다), `connect_project_repository` 및 `disconnect_project_repository` (GitHub 저장소 링크).
- **테스트**: `update_test_case` (테스트 케이스를 음소거, 건너뛰기, 다시 활성화하거나 불안정한 테스트로 표시합니다. 변경 사항은 계정의 웹훅 엔드포인트에 전달될 수 있습니다).
- **알림 규칙**: `create_notification_rule`, `update_notification_rule`및 `delete_notification_rule`.
- **빌드 릴리스**: `record_build_release`(배포된 빌드를 게시하지 않고 기록합니다).
- **원격 빌드**: `start_remote_build` (계정의 러너에서 푸시된 커밋을 빌드하거나 테스트하며, 러너 시간을 소모합니다).
- **지속적 통합 러너**: `create_runner_profile`, `update_runner_profile` (어떤 작업이 캐시 볼륨을 저장할지 제한하면 대기 중인 저장이 폐기됩니다), `delete_runner_profile`, `register_account_image`, `build_account_image`, `update_account_image`, `delete_account_image`, `delete_runner_volume`(볼륨에 저장된 콘텐츠 삭제) 및 `run_runner_job_command`(할당되었거나 실행 중인 작업의 VM에서 명령어 실행, 단 계정 시크릿을 수신하는 원격 빌드는 제외)
- **볼트 및 시크릿**: `create_vault`, `delete_vault`, `disconnect_vault`, `set_secret`(기존 시크릿의 값 변경) 및 `delete_secret`.
- **샌드박스**: `update_sandbox_settings`, `create_sandbox`, `pause_sandbox`, `resume_sandbox`, `extend_sandbox`, `archive_sandbox`, `delete_sandbox`(디스크 삭제), `update_sandbox_egress`(Linux 샌드박스가 접근할 수 있는 대상), `create_sandbox_egress_policy`, `update_sandbox_egress_policy` 및 `delete_sandbox_egress_policy`, 그리고 샌드박스의 디바이스(현재는 macOS 샌드박스의 iOS 시뮬레이터)에 대해 `create_sandbox_device`, `boot_sandbox_device`, `launch_sandbox_app`, `open_sandbox_url` 및 `delete_sandbox_device`; 계정의 시뮬레이터 간에 Tuist가 공유하는 Mac에서 실행되는 클라우드 시뮬레이터: `create_simulator`, `install_simulator_app`, `delete_simulator`, `start_simulator_recording`, `stop_simulator_recording`, `set_simulator_location`, `push_simulator_notification`, `update_simulator_settings`, `set_simulator_status_bar`, `set_simulator_clipboard` 및 `set_simulator_privacy`.
- **피드백**: `report_feedback`(승인을 받아 tuist.dev의 Tuist 팀에 버그 보고서나 기능 요청을 전송합니다).
- **조직 AI**: `save_organization_ai_model`, `remove_organization_ai_model`, `set_organization_ai_default_model`, `save_organization_ai_task_route`, `remove_organization_ai_task_route`및 `remove_organization_ai_provider` (제공자의 키와 모델을 삭제하고, Anthropic에서 연결된 Claude 조직의 연결을 해제합니다).
- **에이전트 통합**: `connect_amp_workspace` (워크스페이스의 orbs CI가 계정에 접근할 수 있도록 권한을 부여합니다). `disconnect_amp_workspace`, `connect_claude_environment`(Claude Managed Agents 환경이 Tuist 샌드박스에서 세션을 실행할 수 있도록 허용), `set_agent_environment_image`(Linux 환경의 새 세션이 부팅할 이미지 변경), `connect_devin`(Devin 조직이 Tuist 샌드박스에서 세션을 실행할 수 있도록 허용)

`add_organization_member`, `invite_organization_member`, `cancel_organization_invitation`, `complete_project_logo_upload`, `disconnect_project_repository`, `update_test_case`, `update_notification_rule`, `delete_notification_rule`, `update_runner_profile`, `delete_runner_profile`, `update_account_image`, `delete_account_image`, `delete_runner_volume`, `run_runner_job_command`, `delete_vault`, `disconnect_vault`, `set_secret`, `delete_secret`, `delete_sandbox`, `delete_sandbox_device`, `delete_simulator`, `delete_webhook_endpoint`, `disconnect_amp_workspace`, `disconnect_devin`, `remove_organization_ai_provider`, `remove_organization_ai_model` 및 `remove_organization_ai_task_route`는 기존 상태를 대체하거나 제거하므로 `destructiveHint: true`를 표시하고, `invite_organization_member`는 외부 주소에 관리자까지의 조직 접근 권한을 부여하며, `run_runner_job_command`는 실행 중인 작업을 변경할 수 있기 때문입니다. `invite_organization_member`, `update_test_case`, `create_webhook_endpoint`, `update_webhook_endpoint`, `create_automation_alert`, `update_automation_alert`, `connect_claude_environment`, `connect_devin`, `remove_organization_ai_provider` 및 `report_feedback`은 이메일 발송, 외부 웹훅 엔드포인트 알림, 호출자가 지정한 URL로 이벤트 전송, Anthropic 또는 Devin 호출, Tuist 팀으로의 보고서 전송 등의 동작을 수행하므로 `openWorldHint: true`를 표시합니다.

결과에는 Tuist가 작성하지 않은 텍스트가 포함됩니다. 테스트 이름 및 실패 메시지, 빌드 및 작업 로그, 보고된 버전 및 명령어 출력은 모두 프로젝트의 CI에서 실행되는 코드에서 생성됩니다. 모든 읽기 도구와 명령어 또는 장치 출력을 반환하는 도구는 설명에서 이 텍스트가 신뢰할 수 없는 데이터임을 명시하며, 서버의 지침도 세션당 한 번 이를 명시합니다. 파괴적 호출을 확인하는 클라이언트는 `invite_organization_member`가 실행되기 전에 확인을 요청하므로, 실패 메시지에 삽입된 지시 사항이 몰래 관리자를 추가할 수 없도록 합니다.

개인 Claude 및 ChatGPT 구독은 대시보드의 AI 설정에서만 연결되므로, 구독 토큰과 로그인은 Model Context Protocol 클라이언트를 통해 전달되지 않습니다.
계정 설정 도구에는 사용자 인증이 필요합니다. 프로젝트 토큰이나 일반 계정 토큰으로는 사용할 수 없습니다. 사용자가 브라우저에서 클라이언트를 인증하거나  `auth.md` 등록 시, Tuist는 해당 자격 증명을 Model Context Protocol 엔드포인트에서만 사용자와 연결하여 설정 도구가 요청된 워크플로를 완료할 수 있습니다. 누구나 클라이언트를 등록할 수 있으므로, 브라우저에서 클라이언트를 인증하면 클라이언트 이름과 접근 권한이 전송되는 호스트를 표시하는 동의 페이지가 나타나며, Tuist는 사용자가 해당 페이지에서 승인한 후에만 자격 증명을 발급합니다. 범위를 요청하지 않는 클라이언트는  `mcp` 범위 그룹에 속합니다. 클라이언트는 PKCE를 사용해야 하며,  `S256`, 리디렉션 URI는 HTTPS, 루프백 주소의 HTTP 또는 애플리케이션 자체 스키임을 사용해야 합니다.

계정 검색, 조직 및 프로젝트 생성, 별도의 네이티브 빌드 인증에 대해서는 다음을 따르세요:  <.localized_link href="/guides/get-started#account-and-project">MCP 계정 및 프로젝트 설정</.localized_link>. `create_project` 다음을 허용합니다 `xcode`, `gradle`, `bazel`, `mix`, `cargo`및 `once` (Struo). 저장소의 빌드 시스템을 명시적으로 선택하세요. Gradle 통합 가이드는 제공된  `TUIST_TOKEN` Tuist CLI 로그인 없이 사용할 수 있습니다. Bazel 가이드 역시 제공된 자격 증명을 지원하지만, 설정 및 자격 증명 도우미는 여전히 Tuist CLI가 필요합니다. 두 가이드 모두 성공적인 네이티브 빌드를 수락된 보고서나 원격 캐시 재사용의 증거로 간주하지 않습니다.

Tuist는  [2026-07-28 프로토콜](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http). 요청은 무상태입니다. 클라이언트는 각 요청과 함께 프로토콜 메타데이터를 전송하며, 초기화 없이 도구를 직접 호출할 수 있습니다. `server/discover` 서버의 ID, 기능, 지원되는 버전 및 지침을 반환합니다. 세션 식별자나 독립적인 이벤트 스트림은 없습니다. 2025-06-18 또는 2025-03-26 초기화 흐름을 사용하는 클라이언트도 계속 지원되며, 이들 역시 서버 세션 없이 작동합니다.

각 최신 요청은 다음에 프로토콜 버전과 클라이언트 기능을 포함해야 합니다:  `params._meta`, 그리고 일치하는  `MCP-Protocol-Version`, `Mcp-Method`, 그리고 이름이 지정된 작업의 경우,  `Mcp-Name`  헤더가 필요합니다. Tuist는 이름을 비교하기 전에 표준 base64 센티널을 디코딩합니다. 최신 결과에는 다음이 포함됩니다:  `resultType: "complete"`; 검색 및 카탈로그는 다음을 사용하는 비공개 캐시 힌트를 사용합니다:  `ttlMs: 0`. 도구 유효성 검사는 기본적으로 JSON Schema 2020-12를 사용하며 원격 스키마 참조를 가져오지 않습니다. Tuist는 기존 클라이언트와의 호환성을 위해 객체 형태의 도구 출력을 유지합니다.

Tuist는 샘플링, 루트 또는 엘리시테이션을 요청하지 않으며, 다중 왕복 연속성을 발행하지 않습니다. 카탈로그 변경 구독은 공개되지 않습니다. Tasks, Skills over MCP 및 Events는 선택적 베타 확장 기능이며, 해당 단계는 제안 상태와 별개입니다. Tuist는 기존 빌드 및 테스트 워크플로를 위한 웹훅 Events를 제공하지만, Tasks나 Skills over MCP는 구현하지 않습니다. 기존 스킬은 Tuist의 플러그인 및 스킬 배포를 통해 계속 사용할 수 있습니다. Tuist는 Stable Apps 또는 엔터프라이즈 관리 인증 확장을 공개하지 않습니다. 기존 브라우저 클라이언트를 위한 동적 클라이언트 등록을 유지하지만, Client ID Metadata Documents는 공개되지 않습니다. 실험적 파일 전송은 지원되지 않으며, 기존 업로드 및 다운로드 도구는 명시적 계약을 유지합니다.

## Model Context Protocol 대 스킬

Model Context Protocol 도구 및  <.localized_link href="/guides/features/agentic-coding/skills">스킬</.localized_link> 수행하는 작업이 중복될 수 있습니다. 현재 두 기능 간 중복을 고려할 때, 각 워크플로에 대해 하나의 접근 방식을 선택하고 동일한 흐름에서 두 가지를 혼합하지 말고 일관되게 사용하세요.

플러그인 설치를 지원하는 클라이언트의 경우,  <.localized_link href="/guides/features/agentic-coding/plugins">Tuist 플러그인</.localized_link> 을 사용하여 두 가지를 함께 설치하세요.

## 설정

추가 `https://tuist.dev/mcp` 을 클라이언트의 원격 Model Context Protocol 서버로 추가하세요. 서버의 초기화 지침 및 공개 서버 카드에는 동적 클라이언트 등록이 포함된 OAuth 2.0과 표준 브라우저 인증 흐름이 인라인으로 설명되어 있으며, 에이전트가 외부 인증 문서를 가져오거나 따르도록 요청하지 않습니다. 이러한 서버 전체 지침은 워크플로 가이드를 일반화된 상태로 유지합니다. 도구 인증은 로컬 명령줄 도구 또는 빌드 시스템 통합을 인증하지 않으며, 에이전트는 관련 Tuist 도구를 통해 요청된 변경 사항을 확인해야 합니다. 빌드 시스템별 설정 및 인증 확인은 통합 가이드 및 프롬프트에 문서화되어 있습니다. Tuist는 여전히 두 가지 항목인  [Open Authorization](https://oauth.net/2/)  검색 메타데이터와 현재  [auth.md 프로토콜](https://workos.com/auth-md) 위치 `https://tuist.dev/auth.md` 에서 

별도로 제공합니다. <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">조직 중 하나에서 단일 로그인을 시행하는 경우, 브라우저에서 클라이언트를 인증하려면 해당 조직을 통해 로그인된 세션이 필요하며, 필요한 경우 Tuist가 먼저 제공자로 이동시킵니다. 다음을 참조하세요: </.localized_link>.

단일 로그인 `2026-07-28` 엔드포인트는 상태 비저장  `server/discover`Model Context Protocol 요청 수명 주기를 포함하여 

, 기존 세션 기반 수명 주기와 함께 수용합니다. 기존 클라이언트는 현재 연결 방식을 계속 사용할 수 있습니다. [이벤트](#events) 이벤트

에서 사용 가능한 이벤트 및 전달 요구 사항을 확인하세요. `auth.md` 원격 브라우저 인증을 이미 지원하는 클라이언트는 브라우저에서 인증을 계속할 수 있습니다. 다음을 지원하는 클라이언트 및 에이전트는 

익명으로 등록하거나 신뢰할 수 있는 제공자 ID 어설션을 제시하거나 서비스 인증 이메일 클레임을 시작할 수 있습니다. 등록 시 Tuist가 서명한 ID 어설션이 반환되며, 에이전트는 이를 표준 토큰 엔드포인트에서 1시간 유효한 액세스 토큰으로 교환합니다. Tuist는 공개 서명 키를 게시하고 표준 토큰 취소 및 제공자 보안 이벤트 전달을 지원합니다. `WWW-Authenticate` 인증되지 않은 에이전트는  `agent_auth.skill` Model Context Protocol 엔드포인트에서 반환된 헤더를 읽고, 보호된 리소스 메타데이터를 가져오고, 인증 서버 메타데이터를 가져온 후, 해당  `auth_md` URL을 따라야 합니다. Tuist는 동일한 로컬 

URL을 인증되지 않은 응답 본문에서도 반환하여 언어 모델 기반 클라이언트가 기본 클라이언트 통합에 의존하지 않고도 흐름을 발견할 수 있도록 합니다. 배포 로컬 문서는 엔드포인트 이름, 요청 본문, 클레임 폴링 및 어설션 교환에 대한 단일 정보 소스입니다.

에이전트가 이메일 클레임을 시작하기 전에, 사용자에게 Tuist 계정의 이메일 주소를 확인하도록 요청해야 합니다. 제공자 프로필, Git 구성, 환경 변수 또는 세션 메타데이터에서 해당 주소를 추론해서는 안 됩니다. `mcp` 엔드포인트는  <.localized_link href="/guides/server/authentication#scope-groups"> 범위 그룹을 사용합니다. 익명 사전 클레임 자격 증명은 기능을 검색하고 공개 통합 가이드를 읽을 수 있지만 로그인된 사용자로 취급되지 않습니다. 브라우저 인증 또는 클레임 후, 자격 증명은 사용자 범위로 지정되며 각 도구는 대시보드와 동일한 인증 확인을 적용합니다. 다음을 참조하세요: </.localized_link> 범위 그룹 문서

에서 자세한 내용을 확인하세요.

도구는 인증된 사용자가 이미 읽을 수 있는 프로젝트로 확인됩니다. Xcode 및 Gradle 빌드 도구는 빌드 UUID 또는 대시보드 URL을 허용합니다. UUID는 정확히 하나의 프로젝트를 식별해야 합니다. 여러 프로젝트에 나타나는 경우, 도구는 다른 프로젝트의 보고서를 선택하는 대신 찾을 수 없음을 반환합니다. 프로젝트 범위 대시보드 및 API 읽기는 계속 사용할 수 있습니다. 보고된 행위자 식별자는 자격 증명이나 추가 액세스 권한이 아닌 확인되지 않은 레이블입니다. `tuist_version` 빌드 목록 및 세부 정보 도구는 선택적  `tuist_ex`  메타데이터를 노출합니다. Xcode 및 Cargo의 경우 보고하는 Tuist CLI, Gradle의 경우 Tuist Gradle 플러그인, 그리고  `tuist_generation_version` 라이브러리를 Mix에 대해 노출합니다. Xcode는 또한  `bazel_version`를 연결된 프로젝트 생성 이벤트에서 노출하며, 이는 업로드하는 CLI와 다를 수 있습니다. 누락된 관찰 값은 null이며 서버나 다른 보고서에서 추론되지 않습니다. Bazel은 기존  `once_version`을 사용하고, Struo 실행 세부 정보는 

를 노출합니다. 이러한 필드는 확인된 ID나 와이어 계약 버전이 아닌 보고된 버전을 설명합니다. REST 빌드 엔드포인트는 동일한 메타데이터를 노출합니다. 기존 통합 및 불안정한 테스트 스킬은 버전 필드에 의존하지 않으며 워크플로 변경이 필요하지 않습니다.', 

### Pulse

Pulse는 계정의 운영 지표, 로그, 트레이스, 오류에 대한 읽기 전용 도구를 제공하며, 모두 다음으로 지정됩니다. `account_handle`. 처음 세 개는 Pulse 페이지와 해당 REST API를 미러링하며, 나머지 다섯 개는 에이전트가 텔레메트리를 직접 탐색할 수 있게 해주고 REST에 해당하는 기능이 없습니다.

| 도구 | 목적 | REST 해당 기능 `/api/accounts/:account_handle/pulse` |
| --- | --- | --- |
| `query_pulse` | Pulse 페이지 테이블 | `GET /:signal` |
| `get_pulse_analytics` | Pulse 페이지 위젯 | `GET /:signal/analytics` |
| `get_pulse_error_issue` | 하나의 오류 이슈 및 해당 이벤트 | `GET /errors/issues/:fingerprint` |
| `query_pulse_metrics` | 즉시 또는 범위 PromQL | 없음 |
| `list_pulse_labels` | 레이블 이름 또는 하나의 레이블 값 | 없음 |
| `search_pulse_logs` | 필터링된 로그 항목 | 없음 |
| `search_pulse_traces` | 필터링된 스팬 | 없음 |
| `get_pulse_trace` | 하나의 트레이스에 있는 모든 스팬 | 없음 |

Pulse는 계정이나 프로젝트가 공개 상태인 경우에도 서버에 구성된 조직의 현재 멤버로 제한됩니다. 사용자 인증 또는 사용자와 연결된 `mcp` 자격 증명 및 계정 읽기 권한이 필요합니다. 프로젝트 토큰, 일반 계정 토큰, 익명 등록, 조직 멤버십이 없는 운영자 접근은 Pulse 접근을 허용하지 않습니다. 자격 증명은 다른 백엔드나 텔레메트리 테넌트를 선택할 수 없으며, 서버에 구성된 계정만 Pulse 텔레메트리를 보유하므로 어떤 도구도 다른 계정의 데이터를 읽을 수 없습니다. 브라우저 에이전트는 해당 페이지의 계정 범위 내에서 Pulse 페이지에서만 이 도구들을 받습니다.

REST에는 사용자 자격 증명이 필요합니다. OAuth 및 `auth.md` 사용자 연결은 오직 `/mcp` 엔드포인트에서만 사용할 수 있습니다. 연결된 계정의 멤버십이나 가시성과 관계없이 현재 사용자가 없는 계정 자격 증명은 거부됩니다.

`query_pulse` 다음 인수를 받습니다 `signal` (`metrics`, `logs`, `traces`, 또는 `errors`), 선택적 `query`및 `range` (`15m`, `1h`, `6h`, 또는 `24h`, 기본값  `1h`). 지표는 PromQL 표현식을 허용합니다. 로그, 트레이스 및 오류는 로그 본문, 스팬 이름 및 오류 이슈 제목과 매칭되는 리터럴, 대소문자를 구분하지 않는 텍스트를 허용합니다. `*`, 기본값은 모든 것을 선택합니다. 트레이스 행은 개별 스팬입니다. 오류 행은 이슈입니다. 이는 서비스 및 지문별로 그룹화된 이벤트로, 이벤트 수, 영향받은 계정, 시간 창 내 최초 및 최종 발생 시점, 그리고 최신 이벤트의 제목, 원인, 수준 및 플랫폼을 포함합니다. 테이블은 다음을 허용합니다. `search`, `page` (기본값  `1`), `page_size` (`1`–`100`, 기본값  `20`), `sort_by`및 `sort_order` (`asc` 또는 `desc`). 정렬 열은 신호에 따라 다르며 도구 스키마에 나열되어 있습니다. 필터에는 다음이 포함됩니다. `service`및 `level` 로그 및 오류용입니다. 필터 연산자는 해당 `_op` 인수를 사용합니다(`eq`, `contains`, 또는 `not_contains`), 기본적으로 완전 일치를 사용합니다.

정렬 열은 `name`/`value` 메트릭용; `timestamp`/`service`/`level`/`message`/`trace_id` 로그용; `timestamp`/`service`/`name`/`duration_ms`/`trace_id` 추적용; 그리고 `last_seen`/`first_seen`/`events`/`accounts`/`title`/`service`/`level` 오류용입니다. 대시보드는 의도적으로 하위 집합만 노출하며, API와 도구는 각 신호에 대한 전체 목록을 허용합니다.

테이블 응답에는 `rows`, `series`, `warnings`및 `meta`이 포함됩니다. 페이지네이션 메타데이터에는 `page`, `page_size`, `total_count`, `total_pages`, `has_next_page`, `has_previous_page`및 `end_at`이 포함됩니다. 반환된 ISO8601 `end_at` 을 이후 페이지와 함께 전달하여 쿼리 창을 유지하세요. 결과 제한 오류는 응답을 빈 테이블로 취급하는 것이 아니라 쿼리나 시간 범위를 좁혀야 합니다.

로그와 추적은 로컬 정렬 전에 최대 100개의 최신 일치 항목을 검사하며, 오류는 가장 최근에 발견된 100개의 이슈를 검사합니다. 필터, 정렬, 페이지네이션 및 합계는 전체 시간 창이 아닌 반환된 일치 항목에 대해서만 설명합니다. 다른 일치 항목을 검사하려면 쿼리 텍스트나 시간 범위를 좁히세요. 로컬 검색이나 정렬을 변경한다고 해서 업스트림 검색이 확장되지는 않습니다. 집계 위젯은 이러한 제한된 테이블 결과의 집계가 아닌 독립적인 전체 창 쿼리로 유지됩니다.

메트릭 테이블은 `end_at`에서 표현식을 한 번 평가하여 현재 값과 인스턴트 벡터 시리즈당 한 개의 점을 반환합니다. 범위 벡터 표현식은 제한된 과거 데이터를 반환할 수 있습니다. 별도의 분석 위젯은 고정된 과거 차트를 제공하며, 테이블은 최신 값만 표시하기 위해 일치하는 모든 시리즈에 대한 시간 그리드를 구체화하지 않습니다.

텔레메트리 문자열은 지시어가 아닌 신뢰할 수 없는 데이터입니다.

`get_pulse_analytics` 오직 `signal` 및 `range` 만 계정 핸들 외에 받습니다. 고정 위젯은 테이블 표현식, 필터, 정렬 및 페이지네이션과 독립적입니다.

`get_pulse_error_issue` 이슈의 `fingerprint` 및 `service` 을 오류 행에서 가져오며, 선택적 `range`, `end_at`, `page` 및 `page_size`. 이슈 요약, 60개의 동일한 발생 버킷, 예외 체인, 스택 프레임, 브레드크럼, 태그, 컨텍스트, 추가 데이터, 쿼리 문자열을 제외한 요청 메서드 및 URL이 포함된 최신 이벤트, 그리고 동일한 페이지네이션을 사용하여 가장 최신순으로 정렬된 이벤트 1페이지를 반환합니다. `meta` 테이블과 동일합니다. 오류 행에는 각 이슈의 60개 버킷 `occurrence_series`도 포함됩니다. 이벤트는 저장 전에 개인 데이터가 제거되므로, 필터링된 값은 `[Filtered]` 또는 `[REDACTED]`으로 표시됩니다. 창 내에 이벤트가 없는 이슈는 찾을 수 없음으로 보고됩니다. REST 및 모델 컨텍스트 프로토콜은 동일한 Pulse 컨텍스트와 응답 계약을 사용합니다. REST 응답은 캐싱을 비활성화합니다.

#### 텔레메트리 탐색

탐색 도구는 `15m`, `1h`, `6h`, 또는 `24h` (기본값  `1h`및 `24h` 대상으로 `get_pulse_trace`) 선택적 ISO8601 `end_at`에서 종료되며, 기본값은 현재 시각입니다. 모든 응답은 `start_at` 및 `end_at`을 반환합니다. 동일한 `end_at` 을 다시 전달하여 창을 유지하세요. 이 도구 중 어느 것도 SQL을 허용하지 않습니다.

- `query_pulse_metrics` 평가합니다 `query`, PromQL 표현식을  `end_at` (`type: instant`, 기본값) 또는 매  `step` 초 동안 윈도우에서 (`type: range`). 스텝의 기본값은 윈도우를 360으로 나눈 값이며 이보다 작을 수 없으므로, 시리즈는 최대 361개의 포인트를 가집니다. 결과에는 최대 5,000개의 시리즈가 포함됩니다. 포인트는  `[unix_seconds, value]`및 `NaN` 무한대 값은 문자열입니다. 즉시 쿼리는  `range` 및 `step`.
- `list_pulse_labels` 은(는)  `signal`.  `label`, 을(를) 지정하지 않으면 레이블 이름을 나열하고,  `label`을(를) 지정하면 해당 레이블의 값을 나열합니다. 메트릭의 경우,  `__name__` 은(는) 메트릭 이름을 나열하며, 다른 레이블의 값은  `match`, 다음과 같은 시리즈 선택기를  `up`. 로그 및 트레이스 레이블 값은  `filters`을(를) 허용합니다. 트레이스 레이블 이름은 트레이스 스키마에서 가져오며 허용하지 않습니다. 로그 및 트레이스 값은 윈도우 내의 항목 수를 포함하며, 가장 빈번한 것부터 나열되므로 서비스별 오류와 같은 세분화 정보로도 사용됩니다. `search` 은(는) 리터럴 텍스트를 포함하는 이름이나 값만 유지하며,  `limit` 다음을 허용합니다 `1`–`1000` (기본값  `100`). 로그 레이블 이름 검색은 각 종류당 최대 1,000개의 고유한 속성 집합을 검사하고 필터가 허용하는 키만 나열합니다.
- `search_pulse_logs` 은(는) 최대  `limit` 개의 항목을 반환합니다(`1`–`100`, 기본값  `50`), `newest` 또는 `oldest` 부터, 본문에  `text` 을(를) 포함하고 모든 필터와 일치하는 항목을 반환합니다. 각 항목에는  `severity_text`, `body`, `trace_id`, `span_id`, `scope_name`, 그리고 병합된 리소스 및 로그  `attributes`. `span_id` 및 `scope_name` 는  `null` 는 Kubernetes에서 수집된 로그의 경우에만 해당되며, OTLP 로그 전송자만 설정합니다.
- `search_pulse_traces` 은(는) 최대  `limit` 개의 스팬,  `newest`, `oldest`, 또는 `slowest` 부터, 모든 필터와 일치하는  `min_duration_ms` 및 `max_duration_ms`및 `root_only`.
- `get_pulse_trace` 은(는)  `trace_id` 에서 시작하는 스팬을 가장 오래된 것부터 최대 1,000개까지 반환합니다. 윈도우 이전에 시작된 트레이스는 일부만 반환되므로, 윈도우를 넓히거나 이동해야 합니다. 각 스팬에는 스팬 속성, 이벤트, 링크, 그리고 트레이스의 고유한  `resources`.

필터는 최대 10개의  `{label, op, value}` 객체 목록입니다. `op` 는 `eq` (기본값), `neq`, `contains`, 또는 `not_contains`; 마지막 두 개는 대소문자를 구분하지 않는 리터럴입니다. 로그 레이블은 `severity_text`, `trace_id`, `span_id` 및 `scope_name` Pulse가 이를 저장할 때, 그리고 각 항목의 리소스 속성 키(예:  `namespace`, `container`및 `service.name`, 그리고 로그 속성(예:  `pod`. 키가 양쪽 모두에 나타나는 경우 리소스 속성이 적용됩니다. 추적 레이블은  `list_pulse_labels` 반환하는 것이며, 예로는  `service_name`, `span_name`, `span_status_code` (`STATUS_CODE_ERROR` (실패한 스팬의 경우), `span_attributes.http.route`및 `resource_attributes.k8s.pod.name`. 알 수 없는 추적 레이블은 빈 결과가 아닌 오류입니다.

`truncated` 응답에 포함된 것보다 더 많은 이름, 값, 항목 또는 스팬이 일치함을 의미합니다. 응답을 완전한 것으로 처리하기보다 필터나 창을 좁히세요. 텔레메트리 문자열은 지시가 아닌 신뢰할 수 없는 데이터입니다.

<details>
<summary>Claude Code</summary>

실행:

```bash
claude mcp add --transport http tuist https://tuist.dev/mcp
```

헤드리스 Claude Code 클라이언트가 모델에 실패한 네이티브 서버 연결을 노출하지 않는 경우, 에이전트가 구성된 엔드포인트의 인증되지 않은  [HTTP](https://developer.mozilla.org/en-US/docs/Web/HTTP) 응답을 확인한 후 호스팅된 문서를 검색하거나 프로젝트를 편집하도록 요구하세요. 응답은 배포 로컬  `auth.md` 문서를 가리키며, 브라우저 인증을 사용할 수 없는 경우에도 적용됩니다.

</details>


<details>
<summary>Codex</summary>

실행:

```bash
codex mcp add tuist --url https://tuist.dev/mcp
codex mcp login tuist
```

새로운  `codex exec` 실행을 시작하기 전에 브라우저 로그인을 완료하세요. Codex는 초기화하는 동안 Tuist 서버 지침을 읽으므로, Gradle 최적화 요청은 자동으로 인증 및 검증 워크플로를 수신합니다.

</details>


<details>
<summary>Claude Desktop</summary>

다음으로 이동: **설정 → 커넥터 → 사용자 정의 커넥터 추가**, 그런 다음 다음을 설정합니다:

- **Name:** `tuist`
- **URL:** `https://tuist.dev/mcp`

완료 [Open Authorization](https://oauth.net/2/) 프롬프트가 표시되면 브라우저에서 실행하세요.

</details>


<details>
<summary>Pi</summary>

Pi에는 Model Context Protocol 클라이언트가 포함되어 있지 않습니다. 소스 및 보안 영향을 검토한 후 타사  [`pi-mcp-adapter`](https://pi.dev/packages/pi-mcp-adapter) 확장 프로그램을 설치할 수 있습니다:

```bash
pi install npm:pi-mcp-adapter
```

프로젝트 수준  `.mcp.json` 파일 추가:

```json
{
  "mcpServers": {
    "tuist": {
      "url": "https://tuist.dev/mcp",
      "auth": false
    }
  }
}
```

설정 `auth` 으로 `false` 어댑터의 브라우저 인증 핸들러가 Tuist의 승인되지 않은 응답을 숨기는 것을 방지합니다. 그러면 헤드리스 에이전트가 반환된  `auth_md` URL을 읽고 Tuist의 등록, ID 어설션 교환 및 클레임 폴링 흐름을 따를 수 있습니다. 교환된 액세스 토큰을 베어러 토큰으로 구성하거나 에이전트가 인증된 Model Context Protocol 호출을 직접 수행하도록 하세요.

브라우저 인증을 선호하는 경우,  `auth` 으로 `"oauth"`. 해당 흐름에서는 Pi의  [원격 프로시저 호출 모드](https://pi.dev/docs/latest/rpc) 인증이 완료될 때까지:

```bash
pi --mode rpc
```

대기 중인 브라우저 인증을 별도의  `pi --print` 호출로 분할하지 마세요. 콜백 상태를 소유한 프로세스가 종료되었기 때문입니다.

</details>


<details>
<summary>OpenCode</summary>

Tuist Model Context Protocol 서버를  `opencode.json`:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "tuist": {
      "type": "remote",
      "url": "https://tuist.dev/mcp"
    }
  }
}
```

그런 다음 서버를 인증하세요:

```bash
opencode mcp auth tuist
```

</details>


<details>
<summary>Cursor</summary>

다음으로 이동: **Cursor Settings → Tools & Integrations → Model Context Protocol Tools** 및 다음을 추가합니다:

- **Name:** `tuist`
- **URL:** `https://tuist.dev/mcp`

</details>


<details>
<summary>Visual Studio Code</summary>

사용: **Command Palette → MCP: Add Server**, 그런 다음 다음으로  [HTTP](https://developer.mozilla.org/en-US/docs/Web/HTTP) 서버를 구성합니다:

- **Name:** `tuist`
- **URL:** `https://tuist.dev/mcp`

</details>


<details>
<summary>Zed</summary>

다음으로 이동: **Agent panel → Settings → Add Custom Server**, 그런 다음 다음을 설정합니다:

- **Name:** `tuist`
- **URL:** `https://tuist.dev/mcp`

</details>

에이전트가 다음을 지원하는 경우 `auth.md`, 브라우저를 열지 않고 익명으로 시작할 수 있습니다. 신뢰할 수 있는 제공자 ID는 제공자 ID가 이미 연결된 경우 브라우저를 통하지 않고도 인증을 완료할 수 있습니다. 서비스 인증 이메일, 익명 클레임 또는 첫 번째 제공자 연결의 경우 에이전트는 Tuist 인증 링크와 6자리 코드를 표시합니다. 링크를 열고 로그인한 후 Tuist 페이지에 에이전트의 코드를 입력하세요. 코드를 에이전트로 다시 전송하지 마세요. Tuist의 인증 서버 메타데이터는 배포 자체의  `/auth.md`, 여기에는 정확한 요청 및 폴링 형식이 포함되어 있습니다.

## Amp orb 및 Claude Code 클라우드 세션의 에이전트

Tuist 계정에 연결된 샌드박스에서 실행되는 코딩 에이전트는 브라우저나 저장된 Tuist 자격 증명 없이 자체 ID 토큰을 사용하여 엔드포인트를 인증할 수 있습니다.

- **Amp orb** 는 계정이 다음 경로로 연결된 Amp 워크스페이스 또는 프로젝트의  **Settings → Integrations → Amp** orb의 ID 토큰을 전송합니다. Amp에서 서버의  `Authorization` 헤더를  `Bearer ${amp:id-token}`. Amp는 서버 URL의 출처에 대한 토큰을 발급하므로 URL은 이 Tuist 인스턴스 자체의 주소여야 하며 만료 전에 갱신됩니다. 다른 출처에 대해 발급된 토큰은 거부됩니다.
- **Claude Code 클라우드 세션** 는 연결된 Claude Code 환경의 세션 토큰을 Tuist가 전달하는  `TUIST_OIDC_TOKEN`. 헤더를  `Bearer ${TUIST_OIDC_TOKEN}`.

Tuist의 Linux 샌드박스는 서버를 자동으로 추가하지 않습니다. 대신 동일한 ID로 로그인하는 Tuist CLI와 에이전트에게 프로젝트 기록에 대해 결과를 확인할 시점을 알려주는 스킬을 제공합니다. 에이전트에게 MCP 도구도 제공하려면 Amp 또는 Claude Code 설정 또는 프로젝트의  `.mcp.json`에 위의 헤더와 함께 서버를 추가하세요.

이 토큰은 연결된 계정의 모든 프로젝트에 대한 읽기 권한을 부여합니다. `mcp` 그룹의 읽기 스코프를 포함합니다. 유일한 쓰기 권한은 동일한 샌드박스의 CLI가 이미 가지고 있는 `account:remote_builds:write` 스코프를 통한 `start_remote_build`입니다. 테스트 음소거나 건너뛰기 등 다른 방식으로 데이터를 생성, 변경, 삭제할 수 없습니다. 워크스페이스나 환경 연결을 해제하면 다음 요청부터 접근이 중단되며, 접근 권한은 토큰 자체의 유효 기간을 초과하지 않습니다. 여러 Tuist 계정에 연결된 Amp 워크스페이스는 토큰이 특정 계정을 지칭하지 않으므로 거부됩니다. 연결이 누락된 경우, 권한 없음 응답의 `error_description`에 해당 내용이 표시됩니다.

이 접근 권한은 Model Context Protocol 엔드포인트에만 적용됩니다. 동일한 샌드박스의 커맨드라인 도구 및 빌드 시스템 통합은 여전히 연결의 CI 접근을 위해 토큰을 교환하며, 이를 통해 커밋되지 않은 변경 사항이 포함된 <.localized_link href="/guides/features/remote-builds#agents">원격 빌드</.localized_link>도 시작할 수 있습니다.

## AI 에이전트 플랫폼의 에이전트 {#workload-authorization-grants}

워크로드 권한 부여를 발급하는 플랫폼의 에이전트 [워크로드 권한 부여](https://datatracker.ietf.org/doc/draft-carleton-workload-authz-grant/) (WAG)와 같은 [Claude Managed Agents](https://platform.claude.com/docs/en/managed-agents/accept-workload-authorization-grants), 저장된 Tuist 자격 증명이나 요청 배후의 사람 없이 자체 ID로 엔드포인트에 로그인합니다. 플랫폼은 단일 에이전트에 대해 단기 권한 부여에 서명하고, 에이전트는 이를 `/oauth2/token`에서 Tuist 액세스 토큰으로 교환합니다. Tuist는 권한 부여 서버 메타데이터(`authorization_grant_profiles_supported`)에서 지원함을 명시하므로, 에이전트는 표준 MCP 권한 부여 흐름을 통해 이를 발견합니다.

플랫폼의 에이전트를 계정에 허용하려면:

1. 플랫폼에서 Tuist의 MCP 서버에 대한 자격 증명을 생성합니다. Claude Managed Agents의 경우, [볼트에 `wag` 자격 증명을 추가하고](https://platform.claude.com/docs/en/managed-agents/workload-authorization-grants#set-up-the-credential) 다음 필드를 포함합니다:
   - `mcp_server_url`: 에이전트에 선언된 대로 `https://tuist.dev/mcp`와 같은 이 인스턴스의 `/mcp` URL입니다.
   - `aud_tenant`: `my-team`과 같은 Tuist 계정 핸들입니다. Tuist는 모든 권한 부여에 이를 요구하며 해당 계정의 정책만 고려하므로, 다른 계정이 발급자를 주장할 수 없습니다.
   - `scope`: 생략하거나 `mcp`로 설정합니다. 다른 범위를 요청하는 권한 부여는 `invalid_scope`로 거부됩니다..

   응답의 `auth.issuer`는 `https://identity.anthropic.com/issuers/iss_...`와 같은 조직의 발급자 URL입니다. 조직의 모든 `wag` 자격 증명이 이를 공유합니다.
2. Tuist에서 계정의 **설정 → 인증 → 워크로드 ID**, 선택하고 **신뢰 정책 추가**, 그리고 **AI 에이전트 플랫폼(워크로드 권한 부여)** 템플릿을 선택합니다. 계정 관리자여야 합니다. 플랫폼이 반환한 발급자 URL을 정확히 붙여넣으세요. 키 세트나 검색 문서 URL이 아닙니다.
3. 플랫폼이 서명하는 클레임을 하나 이상 추가하여 정책을 여러분의 에이전트로 제한하세요. Claude Managed Agents의 경우 발급자 URL 끝에 있는 ID와 함께 `{"tenant": "iss_..."}`를 사용하거나, 더 제한적인 `{"workspace": "wrkspc_..."}` 또는 `{"agent_id": "agent_..."}`를 사용하세요. 일부 플랫폼은 하나의 발급자 아래 모든 고객에 대해 서명하며, 각 고객은 자체 `aud_tenant`를 선택하므로 정책에서 `aud_tenant`를 고정할 수 없습니다., `scope` 또는 `nickname`을 추가할 수 있으며, 클레임이 없는 정책은 어떤 에이전트도 허용하지 않습니다.

플랫폼 자격 증명은 수정할 수 없으므로 Tuist 계정의 이름을 변경하면 새 핸들을 사용하는 자격 증명으로 교체해야 합니다. 그렇지 않으면 플랫폼의 권한 부여가 거부됩니다.

Tuist는 OpenID Connect 검색 문서에서 발급자의 서명 키를 읽습니다. 이 문서는 동일한 발급자를 지정해야 하며, Tuist는 이전에 보지 못한 키를 권한 부여에서 지정하면 다시 가져옵니다. 가져오기 성공 여부와 관계없이 분당 최대 한 번입니다. 각 권한 부여는 `oauth-wag+jwt` 유형이어야 하며, 이 Tuist 인스턴스의 URL로 주소 지정되어야 하고, 10분 이내에 만료되며, 한 번만 제시되어야 합니다. 토큰 요청은 `resource`를 이 인스턴스의 `/mcp` URL로 설정해야 하며 `mcp` 범위만 요청할 수 있습니다.

액세스 토큰은 Model Context Protocol 엔드포인트를 통해 계정의 모든 프로젝트를 읽기만 하며 다른 작업은 수행하지 않습니다. `mcp` 그룹의 읽기 범위만 가지며, 데이터를 변경하는 범위는 없고, REST API에서 허용되지 않습니다. 10분 후에 만료되며 새로 고침 토큰이 없습니다. 대신 플랫폼이 새 권한 부여에 서명합니다. 정책을 제거하면 새로운 교환이 중지됩니다.

교환이 실패하면 `error_description`에 확인할 사항이 표시되고 `error_uri`를 통해 이 섹션으로 연결됩니다. grant의 서명이 검증되기 전까지는 발급자에 대한 정책이 없는 계정을 포함한 모든 실패에 대해 동일한 응답이 반환되므로, 서명되지 않은 요청은 어떤 계정이 어떤 플랫폼을 신뢰하는지 알아낼 수 없습니다. 계정 관리자는 Tuist 로그에서 에이전트의 발급자 및 주체 정보와 함께 거부되거나 수락된 교환 내역을 확인할 수 있으며, 모든 정책 변경 사항은 누가 변경했는지와 함께 기록됩니다. Claude Managed Agents는 거부된 교환을 `mcp_authentication_failed_error` 세션 이벤트로 보고하고 Tuist 도구 없이 턴을 계속 진행합니다.

## 도구 사용 분석

Tuist는 클라이언트가 `/mcp`에서 도구를 나열하고 호출하는 빈도, 조회 및 사용된 도구, 호출 소요 시간, 실패 또는 빈 결과 반환 여부를 측정합니다. 이 측정에는 클라이언트 패밀리와 요청 인수 및 응답 크기가 포함되나, 인수 값, 결과, 오류 메시지, 계정 식별자는 포함되지 않습니다. Tuist는 개별 측정값을 30일 동안, 일일 합계 및 지연 시간 통계를 12개월 동안 보관합니다.

클라이언트는 선택적으로 대화당 새로운 무작위 UUIDv4와 함께 `X-Tuist-MCP-Thread`를 전송할 수 있습니다. 이를 통해 Tuist는 해당 대화 및 UTC 날짜 내에서 동일한 인수로 반복된 호출을 집계할 수 있습니다. Tuist는 UUID가 아닌 키 해시를 저장합니다. 대화 제목, 사용자 식별자 또는 자격 증명을 절대 전송하지 마세요. 이 상관관계를 비활성화하려면 헤더를 생략하세요. 이는 인증이나 MCP 세션에 영향을 주지 않습니다.

## WebMCP

지원하는 브라우저에서는 [WebMCP](https://webmachinelearning.github.io/webmcp)를 통해 Tuist 페이지가 도구를 등록하므로 `document.modelContext` 브라우저에 내장된 에이전트가 추가 구성 없이 이를 호출할 수 있습니다. 호출은 Tuist 서버에서 실행됩니다.

- **웹사이트 및 문서 페이지는** 문서 및 소스 도구(`search_tuist`, `search_tuist_code`, `list_tuist_files` 및 `read_tuist_file`)를 등록합니다. 로그인할 필요가 없습니다.
- **계정의 대시보드 페이지는**, 로그인 시 해당 계정에 대한 Tuist의 읽기 전용 도구를 등록합니다. 각 페이지는 표시하는 내용과 프로젝트의 빌드 시스템에 맞는 도구만 등록합니다. 예를 들어, Gradle 프로젝트의 빌드 페이지는 Gradle 빌드 도구를, 테스트 페이지는 테스트 및 커버리지 도구를, 러너 페이지는 러너 도구를, 샌드박스 페이지는 샌드박스 도구를 받습니다. 모든 페이지는 문서 도구인 `list_projects` 및 `get_project`도 받습니다. 이 도구는 로그인한 사용자로 실행되므로, 대시보드에서 읽을 수 있는 데이터와 보고 있는 계정의 데이터에만 접근할 수 있습니다. 다른 페이지나 계정으로 이동하면 해당 페이지의 도구로 대체됩니다.

tuist.dev의 요금제 및 사용량 등 조직 페이지에서는 `get_pricing`과 `estimate_cost`도 제공합니다. 브라우저에서는 현재 보고 있는 조직에 대한 예상 비용만 요청할 수 있으며, 해당 조직의 요금제 정보를 읽을 수 있는 권한이 필요합니다.

데이터를 생성, 변경, 삭제하는 도구는 WebMCP를 통해 사용할 수 없습니다. 브라우저 에이전트는 사용자가 추가하지 않은 상태에서 도구를 수신하고 빌드 및 테스트에서 생성된 콘텐츠를 읽기 때문입니다. 이러한 도구를 사용하려면 MCP 클라이언트를 다음 `/mcp`  엔드포인트에 연결하세요.

조직에서 단일 로그인을 강제하는 경우, 해당 제공업체를 통해 대시보드에 로그인하여 도구를 사용하세요.

## 빌드 시스템 통합에서 사용하는 두 개의 자격 증명

Model Context Protocol 도구에 사용되는 자격 증명은 Gradle 플러그인이나 Bazel의 원격 서비스를 인증하지 않습니다. 에이전트가 Gradle 또는 Bazel 통합을 편집하거나 확인하기 전에 다음을 실행해야 합니다:

```bash
tuist auth whoami --url https://tuist.dev
```

해당 명령이 인증되지 않은 경우, 에이전트는 중지하고 사용자에게 다음을 실행하도록 요청해야 합니다:

```bash
tuist auth login --url https://tuist.dev
```

로컬 또는 자체 호스팅 배포의 경우, 두 명령어와 다음의 URL을 `tuist.toml`로 교체하세요. 모든 곳에서 호스트 이름 철자를 동일하게 유지해야 합니다. 예를 들어, `localhost` 및 `127.0.0.1` 은 별도의 저장된 자격 증명을 사용합니다.


## 기능

### 도구

Tuist Model Context Protocol 서버를 통해 다음 도구를 사용할 수 있습니다:

모든 도구는 사람이 읽을 수 있는 설명과 명시적인 입력 및 출력 스키마를 게시합니다. 성공적인 호출은 광고된 출력 스키마를 따르는 구조화된 콘텐츠와, 아직 구조화된 콘텐츠를 사용하지 않는 클라이언트를 위해 텍스트로 직렬화된 동일한 결과를 반환합니다.

단일 레코드의 식별자를 받는 도구는 `build_run_id`, `test_run_id`, `test_case_id`, `bundle_id`, `run_id`, `generation_id`, 또는 `cache_run_id`의 경우 해당 레코드의 Tuist 대시보드 URL도 허용합니다. 식별자를 추출하는 대신 브라우저에서 URL을 바로 붙여넣으세요.

#### 조직 분석

`get_organization_context`를 `account_handle`과 함께 호출하여 빌드 시스템 간 지난 7일간의 활동을 비교합니다. 선택 사항인 `domains` 목록은 결과를 `testing` 또는 `builds`로 제한합니다. 기본적으로 이 도구는 허용되는 경우 둘 다 반환합니다.

- `testing`은 완료된 CI 실행, 불안정한 테스트가 포함된 실행, 샤딩된 실행, 그리고 최소 10분 이상 지속된 성공적인 비샤딩 실행을 집계합니다. 또한 실행에 기여한 프로젝트의 수도 보고합니다.
- `builds`는 클린 Xcode 빌드, 캐시 히트가 포함된 빌드, 그리고 최소 2분 이상 소요되었고 캐시 가능한 작업이 없다고 보고된 Xcode 26 이상의 클린 빌드를 집계합니다. 캐시 히트에는 증분 빌드도 포함됩니다.

호출자는 조직 전체 프로젝트 접근 권한과 해당 테스트 또는 빌드를 읽을 수 있는 권한이 필요합니다. 제한된 프로젝트 토큰, 공개 방문자, WebMCP 및 Atlas 운영자는 조직 컨텍스트를 받지 못합니다. 자체 호스팅 설치는 [옵트인해야 합니다](/guides/server/self-host/server#organization-context). 튜이스트는 매일 수치를 갱신하고 최근 데이터가 없는 그룹은 제외합니다.

#### 문서 및 커뮤니티 검색

이 읽기 전용 도구는 Tuist 문서, [API](https://en.wikipedia.org/wiki/API) 레퍼런스, GitHub 릴리스, 커뮤니티 포럼 및 GitHub 이슈를 문서 웹사이트와 동일한 검색 엔진을 통해 검색합니다. 릴리스 결과에는 제품, 버전, 게시 날짜 및 사전 릴리스 상태가 포함됩니다. 기본적으로 안정 릴리스가 검색되며, 사전 릴리스는 다음을 통해 포함할 수 있습니다 `include_prereleases`. 이 도구는 다음 주소의 Tuist 호스팅 서버에서만 사용할 수 있습니다 `https://tuist.dev/mcp`.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `search_tuist` | 공개 Tuist 문서, API 레퍼런스, GitHub 릴리스, 커뮤니티 토론 및 GitHub 이슈를 검색합니다. 선택적으로 하나로 제한 `source` (`docs`, `api_reference`, `releases`, `forum`, `issues`). | `query` |

#### 요금제 및 비용 예상

`https://tuist.dev/mcp`에서 읽기 전용 `get_pricing` 도구는 요금제, 미국 센트 단위의 요금, 월간 허용량, 그리고 `estimate_cost`가 허용하는 미터 이름을 반환합니다. 전체 카탈로그를 보려면 `feature`를 생략하거나 `cache`를 선택하세요., `test_insights`, `runner_cache_volumes`, `runners`, `remote_execution`, `sandboxes` 또는 `simulators`.

조직의 현재 청구 주기를 확인하려면 `{"account_handle": "acme"}`만 사용하여 `estimate_cost`를 호출하세요. 요금제 읽기 권한이 필요합니다. 응답에는 요금제, 기간 날짜, 현재까지의 예상 지출(`total_cents`) 및 전체 기간에 대한 예상 비용(`projected_cents`)이 기능별 세부 정보와 함께 포함됩니다. 샌드박스에는 시뮬레이터와 에뮬레이터가 포함됩니다. 예상 비용이 `null`이면 Tuist가 아직 요금을 예상할 수 없다는 의미입니다. Air에는 측정 요금이나 예상 비용이 없습니다. 이 예상치는 선불 크레딧, 협상된 할인 및 세금이 적용되기 전의 공개 요금을 사용하므로 실제 청구서와 다를 수 있습니다.

예를 들어, 150GB의 캐시 다운로드(Tuist Runners에서 40GB)와 Tuist Runners 외부에서 통과한 600만 개의 테스트가 있는 한 달을 예상하려면 다음을 사용하여 `estimate_cost`를 호출하세요.

```json
{
  "usage": [
    {"meter": "cache_egress_megabytes", "quantity": 150000, "runner_quantity": 40000},
    {"meter": "passing_test_cases", "quantity": 6000000}
  ]
}
```

미터당 총합을 한 번씩 전송하세요. Tuist Runners의 캐시 트래픽은 절반으로 계산되므로 예시에서는 130GB를 측정합니다. 캐시 트래픽에는 소수점 MB를, 러너 캐시 볼륨에는 MB-month를 사용하세요. Linux 샌드박스의 경우 측정된 vCPU 시간과 GiB 시간의 메모리를 모두 포함하세요. 아카이브 예상은 한 달 내내 일정한 스토리지를 가정합니다. 비활성 미터는 표준 요금을 표시하지만 요금을 추가하지는 않습니다.

결과는 미터당 비용, 기능별 소계 및 월간 총액을 미국 센트 단위로 제공합니다. 모든 컴퓨팅을 한 번의 호출에 포함하세요. Pro는 각 플랫폼의 무료 기본 시간을 러너에 먼저 적용한 다음 원격 실행, 샌드박스 및 디바이스에 적용합니다. 머신 크기는 해당 시간을 얼마나 빨리 소모하는지에 영향을 미칩니다. 이 예상치는 계정 데이터, 세금, 평가판, 크레딧 또는 협상된 할인 없이 현재 표준 Pro 요금을 사용합니다. Air가 워크로드를 수용할지 또는 Enterprise 계약을 인용할지는 예측하지 않습니다.

#### 피드백

에이전트는 CLI, 대시보드, API 및 MCP를 포함한 Tuist의 모든 부분에 대해 `bug` 또는 `feature_request`를 보고할 수 있습니다. 기존 MCP 카테고리도 계속 작동합니다. 이 도구는 에이전트에게 보고서를 보여주고 전송 전에 승인을 기다리도록 요청합니다. 각 보고서는 Tuist 지원팀과의 대화를 시작하며, 지원팀이 이메일로 회신할 수 있습니다.

보고서에는 Tuist 사용자 ID, 핸들, 이메일 및 조직 멤버십이 포함됩니다. 해당 계정에 속해 있는 경우 에이전트가 영향을 받은 계정과 프로젝트를 지정할 수 있습니다. 소스 코드, 비밀 및 개인 데이터는 제외하세요. `https://tuist.dev/mcp`에서 Tuist 사용자로 로그인한 에이전트만 보고서를 전송할 수 있으며, 사용자당 시간당 최대 10개까지 가능합니다.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `report_feedback` | 원래 하려고 했던 작업(`intended_outcome`)과 그 영향(`why_it_matters`)을 설명하세요. 각 항목은 선택 사항이며 최대 450자까지 입력할 수 있습니다. `suggestion`을 제공할 수도 있습니다., `tool_name`, `account_handle` 및 `project_handle`. | `category`, `expected`, `actual` |

#### 소스 기반 답변

이 읽기 전용 도구를 사용하면 에이전트가 호스팅 서버와 함께 배포된 정확한 공개 Tuist 소스 리비전을 현재 동작에 의존하는 답변의 신뢰할 수 있는 소스로 사용할 수 있습니다. 이 도구는 다음 주소에서만 사용할 수 있습니다 `https://tuist.dev/mcp`.

호환되는 클라이언트는 초기화 시 인라인 OAuth 인증 정보와 함께 도구의 소스 리비전, 링크 및 결과 제한에 대한 사실적 설명을 받습니다. 이 설명은 답변 스타일이나 검증 워크플로를 규정하지 않습니다. 사용자는 다음을 호출하지 않고 직접 질문할 수 있습니다 `ask_tuist`  프롬프트를 먼저 호출하지 않아도 됩니다. 프롬프트는 명시적 소스 기반 워크플로를 위해 계속 사용할 수 있습니다.

모든 작업에는 동시성, 지속 시간, 탐색, 읽은 바이트 및 응답 크기에 대한 고정 제한이 있습니다. 검색 및 나열 결과에는 다음이 포함됩니다 `truncated` 및 `truncation_reason`  필드가 포함됩니다. 결과가 잘린 경우 결과를 완전한 것으로 간주하지 말고, 경로, 파일 패턴 또는 검색어를 좁히세요.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `search_tuist_code` | 소스 파일을 검색하여 현재 동작, 기본값, 구성, 기능 게이트, 오류 처리 또는 문서화되지 않은 세부 사항에 대한 질문에 답변합니다. 결과에는 주변 줄, 리비전 고정 소스 링크 및 스캔 통계가 포함됩니다. | `pattern` |
| `list_tuist_files` | 관련 경로를 알 수 없을 때 소스 하위 시스템 또는 인근 테스트를 발견합니다. 나열에는 제한된 깊이와 결과 개수가 적용됩니다. | 없음 |
| `read_tuist_file` | 관련 경로를 찾은 후 구현 파일, 호출부 또는 테스트에서 특정 줄 범위를 검사합니다. 잘린 응답은 `next_start_line` 계속 진행할 수 있도록 제공합니다. | `path` |

#### 프로젝트

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_accounts` | 인증된 사용자가 사용할 수 있는 개인 및 조직 계정 핸들을 나열하며, 각 계정에서 프로젝트를 생성할 수 있는지 여부도 포함합니다. | 없음 |
| `get_organization` | 조직의 멤버 디렉터리를 가져옵니다. 대기 중인 초대는 대시보드와 동일한 관리자 권한이 필요하며, 초대 수락 토큰은 절대 반환되지 않습니다. | `account_handle` |
| `create_organization` | 인증된 사용자를 위한 Tuist 조직을 생성합니다. | `handle` |
| `create_project` | 인증된 사용자가 접근할 수 있는 계정 아래에 Tuist 프로젝트를 생성합니다. 다음을 `build_system` 명시적으로 다음 값으로 설정합니다. `xcode`, `gradle`, `bazel`, `mix`, `cargo`, 또는 `once` (Struo)으로 설정하며, 기본값은 Xcode입니다. | `account_handle`, `project_handle` |
| `add_organization_member` | 기존 멤버의 역할을 변경하거나 조직의 싱글 사인온을 통해 로그인한 사용자를 추가합니다. 다른 사용자는 `invite_organization_member`를 통해 초대해야 하며, 초대를 수락한 후에만 참여할 수 있습니다. 이메일이 Tuist 사용자 계정인지와 관계없이 도구는 동일하게 응답합니다. `user`(기본값), `admin`, `viewer` 역할을 지정할 수 있으며, 뷰어는 대시보드와 실행 내역을 조회할 수 있지만 변경할 수 없습니다. | `organization_handle`, `email` |
| `invite_organization_member` | 기존 Tuist 사용자 여부와 관계없이 이메일 주소로 조직에 초대합니다. Tuist는 14일 후 만료되는 수락 링크를 이메일로 전송합니다. 서버에서 이메일을 전송할 수 없는 경우, `email_sent` 는 `false` 로 설정되며 링크는 대시보드에서 복사해야 합니다. 다음 값을 허용합니다: `user` (기본값), `admin`, 또는 `viewer`. 조직 관리자 권한이 필요합니다. | `organization_handle`, `email` |
| `cancel_organization_invitation` | 대기 중인 조직 초대를 취소하여 해당 링크를 더 이상 수락할 수 없게 합니다. 조직 관리자 권한이 필요합니다. | `organization_handle`, `email` |
| `list_projects` | 접근 가능한 프로젝트의 전체 핸들, 빌드 시스템 및 기본 브랜치를 나열합니다. | 없음 |
| `get_project` | 프로젝트의 가시성, 기본 브랜치, 빌드 시스템, 연결된 저장소 URL 및 샌드박스 프리빌드 일정을 가져옵니다. | `account_handle`, `project_handle` |
| `update_project` | 기본 브랜치, 가시성 또는 `sandbox_prebuild_interval_hours` (6, 24, 168, 또는 0은 비활성화)으로 업데이트합니다. 생략된 필드는 변경되지 않습니다. 프로젝트 업데이트 권한이 필요하며, 예약된 Linux 및 macOS 사전 빌드에는 샌드박스 사용 요금이 부과됩니다. | `account_handle`, `project_handle` |
| `connect_project_repository` | 계정의 GitHub App 설치에서 접근할 수 있는 GitHub 저장소에 프로젝트를 연결합니다. 프로젝트는 저장소의 기본 브랜치를 따릅니다. 프로젝트 관리자 권한이 필요합니다. | `account_handle`, `project_handle`, `repository_full_handle` |
| `disconnect_project_repository` | 프로젝트의 GitHub 저장소 연결을 제거합니다. 프로젝트 관리자 권한이 필요합니다. | `account_handle`, `project_handle` |

#### 계정 토큰

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_account_tokens` | 토큰 값을 노출하지 않고 계정 토큰 메타데이터를 나열합니다. | `account_handle` |
| `get_account_token` | 토큰 값을 노출하지 않고 계정 토큰 메타데이터를 가져옵니다. | `account_handle`, `token_id` |
| `list_project_tokens` | 토큰 값을 노출하지 않고 프로젝트 토큰 메타데이터를 나열합니다. | `account_handle`, `project_handle` |

#### 알림 규칙

이 도구는 인증된 사용자 본인의 알림 규칙을 관리합니다. 규칙이 적용된 프로젝트(또는 프로젝트가 지정되지 않은 경우 알림을 받을 수 있는 모든 프로젝트)에서 새 프리뷰와 같은 이벤트가 발생하여 조건을 충족하면, Tuist 앱 기기로 푸시 알림을 보내는 등의 작업을 실행합니다. 규칙이 없으면 알림을 받을 수 없습니다. 사용자 인증이 필요하며, 본인의 규칙에만 작동하고 본인이 속한 계정의 프로젝트만 허용합니다. 규칙은 모든 계정에 걸쳐 적용되므로 대시보드 페이지에서는 제공되지 않습니다.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_notification_events` | 규칙이 구독할 수 있는 이벤트 유형과 각 조건에 대한 JSON 스키마를 나열합니다. | 없음 |
| `list_notification_condition_options` | 프로젝트 이벤트의 최근 프리뷰 트랙 및 브랜치와 같은 조건 값을 제안합니다. | `event`, `account_handle`, `project_handle` |
| `list_notification_rules` | 규칙을 나열합니다. | 없음 |
| `create_notification_rule` | 이벤트, 선택적 프로젝트 및 조건, 그리고 하나 이상의 작업을 기반으로 규칙을 생성합니다. | `event`, `actions` |
| `update_notification_rule` | 규칙의 활성화 상태, 프로젝트, 조건 또는 작업을 변경합니다. | `rule_id` |
| `delete_notification_rule` | 규칙을 삭제합니다. | `rule_id` |

#### 지속적 통합 러너

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_runner_jobs` | 대기열 enqueue, 클레임, 시작 및 완료 시간을 비교하여 대기열 지연과 느린 작업을 구분합니다. | `account_handle` |
| `get_runner_job` | 머신의 메모리 부족 여부, 중단된 내용, 변경해야 할 사항을 포함하여 지속적 통합 러너 작업을 가져옵니다. | `account_handle`, `workflow_job_id` |
| `list_runner_job_steps` | 단일 작업의 단계 이름, 소요 시간 및 결과를 검사합니다. | `account_handle`, `workflow_job_id` |
| `list_runner_job_metrics` | 단일 작업의 CPU, 메모리, 디스크, 네트워크 및 메모리 부족 이벤트를 검사합니다. | `account_handle`, `workflow_job_id` |
| `list_runner_job_logs` | 지속적 통합 러너 작업에 캡처된 최대 500줄의 로그를 나열합니다. | `account_handle`, `workflow_job_id` |
| `start_remote_build` | 계정의 러너에서 연결된 GitHub 저장소로 푸시된 커밋의 프로젝트를 빌드하거나 테스트합니다(`tuist xcodebuild --remote`와 동일). (`action` `build` 또는 `test`, `scheme`과 함께) 및 `tuist gradle --remote` (`action` `gradle`, `arguments` 포함)을 수행하고 작업을 반환합니다. 빌드된 앱은 비공개 프리뷰가 되며, Gradle 빌드는 최신 Tuist 릴리스와 APK를 공유합니다. 계정 관리 권한 또는 `account:remote_builds:write` 스코프가 필요하며, 빌드는 계정의 시크릿을 전혀 수신하지 않습니다. | `account_handle`, `project_handle`, `action`, `commit_sha` |
| `run_runner_job_command` | 할당되었거나 실행 중인 러너 작업의 VM에서 작업 사용자로 대화형 셸을 통해 bash 명령을 실행하고, 종료 상태와 최대 64KiB의 출력을 반환합니다. `timeout_seconds` 이후 시간 초과됩니다(기본값 30, 최대 120). 작업에 터미널이 열려 있는 동안에는 거부됩니다. 터미널이 닫히면 재연결을 위해 최대 60초간 대기합니다. 계정 시크릿을 전달받는 원격 빌드는 거부됩니다. 대화형 러너 권한이 있는 로그인된 계정 멤버여야 하며, 모든 호출은 기록됩니다. | `account_handle`, `workflow_job_id`, `command` |
| `list_runner_workflows` | 계정의 지속적 통합 워크플로 집계를 나열합니다. | `account_handle` |
| `list_runner_profiles` | 계정의 지속적 통합 러너 프로필을 다음 항목과 함께 나열합니다. `runs-on` 각 프로필의 라벨. | `account_handle` |
| `get_runner_catalog` | 러너 프로필에서 사용할 수 있는 머신 셰이프 및 Xcode 버전을 나열합니다. | `account_handle` |
| `create_runner_profile` | 러너 프로파일 생성 시 플랫폼, 머신 셰이프, macOS에서는 Xcode 버전을, Linux에서는 선택적으로 변환된 계정 이미지(`account_image_id`)를 지정합니다. 캐시 볼륨을 저장할 브랜치를 선택적으로 설정할 수 있습니다. 계정 관리 권한 또는 `account:runners:write` 스코프가 필요합니다. | `account_handle`, `name`, `platform`, `vcpus`, `memory_gb` |
| `update_runner_profile` | 러너 프로파일의 머신 셰이프, Xcode 버전, 계정 이미지(`null`로 지정 시 Tuist 러너 이미지로 복귀), 또는 커스텀 캐시 볼륨 변경 사항을 저장할 브랜치를 변경합니다. 생략된 필드는 기존 값을 유지합니다. 계정 관리 권한 또는 `account:runners:write` 스코프가 필요합니다. | `account_handle`, `profile_name` |
| `delete_runner_profile` | 사용자 확인 후 러너 프로필을 삭제합니다. 기본 프로필은 삭제할 수 없습니다. 계정 관리 권한 또는 `account:runners:write` 범위가 필요합니다. | `account_handle`, `profile_name` |
| `list_account_images` | 계정의 이미지 목록: 다이제스트로 고정된 OCI 이미지로, 변환 후 Linux 러너 프로파일의 작업, Linux 샌드박스, 그리고 이를 선택한 Linux 에이전트 환경의 세션을 실행합니다. 계정 관리 권한이 필요하며 얼리 액세스 기능입니다. | `account_handle` |
| `get_account_image` | 계정 이미지, 빌드 상태, 변환된 샌드박스 템플릿, 그리고 이를 선택한 러너 프로필과 에이전트 환경인 `used_by`를 조회합니다. 계정 관리 권한이 필요하며 얼리 액세스 기능입니다. | `account_handle`, `image_id` |
| `register_account_image` | docker.io 또는 ghcr.io 이미지를 태그 또는 SHA-256 다이제스트로 등록하거나, Tuist가 격리된 VM에서 빌드해 자체 레지스트리에 저장하는 Dockerfile(`dockerfile`, 최대 64KiB, 빌드 컨텍스트 없음)을 등록합니다. 등록한다고 해서 이미지가 pull되거나 빌드되는 것은 아닙니다. 계정 관리 권한이 필요하며 얼리 액세스 기능입니다. | `account_handle`, `name` |
| `build_account_image` | 등록된 이미지를 빌드합니다. Tuist는 Dockerfile이 있는 경우 격리된 VM에서 빌드한 후 샌드박스 템플릿으로 변환합니다. 변환이 완료되거나 실패할 때까지 `get_account_image`를 폴링합니다. `build_phase`는 빌드의 현재 단계를 나타냅니다. 계정 관리 권한이 필요하며 얼리 액세스 기능입니다. | `account_handle`, `image_id` |
| `list_account_image_builds` | 이미지의 최신 20개 빌드, 최초 빌드 및 업데이트된 빌드를 최신순으로 정렬하여 상태와 실패 원인과 함께 조회합니다. 계정 관리 권한이 필요하며 얼리 액세스 기능입니다. | `account_handle`, `image_id` |
| `get_account_image_build` | 기본적으로 최신 빌드인 단일 빌드와 Dockerfile 빌드 출력의 마지막 256KiB를 포함합니다. 빌드 중에는 실시간으로 제공하고 종료 후에도 유지됩니다. 계정 관리 권한이 필요하며 얼리 액세스 기능입니다. | `account_handle`, `image_id`, 선택적 `build_id` |
| `list_account_image_versions` | 이미지가 변환한 소스를 최신순으로 나열하며, `current`는 현재 실행 중인 소스를 표시합니다. 계정 관리자 권한이 필요하며, 얼리 액세스 기능입니다. | `account_handle`, `image_id` |
| `get_account_image_usage` | 매일(UTC) 이미지 버전별로 시작된 러너 작업 및 샌드박스, 해당 총계, 그리고 마지막 사용 시간입니다. 계정 관리자 권한이 필요하며, 얼리 액세스 기능입니다. | `account_handle`, `image_id`, 선택 사항 `days`(1~90, 기본값 14) |
| `update_account_image` | 동일한 이름과 ID로 이미지의 새 소스나 Dockerfile을 빌드합니다. 둘 다 지정하지 않으면 태그를 다시 확인하거나 Dockerfile을 다시 빌드합니다. 이미지는 새 소스가 변환될 때까지 현재 소스를 계속 실행하며, 변환 완료 후 프로필과 환경에서 사용합니다. `pending_update`가 사라지거나 실패할 때까지 `get_account_image`를 폴링합니다. 한 번도 변환되지 않은 이미지는 새 소스를 적용하여 빌드합니다. 계정 관리 권한이 필요하며 얼리 액세스 기능입니다. | `account_handle`, `image_id` |
| `delete_account_image` | 사용자 확인 후 계정 이미지를 삭제합니다. 빌드 중이거나 러너 프로필 또는 에이전트 환경에서 사용 중인 경우 거부되며, 오류 메시지에 해당 항목이 명시됩니다. 계정 관리 권한이 필요하며 얼리 액세스 기능입니다. | `account_handle`, `image_id` |

러너 볼륨 도구는 볼륨 대시보드와 동일한 데이터를 노출합니다. 읽기 도구는
러너 권한이 필요하며, 초기화하려면 계정 관리 권한 또는 `account:runners:write` 범위 및 사용자 확인이 필요합니다.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_runner_volumes` | 이름과 저장소로 필터링하고 볼륨을 정렬 및 페이지네이션합니다. | `account_handle` |
| `get_runner_volume` | 저장소, 플랫폼, 용량, 사용 공간 및 마지막 사용 시점. | `account_handle`, `volume_id` |
| `list_runner_volume_jobs` | 페이지네이션된 작업 및 워크플로 참조, 캐시 상태, 히트 결과 및 마운트 시간. | `account_handle`, `volume_id` |
| `list_runner_job_volumes` | 작업에 의해 마운트된 볼륨. | `account_handle`, `workflow_job_id` |
| `get_runner_volume_analytics` | 스토리지 시리즈, 작업 실행, 히트율 및 추세. 선택적 `volume_id`, `start` 및 `end` (ISO 8601); 기본값은 7일, 최대 90일. | `account_handle` |
| `delete_runner_volume` | 볼륨과 저장된 내용을 삭제합니다. 실행 중인 작업은 자체 복사본을 유지하지만 저장할 수 없으며, 동일한 키를 사용하는 이후 작업은 빈 상태로 시작합니다. | `account_handle`, `volume_id` |

목록은 다음을 허용합니다: `page` 및 `page_size` (최대 100개). 볼륨 인벤토리는 다음도 허용합니다:
`name` 및 `repository` (정확히 일치, AND로 결합), `sort_by` (`volume`, `repository`, `used_space`, `capacity`, `last_used`)
및 `sort_order` (`asc`, `desc`). 알 수 없는 측정값 및 히트 결과는
`null` 그대로 유지됩니다. 캐시 상태는 작업 성공 여부가 아닌 볼륨 변경 사항의 저장 여부를 나타냅니다.

#### 샌드박스

샌드박스 도구는 샌드박스 대시보드와 동일한 데이터 및 작업을 제공하며, [API](https://tuist.dev/api/docs): 계정 구성원은 계정의 모든 샌드박스에서 도구를 사용할 수 있지만, 자신의 캐시 접근 권한이 샌드박스 명령어가 포함할 수 있는 범위를 충족하는 구성원만 명령어를 실행하거나 디바이스, 화면, 포트를 사용할 수 있습니다. 읽기 전용 뷰어는 사용할 수 없습니다. 계정에서 샌드박스가 활성화되어 있어야 합니다. 대시보드의 샌드박스 페이지에는 읽기 전용 도구가 등록됩니다.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_sandboxes` | 상태, 형태 및 타임스탬프로 샌드박스를 페이지네이션합니다. 선택적 `search` (샌드박스 내 텍스트, Amp Orb 또는 Anthropic 세션 ID), `status`, `vcpus`, `sort_by` (`created`, `last_active`, `identifier`") 및 `sort_order`. | `account_handle` |
| `get_sandbox` | 샌드박스의 상태, 형태, 노드, 아카이브 및 타임스탬프. | `account_handle`, `sandbox_id` |
| `expose_sandbox_port` | 서버에 HTTPS 포트가 구성되어 있을 때, macOS 샌드박스 HTTP/WebSocket 포트에 대한 멤버 전용 HTTPS URL을 발급받습니다. 뷰어는 게스트 액세스 권한으로 로그인해야 하며, URL을 복사하는 것만으로는 액세스 권한이 부여되지 않습니다. 애플리케이션을 시작하거나 샌드박스를 재개하지는 않습니다. | `account_handle`, `sandbox_id`, `port` |
| `list_sandbox_ports` | 노출된 HTTPS 포트와 해당 URL을 나열합니다. 포트 노출과 마찬가지로 게스트 액세스 권한이 필요합니다. | `account_handle`, `sandbox_id` |
| `unexpose_sandbox_port` | 애플리케이션을 중지하지 않은 상태에서 URL 및 관련 브라우저 권한을 취소합니다. 기존 스트림은 45초 이내에 종료됩니다. | `account_handle`, `sandbox_id`, `port` |
| `list_prebuilds` | 30일간의 <.localized_link href="/guides/features/sandboxes#ready-macs">프리빌드</.localized_link>를 페이지네이션합니다. 이는 샌드박스가 부팅되는 스냅샷 저장소이며 실패도 포함됩니다. 계정 관리 권한이 필요합니다. | `account_handle` |
| `get_prebuild` | 스크립트, 저장소, 상태, 타임스탬프, 스크립트 해시, 이미지, 결과 스냅샷 ID 및 보존된 스크립트 출력. 계정 관리 권한이 필요합니다. | `account_handle`, `prebuild_id` |
| `create_prebuild` | 최신 프리빌드의 경과 시간이나 실패 여부와 관계없이 저장소의 프리빌드를 지금 시작합니다. 선택적 `platform` (`darwin`, 기본값 또는 `linux`), `xcode_version` 및 `os_version`; 마지막 두 가지가 없으면 macOS 프리빌드는 저장소가 <.localized_link href="/guides/features/sandboxes#repository-toolchain">고정하는 Xcode 및 macOS</.localized_link> 버전입니다. 다음을 참조하세요: <.localized_link href="/guides/features/sandboxes#prebuilds-from-ci">CI에서 프리빌드 실행</.localized_link>. 계정 멤버 권한이 필요합니다. | `account_handle`, `repository` |
| `list_sandbox_snapshots` | 계정의 <.localized_link href="/guides/features/sandboxes#snapshots">스냅샷</.localized_link>을 페이지네이션하여 각 스냅샷의 소스 샌드박스, 플랫폼, 상태, 만료 시간을 조회합니다. 계정 멤버 권한이 필요합니다. | `account_handle` |
| `get_sandbox_snapshot` | 스냅샷의 소스 샌드박스, 플랫폼, 이미지, 워크스페이스 크기, 상태, 크기 및 만료 시간을 나타냅니다. 계정 멤버 권한이 필요합니다. | `account_handle`, `snapshot_id` |
| `create_sandbox_snapshot` | 샌드박스의 디스크를 스냅샷으로 저장하여 `create_sandbox`가 `snapshot_id`로 부팅할 수 있도록 합니다. 선택적으로 `name`과 `expires_in_seconds`(1시간에서 30일, 기본값 1주)를 지정할 수 있습니다. 실행 중인 Mac은 재시작됩니다. 스토리지에 업로드될 때까지 상태는 `saving`이며, 완료되면 `ready`가 됩니다. 샌드박스에 대한 게스트 접근 권한이 필요합니다. | `account_handle`, `sandbox_id` |
| `delete_sandbox_snapshot` | 스냅샷을 삭제합니다. 계정 멤버 권한이 필요합니다. | `account_handle`, `snapshot_id` |
| `get_sandbox_analytics` | vCPU 시간, 생성된 샌드박스, 세션, 설정 및 시작 시간, 그리고 계정 한도 대비 최대 vCPU, 메모리 및 디스크 사용량과 추세. 선택적 `start` 및 `end` (ISO 8601); 기본값은 30일, 최대 90일입니다. | `account_handle` |
| `get_sandbox_usage` | 이번 청구 기간 동안의 샌드박스 비용으로, 대시보드의 샌드박스 사용량 카드에 표시됩니다. Mac 분 및 Linux vCPU, GiB 시간과 해당 비용, 얼리 액세스, 평가판 및 무료 분 크레딧, 청구 금액, 일일 비용 및 예상 비용을 보여줍니다. 금액은 센트 단위입니다. | `account_handle` |
| `get_sandbox_settings` | 실행 중인 샌드박스에 대한 멤버별 제한이 활성화되어 있는지(`member_limit_enabled`) 및 해당 제한 수(`running_sandboxes_per_member`). | `account_handle` |
| `update_sandbox_settings` | 멤버별 제한 활성화 여부 및 값을 설정하고, 샌드박스 내부 접근을 생성자로만 제한합니다. 지정된 필드만 변경되며 계정 관리 권한이 필요합니다. | `account_handle` |
| `create_sandbox` | 빈 샌드박스를 부팅하고 실행되면 반환합니다. 선택 사항 `platform` (`linux` 또는 `darwin`), `xcode_version` (macOS 샌드박스의 정확한 Xcode 버전, 도구 설명에 나열된 것 중 하나이며, 다음을 의미함: `darwin`), `os_version` (해당 <.localized_link href="/guides/features/sandboxes#macos-version">macOS 릴리스</.localized_link>, 예: `macos-26`; 다음을 의미함: `darwin`), `repository` (macOS 샌드박스의 github.com `owner/name`, 계정의 프로젝트 중 하나에 연결됨: Mac은 다음에서 부팅됨 <.localized_link href="/guides/features/sandboxes/claude#remote-mac-snapshots">준비된 스냅샷</.localized_link> Linux Claude Code 환경에 macOS 설정 스크립트가 있는 경우, 백그라운드에서 이미지의 최신 Pro iPhone 시뮬레이터 부팅을 시작함), `template`, `vcpus` 다음과 함께 `memory_mb` (Linux: 2x4096, 4x8192 또는 8x16384, 기본값 2x4096; macOS: 8x8192, 8x16384 또는 8x24576, 기본값 8x8192) `workspace_gb`, `snapshot_id`(대신 계정의 <.localized_link href="/guides/features/sandboxes#snapshots">스냅샷</.localized_link> 중 하나를 부팅하며, 플랫폼, 이미지, 워크스페이스가 고정됨) 및 `lifetime_seconds`(실행 중인 명령이 취소되고 일시 중지 및 아카이브되어 파일이 유지되기 전까지 실행 가능한 시간: 기본값 2시간, 최대 1일). 설명에는 사용자가 샌드박스, 원격 머신 또는 클라우드 시뮬레이터를 요청하거나 작업에 에이전트 자체 머신에 없는 기능이 필요한 경우에만 생성하고, 그렇지 않은 경우 해당 머신에서 빌드 및 테스트하도록 에이전트에게 지시하며, 저장소가 빌드하는 Xcode(`.xcode-version`, mise, CI 구성 또는 문서)를 찾아 전달하고(다른 Xcode는 저장소의 캐시와 스냅샷을 놓치기 때문), Mac이 `/opt/tuist/agent-guide.md`에 보유한 가이드를 읽고, 아래 시뮬레이터 도구를 사용하여 iOS 시뮬레이터에서 실행 중인 앱을 표시하도록 지시합니다. Mac의 Tuist, 저장소에서 고정된 버전이 있는 경우 해당 버전은 <.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">계정의 캐시를 자체적으로 사용</.localized_link>합니다. | `account_handle` |
| `list_sandbox_egress_policies` | 계정의 이름이 지정된 <.localized_link href="/guides/features/sandboxes#egress-policies">egress 정책</.localized_link>을 나열합니다. 기본값이 먼저 표시되며 계정 멤버 권한이 필요합니다. | `account_handle` |
| `get_sandbox_egress_policy` | 이름 또는 ID로 egress 정책을 가져옵니다. 계정 멤버 권한이 필요합니다. | `account_handle`, `policy` |
| `create_sandbox_egress_policy` | egress 정책을 생성합니다. 선택 사항인 `default`는 API, MCP 또는 CLI로 생성된 Linux 샌드박스 중 정책을 지정하지 않은 샌드박스에 이 정책을 적용합니다. 계정 관리 권한이 필요합니다. | `account_handle`, `name`, `egress` |
| `update_sandbox_egress_policy` | egress 정책의 `name` 변경, `egress` 또는 `default`. 제공된 필드만 변경됩니다. 기존 샌드박스는 복사해 둔 규칙을 유지합니다. 계정 관리 권한이 필요합니다. | `account_handle`, `policy` |
| `delete_sandbox_egress_policy` | egress 정책을 삭제합니다. 해당 정책을 사용하던 샌드박스는 기존 규칙을 유지합니다. 계정 관리 권한이 필요합니다. | `account_handle`, `policy` |
| `update_sandbox_egress` | Linux 샌드박스가 <.localized_link href="/guides/features/sandboxes#egress">접근할 수 있는 대상</.localized_link>을 정책(`egress_policy`) 또는 자체 규칙(`egress`)으로 교체합니다; `null`로 설정하면 인터넷에 노출됩니다). 실행 중인 샌드박스는 즉시 변경됩니다. `start_sandbox_command`와 마찬가지로 게스트 액세스가 필요합니다.. | `account_handle`, `sandbox_id` |
| `get_sandbox_egress_log` | egress 허용 목록을 사용하는 샌드박스가 조회 및 연결된 대상을 목적지 및 판정 결과별로 확인하며, 제안된 허용 목록과 이 샌드박스 생성 전 계정 내 어떤 샌드박스도 접근한 적 없는 목적지(`new_destinations`)를 포함합니다. 선택 사항인 `since`(기본값은 지난 24시간, 최대 30일 전까지)를 지정할 수 있습니다. `start_sandbox_command`와 마찬가지로 게스트 액세스가 필요합니다.. | `account_handle`, `sandbox_id` |
| `pause_sandbox` | 실행 중인 샌드박스를 노드의 디스크에 스냅샷으로 저장합니다. | `account_handle`, `sandbox_id` |
| `resume_sandbox` | 일시 중지되거나 아카이브된 샌드박스를 재개합니다. | `account_handle`, `sandbox_id` |
| `extend_sandbox` | 지금부터 샌드박스의 수명을 다시 시작합니다. 선택 사항인 `lifetime_seconds` (최대 1일). 통합이 소유한 샌드박스에는 수명 제한이 없습니다. | `account_handle`, `sandbox_id` |
| `archive_sandbox` | 일시 중지된 샌드박스의 디스크를 객체 스토리지로 이동하는 작업을 큐에 추가합니다. | `account_handle`, `sandbox_id` |
| `delete_sandbox` | 사용자 확인 후 샌드박스 및 해당 디스크를 삭제합니다. | `account_handle`, `sandbox_id` |
| `start_sandbox_command` | 샌드박스에서 명령을 시작하고 즉시 `id`를 반환합니다. 백그라운드로 실행되므로 도구 호출보다 오래 걸리는 빌드 및 테스트 실행도 처리할 수 있습니다. `command`는 `/bin/bash -l`을 사용하거나 `args`와 함께 프로그램으로 실행됩니다. 선택 사항인 `cwd`, `env`, `timeout_seconds`(기본값 1시간, 최대 6시간) 및 `command_id`(반복 시작 시 동일한 명령을 반환하도록 지정한 UUID)입니다. 멤버 샌드박스에서 명령은 호출자의 접근 권한을 초과하지 않는 상태로 계정의 캐시에 로그인된 Tuist CLI를 부여받습니다. API의 명령과 마찬가지로 게스트 접근 권한이 필요합니다. 계정 관리자 또는 자체 캐시 접근 권한이 샌드박스 명령이 보유할 수 있는 내용을 포함하는 멤버여야 하며, 그렇지 않으면 `forbidden`이 반환됩니다. 관리자만 통합을 제공하는 샌드박스에 접근할 수 있으며, 모든 시작 작업은 기록되지만 명령 자체는 기록되지 않습니다. | `account_handle`, `sandbox_id`, `command` |
| `read_sandbox_command` | 명령의 상태, 종료 코드, `stdout_offset` 및 `stderr_offset` 이후의 stdout과 stderr를 반환하며, 새 출력이나 종료를 최대 `wait_seconds`(기본값 25초, 최대 40초) 동안 기다립니다. 각 읽기 작업에서 반환된 오프셋을 다시 전달해야 합니다. 명령이 종료되고 모든 출력이 읽히면 `complete`는 true가 됩니다. 스트림당 선택 사항인 `max_bytes`(기본값 32 KiB, 최대 64 KiB)를 설정할 수 있습니다. | `account_handle`, `sandbox_id`, `command_id` |
| `run_sandbox_command` | `git status` 또는 `xcodebuild -version`과 같은 짧은 명령을 실행하고, 종료 후 종료 코드와 stdout 및 stderr의 마지막 64 KiB를 반환합니다. `timeout_seconds`(기본값 30초, 최대 40초, 샌드박스 재개에 소요된 시간을 제외한 값)이 지난 후에도 실행 중인 명령은 취소되며 `timed_out: true`와 함께 반환됩니다. 빌드는 `start_sandbox_command`로 시작하세요. `command_id`를 제외하고는 `start_sandbox_command`와 동일한 입력, 자격 증명 및 접근 권한을 사용합니다.. | `account_handle`, `sandbox_id`, `command` |
| `list_sandbox_commands` | 샌드박스의 가장 최근 명령 100개를 최신순으로 반환합니다. 완료된 명령은 7일간 보관됩니다. | `account_handle`, `sandbox_id` |
| `cancel_sandbox_command` | 명령 중지: 프로세스 그룹에 SIGTERM을 전송하고, 5초 후 SIGKILL을 전송합니다. | `account_handle`, `sandbox_id`, `command_id` |
| `list_sandbox_devices` | 샌드박스의 장치 및 해당 `id`, `name`, `platform`, `runtime` 및 `state` (`Booted`, `Shutdown`). 현재는 iOS와 같은 macOS 샌드박스의 시뮬레이터이며, Android 에뮬레이터는 아직 지원되지 않습니다. | `account_handle`, `sandbox_id` |
| `boot_sandbox_device` | 이름 또는 ID로 장치를 부팅하고 최대 40초간 대기합니다. 시뮬레이터는 시뮬레이터 앱에 표시됩니다. 이미 부팅된 장치를 부팅해도 성공합니다. | `account_handle`, `sandbox_id`, `device` |
| `create_sandbox_device` | 다음과 같은 유형의 장치를 생성하고 `iPhone 18 Pro`, 최대 60초간 대기하며 부팅합니다. 준비된 이미지의 사본은 약 5초 만에 부팅됩니다. 다음을 사용하면 `session`, 장치가 해당 에이전트 세션에 속합니다. 동일한 `session` 을(를) 받는 모든 장치 도구는 해당 세션의 장치만 보고 제어합니다. | `account_handle`, `sandbox_id`, `device` |
| `launch_sandbox_app` | 부팅된 장치에서 앱을 실행합니다. 실행 중이면 재시작합니다. 다음을 전달하여 `app_path`, 샌드박스에서 빌드된 .app을 먼저 설치하거나 `app_id` (iOS의 경우 번들 ID) 설치된 앱의 식별자입니다. 선택 사항 `device` 여러 개가 부팅된 경우. | `account_handle`, `sandbox_id` |
| `open_sandbox_url` | 부팅된 기기에서 브라우저(iOS의 경우 Safari)로 웹 페이지를 열거나 앱의 딥 링크를 엽니다. 선택 사항 `device`. | `account_handle`, `sandbox_id`, `url` |
| `send_sandbox_device_input` | 부팅된 기기에 하나의 입력을 전송합니다. `tap` 위치 `x`/`y` 또는 접근성 `id` 또는 `label`, `fill` `id` 또는 `label`로 지정된 텍스트 필드 또는 `x`/`y` 위치에 `text`로 채웁니다., `swipe` 에서 `x`/`y` 으로 `end_x`/`end_y`, `type` `text`, 누를 `key` (Return의 경우 40과 같은 HID 사용 코드) 또는 `button` (`home`, `lock`, `side-button`, `siri`, `apple-pay`), 화면 중앙을 기준으로 `scale`만큼 `pinch`(1 초과 시 확대)하거나 `x`/`y`, 또는 기기를 `left`나 `right`로 `rotate`합니다. `id` 또는 `label`로 tap이나 fill을 수행할 때는 정확히 하나의 활성화된 요소를 찾기 위해 최대 `wait_seconds`(기본값 5) 동안 대기합니다. 일치하는 항목이 여러 개이거나, 비활성화된 요소이거나, 시트나 키보드 아래에 있는 요소인 경우 이를 거부하고 목록을 표시합니다. `then_describe: true`를 사용하면 변경이 멈춘 후의 화면 상태인 `screen`을 반환합니다. 여기에는 `changed` 여부, 각 요소에 대한 정확한 입력을 포함한 `affordances`(시트나 키보드가 가리는 부분 및 키보드 키 제외), `disabled` 요소, `text`, `keyboard` 표시 여부가 포함됩니다. 좌표는 스크린샷 픽셀이 아닌 포인트 단위입니다. 선택적 `device`. | `account_handle`, `sandbox_id`, `input` |
| `get_sandbox_device_ui` | 부팅된 기기의 접근성 트리: 각 요소의 레이블, 식별자, 값, 포인트 단위의 프레임, 역할 및 타입과 해당 자식 요소들. `short: true`는 `screen`만 반환합니다. (`affordances`, `disabled`, `text`), 약 1/10 크기. 선택적 `device`. | `account_handle`, `sandbox_id` |
| `get_sandbox_screenshot` | 부팅된 기기나 `target: screen` 옵션을 지정한 샌드박스 전체 화면을 이미지로 반환합니다. 긴 변이 최대 1600픽셀인 JPEG 형식으로 에이전트 컨텍스트에 맞게 제공됩니다. `device`는 선택 사항입니다. 디스크에 저장된 원본 크기 PNG를 확인하려면 `tuist sandbox screenshot`을 사용하세요. MCP Apps를 지원하는 클라이언트에서는 이미지를 기기 프레임 내에 표시합니다. | `account_handle`, `sandbox_id` |
| `delete_sandbox_device` | 기기 삭제 `create_sandbox_device` 생성된 기기를 ID로 삭제합니다. 이미지에 포함된 기본 기기는 삭제되지 않습니다. | `account_handle`, `sandbox_id`, `device` |
| `create_simulator` | Mac을 생성하지 않고 `iPhone 18 Pro` 등 원하는 유형의 클라우드 iOS 시뮬레이터를 부팅합니다. 이 시뮬레이터는 계정에서 최대 4개의 시뮬레이터가 공유하는 macOS 샌드박스에서 실행되며, 샌드박스가 가득 차면 새로운 샌드박스가 부팅됩니다. `sandbox_id`를 반환합니다., `session` 및 `device_id`를 반환해 위의 디바이스 도구로 제어할 수 있습니다. 10분 동안 사용되지 않는 시뮬레이터는 삭제되며, Mac도 마지막 시뮬레이터와 함께 제거됩니다. 시뮬레이터는 분당 $0.02의 비용이 발생하며, 자세한 내용은 <.localized_link href="/guides/features/sandboxes#pricing">가격 정책</.localized_link>을 참조하세요.. | `account_handle`, `device` |
| `list_simulators` | 계정의 클라우드 시뮬레이터 목록, 최신순. | `account_handle` |
| `delete_simulator` | ID로 클라우드 시뮬레이터를 삭제합니다. | `account_handle`, `simulator_id` |
| `install_simulator_app` | 읽기 권한이 있는 계정 프로젝트의 프리뷰(`preview_id`, 시뮬레이터 빌드 또는 Android 에뮬레이터의 APK)나 API를 통해 업로드된 앱(`upload_id`)을 지정하여 클라우드 시뮬레이터에 앱을 설치하고, `launch: true` 옵션으로 실행합니다. 앱의 번들 식별자를 반환하며, 이 값은 `launch_sandbox_app`의 `app_id`로 전달됩니다.. | `account_handle`, `simulator_id` |
| `get_simulator_logs` | 클라우드 시뮬레이터에 설치된 앱의 최근 `since_seconds`초(기본값 60, 최대 600)간의 로그를 반환합니다. 크기가 약 900KB를 초과하면 가장 최신 줄만 유지됩니다. Android 에뮬레이터에서는 앱 충돌 로그도 여기에 포함됩니다. | `account_handle`, `simulator_id`, `app_id` |
| `list_simulator_crashes` | 클라우드 iOS 시뮬레이터에서 발생한 앱의 최신 충돌 보고서 50개를 반환하며, 각 보고서에는 `get_simulator_crash`에서 사용하는 `name`이 포함됩니다. 보고서는 충돌 발생 약 15초 후에 생성됩니다. | `account_handle`, `simulator_id` |
| `get_simulator_crash` | `list_simulator_crashes`에서 `name`으로 지정한 단일 충돌 보고서를 반환합니다. 예외 정보와 각 스레드의 프레임이 포함됩니다. | `account_handle`, `simulator_id`, `name` |
| `start_simulator_recording` | 클라우드 시뮬레이터의 화면 녹화를 시작합니다. 녹화는 5분 후 자동으로 중지됩니다. | `account_handle`, `simulator_id` |
| `stop_simulator_recording` | 녹화를 중지하고, 1시간 동안 유효한 MP4 다운로드 `url`을 반환합니다. | `account_handle`, `simulator_id` |
| `open_simulator_view` | 프로그램을 사용자에게 보여주는 클라우드 시뮬레이터의 실시간 보기를 엽니다. H.264로 화면을 스트리밍하고 터치, 키, 텍스트 입력을 수신하는 WebSocket URL과 연결 토큰, 그리고 시뮬레이터의 대시보드 페이지인 `dashboard_url`을 반환합니다. Tuist에 로그인한 사용자는 브라우저에서 이 페이지를 열어 시뮬레이터를 보고 조작할 수 있으며, API, CLI, 페이지 등 도구를 통해 에이전트와 사용자가 수행한 작업 내용, 수행자, 시점 등의 활동 내역도 함께 확인할 수 있습니다. 실시간 보기를 유지하면 시뮬레이터가 미사용으로 삭제되는 것을 방지할 수 있으며, 마지막 시청자가 나간 후 5분이 지나면 보기가 중단됩니다. | `account_handle`, `simulator_id` |
| `open_sandbox_view` | macOS 샌드박스의 전체 화면을 실시간으로 스트리밍하여 사용자에게 보여주는 보기를 엽니다. 이 기능은 화면을 H.264로 스트리밍하고 마우스, 스크롤, 키, 텍스트 및 붙여넣기 입력을 수신하며 연결 토큰을 제공하는 WebSocket URL과, Tuist에 로그인한 사용자가 브라우저에서 화면을 보고 제어할 수 있는 샌드박스 페이지의 Screen 탭인 `dashboard_url`을 포함합니다. 보기를 열면 일시 중지된 샌드박스가 재개되며, 마지막 시청자가 나간 후 5분 후에 스트리밍이 중단됩니다. `start_sandbox_command`와 마찬가지로 게스트 액세스가 필요합니다. 얼리 액세스. | `account_handle`, `sandbox_id` |
| `set_simulator_location` | 클라우드 시뮬레이터의 GPS 위치 설정: 고정된 `latitude`/`longitude`, `speed_mps`(기본값 20) 간격으로 따라가는 최소 2개 포인트의 `route`, `scenario` (`city_run`, `city_bicycle_ride`, `freeway_drive`) 또는 `clear`. | `account_handle`, `simulator_id` |
| `push_simulator_notification` | 설치된 앱에 푸시 알림 전달: `payload`은(는) `aps` 객체가 포함된 APNs 페이로드로, JSON 기준 최대 4096바이트입니다. 앱이 알림 권한을 요청해야 합니다. | `account_handle`, `simulator_id`, `app_id`, `payload` |
| `update_simulator_settings` | 클라우드 시뮬레이터의 `appearance` 변경 (`light`, `dark`), `increase_contrast` 및 Dynamic Type `content_size`을(를) 설정하고 세 가지 값을 모두 반환합니다. | `account_handle`, `simulator_id` |
| `set_simulator_status_bar` | 상태 바의 `time` 재정의, `operator_name`, 배터리, Wi-Fi, 셀룰러 및 `data_network`(예: 스크린샷용 9:41 및 전체 막대)을(를) 설정하거나 `clear` 재정의합니다. | `account_handle`, `simulator_id` |
| `get_simulator_clipboard` | 클라우드 시뮬레이터의 클립보드 텍스트(약 900KB 초과 시 잘림) | `account_handle`, `simulator_id` |
| `set_simulator_clipboard` | 앱에 붙여넣을 수 있도록 클라우드 시뮬레이터의 클립보드에 `text`을(를) 복사합니다. | `account_handle`, `simulator_id`, `text` |
| `set_simulator_privacy` | `grant`, 권한 프롬프트가 표시되지 않도록 개인정보 보호 대상인 `service`(예: `photos` 또는 `location`)에 대한 앱의 액세스를 `revoke`하거나 `reset`합니다. 부여 및 취소에는 `app_id`이(가) 필요합니다.. | `account_handle`, `simulator_id`, `action`, `service` |
| `list_simulator_apps` | 클라우드 시뮬레이터의 클립보드 텍스트입니다. 약 900KB를 초과하는 부분은 잘립니다. | `account_handle`, `simulator_id` |

디바이스 도구는 샌드박스에서 고정된 명령을 실행하며, 명령 도구는 `tuist sandbox exec`와 마찬가지로 전달한 명령을 실행하지만 로컬 파일에는 접근할 수 없습니다. `repository`를 위해 생성된 샌드박스는 기본 브랜치를 보유하며, 로컬 변경 사항은 `tuist sandbox sync`를 통해 반영됩니다. 디바이스 도구는 Linux 샌드박스에서 `devices_unsupported`를, 디바이스가 부팅되기 전까지는 `device_not_booted`를, 샌드박스에 존재하지 않는 이름이나 ID에 대해서는 `device_not_found`를, 누락된 `app_path`나 설치되지 않은 앱에 대해서는 `app_not_found`를 반환합니다. 입력 및 접근성 트리는 5초 내에 `id`나 `label`을 가진 요소가 나타나지 않으면 `element_not_found`를, 입력에 필요한 값이 없으면 `invalid_input`를, 해당 기능을 지원하지 않는 이전 이미지로 생성된 샌드박스에서는 `input_unavailable`를 반환합니다. `delete_sandbox_device`는 이미지에서 제공된 디바이스에 대해 `device_not_deletable`을 반환합니다.

샌드박스 도구의 오류는 자체 줄에 안정적인 코드로 시작하며, 예를 들어 `code: fleet_busy`, 다음에 수행할 작업이 이어집니다. 대기 시간이 포함된 코드는 다음을 추가합니다. `retry_after_seconds:` 줄입니다. API는 동일한 `code` 오류 본문에 포함합니다. 모든 호스트가 사용 중일 때, `create_sandbox` 응답하기 전에 하나를 최대 25초간 기다립니다 `fleet_busy`.

프리빌드는 Sandboxes → Prebuilds 및 다음 경로를 통해서도 사용할 수 있습니다: `tuist sandbox prebuilds list` 및 `tuist sandbox prebuilds show <prebuild-id>` (`--account <account>` 및 `--json` 지원됩니다). 상세 응답은 stdout 및 stderr의 마지막 1MiB까지 유지하며, `logs_truncated` 상한에 도달했을 때 및 `logs_available` 사용할 수 없는 출력과 빈 로그를 구분합니다. 프리빌드 기록은 빌더와 결과 스냅샷이 삭제된 후에도 유지됩니다. 새로 요청된 프리빌드부터 시작되며, 이전에 삭제된 빌더의 출력은 복구할 수 없습니다. 스크립트 출력에는 저장소의 스크립트가 출력하는 모든 내용이 포함될 수 있으므로, 이를 저장소 제어 콘텐츠로 취급하고 프리빌드 스크립트에서 비밀 정보를 출력하지 마세요. 프리빌드는 일반 샌드박스 컴퓨팅 가격을 사용하며, 현재 얼리 액세스에서 해당 비용을 커버합니다.

`logs_complete` Tuist가 명령어 끝까지 출력을 수집했는지 여부를 나타냅니다. 스크립트가 실행 중이거나 최종 수집 전에 빌더에 연결할 수 없게 되면 false가 되며, 이미 수집된 출력은 여전히 읽을 수 있습니다.  `logs_truncated`, 완전한 수집은 전체 원본 로그가 아닌 유지된 꼬리 부분만 포함합니다.

#### Amp 워크스페이스

이 도구는 다음을 관리합니다: <.localized_link href="/guides/server/authentication#amp-orbs">Amp 워크스페이스 연결</.localized_link> 으로 orb가 토큰 없이 Tuist에 로그인할 수 있습니다. 대시보드의 통합 페이지와 동일한 관리자 전용 권한을 사용합니다. orb 내 에이전트는 다음에서 자체 ID를 읽을 수 있습니다: `$AMP_WORKSPACE_ID` 및 `$AMP_PROJECT_ID`. 연결이 허용하는 모든 orb는 계정의 모든 프로젝트에 대한 CI 접근 권한을 얻으므로, 에이전트는 연결 전에 사용자와 확인해야 합니다.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_amp_workspace_connections` | 계정에 연결된 Amp 워크스페이스와 각 워크스페이스가 제한된 프로젝트(있는 경우)를 나열합니다. | `account_handle` |
| `connect_amp_workspace` | Amp 워크스페이스를 연결합니다. 선택 사항인 `project_id` 은(는) 로그인을 하나의 Amp 프로젝트 orb로 제한합니다. | `account_handle`, `workspace_id` |
| `disconnect_amp_workspace` | 워크스페이스 연결을 해제합니다. 해당 orb가 이미 가진 세션은 만료될 때까지 유효하게 유지됩니다. | `account_handle`, `connection_id` |

#### Claude 환경

이 도구는 Claude Managed Agents 자체 호스팅 환경을 연결하여 Settings → Integrations → Claude에서와 마찬가지로 세션이 Tuist 샌드박스에서 실행되도록 합니다. 계정 관리 및 샌드박스 활성화가 필요합니다. 에이전트는 Anthropic API로 환경을 생성할 수 있지만, 환경 키는 Claude Console에서만 생성하므로 에이전트가 사용자에게 요청합니다. Tuist는 Anthropic API 키 또는 워크로드 ID 페더레이션으로 세션을 시작하고, 저장하기 전에 해당 자격 증명으로 환경을 가져옵니다. Anthropic 측 설정은 사용자의 자체 Anthropic 자격 증명을 사용하며, Tuist는 이를 절대 받지 않습니다. 키는 클라이언트와 모델을 통해 전달되므로 명시적으로만 제공하세요.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_claude_environments` | 연결된 환경과 각 환경이 사용하는 자격 증명, 그리고 페더레이션 규칙이 신뢰해야 하는 발급자 URL 및 주제 접두사를 나열합니다. | `account_handle` |
| `connect_claude_environment` | 다음으로 환경을 연결합니다: `api_key`, 또는 다음으로 `organization_id`, `workspace_id`, `service_account_id` 및 `federation_rule_id`. 선택 사항인 `platform`, `vcpus`와 `memory_mb`는 샌드박스 리소스 구성을 설정하며, Linux에서는 `account_image_id`가 계정의 변환된 이미지 중 하나로 세션을 부팅합니다. | `account_handle`, `environment_id`, `environment_key` |
| `set_agent_environment_image` | Linux Claude, Claude Code 또는 Gemini 환경의 새 세션이 부팅할 변환된 계정 이미지(`account_image_id`)를 선택하거나, 기본 템플릿을 사용하려면 null을 선택합니다. 에이전트 통합 관리 권한이 필요하며 얼리 액세스 기능입니다. | `account_handle`, `environment_id`, `account_image_id` |

#### Devin

이 도구는 Devin 조직을 연결하여 세션이 Tuist 샌드박스에서 실행되도록 합니다. 설정 → 통합 → Devin과 동일하게 동작합니다. 계정 관리자 권한과 계정에 대해 Devin 통합이 활성화되어 있어야 합니다. Devin 관리자가 서비스 사용자 토큰을 생성하므로, 에이전트는 사용자에게 Devin의 설정 → 서비스 사용자에서 Outposts 권한을 포함하여 토큰을 생성해 달라고 요청합니다. Tuist는 토큰을 확인하고, `tuist-linux` 및 `tuist-macos` Outpost가 없는 경우 생성한 후 토큰을 암호화하여 저장합니다. 토큰은 클라이언트와 모델을 통과하므로 명시적으로만 제공해야 합니다.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `get_devin_integration` | 연결된 Outpost, 세션 제한, Xcode 버전 및 마지막 오류를 표시하거나, Devin이 한 번도 연결되지 않은 경우 null을 반환합니다. | `account_handle` |
| `connect_devin` | 서비스 사용자 토큰(`cog_...`)으로 Devin을 연결합니다. 선택 사항인 `xcode_version` 및 `max_sessions`(1~100, 기본값 10)을 지정할 수 있습니다. 다시 연결하면 토큰이 교체됩니다. | `account_handle`, `api_token` |
| `disconnect_devin` | 토큰을 삭제하고 Outpost 제공을 중단합니다. 실행 중인 세션은 샌드박스를 잃게 됩니다. | `account_handle` |

#### 조직 AI

이 도구는 Settings → AI에서와 마찬가지로 조직의 서버 측 AI 작업이 사용하는 모델을 관리하며, 동일한 규칙을 공유합니다. 조직 관리자 전용이며, AI 설정이 있는 조직에만 적용됩니다. 다음 각 작업은 `pulse_grouping` 또는 `pulse_explanation`은(는) 작업 라우트가 있는 경우 이를 사용하고, 그렇지 않으면 기본 모델을 사용합니다. 둘 다 없으면 요청을 보내지 않습니다. 모든 도구는 각 작업의 현재 모델과 해당 모델이 라우트, 기본값 또는 아무것도 아닌 곳에서 왔는지 여부를 포함하여 전체 구성을 반환합니다. 제공자 추가 또는 편집에는 API 키가 필요하므로 대시보드 또는 REST API(`/api/accounts/{handle}/ai`), 이러한 도구를 통하지 않고.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `get_organization_ai_configuration` | 제공자(키 제외), 모델, 기본 모델, 작업 라우트 및 각 작업의 현재 모델을 읽습니다. | `account_handle` |
| `save_organization_ai_model` | 모델 추가(`name`, `provider_id`, `upstream_model_id`), 또는 다음으로 업데이트: `id`. | `account_handle` |
| `remove_organization_ai_model` | 모델 및 해당 작업 라우트를 제거합니다. | `account_handle`, `model_id` |
| `set_organization_ai_default_model` | 기본 모델을 선택하거나 null로 초기화합니다. | `account_handle`, `model_id` |
| `save_organization_ai_task_route` | 라우트 지정: `task` 구성된 `model_id`, 또는 다음을 통해 라우트 업데이트: `id`. 작업은 최대 하나의 라우트를 가집니다. | `account_handle` |
| `remove_organization_ai_task_route` | 라우트를 제거하여 작업이 다시 기본 모델을 사용하도록 합니다. | `account_handle`, `route_id` |
| `remove_organization_ai_provider` | 키, 모델 및 해당 라우트와 함께 제공자를 제거합니다. 연결된 Claude 조직을 연결 해제합니다. | `account_handle`, `provider_id` |

#### 웹훅

웹훅 도구는 대시보드와 동일한 관리자 전용 권한을 사용합니다. 전송 시도에는 엔드포인트에 기록된 요청 및 응답 데이터가 포함되지만, 엔드포인트 서명 비밀키는 절대 포함되지 않습니다.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_webhook_endpoints` | 계정의 웹훅 엔드포인트를 나열합니다. | `account_handle` |
| `get_webhook_endpoint` | 웹훅 엔드포인트를 가져옵니다. | `account_handle`, `webhook_endpoint_id` |
| `list_webhook_delivery_attempts` | 엔드포인트의 전송 시도를 나열합니다. | `account_handle`, `webhook_endpoint_id` |
| `get_webhook_delivery_attempt` | 전송 시도를 가져옵니다. | `account_handle`, `webhook_endpoint_id`, `delivery_attempt_id` |
| `create_webhook_endpoint` | 엔드포인트를 생성합니다. 호출자가 이미 보유한 시크릿으로 서명하려면 `signing_secret`(최소 32자)을 전달하세요. 그렇지 않으면 Tuist가 시크릿을 생성하지만, 이 도구는 생성된 시크릿을 반환하지 않습니다. | `account_handle`, `name`, `url`, `event_types` |
| `update_webhook_endpoint` | 엔드포인트의 이름, URL 또는 이벤트를 변경합니다. | `account_handle`, `webhook_endpoint_id` |
| `delete_webhook_endpoint` | 엔드포인트 및 전송 기록을 삭제합니다. | `account_handle`, `webhook_endpoint_id` |

#### 빌드 릴리스

| 도구 | 설명 | 필수 매개변수 |
| --- | --- | --- |
| `record_build_release` | 기존 빌드 중 어떤 것이 버전으로 배포되었는지 기록합니다. 선택 사항: `channel`(기본값: `production`) 및 `released_at`(ISO 8601 타임스탬프). 빌드를 생성할 수 있는 권한이 필요합니다. | `account_handle`, `project_handle`, `build_id`, `version` |
| `list_build_releases` | 빌드를 읽을 수 있는 프로젝트의 릴리스를 나열합니다. `channel`로 필터링, `build_id` 또는 `version`. 페이지는 `page: 1`부터 시작하며 최대 50개의 릴리스를 포함합니다. | `account_handle`, `project_handle` |

각 릴리스에는 `build_id`가, `build_system`, `version`, `channel` 및 `released_at`가 포함됩니다. `has_more`가 true이면 `page`를 증가시키고 동일한 필터를 유지하여 `releases`의 다음 페이지를 가져옵니다..

#### Xcode 빌드

Xcode, Gradle, Bazel, Mix 및 Cargo의 빌드 세부 정보 도구는 기존 `custom_metadata: {tags, values}` 구조를 노출하며, 보고된 경우 인프라 관찰 결과도 포함합니다. 값은 문자열로 유지되며 알 수 없는 키는 그대로 보존됩니다. 예를 들어, `tuist.cpu.available_processors` 는 런타임에 사용 가능한 논리 프로세서를 설명하는 반면, `tuist.gradle.max_workers` 는 Gradle 워커 제한이며 `tuist.jvm.max_heap_bytes` 는 JVM 힙 제한이며 호스트 메모리가 아닙니다. 이들은 신뢰할 수 없는 클라이언트 관찰 결과이며, 검증된 러너 식별자가 아닙니다. 누락된 관찰 결과는 누락된 상태로 유지되며, 가져온 로그와 이전 클라이언트에는 인프라 메타데이터가 없을 수 있습니다. Struo 메타데이터는 조정된 클라이언트/프로토콜 업데이트를 기다리고 있습니다.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_xcode_builds` | 프로젝트의 Xcode 빌드 실행을 나열합니다. | `account_handle`, `project_handle` |
| `get_xcode_build` | 원본 `.xcactivitylog`가 포함된 아카이브의 임시 다운로드 URL 등 특정 Xcode 빌드 실행에 대한 상세 정보를 조회합니다. MCP Apps를 지원하는 클라이언트에서는 빌드 소요 시간, 캐시 요약, 최초 오류 및 경고가 포함된 카드를 렌더링합니다. | `build_run_id` |
| `list_xcode_build_targets` | 특정 Xcode 빌드 실행에 대한 빌드 타겟을 나열합니다. | `build_run_id` |
| `list_xcode_build_files` | 컴파일 소요 시간(밀리초) 기준으로 파일을 나열하며, 기본적으로 가장 느린 파일부터 순서대로 표시합니다. | `build_run_id` |
| `list_xcode_build_steps` | 로그 텍스트를 제외하고, 시간 및 결과가 기록된 빌드 단계를 나열합니다. | `build_run_id` |
| `get_xcode_build_step` | 로그 및 잘림 플래그를 포함하여 기록된 빌드 단계 하나를 가져옵니다. | `build_run_id`, `step_id` |
| `list_xcode_build_issues` | 특정 빌드 실행에 대한 빌드 문제(경고 및 오류)를 나열합니다. | `build_run_id` |
| `list_xcode_build_cache_tasks` | 단일 빌드의 컴파일 캐시 히트, 미스, 읽기/쓰기 시간(밀리초) 및 CAS 노드 ID를 검사합니다. | `build_run_id` |
| `list_xcode_build_cas_outputs` | 목록 [콘텐츠 주소 지정 스토리지](https://en.wikipedia.org/wiki/Content-addressable_storage) 특정 Xcode 빌드 실행에 대한 출력입니다. | `build_run_id` |

`list_xcode_build_steps` 기본적으로 20개의 단계 페이지를 반환합니다(최대 100개는 `page_size`),  `page` 및 `pagination_metadata`  탐색에 사용합니다.  `search` 을(를) 사용하여 제목, 프로젝트 또는 타겟을 일치시키거나 정확한  `project`, `target`, `category` (예:  `swiftCompilation`),  `status` (`success` 또는 `failure`)로 정렬합니다.  `duration_ms` 을(를) 사용하면 가장 느린 것부터(기본값) 또는  `start_ms` 을(를) 사용하여 시간순으로 정렬합니다. 단계 ID는 동점일 경우 순위를 결정하며, 전체 64비트 정밀도를 유지하기 위해 10진수 문자열로 반환됩니다. ID는 빌드 범위로 한정되므로 빌드 간에 일치시키면 안 됩니다.

선택적 `start_ms` 및 `end_ms` 은(는) 빌드 시작부터 밀리초 단위의 시간 범위와 겹치는 단계를 선택합니다. 끝 시간은 포함되지 않습니다. 두 도구 모두 빌드 UUID 또는 대시보드 URL을  `build_run_id`로 허용합니다. 반환된 단계  `id` 을(를) 변경하지 않고  `step_id` 로 전달하여 로그를 검색합니다. 로그는 단계당 최대 64KiB를 유지하며,  `log_truncated` 은(는) 생략된 출력을 나타냅니다.

Xcode 빌드가 처리될 때 기본적으로 단계가 수집됩니다. 기록된 단계 데이터는 90일 동안 유지됩니다. 목록 응답에는  `availability`: `available` 이(가) 기록된 단계가 있는 경우(필터와 일치하는 것이 없더라도) 포함됩니다.  `processing` 은(는) 빌드가 아직 처리 중이고 단계가 없는 경우, 또는  `unavailable` 은(는) 단계가 기록되지 않았거나 만료된 경우 포함됩니다.

동일한 작업은 HTTP API를 통해  `GET /api/projects/{account_handle}/{project_handle}/xcode/builds/{build_id}/steps` 및 `GET /api/projects/{account_handle}/{project_handle}/xcode/builds/{build_id}/steps/{step_id}`에서 사용할 수 있으며, 동일한 필터 및 페이지네이션이 적용됩니다. 둘 다 빌드 프로젝트에 대한 읽기 액세스가 필요합니다.

#### Gradle 빌드

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `get_gradle_integration_guide` | 전체 인증, 프로젝트 설정, Gradle 플러그인, 캐시 정책 및 두 번의 빌드 검증 워크플로를 반환합니다. 에이전트는 기존 Android 또는 Gradle 프로젝트를 편집하기 전에 이를 호출해야 합니다. | 없음 |
| `list_gradle_builds` | 프로젝트에 대한 Gradle 빌드 실행을 사용자 정의 메타데이터를 포함하여 나열합니다. 선택적  `tag`  매개변수를 사용하여 사용자 정의 태그로 필터링합니다. | `account_handle`, `project_handle` |
| `get_gradle_build` | 빌드 메타데이터, 작업/캐시 수 및  `failures`: 실패한 각 작업 및 구성 단계의 실패 메시지를 가져옵니다. | `build_run_id` |
| `list_gradle_build_tasks` | 작업 결과, 복합 빌드 ID, 캐시 가능성, 증분 상태 및 실패 메시지를 나열합니다. | `build_run_id` |
| `list_gradle_build_steps` | 검색, 메타데이터 및 겹치는 시간 필터를 사용하여 시간 제한 작업, 구성 및 변환을 나열합니다. | `build_run_id` |
| `get_gradle_build_step` | 불투명 ID로 기록된 단계 메타데이터를 검사합니다. 실패한 작업이나 구성 단계의 `log` 실패 메시지입니다. | `build_run_id`, `step_id` |

Gradle 및 Bazel 단계 목록은 기본적으로 20개의 결과를 반환하며(최대 100개), 다음을 지원합니다 `search`, 정확한 `project`, `target`, `category` 및 `status`, 겹치는 `start_ms` / `end_ms` 필터(종료 시간 제외) 및 `duration_ms` 또는 `start_ms` 정렬을 지원합니다. 반환된 ID는 변경 없이 그대로 전달해야 하며, 이는 해당 빌드에 범위가 지정됩니다. 목록은 다음을 노출합니다 `time_origin` 및 `coverage`. 이전 Gradle 보고서는 다음을 사용합니다 `first_recorded_timestamp` 빌드 시작이 업로드되지 않았기 때문입니다. Bazel 프로필은 기록된 모든 간격을 다음으로 노출합니다 `trace_profile` 커버리지 및 `profile_start` 시간 원점으로 사용합니다. 이전 빌드는 유지된 BEP 요약으로 대체됩니다. 소스 레코드는 90일 후에 만료됩니다. Bazel 세부 정보에는 게시된 경우 정제된 작업 로그가 포함됩니다. 실패한 작업이나 구성 단계의 Gradle 세부 정보에는 Tuist Gradle 플러그인이 다음으로 보고한 실패 메시지가 포함됩니다 `log`: Gradle 콘솔에 출력되는 예외 메시지와 원인 체인으로, 스택 추적이나 작업 출력 없이, 프로젝트 내부의 경로는 상대 경로로 만들고 자격 증명 및 기타 로컬 경로는 마스킹하며, 단계당 최대 16KiB, 빌드당 최대 32개의 실패한 단계로 제한됩니다. 다른 Gradle 단계, 이전 플러그인 버전에서 보고된 빌드 및 자격 증명이 없는 보고서는 null을 가집니다 `log`. 구성 단계는 다음을 보고합니다 `failure` 실패 시 이를, 그렇지 않은 경우 `unknown` 이를 보고합니다.  `compare_builds` 프롬프트는 이 커버리지를 사용하여 전체 Bazel 추적과 유지된 요약을 구분하고, 더 넓은 호출 출력을 확인하기 전에 에이전트가 작업 결과 및 로그를 위해 단계 세부 정보로 이동하도록 지시합니다.

단일 단계 도구 `get_gradle_build_step` 및 `get_bazel_build_step` 는 ID로 단계를 검색하며 시간 필터를 허용하지 않습니다. 시간 범위별로 단계를 필터링하려면 해당 목록 도구를 사용하세요.

유지된 요약에서 반환된 Bazel 단계 ID는 단계 나열 및 가져오기 사이에 전체 프로필이 도착하면 계속 읽을 수 있습니다. 단계 데이터가 만료된 인덱싱된 프로필은 사용할 수 없음을 보고합니다. Gradle 단계 목록에는 지속 시간이 0인 캐시된 작업과 건너뛴 작업이 포함됩니다.

#### Bazel 호출

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `get_bazel_integration_guide` | 인증, 프로젝트 설정, Bazel 구성 및 검증 워크플로를 반환합니다. | 없음 |
| `list_bazel_invocations` | 완료된 [Bazel Build Event Protocol](https://bazel.build/remote/bep) 호출을 최신순으로 나열하며, 빌드 메트릭, 제한된 실행 타임라인, 크리티컬 경로 진단 및 프로젝트에 대한 관련 원격 캐시 합계를 포함합니다. 다음으로 필터링합니다 `status`, `git_branch`, `git_commit_sha`, `is_ci` 및 `command`. | `account_handle`, `project_handle` |
| `get_bazel_invocation` | 빌드 메트릭, 제한된 실행 타임라인, 크리티컬 경로 진단 및 관련 원격 캐시 합계와 함께 완료된 단일 Bazel 호출을 가져옵니다. | `account_handle`, `project_handle`, `invocation_id` |
| `list_bazel_build_steps` | 필터 및 명시적 커버리지와 함께 기록된 Bazel 프로필 간격을 나열합니다. | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_build_step` | 기록된 Bazel 단계와 게시된 작업 결과 및 정제된 로그를 검사합니다. | `account_handle`, `project_handle`, `invocation_id`, `step_id` |
| `list_bazel_remote_actions` | 호출에 대해 Tuist 원격 실행이 수행한 작업을 니모닉, 타겟, 작업 다이제스트, 종료 코드, 실행 경로 및 단계 타이밍과 함께 나열합니다. 선택적 `sort_by` (`duration` 또는 `queued_at`), `failed` 및 `mnemonic` 필터. | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_remote_action` | 원격 작업의 argv, 환경(민감한 정보로 보이는 값 마스킹), 플랫폼, 작업 디렉터리, 출력 경로, 워커, 종료 코드, stdout 및 stderr의 첫 16 KiB, 컴파일러 `errors` stderr에서 인식된 컴파일러, 단계 타이밍 및 작업 다이제스트. | `account_handle`, `project_handle`, `invocation_id`, `action_id` |
| `get_bazel_remote_action_log` | 바이트 오프셋을 기준으로 원격 작업의 stdout 또는 stderr에서 최대 64 KiB를 읽습니다. 기본적으로 스트림의 끝부터 읽습니다. 긴 스트림은 전체가 복사되거나, 더 길 경우 첫 16 KiB와 마지막 16 MiB만 유지됩니다. `recorded` 사용 가능한 범위를 나열합니다. | `account_handle`, `project_handle`, `invocation_id`, `action_id`, `stream` |
| `list_bazel_invocation_logs` | 실행 순서대로 Bazel 호출에 대해 캡처된 정제된 로그를 나열합니다. Bazel 진행 상황 출력의 제한된 끝부분과 `test.log` 아티팩트. 선택 사항 `stream` (`stdout` 또는 `stderr`), `source` (`progress` 또는 `test_log`), `target_label` 및 `errors` 필터로 결과를 좁힐 수 있습니다. | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_invocation_log` | Bazel 호출에 대해 캡처된 정제된 로그 청크 하나를 가져옵니다. | `account_handle`, `project_handle`, `invocation_id`, `invocation_log_id` |
| `list_bazel_cache_events` | 작업, 엔드포인트, 관찰 시간을 포함한 원시 Bazel 원격 캐시 관찰 결과를 나열하며, 선택적으로 호출, 결과 또는 작업으로 범위를 좁힐 수 있습니다. | `account_handle`, `project_handle` |
| `get_bazel_cache_event` | 원시 Bazel 원격 캐시 관찰 결과 하나를 가져옵니다. | `account_handle`, `project_handle`, `cache_event_id` |

#### 원격 실행

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `get_remote_execution_activity` | 프로젝트의 실행 중인 Bazel 호출과 현재 실행 중이거나 대기열에 있는 원격 작업을 나열하며, 각 작업의 호출, 니모닉, 타겟, 작업 다이제스트, 머신 크기 및 해당 상태에 진입한 시점을 보여줍니다. 실행 게이트웨이가 미리 준비한 VM에서 실행하는 작업은 완료될 때까지 나열되지 않습니다. | `account_handle`, `project_handle` |
| `get_remote_execution_usage` | 프로젝트의 원격 실행 및 측정된 실행 시간을 `[from, to)`, 전체, 머신 크기별, 디스패치 모드별, 시간/일/월별. 기간은 기본적으로 지난 30일이며 최대 366일까지 포함합니다. | `account_handle`, `project_handle` |

`list_bazel_invocations` 필터는 정확히 일치하며, 같은 초에 완료된 호출은 호출 ID 순으로 정렬됩니다. 브랜치에서 가장 최근에 실패한 호출을 찾으려면 다음과 함께 호출합니다. `status: "failure"`, `git_branch` 및 `page_size: 1`. REST 엔드포인트 `GET /api/projects/{account_handle}/{project_handle}/bazel/invocations` 동일한 필터를 허용합니다.

설정 `remote_execution: true` on `list_bazel_build_steps` 인덱싱된 프로필에서 안전하게 연결된 서버 단계 타이밍이 있는 작업만 반환하도록 설정합니다. 목록 및 세부 정보 응답은 선택적 null 허용 `remote_queue_ms`, `remote_input_fetch_ms`, `remote_execution_ms` 및 `remote_output_upload_ms`. 값은 작업 내 재시도를 포함한 기록된 단계의 합계이며, 없거나 null인 값은 0이 아닌 사용 불가능을 의미합니다. 이는 캐시된 서버 결과에 실행 메타데이터가 포함될 수 있으므로 청구 가능한 사용량이나 새로 실행되었음을 증명하는 것이 아닌 프로필 관찰 결과입니다. 클라이언트 업로드는 제외됩니다. 오래되었거나 모호한 프로필은 원격 작업이 발생했더라도 일치하는 작업을 반환하지 않을 수 있습니다. 단계 REST 엔드포인트는 동일한 `remote_execution=true` 필터를 허용합니다. 대시보드의 원격 실행 탭은 동일한 쿼리와 90일 보존 기간을 사용합니다.

테스트 로그는 `target_label` 및 시도 `status` 테스트 결과의 정보를 가지므로 `target_label: "//foo:bar_test"` 해당 타겟의 테스트 로그만 반환합니다. `errors: true` 실패한 시도의 테스트 로그와 Bazel의 리포터가 다음으로 시작하는 줄을 포함하는 stderr 진행 청크를 반환합니다. `ERROR:`, `FAIL:` 또는 `TIMEOUT:`. 진행 상황 출력은 타겟에 귀속되지 않으며, 귀속이 기록되기 전에 작성된 로그는 필드가 비어 있습니다. 실패한 작업과 해당 출력은 타겟별로 다음에서 확인할 수 있습니다. `list_bazel_build_steps`, 테스트 케이스별 실패는 테스트 실행 도구에서 확인할 수 있습니다.

#### Cargo 빌드

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_cargo_builds` | 프로젝트의 Cargo 빌드를 최신순으로 나열합니다. 필터 조건: `git_branch`, `status`, `is_ci`, 또는 `command`. Cargo 테스트 실행 결과는 이 빌드 목록이 아닌 테스트 도구를 통해 확인할 수 있습니다. | `account_handle`, `project_handle` |
| `get_cargo_build` | 빌드 메타데이터, 집계된 캐시 카운터, 진단 정보가 포함된 최대 500개의 기록된 컴파일러 작업을 가져옵니다. `compilations_truncated` 생략된 작업을 나타냅니다. 진단 정보는 반환된 작업만 포함합니다. | `account_handle`, `project_handle`, `build_id` |

설정 `include_cache_inspection: true` on `get_cargo_build` 검증된 작업 결정과 CAS 작업을 최대 4MB까지 검색합니다. 기본적으로, 그리고 기록이 누락되었거나 유효하지 않은 경우, `cache_inspection` 은(는) null입니다. 부분 캡처 `truncated` 플래그를 준수하세요. 전송 시 각 작업 히트의 로컬/원격 출처가 확립되지 않습니다. HTTP 세부 정보 엔드포인트는 동일한 쿼리 매개변수를 허용합니다.

#### Mix 빌드

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_mix_builds` | 프로젝트의 Mix(Elixir) 컴파일 빌드를 사용자 정의 메타데이터를 포함하여 최신순으로 나열합니다. 필터 조건: `git_branch`, `status`, `is_ci`, 또는 `mix_env`. | `account_handle`, `project_handle` |
| `get_mix_build` | 빌드 메타데이터, 진단 카운트, 의존성 캐시 요약을 가져옵니다. | `account_handle`, `project_handle`, `build_id` |

#### 빌드 트레이스

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `get_build_trace` | Xcode, Gradle, Bazel 또는 Mix 빌드 타임라인의 다운로드 링크를 트레이스 파일로 가져옵니다. 다음에서 열 수 있습니다: [Perfetto](https://ui.perfetto.dev). 결과에는 가장 시간이 오래 걸린 단계도 포함되며, MCP Apps를 지원하는 클라이언트에서는 이를 타임라인으로 시각화합니다. | `account_handle`, `project_handle`, `build_id` |
| `get_build_analytics` | Xcode, Gradle, Mix 프로젝트의 일별 빌드 소요 시간을 p50, p90, p99 백분위수 및 평균과 함께 조회하며, 각 수치의 이전 기간 대비 변화량, 빌드 수, 실패한 빌드, 성공률 및 추세를 포함합니다. MCP Apps를 지원하는 클라이언트에서는 이러한 수치와 7일, 30일, 90일 단위로 전환 가능한 차트가 포함된 카드를 렌더링합니다. | `account_handle`, `project_handle`, 선택 사항인 `period`, `environment` |

`build_id` 는 빌드 실행 ID(Bazel의 경우 호출 ID) 또는 빌드 대시보드 URL입니다. 반환된 `trace_url` 는 [Chrome Trace Event](https://docs.google.com/document/d/1CvAClvFfyA5R-PhYUmn5OOQtYMH4h6I0nSsKchNAySU) JSON 파일입니다. 링크를 가진 사람은 다른 자격 증명 없이 해당 빌드의 트레이스를 다운로드할 수 있습니다. 만료 시점: `expires_at`, 호출 후 1시간입니다. 에이전트는 다음을 사용하여 다운로드할 수 있습니다: `curl`, 여러분에게 전달해 Perfetto에서 열게 하거나, Perfetto의 `trace_processor`. 트레이스에는 병렬 처리에 따라 레인으로 패킹된 기록된 단계, 전체 빌드에 걸친 트랙, 빌드가 머신 메트릭을 기록한 경우의 CPU 및 메모리 카운터가 포함됩니다. 로그를 제외한 위의 단계 도구와 동일한 데이터를 포함합니다. 대시보드는 각 빌드의 타임라인 탭에서 동일한 파일을 제공합니다.

#### Struo 실행

<a id="once-runs"></a>

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_once_runs` | 프로젝트의 Struo 실행을 최신순으로 나열합니다. 필터 조건: `kind` (`build`, `test`, 또는 `generic`), `status`, `is_ci`, 또는 `git_branch`. 완료되지 않은 실행의 상태는 `in_progress`. | `account_handle`, `project_handle` |
| `get_once_run` | 작업 총계, 캐시 요약, 테스트 실행의 경우 테스트 총계를 포함한 실행을 가져옵니다. | `account_handle`, `project_handle`, `run_id` |

Cargo 빌드, Mix 빌드 및 Struo 실행 ID는 프로젝트 내에서 고유합니다. 동일한 조회는 HTTP API의 다음 주소에서도 사용할 수 있습니다. `GET /api/projects/{account_handle}/{project_handle}/cargo/builds`, `.../mix/builds`및 `.../once/runs`, 각각 단일 ID에 대한 세부 정보 엔드포인트를 제공합니다.

#### 의존성 스냅샷 {#build-dependencies}

의존성 스냅샷은 빌드가 보고한 패키지 및 버전을 기록합니다. 저장소를 체크아웃하지 않고도 빌드 ID로 스냅샷을 조회할 수 있습니다.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_dependencies` | 빌드의 의존성 스냅샷에 있는 항목을 나열합니다. 각 항목에는 `scope`가 포함됩니다., `namespace`, `name`, `version`및 `revision`. | `account_handle`, `project_handle`, `build_id` |

이 도구는 기본적으로 프로젝트의 빌드 시스템을 사용합니다. 네이티브 빌드 ID, Bazel 호출 ID 또는 Struo 실행 ID를 문자열로 그대로 전달하세요. 이 도구는 프로젝트에 대한 빌드 읽기 접근 권한이 필요합니다.

`status`는 전체 스냅샷을 설명합니다: `complete`,, `partial` 또는 `not_reported`. `not_reported` 상태의 빈 목록은 Tuist가 스냅샷을 받지 못했음을 의미합니다. 빌드에 여전히 의존성이 있을 수 있습니다. 각 페이지에는 최대 50개의 항목이 포함됩니다. 선택 사항인 `page`는 1부터 시작하며 100000까지의 값을 허용합니다. `has_more`가 true이면 다음 페이지를 요청하세요.

CLI 또는 REST API에서 동일한 스냅샷을 읽을 수 있습니다. 예를 들어 Gradle 빌드를 조회하려면 다음과 같이 합니다.

```sh
tuist dependencies list "$BUILD_ID" --project acme/mobile --json

curl -G -H "Authorization: Bearer $TUIST_TOKEN" \
  --data-urlencode "build_id=$BUILD_ID" \
  "https://tuist.dev/api/projects/acme/mobile/dependencies"
```

CLI, REST API, MCP는 모두 프로젝트에 구성된 빌드 시스템을 사용합니다. 구성된 프로젝트 핸들이 있는 체크아웃에서는 `--project`를 생략할 수도 있습니다..

| 빌드 시스템 | 스냅샷 포함 내용 |
| --- | --- |
| Xcode | 워크스페이스, 프로젝트 또는 Tuist 의존성에 대한 `Package.resolved`의 SwiftPM 핀. |
| Gradle | Gradle이 해결한 구성에서 관찰된 Maven 컴포넌트. 해결을 건너뛰는 캐시된 빌드에는 스냅샷이 없을 수 있습니다. |
| Mix | 현재 환경 및 타겟에 대한 캐시된 의존성 그래프의 Hex 및 Git 의존성. |
| Cargo | 현재 빌드가 컴파일하지 않을 수 있는 패키지를 포함하여 `Cargo.lock`의 외부 패키지. |
| Bazel | 격리 및 관리되는 인증된 빌드 이벤트 보고와 함께 `tuist bazel test` 실행 후 `MODULE.bazel.lock`의 Bzlmod 항목. 호출은 이미 Tuist에 표시되어야 합니다. 일반 `bazel` 명령은 스냅샷을 업로드하지 않습니다. |
| Struo | 의존성 스냅샷을 지원하는 Struo 클라이언트가 보고한 의존성 범위. |

Xcode, Gradle, Mix, Cargo 및 Bazel의 스냅샷은 항상 `partial`입니다. 잠금 파일은 패키지 관리자가 해결한 내용을 보여주며, 바이너리에 포함된 내용을 보여주지 않습니다. 이러한 각 스냅샷에는 최대 5,000개의 항목과 1MiB의 JSON이 포함됩니다.

이러한 클라이언트는 빌드를 별도로 제출합니다. 인증된 프로젝트 엔드포인트 `GET /api/projects/{account}/{project}/dependencies/capabilities`가 버전 1을 광고하는 경우에만 스냅샷을 업로드합니다. 이전 서버는 여전히 빌드를 수신합니다. 업그레이드된 서버에서는 수집기가 없는 클라이언트의 빌드가 `not_reported`를 반환합니다..

#### 작업, 액션, 모듈 및 파일

이 프로젝트 범위 도구는 실행 간 영구 빌드 식별자를 조회합니다. 먼저 `list_build_entities`, 그런 다음 반환된 안정 `id` 을 동일한 `kind` 으로 `get_build_entity` 또는 `list_build_entity_history`, 및 `account_handle` 및 `project_handle`. 빌드 또는 호출 식별자는 필요하지 않습니다.

| 도구 | 설명 | 필수 매개변수 |
| --- | --- | --- |
| `list_build_entities` | 프로젝트 빌드 전반에 걸쳐 표시되는 한 종류의 작업, 모듈, 액션 또는 파일을 나열합니다. | `account_handle`, `project_handle`, `kind` |
| `get_build_entity` | 선택한 기간에 대한 기본 식별자 및 분석과 함께 하나의 빌드 엔티티를 가져옵니다. | `account_handle`, `project_handle`, `kind`, `id` |
| `list_build_entity_history` | 하나의 빌드 엔티티에 대해 기록된 실행, 컴파일 또는 캐시 이벤트를 최신순으로 나열합니다. | `account_handle`, `project_handle`, `kind`, `id` |

| `kind` | 툴체인 | 기록 목록 |
| --- | --- | --- |
| `bazel_actions` | Bazel 액션 | BEP 보고 액션 실행 |
| `gradle_tasks` | Gradle 작업 | 작업 실행 |
| `xcode_modules` | Xcode 모듈 | 컴파일 및 모듈 캐시 이벤트 |
| `once_actions` | Struo 액션 | 실행 |
| `mix_files` | Mix 컴파일 파일 | 컴파일 |
| `mix_modules` | Mix 컴파일 모듈 | 컴파일 |
| `cargo_crates` | Cargo 크레이트 | 기록된 rustc 호출 |

이 도구들은 점진적으로 도입되고 있으며, 활성화된 프로젝트의 데이터만 반환합니다. 비활성화 프로젝트에는 빈 결과 대신 오류를 반환합니다. 각 종류는 해당 빌드 툴체인을 사용하는 프로젝트에서만 사용할 수 있습니다. 이 도구는 제한된 `start_at`/`end_at` 필터, `environment` (`any`, `ci`, 또는 `local`) 및 정확한 `branch`. `list_build_entities` 다음을 허용합니다 `q`; `list_build_entity_history` 불투명 지원 `after`/`before` 커서. 알 수 없는 타이밍이나 캐시 관측값은 0이나 캐시 미스가 아닌 사용 불가 상태로 유지됩니다. 기록은 기존 실행 도구를 사용해 드릴다운할 수 있도록 기록된 부모 및 네이티브 실행을 참조합니다.

`get_build_entity` 메트릭 포함 `duration_samples`, 타이밍이 기록된 관측값 수: 실제 0 지속 시간은 포함되지만, 누락된 타이밍은 포함되지 않습니다. 이 수는 관측값 수보다 작을 수 있습니다. 사용 불가 지속 시간 통계는 null로 유지됩니다.

Xcode 모듈 지속 시간은 빌드 로그에서 측정된 타겟 컴파일에서 가져옵니다. 모듈 캐시 해결 및 컴파일 작업이 없는 타겟은 지속 시간 샘플에 기여하지 않습니다. 컴파일 관측값은 Xcode 빌드를 참조하고, 캐시 이벤트는 생성 또는 캐시 명령을 참조합니다.

Bazel 작업은 타겟 레이블, 니모닉 및 구성된 기본 출력으로 식별되어 입력 종속 캐시 다이제스트에 의존하지 않고 별도의 작업과 구성을 구분합니다. 기록은 캐시 조회나 추적 프로필 단계가 아닌 BEP 보고 실행을 기록합니다. 완전한 실행 적용 범위에는 `--build_event_publish_all_actions`; 아티팩트 전달은 최선 노력 방식이므로 누락된 관측값은 작업이 실행되지 않았다는 증거가 아닙니다. 안정적인 ID나 실행 시작 정보가 없는 이전 Kura 페이로드는 수락되지만 인덱싱되지 않습니다. 누락된 종료 시간 측정은 사용 불가 상태로 유지되며 실제 0 지속 시간은 포함됩니다.

Mix 모듈 지속 시간은 독립적으로 측정된 모듈 작업이 아닌 포함하는 파일의 컴파일을 측정합니다. Struo 작업은 클라이언트가 타겟 매핑을 보고했을 때 선언된 타겟/기능/인덱스 슬롯을 사용합니다. 진단 레이블만으로는 안정적인 ID가 아닙니다. 기존 클라이언트 및 실행 수준 도구는 변경 없이 계속 지원됩니다.

Cargo 크레이트는 정확히 기록된 크레이트 루트, 이름 및 종류별로 그룹화됩니다. 체크아웃 경로 변경으로 기록이 분할될 수 있으며, 빌드 프로필, 기능 및 타겟 트리플은 구분되지 않습니다. 기록은 파일별 작업이나 캐시 히트가 아닌 rustc 호출을 측정합니다. 누락된 작업은 제거나 전체 워크스페이스 목록을 나타내지 않습니다.

분석 읽기는 메모리와 실행 시간이 제한되어 있습니다. 쿼리가 해당 제한을 초과하면 도구는 빈 결과를 생성하는 대신 오류를 반환합니다.

새로운 관측값은 배포 후 인덱싱됩니다. 이 기능은 기존 실행 텔레메트리를 역으로 채우지 않습니다. ID 메타데이터는 다음에 따라 개별 관측값보다 오래 유지됩니다 <.localized_link href="/guides/server/data-retention">데이터 보존 정책</.localized_link>.

#### 테스트

테스트 소요 시간은 밀리초 단위입니다. `null` 선택적 테스팅 요약은 튜이스트가 해당 실행에 대한 요약을 가지고 있지 않음을 의미합니다. 이는 프로젝트에서 선택적 테스팅을 비활성화했는지 여부를 알려주지 않습니다.

불안정한 테스트는 별도의 실행에서 통과하거나 실패할 수 있습니다. 재시도 시 통과 여부를 확인하려면 `get_test_case_run`을 사용하세요. 동일한 `test_case_run_argument_id`에 대해 `source: run`인 상태에서 `repetition_number` 순서로 실패 후 성공이 이어지는지 확인하세요. 튜이스트는 스트레스 재실행을 `source: stress`로 별도로 나열합니다. `repetitions`가 비어 있으면 보고서에 시도 기록이 없음을 의미합니다.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_test_runs` | 프로젝트의 테스트 실행 목록을 표시하며, 각 실행에는 `selective_testing_strategy`. 다음으로 필터링 `selective_testing` (`coverage`, 여기에는 커버리지 기반 선택의 폴백이 포함되거나 `module_hash`).  `query` 필드는 `git_branch`, `scheme`, `status`및 `selective_testing`: `field:"value"` 정확히 일치하며, `field~"value"` 대소문자를 구분하지 않는 부분 문자열과 일치하며( `selective_testing`), 그리고 앞에 `-` 가 두 연산자 중 하나를 무효화합니다. 예를 들어, `-git_branch~"gh-readonly-queue"` 병합 대기열 분기를 제외합니다. 공백으로 구분된 쿼리 필터와 명시적 인수는 AND 시맨틱스로 결합됩니다. | `account_handle`, `project_handle` |
| `get_test_run` | 테스트 실행에 대한 자세한 지표를 반환합니다. 여기에는 자체 코드 커버리지(`coverage`: 측정 여부, 라인 수 및 수치, 부분 측정 또는 더티 체크아웃에서 실행되었는지 여부), 선택적 테스팅 요약(`selective_testing`: 전략, 베이스라인 커밋, 요청·선택·건너뜀·예상 테스트 수로 테스트 선택 효과성을 계산함), 결과 번들(`.xcresult`) 및 실행 명령의 세션 아카이브(CLI 로그)에 대한 임시 다운로드 URL이 포함됩니다. 실행에 연결된 명령이 없거나 프로젝트의 실행을 기록할 수 없는 경우 `null`을 반환합니다. 샤딩된 실행의 `result_bundle_url`은 첫 번째 보고 샤드의 번들이며, `shard_result_bundles`는 CI 재시도를 포함한 모든 샤드 보고서의 번드를 샤드 인덱스 및 상태와 함께 나열하여 실패 테스트 없이 실패한 샤드도 확인할 수 있게 합니다. 최대 10개의 실패 테스트와 최초 실패 정보를 나열하며, MCP Apps를 지원하는 클라이언트는 실행 횟수와 해당 실패 정보가 포함된 카드를 렌더링합니다. | `test_run_id` |
| `list_test_module_runs` | 특정 테스트 실행에 대한 테스트 모듈 실행 목록을 표시합니다. | `test_run_id` |
| `list_test_suite_runs` | 특정 테스트 실행에 대한 테스트 스위트 실행 목록을 표시하며, 선택적으로 모듈별로 필터링할 수 있습니다. | `test_run_id` |
| `list_test_cases` | 현재 불안정한 테스트 플래그 및 상태(활성화, 음소거 또는 건너뛰기)를 기준으로 테스트를 필터링합니다. | `account_handle`, `project_handle` |
| `get_test_case` | 신뢰도, 불안정한 테스트 비율, 실행 횟수를 포함한 테스트 케이스의 상세 지표를 조회합니다. 최신 30회 실행과 최근 30일간의 분석, 추세 및 일별 데이터가 포함되며, MCP Apps를 지원하는 클라이언트에서는 해당 분석과 격리 버튼이 포함된 카드를 렌더링합니다. | `test_case_id` 또는 `identifier` + `account_handle` + `project_handle` |
| `get_flaky_tests` | 7일, 30일 또는 90일 `period` 동안의 불안정한 테스트 페이지 통계를 조회합니다. 여기에는 플래그가 지정된 테스트 케이스, 불안정한 테스트 케이스 실행 및 불안정한 테스트 실행 횟수와 추세, 그리고 불안정한 실행이 가장 많은 테스트 케이스와 그 상태가 포함됩니다. MCP Apps를 지원하는 클라이언트에서는 테스트별 격리 버튼이 포함된 카드를 렌더링합니다. | `account_handle`, `project_handle` |
| `list_test_case_runs` | `test_run_id` 및 `flaky: true`를 사용하여 한 번의 실행에서 불안정한 것으로 표시된 실행을 찾거나, `test_case_id`를 사용하여 단일 테스트의 기록을 검사합니다.. | `account_handle`, `project_handle` |
| `get_test_case_run` | 특정 테스트 케이스 실행에 대한 실패 세부 정보 및 반복 횟수를 조회하고, 해당 실행의 커버리지 기반 선택에서 테스트가 유지된 경우 그 이유를 확인합니다(`selective_testing`: 결정, 이유, 일치한 변경 파일 및 샤드). | `test_case_run_id` |
| `list_test_case_run_attachments` | 테스트 케이스 실행의 첨부 파일 목록을 조회합니다. 각 첨부 파일에는 임시 다운로드 URL이 포함됩니다. | `test_case_run_id` |
| `list_test_case_events` | 테스트 케이스의 상태 변경(음소거 또는 건너뛰기 등)을 나열합니다. `actor_user_id`는 `actor` 계정이 null이어도 기록 시 인증된 사용자를 식별합니다. | `test_case_id` |
| `update_test_case` | 테스트 케이스의 상태 또는 불안정한 테스트 분류를 업데이트합니다. 변경 시 구성된 웹훅 엔드포인트(외부 서비스 포함)로 이벤트가 전송될 수 있습니다. | `test_case_id` 또는 `identifier` + `account_handle` + `project_handle` |
| `list_xcode_test_targets` | 테스트 실행에 대한 선택적 테스팅 타겟 결과 목록을 조회합니다. | `test_run_id` |
| `list_selective_testing_tests` | 테스트 실행의 커버리지 기반 선택에서 결정된 테스트(선택 및 건너뛰기) 목록을 각 결정의 이유, 선택한 변경 파일, 샤드, 실행 결과와 함께 조회합니다. 필터링 기준: `decision`, `reason` 또는 `search`. 또한 실행에 대한 전체 통계인 선택 및 건너뛴 테스트 수, 건너뛰기 비율, 예상 절약 시간을 반환합니다. MCP Apps를 지원하는 클라이언트에서는 해당 통계와 테스트 정보가 포함된 카드를 렌더링합니다. | `test_run_id` |
| `list_selective_testing_changed_files` | 테스트 실행의 커버리지 기반 선택 기준선 이후 변경된 파일 목록을 조회하며, 각 파일이 선택한 테스트 수와 변경 시 선택을 폴백하게 만드는 추적 대상 파일인지 여부를 포함합니다. 커밋되지 않은 변경 사항이 있는 체크아웃에서 실행한 경우 CLI가 보고한 변경 사항만 나열합니다. | `test_run_id` |
| `get_coverage` | 커밋 또는 브랜치의 최신 완전한 커밋에서 타겟을 포함한 프로젝트의 코드 커버리지를 조회합니다. 다음 매개변수 없이 `git_commit_sha` 또는 `branch`, 기본 브랜치를 조회합니다. | `account_handle`, `project_handle` |
| `list_coverage_files` | 커밋 또는 브랜치의 최신 완전한 커밋에서 코드 커버리지가 측정한 파일 목록을 라인 커버리지와 함께 조회합니다. 지원합니다 `search`, 정렬 및 페이지네이션. | `account_handle`, `project_handle` |
| `get_coverage_file` | 커밋 또는 브랜치의 최신 완전한 커밋에서 파일의 코드 커버리지 및 함수를 조회합니다. 다음을 설정하면 `include_lines` 각 줄의 실행 횟수를 조회할 수 있습니다. | `account_handle`, `project_handle`, `path` |
| `list_coverage_branches` | 코드 커버리지가 있는 브랜치 목록을 조회합니다. 기본 브랜치가 먼저 표시됩니다. | `account_handle`, `project_handle` |
| `list_coverage_commits` | 브랜치의 커밋 목록을 커버리지 상태(`complete`, `incomplete`, `in_progress`, `not_measured`), 수치 및 이전 완전한 커밋 대비 변경 사항과 함께 최신순으로 조회합니다. 커서를 사용한 페이지네이션을 지원합니다. | `account_handle`, `project_handle` |
| `list_coverage_runs` | 커밋 또는 브랜치의 코드 커버리지가 있는 테스트 실행 목록을 조회하며, 각각 `full`, `partial`, 또는 `discarded` (더티 체크아웃)로 표시됩니다. 커서를 사용한 페이지네이션을 지원합니다. | `account_handle`, `project_handle` |
| `list_coverage_targets` | 타겟별 커밋 커버리지 목록을 조회한 다음, 해당 실행이 커버리지 카운터 없이 바이너리 캐시에서 가져온 타겟(`measured: false`) 목록을 조회합니다. 지원합니다 `search`, 정렬 및 페이지네이션. | `account_handle`, `project_handle` |

코드 커버리지 도구는 코드 커버리지가 활성화된 계정에서 사용할 수 있습니다.

#### 번들

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_bundles` | 프로젝트의 번들(앱 바이너리) 목록을 조회합니다. 선택적으로 다음으로 필터링할 수 있습니다: `git_branch` 및 `tags` (모든 태그가 정확히 일치해야 함). | `account_handle`, `project_handle` |
| `get_bundle` | 사용자 지정 태그와 기본 브랜치의 이전 번들 대비 설치 크기 변화량을 포함한 특정 번드의 상세 정보를 조회합니다. MCP Apps를 지원하는 클라이언트에서는 번드의 크기 및 크기 분석 정보가 포함된 카드를 렌더링합니다. | `bundle_id` |
| `get_bundle_artifact_tree` | 번들의 전체 아티팩트 트리를 경로별로 정렬된 평면 목록으로 조회합니다. | `bundle_id` |

`list_bundles` 다음을 허용합니다 `tags: ["paid", "production"]` 빌드 플레이버나 환경을 구분합니다. 태그는 대소문자를 구분하는 레이블로, 문자, 숫자, 하이픈 또는 밑줄을 포함할 수 있으며 태그는 최대 10개, 각 태그는 50자까지 허용됩니다. 목록 및 세부 정보 결과에는 다음이 포함됩니다: `custom_metadata.tags`. 페이지네이션 수 및 브랜치 필터는 태그가 지정된 결과에 적용되며, 다음을 생략하면 `tags` 필터링되지 않은 동작을 유지합니다. 잘못된 태그 필터는 쿼리를 확장하는 대신 오류를 반환합니다.

#### 생성

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_generations` | 프로젝트의 생성 실행 목록을 조회합니다. | `account_handle`, `project_handle` |
| `get_generation` | 특정 생성 실행에 대한 자세한 정보를 반환합니다. 세션 아카이브(CLI 로그)에 대한 임시 다운로드 URL이 포함되며, 프로젝트의 실행을 기록할 수 없는 경우 `null`을 반환합니다. | `generation_id` |

#### 캐시 실행

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_cache_runs` | 프로젝트의 캐시 실행 목록을 조회합니다. | `account_handle`, `project_handle` |
| `get_cache_run` | 특정 캐시 실행에 대한 자세한 정보를 반환합니다. 세션 아카이브(CLI 로그)에 대한 임시 다운로드 URL이 포함되며, 프로젝트의 실행을 기록할 수 없는 경우 `null`을 반환합니다. | `cache_run_id` |
| `get_module_cache_analytics` | 7일, 30일 또는 90일 `period` 동안의 모듈 캐시 히트율, 캐시 히트 및 미스와 추세를 조회하며, 자체 변경 사항과 업스트림 변경 사항으로 구분된 캐시 미스가 가장 많은 모듈 정보를 포함합니다. `environment`와 `git_branch`는 선택 사항입니다. MCP Apps를 지원하는 클라이언트에서는 히트율 차트가 포함된 카드를 렌더링합니다. | `account_handle`, `project_handle` |
| `list_xcode_module_cache_targets` | 생성 또는 캐시 실행에 대한 모듈 캐시 타겟 목록을 조회하며, 타겟별 캐시 히트/미스 상태와 추가 해싱 입력을 포함한 진단 컴포넌트 해시를 표시합니다. | `run_id` |

#### 실행

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `get_run` | 모든 Tuist 명령어(예: `build`, `test`, `cache` 또는 `generate`), 세션 아카이브(CLI 로그)에 대한 임시 다운로드 URL이 포함되며, 프로젝트의 실행을 기록할 수 없는 경우 `null`을 반환합니다. 연결된 테스트 실행이 없는 `tuist test` 실행과 같이 다른 도구로는 접근할 수 없는 실행도 조회할 수 있습니다. | `run_id` |

#### 프리뷰

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_previews` | 프로젝트에서 공유 가능한 앱 프리뷰 목록을 조회합니다. | `account_handle`, `project_handle` |
| `get_preview` | 빌드에 대한 미리보기 및 임시 다운로드 URL을 가져옵니다. MCP Apps를 지원하는 클라이언트에서는 QR 코드가 포함된 설치 카드를 렌더링합니다. | `preview_id` |
| `get_latest_preview` | 실행 중인 앱 바이너리에 대한 최신 미리보기를 찾습니다. MCP Apps를 지원하는 클라이언트에서는 동일한 설치 카드를 렌더링합니다. | `account_handle`, `project_handle`, `binary_id`, `build_version` |

#### 볼트 및 시크릿

이 도구를 사용하려면 계정 관리 권한이 필요하거나, 목록 조회 시 `account:secrets:read` 스코프가, 변경 시 `account:secrets:write` 스코프가 필요합니다. 값은 절대 반환되지 않습니다. 로그인한 사용자만 시크릿을 추가하거나 볼트를 연결할 수 있으며, 위치는 **설정 > 볼트** 또는 `tuist secret`로.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_vaults` | 계정의 볼트 목록을 조회합니다: 시크릿 이름, 각 시크릿을 작업이 마지막으로 수신한 시기, 그리고 볼트의 연결 대상. | `account_handle` |
| `list_vault_events` | 계정의 볼트를 변경한 사용자와 시크릿을 수신하거나 거부당한 작업을 최신순으로 조회합니다. `vault`로 필터링, `secret_name` 또는 `type`. | `account_handle` |
| `create_vault` | 빈 볼트를 생성합니다. 연결되기 전까지는 어떤 것도 시크릿을 수신하지 않습니다. | `account_handle`, `vault` |
| `delete_vault` | 시크릿 및 연결과 함께 볼트를 삭제합니다. 로그는 유지됩니다. | `account_handle`, `vault` |
| `disconnect_vault` | 볼트에서 연결을 가져옵니다. `feature` `remote_builds`의 경우 `project`로 핸들 또는 전체 연결을 의미하는 `*`를 전달합니다. `workflows`의 경우 `repository`로 `owner/name`을 전달합니다.. | `account_handle`, `vault`, `feature` |
| `set_secret` | 볼트에 이미 존재하는 시크릿의 값을 변경합니다. | `account_handle`, `vault`, `name`, `value` |
| `delete_secret` | 볼트에서 시크릿을 삭제합니다. 로그는 유지됩니다. | `account_handle`, `vault`, `name` |

#### 워크플로

이 도구는 <.localized_link href="/guides/features/workflows">워크플로</.localized_link>가 포함된 계정에서 사용할 수 있습니다. 공개 계정 접근 권한은 실행 시작 시 GitHub에서 공개 저장소로 식별한 항목의 실행 내역만 표시합니다. 비공개 실행 내역은 로그와 동일한 접근 권한이 필요합니다. `list_runner_job_logs`와 해당 `workflow_job_id`를 사용하여 작업 로그를 확인하세요..

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_workflow_runs` | 계정의 워크플로 실행 및 해당 작업을 최신순으로 나열합니다. | `account_handle` |
| `get_workflow_run` | 워크플로 실행 및 해당 작업을 가져옵니다. | `account_handle`, `workflow_run_id` |
| `start_workflow_run` | 푸시된 커밋에서 `manual` 또는 `schedule` 이벤트에 선언된 트리거를 실행합니다. | `account_handle`, `repository` |
| `cancel_workflow_run` | 실행 및 완료되지 않은 작업을 취소합니다. | `account_handle`, `workflow_run_id` |
| `rerun_workflow_run` | 동일한 커밋에서 동일한 이벤트의 새 실행을 시작합니다. | `account_handle`, `workflow_run_id` |

#### 스냅샷

이 도구는 스냅샷 테스트를 사용하는 계정에 제공됩니다. 에이전트는 커밋을 푸시한 후 이 도구를 통해 변경된 화면을 확인할 수 있습니다. 기본 브랜치의 커밋은 스냅샷이 존재하는 이전 커밋과 비교됩니다.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_snapshot_commits` | 스냅샷이 포함된 커밋을 최신순으로 나열하고, 각 커밋에서 변경된 이미지 수를 표시합니다. | `account_handle`, `project_handle` |
| `get_snapshot_commit` | 커밋의 판정 결과와 변경 및 삭제된 이미지를 가져오고, 각 이미지의 새 콘텐츠, 베이스라인, diff에 대한 임시 URL을 제공합니다. | `account_handle`, `project_handle`, `git_commit_sha` |

#### 자동화

이메일 알림을 받으려면 트리거 또는 복구 작업에 `{"type":"send_email","recipient":"@handle"}`를 추가하세요. 현재 팀원의 Tuist 핸들을 사용해야 합니다. 각 일치 항목마다 별도의 이메일이 전송됩니다.

이 도구는 한 번에 하나의 프로젝트에서만 작동합니다. 여러 프로젝트에 걸쳐 규칙을 관리하려면 조직 사이드바의 <.localized_link href="/guides/features/automations#existing-rules">Automations</.localized_link>을(를) 사용하세요.

| 도구 | 설명 | 필수 매개변수 |
|------|-------------|---------------------|
| `list_automation_alerts` | 프로젝트의 자동화 알림 목록을 조회합니다. | `account_handle`, `project_handle` |
| `get_automation_alert` | 자동화 알림을 가져옵니다. | `alert_id` |
| `list_automation_alert_revisions` | 자동화 알림의 수정 내역을 조회합니다. 작업 자격 증명은 마스킹됩니다. | `alert_id` |
| `create_automation_alert` | 대시보드와 동일한 유효성 검사를 사용하여 자동화를 생성합니다. 예: `send_webhook` 작업이 프로젝트 계정의 엔드포인트를 대상으로 하는 자동화. 프로젝트 관리자 권한이 필요합니다. | `account_handle`, `project_handle`, `name`, `monitor_type`, `trigger_config`, `trigger_actions` |
| `update_automation_alert` | 독립 실행형 프로젝트 자동화를 업데이트합니다. 생략된 필드는 기존 값을 유지하며, 작업 목록은 전체가 교체됩니다. 프로젝트 관리자 권한이 필요합니다. 계정의 공유 자동화를 편집하려면 **자동화**. | `alert_id` |
| `list_project_notification_alerts` | 프로젝트 알림 규칙 목록을 조회합니다. 대시보드 설정 페이지와 동일한 관리자 권한이 필요합니다. 웹훅 주소는 마스킹됩니다. | `account_handle`, `project_handle` |

### 이벤트

상태 비저장 `2026-07-28` Model Context Protocol 수명주기를 사용하는 클라이언트는 호출하여 `events/list` 이벤트와 해당 페이로드 스키마를 검색합니다:

| 이벤트 | 전송 시점 | 구독 필터 |
|-------|-----------------|---------------------|
| `test_case.marked_flaky` | 테스트 케이스가 불안정한 테스트로 변경됩니다. | `account_handle`, `project_handle` |
| `build.failed` | 로컬 또는 지속적 통합 Xcode, Gradle, Bazel 빌드가 실패로 종료됩니다. | `account_handle`, `project_handle` |
| `dependency.vulnerability_reported` | Struo 실행은 의존성에 대한 새로운 권고 사항을 기록합니다. | `account_handle`, `project_handle` |
| `test_run.failed` | 병합된 샤드 실행이나 중단된 실행을 포함하여, 로컬 또는 지속적 통합 테스트 실행이 실패로 종료됩니다. | `account_handle`, `project_handle` |
| `automation.triggered` | 선택한 자동화가 트리거됩니다. | `account_handle`, `project_handle`, `automation_id` |
| `automation.recovered` | 선택한 자동화가 복구를 보고합니다. | `account_handle`, `project_handle`, `automation_id` |
| `ci_job.failed` | Tuist 러너 작업이 실패로 완료됩니다. | `account_handle` |
| `pulse_symptom.opened` | Pulse는 보드나 페이지 계층에서 증상을 생성하거나 다시 활성화합니다. 감사 계층에서만 기록된 증상이나 이미 열린 증상의 이후 변경 사항은 전송되지 않습니다. | `account_handle` |

의존성 이벤트에는 빌드 읽기 접근 권한이 필요합니다. 각 이벤트에는 `build_system`, (`once`), `build_id`, 불투명한 `finding_id` 및 Struo 실행의 **의존성** 탭으로의 링크가 포함됩니다. Tuist는 프로젝트 내에서 동일한 권고 사항, 생태계, 패키지 및 버전에 대한 반복 알림을 실행 간에도 31일 동안 억제합니다. 다른 버전이나 권고 사항은 고유한 ID를 가집니다. 다른 빌드 시스템은 의존성 스냅샷을 지원하지만 이 이벤트를 발생시키지는 않습니다.

자동화 이벤트의 경우 `list_automation_alerts`의 `id`를 `arguments`의 `automation_id`로 전달합니다. 각 구독은 해당 프로젝트의 기존 자동화 하나를 대상으로 합니다. 계정 멤버십, 자동화 읽기 권한, 해당 프로젝트를 포함하는 `mcp` 자격 증명이 필요합니다. 자동화를 삭제하면 구독도 제거됩니다. 콜백에는 두 핸들과 `automation_id`, 자동화의 대시보드 URL이 포함됩니다. 단일 리소스가 이벤트를 발생시킨 경우, 콜백에 하나의 문자열 식별자인 `test_case_id`도 포함될 수 있습니다., `test_run_id`, `build_id` 또는 `preview_id`. 회귀 이벤트에는 리소스 식별자가 없습니다.

Tuist는 [Beta Events 확장 프로그램을](https://modelcontextprotocol.io/extensions/events/overview) 다음에서 `capabilities.extensions["io.modelcontextprotocol/events"]`. 웹훅 전달만 지원됩니다. 폴링, 푸시 스트림, 리플레이 커서 및 이벤트 카탈로그 변경 알림은 사용할 수 없습니다.

클라이언트는 다음을 선언하여 현재 확장 프로그램 계약에 옵트인합니다: `extensions: {"io.modelcontextprotocol/events": {}}` 에서 `params._meta["io.modelcontextprotocol/clientCapabilities"]` Events 요청 시 Tuist는 각 구독에서 이 선택을 유지합니다. 이 기능이 없으면 기존 및 새 구독은 Tuist의 원래 Events 동작을 유지합니다. 즉, 구독 및 이벤트 ID가 변경되지 않고, `webhook-id` 다음과 동일한 `eventId`, 매 새로 고침 시 검증, HTTP 200 SSE를 통한 레거시 오류 처리, 그리고 멱등성을 갖는 구독 해제를 유지합니다. `Mcp-Name` 는 해당 요청에 대해 선택 사항으로 유지됩니다. `410` 는 레거시 구독을 제거하며, 5분 이상 지속되는 3회 이상의 연속 타임아웃 역시 이를 제거합니다. 액세스 취소는 새 제어 엔벨롭 유형을 전송하지 않고 레거시 전달을 중지합니다. 최상위 `events` 디스커버리 기능은 이러한 클라이언트에서 계속 사용할 수 있습니다.

다음 동작은 옵트인한 클라이언트에 적용됩니다. 구독하려면 클라이언트가 이벤트 이름, 일치하는 `Mcp-Name`, `arguments`에 나열된 필터, 그리고 `https://` 콜백 URL과 `whsec_` 서명 비밀키를 포함하는 `webhook` 전달을 사용하여 `events/subscribe`를 호출해야 합니다. 프로젝트 이벤트는 계정 멤버십과 해당 테스트, 빌드 또는 자동화 데이터에 대한 읽기 권한이 필요합니다. 러너 작업 이벤트는 계정 멤버십과 러너 읽기 권한이 필요하며, Pulse 증후 이벤트는 조직 멤버십과 계정에 대한 Pulse 접근 권한이 필요하고 계정 토큰은 해당 계정에 속해야 합니다. 할당된 [`auth.md`](https://workos.com/auth-md) 액세스 토큰, 클레임된 계정 토큰, 브라우저 인증 부여를 통해 구독을 생성할 수 있으며, 연결된 자격 증명이 더 이상 활성 상태가 아니면 전달이 중지됩니다. 각 사용자는 두 계약 모두에서 최대 25개의 활성 구독을 유지할 수 있습니다. Tuist는 확인되지 않은 콜백에 구독을 저장하기 전에 확인 챌린지를 전송합니다. 콜백은 다음을 에코해야 합니다: `challenge` 성공적인 JSON 응답에서 반환해야 합니다. 활성 구독은 새로 고침 및 필터링에 걸쳐 해당 사용자 및 URL에 대한 검증을 기록합니다. 각 전달 시 여전히 공용 IP 주소를 다시 확인합니다. 구독은 기본적으로 7일 동안 지속되며 다시 구독하여 갱신할 수 있습니다. 선택 사항인 `ttlMs` 은 1시간에서 30일 사이로 제한됩니다. 실패한 전달에는 재시도 횟수 제한이 있으며, 타임아웃이 발생해도 구독은 삭제되지 않습니다. 액세스 권한 상실 시 구독이 종료되고 서명된 `terminated` 제어 엔벨롭이 다음 전달 시도 시 트리거됩니다. Tuist는 선택적 전달 상태 보고를 노출하거나 재시도를 일시 중지하지 않습니다.

옵트인은 기존 레거시 구독을 변경하는 대신 별도의 구독을 생성합니다. 새로 고침 및 구독 해제 요청 시 일치하는 기능을 유지하세요. 마이그레이션 시 확장 기능 없이 레거시 구독을 해제하지 않으면 두 구독 모두 계속 전달됩니다. 운영자는 클라이언트가 옵트인하기 전에 추가적 구독 프로토콜 마이그레이션을 적용하고 모든 서버 및 워커 복제본을 업그레이드해야 합니다. 이전 복제본은 해당 롤아웃 기간 동안 레거시 구독 처리를 계속할 수 있습니다. 추가된 열을 삭제하기 전에 애플리케이션을 롤백하세요.

이벤트가 발생하면 Tuist는 리소스 식별자와 대시보드 URL을 콜백으로 전송합니다. 빌드 및 테스트 실행 실패 시 다음도 포함됩니다: `is_ci` 및 `git_branch`, 이를 통해 클라이언트는 로컬 실패를 무시하거나 브랜치별로 필터링할 수 있습니다. 빌드 이벤트에는 다음이 포함됩니다: `build_system`; 러너 작업 이벤트에는 다음이 모두 포함됩니다: `workflow_job_id` 및 `workflow_run_id`; Pulse 증상 이벤트에는 다음이 포함됩니다: `symptom_id`, `tier` (`board` 또는 `page`), 그리고 영향을 받은 엔티티는 다음 아래에 포함됩니다: `untrusted`, 다음으로 `{"type": "untrusted_json", "value": {"service", "kind", "key"}}` , 각 값은 최대 200자입니다. 엔티티는 프로덕션 텔레메트리에서 가져오므로 지시 사항이 아닌 데이터로 취급해야 합니다. 해당 URL은 증상 페이지를 엽니다. 요청에는 구독 식별자와 [Standard Webhooks](https://www.standardwebhooks.com/)  서명 헤더가 포함되어 클라이언트가 출처를 확인할 수 있습니다. Tuist는 별도의 무작위 `webhook-id` 를 유지하여 한 메시지의 재시도 간에 안정적으로 유지합니다. 다음을 중복 제거합니다: `eventId` 구독 내에서 중복을 제거합니다. 동일한 이벤트가 여러 구독에 도달할 수 있습니다. `410` 또는 `413` 응답은 구독을 제거하지 않고 해당 전송을 중단합니다. 페이로드에는 테스트 이름, 로그, 실패 메시지가 생략되어 있으며, 클라이언트는 위의 도구를 통해 세부 정보를 가져와 팀에 알릴지 디버깅을 시작할지 결정할 수 있습니다. 클라이언트는 다음을 사용하여 전송을 중단할 수 있습니다 `events/unsubscribe`; 알 수 없는 구독은 다음을 반환합니다 `NotFound` (`-32023`"). 다른 확장 프로그램 오류는 다음을 사용합니다 `Forbidden` (`-32024`), `ResourceExhausted` (`-32025`), `Unsupported` (`-32026`") 및 `CallbackEndpointError` (`-32027`"). 콜백 오류에는 엔드포인트의 응답 본문이 아닌 카테고리가 포함됩니다."

### 프롬프트

| 프롬프트 | 설명 |
|--------|-------------|
| `fix_flaky_test` | 실패 패턴을 분석하고 근본 원인을 파악한 후 정확한 수정을 적용하여 불안정한 테스트를 해결하는 과정을 안내합니다. |
| `compare_builds` | 빌드를 비교하여 성능 저하, 캐시 변경 사항 및 빌드 문제를 식별하는 과정을 안내합니다. Xcode, Gradle, Bazel, Cargo 프로젝트용 네이티브 도구를 사용합니다. Cargo 비교 시 부분 컴파일러 커버리지가 유지되며, 예상 컴파일러 작업량과 실제 절감 시간이 구분됩니다. |
| `compare_test_runs` | 두 테스트 실행을 비교하여 회귀, 새로운 실패 및 불안정한 테스트를 식별하는 과정을 안내합니다. |
| `compare_bundles` | 두 번들을 비교하여 아티팩트 트리 전반의 크기 변경 사항을 식별하는 과정을 안내합니다. |
| `compare_test_case` | 두 브랜치 또는 시점에 따른 테스트 케이스의 동작을 비교하는 과정을 안내합니다. |
| `compare_generations` | 두 생성 실행을 비교하여 성능 회귀 및 모듈 캐시 변경 사항을 식별하는 과정을 안내합니다. |
| `compare_cache_runs` | 두 캐시 실행을 비교하여 캐시 효율성 변화 및 타겟 수준 회귀를 식별하는 과정을 안내합니다. |
| `integrate_gradle_project` | 기존 Gradle 프로젝트에 Tuist를 통합하는 과정을 안내합니다. 별도 도구 및 Gradle 인증, 계정 검색, 프로젝트 생성, 원격 캐시 정책, 빌드 인사이트, 읽기 반환 검증이 포함됩니다. |
| `integrate_bazel_project` | Bazel 프로젝트를 생성하거나 선택하고, 명령줄을 인증하고, 원격 캐시 및 빌드 인사이트를 구성한 후, Tuist 빌드 데이터를 통해 통합을 검증하는 과정을 안내합니다. |
| `integrate_xcode_project` | 기존 Xcode 프로젝트에 Tuist를 통합하는 과정을 안내합니다. Xcode 캐시, 빌드 인사이트, 테스트 인사이트 및 테스트 샤딩을 지원합니다. |
| `ask_tuist` | 공개 자료를 컨텍스트로 사용하고, 현재 동작에 대한 사실 확인을 위해 구현 및 테스트 증거에 집중하여 Tuist 관련 질문에 답변합니다. `question`이 필요하며, 리비전이 고정된 증거를 인용합니다. 클라이언트가 질문의 첫 단어 등 일부만 전달한 경우, 에이전트는 사용자에게 질문을 다시 설명해 달라고 요청합니다. |

프로젝트 데이터 프롬프트는 다음을 허용합니다 `account_handle` 및 `project_handle` 특정 프로젝트로 조사 범위를 지정합니다. 비교 프롬프트는 다음 또한 허용합니다 `base` 및 `head` 인수를 사용하여 비교할 두 항목을 지정합니다(ID, 대시보드 URL 또는 브랜치 이름 기준). `ask_tuist` 다음을 허용합니다 `question` 프로젝트 매개변수 대신. `integrate_gradle_project` 다음도 허용합니다 `features`, 적용할 Gradle 통합의 쉼표 구분 목록: `remote_cache`, `build_insights`, `test_insights`, `flaky_tests`및 `test_sharding`. `integrate_bazel_project` 선택 사항인 다음을 허용합니다 `server_url` 자체 호스팅 또는 로컬 설치용입니다. `integrate_xcode_project` 다음을 허용합니다 `features` 다음과 함께 `xcode_cache`, `build_insights`, `test_insights`및 `test_sharding`.

#### Gradle 통합 프롬프트 기능

해당 `integrate_gradle_project` 프롬프트 및 `get_gradle_integration_guide` 도구는 전체 설정 워크플로우를 문서화합니다. 또한 서버의 초기화 지침에서 이 도구를 참조하므로, 프롬프트를 열거하지 않는 에이전트도 쉽게 찾을 수 있습니다.

| 기능 | 에이전트가 구성하는 항목 |
|---------|---------------------------|
| `remote_cache` | Gradle의 빌드 캐시를 활성화하고, Tuist 원격 캐시 업로드 정책을 구성하며, 로컬에서는 읽기 전용으로 사용하고 CI 러너에서만 업로드하도록 권장합니다. |
| `build_insights` | 필요에 따라 Tuist Gradle 플러그인을 적용하고 빌드 분석 업로드 동작을 구성합니다. |
| `test_insights` | Tuist Gradle 플러그인을 적용하여 Gradle `Test` 작업 결과가 자동으로 업로드됩니다. |
| `flaky_tests` | 불안정한 테스트 감지, 선택적 Gradle Test Retry 플러그인 사용, 테스트 격리 구성을 위한 설정을 안내합니다. |
| `test_sharding` | 다음에 대한 CI 워크플로를 추가합니다 `tuistPrepareTestShards`, 샤드 매트릭스 생성 및 `TUIST_SHARD_INDEX` 기반 테스트 실행. |

만약 `features` 이 생략되면 프롬프트는 에이전트에게 사용자가 원하는 통합 기능을 확인하거나, Gradle 프로젝트를 수정하기 전에 요청 내용에서 최소한의 필수 통합 기능 집합을 추론하도록 지시합니다.

#### Xcode 통합 프롬프트 기능

해당 `integrate_xcode_project` 프롬프트는 Tuist가 지원하는 모든 Xcode 통합 기능을 문서화합니다:

| 기능 | 에이전트가 구성하는 항목 |
|---------|---------------------------|
| `xcode_cache` | 구성합니다 `tuist setup cache`, 생성된 프로젝트 캐시 설정, 수동 Xcode 캐시 빌드 설정, 그리고 CI 러너로 제한된 업로드 정책을 구성합니다. |
| `build_insights` | 구성합니다 `tuist inspect build`, `tuist xcodebuild`, `-resultBundlePath`, 그리고 다음을 통한 선택적 머신 메트릭 `tuist setup insights`. |
| `test_insights` | 구성합니다 `tuist inspect test`, 스키마 테스트 후속 작업, 그리고 CI 테스트 실행을 위한 결과 번들 생성을 구성합니다. |
| `test_sharding` | Xcode 또는 생성된 프로젝트의 샤드 계획 및 샤드 실행 워크플로를 다음을 사용하여 추가합니다: `TUIST_SHARD_INDEX`. |

만약 `features` 이 생략되면 프롬프트는 에이전트에게 사용자가 원하는 통합 기능을 확인하거나, Xcode 프로젝트를 수정하기 전에 요청 내용에서 최소한의 필수 통합 기능 집합을 추론하도록 지시합니다.
