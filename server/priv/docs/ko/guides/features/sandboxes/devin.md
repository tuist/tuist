---
{
  "title": "Devin",
  "titleTemplate": ":title · 샌드박스 · 기능 · 가이드 · Tuist",
  "description": "Tuist의 macOS 및 Linux 샌드박스에서 Devin 세션을 실행하여 Devin이 Xcode로 Apple 앱을 빌드하고 테스트할 수 있도록 합니다."
}
---
# Devin {#devin}

실행 [Devin](https://devin.ai) Tuist <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>에서 세션을 실행하세요. Devin은 에이전트 루프를 계속 실행합니다. 계획, 컨텍스트, 추론은 Devin의 클라우드에 유지됩니다. 각 세션의 셸 명령, 파일 편집, 리포지토리 접근, 빌드 및 테스트 실행은 macOS 또는 Linux의 자체 Tuist 샌드박스에서 이루어집니다. macOS에서 Devin은 Xcode 및 iOS 시뮬레이터를 사용하여 Apple 앱을 빌드하고 테스트합니다.

통합은 [Devin Outposts](https://docs.devin.ai/cloud/outposts/overview)를 사용합니다. Devin을 Tuist 계정에 한 번만 연결하면 Tuist가 나머지를 처리합니다. 누군가 outpost에서 세션을 시작하면 Tuist가 해당 세션을 위한 샌드박스를 생성하고 그 안에서 Devin의 워커를 실행하므로, 에디터를 포함한 Devin의 도구들이 샌드박스의 파일에서 작동합니다. 세션이 절전 모드로 전환되면 샌드박스도 파일과 함께 일시 중지되고, 세션이 종료되면 샌드박스가 삭제되어 모든 세션이 깨끗한 환경에서 시작되고 이후에 실행 중인 프로세스가 남지 않습니다. 호스팅할 것이 전혀 없습니다.

## 요구 사항 {#requirements}

- Outposts가 포함된 Devin 계정: Pro, Max 및 Teams 계정에 제공됩니다. Dedicated Tenant 배포의 경우 Devin 계정 팀에서 활성화합니다.
- 샌드박스가 포함된 Tuist 계정 및 Devin을 연결할 해당 계정의 관리자.

## 1. 서비스 사용자 생성 {#service-user}

Devin에서 **설정 → Devin API → 서비스 사용자** 로 이동하여 역할에 **Outposts write** 권한이 있는 서비스 사용자를 생성하세요. `cog_`로 시작하는 토큰을 복사합니다. 개인 API 키는 작동하지 않습니다.

## 2. Devin을 Tuist에 연결 {#connect}

Tuist에서 계정의 **설정 → 통합**, 으로 이동하여 **연결** Devin 카드에서 클릭하고 토큰을 붙여넣으세요.

Tuist는 저장하기 전에 Devin과 토큰을 확인하므로 잘못된 토큰은 여기서 실패합니다. 토큰을 암호화하여 저장하며 다시는 표시하지 않습니다. 그런 다음 Devin 계정에 두 개의 outpost를 생성하거나 기존 outpost가 있는 경우 재사용합니다.

| Outpost | 세션 실행 환경 |
| --- | --- |
| `tuist-macos` | Xcode가 포함된 macOS, 8 vCPU, 8 GiB RAM, 30 GB 작업 공간 |
| `tuist-linux` | Linux, 4 GiB RAM, 10 GB 작업 공간 |

Tuist가 제공하면 카드에 두 outpost가 모두 나열됩니다. 하나의 Tuist 계정은 하나의 Devin 계정을 제공하며, 하나의 Devin 계정은 하나의 Tuist 계정을 제공합니다. 해당 Devin 계정에서 세션을 시작할 수 있는 모든 사용자는 연결된 Tuist 계정에서 세션을 실행하며 비용이 청구됩니다. 중지하려면 **연결 해제** 를 클릭하세요. Tuist가 실행 중 및 절전 상태인 세션의 샌드박스를 삭제합니다. 다른 Devin 계정으로 전환하려면 먼저 연결을 해제하세요.

API를 통해 연결할 수도 있습니다. Tuist 계정의 관리자로 `tuist auth login`을 사용하여 인증한 다음 토큰을 전송합니다.

```bash
export TUIST_TOKEN=$(tuist auth token)
curl -X PUT "https://tuist.dev/api/accounts/my-org/sandboxes/devin-integration" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "api_token": "<service user token>" }'
```

## 3. 세션 실행 {#run}

Devin에서 새 세션을 열고 **설정**, 을 클릭하여 **가상 환경** 을 펼친 후 **tuist-macos** 또는 **tuist-linux**. 작업을 보내기 전에 먼저 선택하세요. 세션은 이후 다른 환경으로 이동할 수 없습니다. Devin에게 다음과 같은 작업을 부여하세요:

```text
Build the app for the iOS Simulator and run its unit tests.
```

Slack에서 `!outpost`를 사용하여 아웃포스트 이름을 지정하세요:

```text
@Devin !outpost tuist-macos run the snapshot tests and fix the ones that fail
```

기본적으로 Tuist에서 새 세션을 실행하려면 Devin 관리자가 다음 경로에서 아웃포스트를 선택합니다 **설정 → Devin → 기본 플랫폼**.

## 에이전트가 연결할 수 있습니다 {#agents}

<.localized_link href="/guides/features/agentic-coding/mcp#devin">Tuist MCP 서버</.localized_link>에 연결된 에이전트는 `connect_devin`으로 Devin을 대신 연결하고, `get_devin_integration`으로 연결 상태를 확인하고, `disconnect_devin`으로 연결을 해제할 수 있습니다. Devin 관리자만 서비스 사용자 토큰을 생성할 수 있으므로 여전히 토큰을 요청합니다.

## Tuist 로그인 {#tuist-login}

세션은 연결된 Tuist 계정에 자동으로 로그인하므로 계정의 <.localized_link href="/guides/features/cache">캐시</.localized_link>를 사용하고 CI처럼 빌드 및 테스트 실행을 보고합니다. Tuist CLI나 Gradle 플러그인이 로그인되어 있지 않으면 세션의 Devin ID를 Tuist 세션으로 교환합니다. 이 세션은 계정의 프로젝트에 대한 CI 접근 권한을 얻지만 샌드박스를 생성하거나 원격 빌드를 시작할 수 없습니다. <.localized_link href="/guides/server/authentication#devin-sessions">Devin 세션</.localized_link>을 참조하세요..

## 네트워크 정책 {#network-policy}

Devin의 [보안 프로필](https://docs.devin.ai/product-guides/security-profiles) 세션의 네트워크를 제한할 때, Tuist는 세션의 Linux 샌드박스에 허용 목록을 적용합니다. 이 허용 목록은 Tuist 계정에서 Devin에 대해 선택한 <.localized_link href="/guides/features/sandboxes#egress-agents">egress 정책</.localized_link>을 대체합니다. 정책이 없는 세션은 해당 정책이나 계정의 기본 정책을 적용받습니다. 또한 샌드박스는 항상 Devin의 워커와 Tuist에 필요한 `*.devin.ai`에 접근할 수 있습니다.

- **세션이 시작될 때와 깨어날 때마다 적용됩니다.** 세션 실행 중에 승인한 대상은 다음에 깨어날 때 열립니다. 제한 없이 깨어난 세션은 기존에 사용하던 허용 목록을 유지합니다.
- **이름은 정확히 일치하거나 `*.`로 시작해야 합니다..** `*.example.com`은 `example.com`도 허용합니다. 다른 곳에 `*`가 포함된 항목(예: `api-*.example.com`)은 차단된 상태로 유지되며, 세션에서 어떤 항목이 차단되었는지 표시합니다.
- **macOS 세션은 아직 제한되지 않습니다.** 열린 인터넷 접근 권한으로 시작되며, 세션에 해당 내용이 표시됩니다.

## 옵션 {#options}

API를 통해 연결할 때 토큰과 함께 다음을 전송하세요.

| 필드 | 설명 |
| --- | --- |
| `xcode_version` | `tuist-macos` 세션의 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>입니다. |
| `max_sessions` | 동시에 실행되는 세션 수, 1~100. 기본값은 10입니다. |

`GET /api/accounts/my-org/sandboxes/devin-integration`은 연결 상태를 보여줍니다. Tuist가 Devin에 연결할 수 없거나 Devin이 토큰을 거부하는 경우(예: 서비스 사용자가 삭제된 후) `last_error`를 표시합니다. `DELETE /api/accounts/my-org/sandboxes/devin-integration`은 Devin 연결을 해제하고 해당 세션의 샌드박스를 삭제합니다.

## 작동 방식 {#how-it-works}

Devin은 오케스트레이션을 실행합니다. 에이전트 루프, 계획, 컨텍스트 관리 및 추론이 여기에 해당합니다. Tuist는 실행을 담당합니다. 셸 명령, 파일 편집, 저장소 접근, 빌드 및 테스트 실행은 샌드박스에서 이루어집니다. Tuist는 Devin의 [오케스트레이션 계약](https://docs.devin.ai/cloud/outposts/orchestration):

1. Tuist는 아웃포스트를 모니터링하여 몇 초 내에 모든 새 세션을 할당합니다.
2. 각 할당에 대해 Tuist는 아웃포스트 플랫폼에 샌드박스를 생성하거나, 재개되는 세션의 경우 기존 파일과 함께 해당 샌드박스를 다시 할당합니다.
3. Tuist는 샌드박스 내에서 Devin의 워커인 `devin-remote`를 다운로드하고 체크섬을 확인한 후 Devin이 세션의 저장소를 복제하는 `~/devin`에서 시작합니다. 워커는 Devin으로 나가는 연결을 열므로 샌드박스에 공용 주소가 필요하지 않습니다. 샌드박스는 자체 세션에 제공되는 토큰만 받으며 서비스 사용자 토큰은 받지 않습니다.
4. 세션이 작동하는 동안 Tuist는 샌드박스를 활성 상태로 유지합니다. Devin이 세션을 절전 모드로 전환하면 Tuist는 샌드박스를 일시 중지하고 세션이 종료되면 삭제합니다.
5. 사용 가능한 Mac이 없는 등의 이유로 Tuist가 샌드박스를 생성할 수 없는 경우 세션을 Devin의 대기열로 다시 반환하고 세션에 배너로 이유를 표시한 후 약 1분 후에 다시 시도합니다.

샌드박스에는 세션의 토큰이 포함되어 있으므로 Tuist 계정의 관리자만 이 샌드박스 내부에 접근할 수 있습니다.

## 제한 사항 {#limits}

- 최대 `max_sessions`개의 세션이 동시에 실행됩니다. 이후 세션은 하나라도 종료될 때까지 Devin의 대기열에서 대기합니다.
- Devin의 브라우저 및 컴퓨터 사용 도구는 샌드박스에서 설정되지 않습니다. Devin은 셸과 에디터를 통해 작동하며 `xcrun simctl`을 사용하여 iOS 시뮬레이터를 제어할 수 있습니다..
- 각 세션의 샌드박스는 다른 샌드박스처럼 Tuist 계정의 사용량에 포함됩니다. <.localized_link href="/guides/features/sandboxes#pricing">가격 정책</.localized_link>을 참조하세요..
