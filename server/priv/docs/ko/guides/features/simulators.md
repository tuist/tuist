---
{
  "title": "클라우드 시뮬레이터",
  "titleTemplate": ":title · 기능 · 가이드 · Tuist",
  "description": "Tuist 머신에서 iOS 시뮬레이터와 Android 에뮬레이터를 부팅하고, 대시보드, CLI, API 또는 MCP를 통해 에이전트로 제어하여 Previews를 설치합니다."
}
---
# 클라우드 시뮬레이터 {#cloud-simulators}

클라우드 시뮬레이터는 로컬 머신 대신 Tuist 머신에서 실행되는 iOS 시뮬레이터 또는 Android 에뮬레이터입니다. 기기를 요청하면 Tuist가 부팅하며, 여러분이나 코딩 에이전트가 어디서든 제어할 수 있습니다. 탭, 타이핑, 스와이프, 접근성 트리 읽기, 스크린샷 찍기, 화면 녹화, 앱 로그 확인, 브라우저에서 실시간 시청이 가능합니다.

실행되는 머신을 직접 생성하거나 관리할 필요가 없습니다. Tuist는 계정당 최대 4개의 iOS 시뮬레이터를 하나의 Mac에 할당하고, 각 Android 에뮬레이터에는 전용 Linux 머신을 제공하며, 사용이 끝나면 삭제합니다. 각 시뮬레이터는 분 단위로 과금됩니다.

클라우드 시뮬레이터는 앱을 <.localized_link href="/guides/features/previews">Preview</.localized_link>로 실행하거나 직접 빌드한 앱으로 실행합니다. Mac 없이 PR 빌드를 테스트하거나, 에이전트가 자체 변경 사항을 확인하거나, 팀원에게 버그를 보여줄 때 활용하세요.

## 시뮬레이터 생성 {#create}

계정의 모든 멤버가 시뮬레이터를 생성할 수 있습니다. 뷰어는 시뮬레이터를 볼 수 있지만 생성하거나 사용할 수는 없습니다.

| | iOS 시뮬레이터 | Android 에뮬레이터 |
| --- | --- | --- |
| 실행 환경 | Mac, Mac당 최대 4개 | 전용 Linux 머신 |
| 기기 | iPhone 및 iPad | `pixel_7` |
| 기본 기기 | `iPhone 18 Pro` | `pixel_7` |
| OS | iOS 27.3 (기본값), 27.2, 27.0 | Android 14 (API 34) |
| 준비 시간 | 최대 약 1분 | 약 25초 |

Tuist는 몇 가지 기본 기기(`iPhone 18 Pro` 및 `pixel_7`)를 미리 부팅해 두므로, 생성 요청 시 이 중 하나를 할당하여 약 1초 만에 응답합니다. 계정에서 이미 실행 중인 Mac에 새 iOS 시뮬레이터를 생성하는 경우 몇 초가 걸립니다. 호스트가 사용 중일 때는 생성에 몇 분 정도 소요될 수 있습니다.

### 대시보드에서 {#create-dashboard}

열기 **시뮬레이터** 를 계정 사이드바에서 열고 클릭 **시뮬레이터 생성**. 플랫폼, 기기, iOS의 경우 런타임을 선택한 후 클릭 **생성**. 시뮬레이터 페이지가 열리고 부팅되는 즉시 기기가 표시됩니다.

Preview를 실행하려면 열고 클릭 **실행**, 을 클릭한 후 **브라우저에서**. Tuist는 해당 플랫폼에서 생성된 시뮬레이터 중 아직 실행 중인 가장 최신 시뮬레이터를 사용하거나 새로 생성한 후, 해당 시뮬레이터에 Preview를 설치하고 실행합니다.

### CLI에서 {#create-cli}

`tuist simulator` 명령어는 Tuist 4.221 이상 버전이 필요합니다. 로그인한 후 시뮬레이터를 생성하세요.

```bash
tuist auth login
tuist simulator create --account <account-handle>
```

명령어는 시뮬레이터가 준비되면 ID를 출력합니다. Android 에뮬레이터는 `--platform android`를, 다른 기기는 `--device "iPad Air 11-inch (M4)"`와 같이 `--device`를, 다른 iOS 런타임은 `--runtime "iOS 27.2"`를 전달하세요. `--preview <id-or-link>`는 시뮬레이터 부팅 후 Preview를 설치하고 실행하며, `--open`은 Mac의 창에 표시합니다.

다른 모든 명령어는 시뮬레이터 ID를 첫 번째 인수로 받습니다. `TUIST_SIMULATOR_ID`를 설정하면 인수를 생략할 수 있습니다.

