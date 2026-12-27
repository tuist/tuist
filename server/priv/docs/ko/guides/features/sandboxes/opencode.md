---
{
  "title": "OpenCode",
  "titleTemplate": ":title · 샌드박스 · 기능 · 가이드 · Tuist",
  "description": "Linux 또는 Xcode가 포함된 macOS의 Tuist 샌드박스에서 OpenCode의 코딩 도구를 실행합니다."
}
---
# OpenCode {#opencode}

Tuist <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>를 작업 공간으로 사용 [OpenCode](https://opencode.ai). OpenCode는 인터페이스, 대화 및 모델 자격 증명을 로컬 머신에 유지합니다. 코딩 도구는 샌드박스(Linux 또는 macOS)에서 파일을 읽고, 편집하고, 검색하며 명령을 실행합니다. 대부분의 프로젝트에는 Linux 샌드박스를 사용하고, Xcode 및 시뮬레이터가 포함된 macOS 샌드박스를 사용하면 어떤 머신에서든 Apple 플랫폼 앱을 빌드, 테스트 및 실행할 수 있습니다.

## 플러그인 설치 {#install}

이 플러그인은 OpenCode 1.18.29 이상 및 OpenCode 2에서 작동합니다. 전역 `~/.config/opencode/opencode.json`의 플러그인에 `@tuist/opencode-sandbox`를 추가하거나, 특정 프로젝트에서만 샌드박스를 사용하려면 해당 프로젝트의 `opencode.json`에 추가하세요.

OpenCode 2의 경우:

```json
{
  "plugins": [{ "package": "@tuist/opencode-sandbox" }]
}
```

OpenCode 1의 경우:

```json
{
  "plugin": ["@tuist/opencode-sandbox"]
}
```

OpenCode를 시작하고 `uname -a` 실행을 요청합니다. 첫 번째 도구 호출 시 몇 초 정도 소요되어 Linux 샌드박스가 생성됩니다.

기본적으로 macOS 샌드박스를 사용하려면 `platform` 옵션을 설정하세요. 시작하는 데 최대 1분 정도 소요됩니다.

```json
{
  "plugins": [
    { "package": "@tuist/opencode-sandbox", "options": { "platform": "macos" } }
  ]
}
```

OpenCode 1의 경우 항목은 `["@tuist/opencode-sandbox", { "platform": "macos" }]`입니다. 어느 쪽이든 `/tuist-sandbox macos` 또는 `/tuist-sandbox linux`를 사용하면 단일 세션을 전환할 수 있습니다.

## 로그인 {#sign-in}

플러그인은 Tuist CLI와 동일한 방식으로 인증합니다.

- **OpenCode에서 로그인합니다.** `tuist auth login`을 실행한 경우 OpenCode는 해당 세션을 사용하고 CLI와 충돌 없이 세션을 갱신합니다. 그렇지 않으면 첫 번째 도구 호출 시 브라우저가 열려 로그인합니다. OpenCode 2는 세션 내에 링크와 확인할 코드가 포함된 로그인 프롬프트를 표시하며, 이를 닫으면 로그인이 취소됩니다. OpenCode 1은 알림과 도구 제목에 코드를 표시합니다. OpenCode 2에서는 `/tuist-login`을 사용하여 미리 로그인할 수 있습니다. 세션은 Tuist CLI와 공유되므로 두 도구 모두 한 번만 로그인하면 됩니다.
- **계정 토큰 사용** CI의 경우 `account:sandboxes:write` 스코프가 포함된 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 생성하고, `TUIST_TOKEN`을 해당 토큰으로, `TUIST_ACCOUNT_HANDLE`을 해당 계정으로 설정하세요. `TUIST_TOKEN`은 저장된 세션보다 우선합니다.

여러 조직에 속해 있는 경우 OpenCode 2는 세션의 샌드박스를 소유한 계정을 묻습니다. OpenCode 1을 사용하거나 질문을 건너뛰려면 `account` 옵션 또는 `TUIST_ACCOUNT_HANDLE`을 설정하세요..

## 샌드박스에서 실행되는 항목 {#tools}

플러그인은 OpenCode의 기본 도구를 샌드박스를 사용하는 버전으로 대체합니다. `read`, `write`, `edit`, `glob`, `grep` 및 모든 환경의 셸, OpenCode 2의 `patch` 및 `apply_patch`, OpenCode 1의 `multiedit` 및 `list`. 하위 에이전트는 상위 세션의 샌드박스를 사용합니다. OpenCode 자체, 웹 가져오기, 스킬 및 MCP 서버는 여전히 로컬 머신에서 실행됩니다.

로컬 체크아웃은 마운트되지 않습니다. `repository` 옵션을 사용하여 연결된 GitHub 저장소가 체크아웃된 macOS 샌드박스를 부팅하거나, OpenCode가 샌드박스 내에서 저장소를 복제하도록 할 수 있습니다.

## 샌드박스 전환 또는 재개 {#switch}

각 OpenCode 세션은 자체 샌드박스를 유지합니다. 나중에 세션을 계속하면 플러그인이 동일한 샌드박스에 다시 연결되고, 일시 중지된 경우 재개합니다. 플러그인은 도구 호출 없이 15분이 경과하거나 OpenCode가 종료되면 생성한 샌드박스를 일시 중지하여 파일을 유지합니다.

`/tuist-sandbox`를 실행하여 세션의 샌드박스를 선택합니다. OpenCode 2에서는 현재 샌드박스, 새 macOS 또는 Linux 샌드박스, 계정의 최근 샌드박스 및 임의의 샌드박스 ID를 입력하는 필드가 포함된 선택기를 엽니다. OpenCode 1에서는 에이전트가 동일한 선택지를 나열하고 사용할 항목을 묻습니다. `/tuist-sandbox macos`를 사용하여 선택기를 건너뛸 수도 있습니다., `/tuist-sandbox linux` 또는 `/tuist-sandbox <id>`. 플러그인은 연결한 샌드박스에서만 연결을 해제하며 절대 일시 중지하지 않습니다.

## 시뮬레이터 {#simulators}

macOS 샌드박스에서 에이전트는 `sim_boot`를 사용하여 iOS, iPadOS, tvOS, watchOS 및 visionOS 시뮬레이터를 구동합니다., `sim_screenshot`, `sim_describe`(접근성 트리), `sim_tap`, `sim_swipe`, `sim_type`, `sim_button` 및 `sim_launch`. `sim_boot`은 `Apple TV 4K (3rd generation)` 또는 `Apple Vision Pro`와 같은 기기 이름을 인수로 받아 해당 플랫폼의 최신 런타임에서 부팅합니다. 인수가 없으면 최신 Pro iPhone을 부팅합니다. 스크린샷은 이미지로 모델에 전달됩니다. 시뮬레이터 도구에는 macOS 샌드박스가 필요하며, Linux 샌드박스에서는 전환을 요청합니다.

OpenCode의 터미널 인터페이스는 시뮬레이터를 표시할 수 없으므로 `sim_boot`은 브라우저에서 실시간으로 시뮬레이터를 보여주고 탭 및 입력도 할 수 있는 링크를 반환합니다. 이 링크는 Tuist API가 샌드박스로 전달하는 로컬 머신의 포트를 가리키며 OpenCode가 실행되는 동안 작동합니다. `/tuist-sim`을 실행하여 시뮬레이터를 부팅하고 해당 링크를 확인하세요. 링크를 끄려면 `simulatorView` 옵션을 `false`로 설정하세요.

## 옵션 {#options}

| 옵션 | 환경 변수 | 용도 |
| --- | --- | --- |
| `platform` | `TUIST_SANDBOX_PLATFORM` | 새 샌드박스에 대해 `macos` 또는 `linux`. 기본값은 Linux입니다. |
| `account` | `TUIST_ACCOUNT_HANDLE` | 샌드박스를 소유한 Tuist 계정입니다. |
| `xcodeVersion` | `TUIST_SANDBOX_XCODE_VERSION` | macOS 샌드박스의 정확한 Xcode 버전(예: `26.1.1`). |
| `repository` | | `acme/app`과 같이 연결된 GitHub 저장소는 macOS 샌드박스 내 `~/work/app`에 체크아웃됩니다. |
| `sandboxId` | `TUIST_SANDBOX_ID` | 새 세션을 생성하지 않고 이 샌드박스에 연결합니다. |
| `cwd` | `TUIST_SANDBOX_CWD` | 샌드박스 내 작업 디렉터리. |
| `idleMinutes` | | 도구 호출이 없는 상태에서 샌드박스가 일시 중지되기까지의 시간(분)입니다. 기본값은 15이며, `0`으로 설정하면 계속 실행됩니다. |
| `simulatorView` | | `sim_boot`이 라이브 뷰 링크를 반환할지 여부입니다. 기본값은 `true`입니다.. |

환경 변수가 옵션보다 우선합니다.