```bash
export TUIST_SIMULATOR_ID=<simulator-id>
tuist simulator list
tuist simulator delete
```

### API에서 {#create-api}

sandbox 쓰기 권한이 있는 계정 토큰을 사용하여 `POST /api/accounts/{account_handle}/sandboxes/simulators`로 시뮬레이터를 생성합니다. 본문은 `platform`을 (`ios` 또는 `android`), `device`, `runtime`(iOS 전용) 및 `wait_seconds`를 받습니다. 다른 시뮬레이터 엔드포인트는 `/api/accounts/{account_handle}/sandboxes/simulators/{simulator_id}` 하위에 있으며, [API 레퍼런스](https://tuist.dev/api/docs) 다음 아래에 나열됩니다. **샌드박스 시뮬레이터**.

`wait_seconds`를 지정하지 않으면 호스트가 사용 중일 때 수 분 이상 소요될 수 있는 시뮬레이터 준비 완료까지 요청이 대기합니다. 이 값을 지정하면 해당 시간 내에 준비되지 않은 시뮬레이터는 `creating` 상태로 응답하고 부팅을 계속합니다. `ready` 상태가 되거나 `error_code` 및 `error_message`와 함께 `failed` 상태가 될 때까지 `GET .../sandboxes/simulators`로 시뮬레이터를 조회하세요..

### MCP를 통한 에이전트 {#create-mcp}

<.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP 서버</.localized_link>에 연결된 에이전트는 `create_simulator`로 시뮬레이터를 생성하고 `sandbox_id`를, `session` 및 `device_id`를 반환받습니다. `send_sandbox_device_input`과 같은 샌드박스 디바이스 도구로 이를 제어합니다., `get_sandbox_device_ui` 및 `get_sandbox_screenshot`에 이 세 값을 전달합니다. `list_simulators`와 `delete_simulator`로 시뮬레이터를 조회하고 삭제합니다.

## 앱 설치 {#install}

시뮬레이터는 다음 두 출처 중 하나에서 앱을 실행합니다.

- **프리뷰** 읽기 권한이 있는 계정 프로젝트 중 하나의 프리뷰입니다. iOS 시뮬레이터는 `-sdk iphonesimulator`로 빌드된 시뮬레이터 빌드를 설치하고, Android 에뮬레이터는 APK를 설치합니다. 하나를 공유하려면 <.localized_link href="/guides/features/previews">Previews</.localized_link>를 참조하세요.
- **로컬 머신의 앱**: 시뮬레이터 `.app`(또는 이를 포함하는 `.zip`) 또는 `.apk`입니다. CLI가 이를 업로드하므로 Tuist는 로컬 머신의 경로를 직접 읽지 않습니다.

설치 방법:

- **대시보드**: 클릭 **프리뷰 실행** 시뮬레이터 페이지에서 버튼을 누른 후 프로젝트와 프리뷰를 선택합니다.
- **CLI**: `tuist simulator install --preview <id-or-link> --launch` 또는 `tuist simulator install MyApp.app --launch`.
- **API**: `preview_id`와 함께 `POST .../simulators/{simulator_id}/install`을 호출하거나, 압축된 앱을 업로드한 `POST .../simulators/{simulator_id}/uploads`의 `upload_id`와 함께 호출합니다. `launch: true`를 포함하면 앱이 실행됩니다.
- **MCP**: `preview_id` 및 `launch: true`와 함께 `install_simulator_app` 호출.

설치하면 앱의 번들 식별자가 반환되며, `tuist simulator launch --app-id`와 `launch_sandbox_app` 도구는 이를 사용하여 앱을 다시 실행합니다.

## 시뮬레이터 제어 {#drive}

CLI, API, MCP는 동일한 작업을 제공합니다. 입력은 접근성 식별자나 레이블로 요소를 찾을 수 있으므로 에이전트는 스크린샷에서 좌표를 계산할 필요가 없으며, 화면 변경이 멈출 때까지 기다린 후 화면 내용을 응답할 수 있습니다.

| 작업 | CLI (`tuist simulator …`) |
| --- | --- |
| 화면을 접근성 트리로 읽기 | `describe-ui` 또는 작업 대상만 표시하는 `describe-ui --short` |
| 요소 또는 지점 탭 | `tap --label "Sign in"`, `tap --id login-button`, `tap --x 120 --y 400` |
| 텍스트 필드의 텍스트 바꾸기 | `fill "jane@example.com" --label Email` |
| 포커스된 필드에 입력 | `type "hello"` |
| 스와이프, 핀치 또는 회전 | `swipe --x 200 --y 600 --end-x 200 --end-y 200`, `pinch --scale 2`, `rotate left` |
| 키 또는 하드웨어 버튼 누르기 | `key 40` (Return), `button home` |
| 웹 페이지나 딥 링크 열기 | `open-url myapp://settings` |
| 스크린샷 찍기 | `screenshot -o screen.png` |
| 화면 녹화하기 | `record start`를 실행한 다음 `record stop -o demo.mp4`를 실행하세요. 녹화는 5분 후에 자동으로 중지됩니다. |
| 앱의 로그 및 충돌 정보 읽기 | `logs --app-id com.example.app`, `crashes` |
| 위치 설정, 푸시 알림 전송 | `location --latitude 52.52 --longitude 13.405`, `push --app-id com.example.app --title Hi` |
| 모양, 상태 표시줄, 클립보드 및 권한 변경 | `settings --appearance dark`, `status-bar --time 9:41`, `clipboard --set text`, `privacy --grant photos --app-id com.example.app` |
| 설치된 앱 목록 보기 | `apps` |

`describe-ui`를 호출하기 전에 sleep을 사용하는 대신, 모든 입력에 `--then-describe-ui`를 추가하면 화면이 안정될 때까지 기다린 후 출력합니다. 모든 명령어와 옵션을 확인하려면 `tuist simulator --help`를 실행하세요. <.localized_link href="/guides/features/agentic-coding/mcp#sandboxes">MCP 도구 목록</.localized_link>에서 일치하는 도구를 확인할 수 있습니다.

## 시뮬레이터 실시간 보기 {#view}

모든 시뮬레이터는 대시보드의 다음 경로에 페이지가 있습니다: **시뮬레이터** 계정 사이드바에서 확인할 수 있습니다. 브라우저에서 기기를 스트리밍하며 마우스와 키보드로 조작할 수 있습니다. 기기 옆의 **활동** 타임라인에서는 에이전트와 사용자가 시뮬레이터에 어떤 작업을 수행했는지, 누가, 언제 수행했는지 보여줍니다. 또한 이 페이지에서는 **프리뷰 실행**, 앱의 라이브 **로그**, 전체 화면 보기 및 **시뮬레이터 삭제**.

- **CLI**: `tuist simulator open`을 실행하면 Mac의 창에 시뮬레이터가 표시됩니다. 클릭은 터치로 작동하며, Option 키를 누르면 두 번째 손가락이 추가되고, Cmd+V를 누르면 Mac의 클립보드 내용이 붙여넣어집니다.
- **API 및 MCP**: `POST .../simulators/{simulator_id}/view`와 `open_simulator_view`는 자체 프로그램에서 화면을 스트리밍할 수 있는 WebSocket URL과 시뮬레이터 페이지인 `dashboard_url`을 반환합니다. 에이전트는 이 링크를 Tuist에 로그인한 사용자에게 전달할 수 있습니다.

시뮬레이터를 보는 것은 사용으로 간주되므로 누군가 보고 있는 동안에는 삭제되지 않습니다. 마지막 시청자가 떠난 후 5분이 지나면 시청이 중단됩니다.

## 시뮬레이터 수명 {#lifetime}

- **시뮬레이터는 10분 동안 사용되지 않으면 삭제됩니다.** 해당 시뮬레이터에 대한 모든 작업, 설치, 모니터링은 사용으로 간주됩니다. 사용이 끝나면 직접 삭제하여 더 이상 과금되지 않도록 하세요.
- **iOS 시뮬레이터의 Mac은 최대 하루 동안 유지됩니다.** 하루가 지나면 사용 중인 시뮬레이터를 포함해 Mac과 그 위의 모든 시뮬레이터가 삭제됩니다. 또한 Mac은 마지막 시뮬레이터와 함께 삭제되며, 다음 iOS 시뮬레이터는 새로운 Mac을 할당받습니다.
- **Android 에뮬레이터는 부팅 후 6시간이 지나면 중지됩니다.** 워밍업된 에뮬레이터는 할당되기 최대 1시간 전에 부팅되었을 수 있으므로 최소 5시간 동안 사용할 수 있다고 예상하세요. 그 이후에는 새 에뮬레이터를 생성하세요.
- **생성에 실패한 시뮬레이터는 5분 동안 유지되며** `error_code` 및 `error_message`와 함께 5분 후 삭제됩니다. 5분 후에도 부팅 중인 시뮬레이터는 실패한 것으로 간주됩니다.

시뮬레이터의 앱과 데이터는 해당 시뮬레이터에만 저장됩니다. 시뮬레이터가 삭제되면 아무것도 유지되지 않습니다.

## 제한 {#limits}

- **무료 계정은 한 번에 최대 4개의 iOS 시뮬레이터를 실행할 수 있으며, Pro 또는 Enterprise 계정은 최대 8개까지 실행할 수 있습니다.** 시뮬레이터는 생성 시점부터 삭제될 때까지 부팅 시간을 포함해 카운트됩니다. 한도를 초과하여 생성하면 HTTP 상태 429와 `simulator_limit` 코드로 즉시 실패합니다. 재시도해도 소용없습니다. 더 이상 필요하지 않은 시뮬레이터를 삭제하거나, 사용되지 않는 시뮬레이터가 삭제될 때까지 기다린 후 다시 생성하세요. 한도를 높이려면 요금제를 업그레이드하거나 contact@tuist.dev로 문의하세요.
- **iOS 시뮬레이터에는 자체 한도가 있습니다.** iOS 시뮬레이터가 사용하는 Mac은 계정의 macOS 샌드박스 한도에 포함되지 않습니다. 각 Android 에뮬레이터는 자체 Linux 머신에서 실행되며, 이는 계정의 Linux 샌드박스 한도에 포함됩니다. 따라서 한도에 도달하면 Android 에뮬레이터 생성 시 `account_limit` 또는 `member_limit` 오류가 발생합니다. <.localized_link href="/guides/features/sandboxes#member-limit">샌드박스 한도</.localized_link>를 참조하세요..
- **Tuist의 시뮬레이터 호스트는 모든 계정에서 공유됩니다.** 생성에 필요한 새 Mac 또는 Linux 머신 자리가 없으면 HTTP 상태 503과 `fleet_busy` 코드로 실패합니다. 반복해서 재시도하지 말고 몇 분 뒤에 다시 시도하세요. 계정의 Mac 중 하나에 할당될 수 있는 iOS 시뮬레이터는 부팅 중이더라도 새 Mac이 필요하지 않으므로 이러한 방식으로 거부되지 않습니다.
- **<.localized_link href="/guides/features/sandboxes#creator-only">샌드박스 접근을 생성자로 제한</.localized_link>은 시뮬레이터에도 적용됩니다.** 이 기능이 켜져 있는 동안에는 시뮬레이터를 생성한 사람만 사용, 설치 또는 모니터링을 할 수 있습니다.

## Android 에뮬레이터의 미지원 기능 {#android}

Android 에뮬레이터는 iOS 시뮬레이터와 동일한 명령, 엔드포인트 및 도구로 작동하지만 다음과 같은 제한이 있습니다.

- **하나의 기기 및 하나의 Android 버전**: Android 14(API 34)에서의 `pixel_7`. `--runtime`은 거부되며 다른 하드웨어 프로필은 지원되지 않습니다.
- **회전, 흔들기 또는 핀치 미지원** 라이브 뷰에는 회전 및 흔들기 대신 뒤로, 홈 및 앱 전환기가 있습니다.
- **`fill` 미지원.** 텍스트 필드를 탭한 다음 입력하세요.
- **충돌 목록 미지원** 앱의 충돌은 해당 앱에 대한 에뮬레이터의 logcat인 로그(`tuist simulator logs`)에 표시됩니다.
- **위치, 푸시 알림, 모양, 상태 표시줄, 클립보드 또는 개인 정보 보호 설정 미지원**
- **소프트웨어 렌더링** 에뮬레이터는 GPU 없이 그리므로 애니메이션과 게임이 휴대전화나 로컬 에뮬레이터보다 느리게 실행됩니다.
- **좌표는 픽셀 단위입니다**, iOS의 포인트 단위가 아닙니다.

## 요금 {#pricing}

각 iOS 시뮬레이터 또는 Android 에뮬레이터의 비용은 **분당 $0.02입니다**, 부팅 후 삭제될 때까지 적용됩니다. 실행되는 Mac 또는 Linux 머신은 과금되지 않습니다. iOS 시뮬레이터 1분은 계정의 무료 macOS 시간 중 0.4를 사용하므로, 100분의 무료 macOS 시간으로 250분의 시뮬레이터 시간을 사용할 수 있으며, 에뮬레이터 1분은 해당 가치만큼 무료 Linux 시간을 사용합니다. 계정의 사용량 페이지에는 시뮬레이터가 전용 카드에 표시됩니다. 무료 시간과 플랜에 대한 자세한 내용은 <.localized_link href="/guides/features/sandboxes#pricing">샌드박스 요금</.localized_link>을 참조하세요.

무료 플랜의 계정은 무료 시간이 소진되면 다음 달이 될 때까지 시뮬레이터를 생성할 수 없으며, `allowance_exhausted` 오류가 발생합니다.
