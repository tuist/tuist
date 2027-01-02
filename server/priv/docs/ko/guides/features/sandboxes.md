---
{
  "title": "샌드박스",
  "titleTemplate": ":title · 기능 · 가이드 · Tuist",
  "description": "코딩 에이전트를 위한 Linux 및 macOS 가상 머신. Tuist 샌드박스는 유휴 상태일 때 일시 중지되며, 파일, 빌드 산출물 및 도구가 그대로 유지된 상태에서 다시 시작됩니다."
}
---
# 샌드박스 {#sandboxes}

샌드박스는 코딩 에이전트가 명령을 실행하고 파일을 편집하는 가상 머신입니다. 각 에이전트 세션은 자체 샌드박스를 가지며, 세션이 유지되는 동안 체크아웃, 빌드 산출물, 설치된 도구를 보존합니다. 에이전트가 유휴 상태가 되면 샌드박스가 일시 중지되며, 다음 메시지가 이전 상태부터 다시 시작합니다.

샌드박스는 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>와 동일한 플릿에서, 팀의 <.localized_link href="/guides/features/cache">캐시</.localized_link>와 함께 실행되므로 에이전트의 빌드가 CI 및 로컬 머신과 동일한 캐시 아티팩트를 사용할 수 있습니다.

Linux 및 macOS 샌드박스는 모든 Tuist 계정에서 사용할 수 있습니다. 다음에서 사용할 수 있습니다:

- **<.localized_link href="/guides/features/sandboxes/amp">Amp</.localized_link>**: Tuist에서 Amp 워크스페이스의 orb를 실행하거나, <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac 플러그인</.localized_link>을 사용해 Amp 스레드에 Xcode 빌드를 위한 Mac을 할당할 수 있습니다..
- **<.localized_link href="/guides/features/sandboxes/claude">Claude</.localized_link>**: Tuist에서 Claude Managed Agents 세션 및 Claude Code 클라우드 세션(claude.ai, 데스크톱 및 모바일 앱, `claude --cloud`)을 실행할 수 있습니다.
- **<.localized_link href="/guides/features/sandboxes/devin">Devin</.localized_link>**: Devin을 한 번 연결하면 Devin Outposts를 통해 세션이 Tuist에서 실행되므로, Devin이 Mac에서 앱을 빌드하고 테스트합니다.
- **<.localized_link href="/guides/features/sandboxes/gemini">Gemini</.localized_link>**: Tuist의 자체 호스팅 환경에서 Linux 또는 macOS로 Google의 Gemini Managed Agents를 실행합니다.
- **<.localized_link href="/guides/features/sandboxes/pi-roam">Pi Roam</.localized_link>**: Mac 또는 Linux 샌드박스를 머신으로 추가하고 어떤 세션에서든 작업하세요.
- **[Tuist CLI](#cli)**: 터미널에서 샌드박스를 생성하고 명령을 실행하거나, API를 통해 자체 도구에서 사용할 수 있습니다.
- **[SSH](#ssh)**: `ssh tuist.run`로 Tuist 프로필의 SSH 키를 사용해 샌드박스에 연결할 수 있으며, CLI는 필요 없습니다.

## CLI 시작하기 {#cli}

`tuist sandbox`로 터미널에서 샌드박스를 생성하고 명령을 실행하세요..

### 1. 로그인 {#cli-log-in}

계정의 모든 멤버가 샌드박스를 생성하고 관리할 수 있습니다.

```bash
tuist auth login
```

### 2. 샌드박스 생성 {#cli-create}

```bash
tuist sandbox create --account <account-handle>
```

`<account-handle>`을 샌드박스를 소유할 계정의 핸들로 변경하세요. 전체 핸들이 구성된 Tuist 프로젝트에서 실행할 때는 `--account`를 생략할 수 있으며, 이 경우 CLI가 해당 핸들의 계정을 사용합니다.

Linux 샌드박스를 생성합니다. Mac을 사용하려면 `--platform macos`를 전달하세요. 특정 버전의 Mac을 사용하려면 `--xcode 26.1.1`과 같이 `--xcode`와 버전을 전달하세요. [Xcode](#xcode); 이는 `--platform macos`를 의미합니다. 더 큰 러너를 위해 `--vcpus`와 `--memory-gb`를 전달하세요 [리소스 크기](#platforms), `--guaranteed-vcpus`를 사용해 Linux 샌드박스에 더 많은 [CPU](#guaranteed-cpu), 더 큰 디스크를 사용하려면 `--workspace-gb`를 지정하세요. 샌드박스는 생성 시점부터 2시간 동안 실행되며, 재개할 때마다 2시간이 추가됩니다. `--lifetime-minutes`를 사용하면 5분에서 하루 사이의 수명을 설정할 수 있습니다. 수명이 종료되면 실행 중인 명령이 취소되고 샌드박스가 일시 중지되어 아카이브되지만 파일은 유지되므로, 잊고 있던 샌드박스가 계정 용량을 계속 사용하는 것을 방지할 수 있습니다. 명령은 샌드박스가 실행되면 즉시 반환되며 ID를 포함한 상세 정보를 출력합니다. CI 작업이 공유 Mac을 사용 중일 때처럼 모든 호스트가 사용 중이면, 서버는 25초간 대기한 후 `fleet_busy` 오류와 함께 생성에 실패합니다. `--wait-timeout 5m`를 전달하면 최대 5분(최대 1시간)까지 계속 시도하며, 분당 약 한 번씩 stderr에 이유가 반복 출력됩니다.

### 3. 명령 실행 {#cli-exec}

```bash
tuist sandbox exec --account <account-handle> <sandbox-id> -- uname -s
```

명령은 샌드박스 내에서 `bash -l`로 실행되며, 일시 중지된 경우 먼저 재개됩니다. `tuist`는 실행 시간과 관계없이 출력을 스트리밍하고 명령의 상태로 종료됩니다. Ctrl-C는 샌드박스 내의 명령을 취소합니다. `--cwd`를, 필요에 따라 `--env NAME=VALUE` 및 `--timeout`(최대 6시간)을 사용합니다. `--timeout`을 지정하지 않으면 명령어는 1시간 후 중지됩니다. `tuist sandbox extend`로 샌드박스를 확장하면 제한 시간이 샌드박스의 새로운 만료 시간으로 갱신되어, 실행한 서버는 샌드박스가 유지되는 동안 계속 실행됩니다. 타임아웃이나 샌드박스 수명 종료로 중지된 명령어는 출력 마지막에 해당 사실을 표시합니다.

명령은 `tuist`와 분리되어 실행되므로 연결이 끊겨도 유지됩니다. 에이전트와 같이 시간 제한이 있는 도구 호출에 긴 빌드를 맞추려면 `--wait <seconds>`를 전달합니다. 시간이 먼저 경과하면 `tuist`는 명령을 계속 실행 상태로 두고 상태 코드 75로 종료한 뒤, 중지된 시점부터 출력을 계속 이어받고 명령의 상태로 종료하는 `tuist sandbox exec <sandbox-id> --attach <command-id> --stdout-offset … --stderr-offset …` 명령을 출력합니다.

### 체크아웃에서 명령 실행 {#cli-run-checkout}

`tuist exec`는 실행용 샌드박스를 생성하여 로컬 체크아웃에서 명령을 실행합니다. 따라서 샌드박스를 직접 관리하지 않고도 테스트 스위트나 빌드를 격리된 환경에서 실행할 수 있습니다:

```bash
tuist exec -- npm test
```

인수는 입력한 그대로 전달되며 따옴표도 그대로 유지됩니다. 여러 명령이나 파이프라인을 실행하려면 `tuist exec -- 'npm ci && npm test'`처럼 따옴표로 묶어 하나의 인수로 전달하세요..

Linux 샌드박스를 생성합니다(Mac의 경우 `--platform macos`, 스냅샷에서 부팅하려면 `--snapshot` [스냅샷](#snapshots)), `tuist sandbox sync`와 마찬가지로 커밋되지 않았거나 추적되지 않은 파일을 포함해 Git 작업 트리를 샌드박스에 미러링한 후, 명령을 실행한 디렉토리와 동일한 구조의 디렉토리에서 명령을 실행합니다. 출력은 스트림으로 전달되며 `tuist`는 명령의 종료 상태로 빠져나갑니다. 명령이 실패하거나 Ctrl-C를 눌러도 샌드박스는 삭제됩니다. `--copy-back <path>`를 사용하면 테스트 보고서 등 명령이 생성한 파일이나 디렉토리를 실패 시에도 체크아웃의 동일한 경로로 다시 가져올 수 있습니다.

단일 샌드박스에서 반복 실행하면 더 빠릅니다. 첫 실행 시 생성된 샌드박스를 유지하려면 `--keep`을 사용하고, 이후 실행에는 `--sandbox <id or name>`을 사용하세요. 변경된 파일만 전송되고 이전 실행의 빌드 산출물이 유지되므로, 증분 빌드와 테스트 러너가 중단된 지점에서 이어서 진행됩니다. `tuist exec`는 `--sandbox`로 지정한 샌드박스를 절대 삭제하지 않습니다..

### 일반 작업 {#cli-tasks}

이 예시는 구성된 Tuist 프로젝트 내에 있다고 가정합니다. 그렇지 않다면 각 명령에 `--account <account-handle>`을 추가하세요.

| 작업 | 명령 |
| --- | --- |
| 샌드박스 목록 | `tuist sandbox list` |
| 하나 보기 | `tuist sandbox show <id>` |
| 일시 중지 또는 재개 | `tuist sandbox pause <id>`, `tuist sandbox resume <id>` |
| 만료 후에도 계속 실행 | `tuist sandbox extend <id> --lifetime-minutes 240` |
| 로컬 Git 워크트리의 파일을 미러링 | `tuist sandbox sync <id>` |
| 실행용 샌드박스에서 체크아웃 대상 명령 실행 | `tuist exec -- <command>` |
| 부팅된 iOS 시뮬레이터 또는 macOS 샌드박스 전체 화면의 스크린샷 찍기 | `tuist sandbox screenshot <id> --out shot.png`, `tuist sandbox screenshot <id> --screen --out screen.png` |
| 파일 복사해 넣거나 빼기 | `tuist sandbox cp <id>:<path> <local-path>`, `tuist sandbox cp <local-path> <id>:<path>` |
| 삭제 | `tuist sandbox delete <id> --yes` |
| 사용량 보기 | `tuist sandbox analytics` |
| 이번 청구 기간의 비용, 크레딧 및 청구 금액 확인 | `tuist sandbox usage` 또는 `GET /api/accounts/{handle}/sandboxes/usage` |

기계 판독 가능한 출력을 위해 `--json`을 추가하세요. 모든 옵션에 대한 자세한 내용은 <.localized_link href="/cli/sandbox">CLI 레퍼런스</.localized_link>를 참조하세요. 코드에서 샌드박스를 제어하려면 대신 다음을 통해 동일한 작업을 사용하세요. [Tuist API](https://tuist.dev/api/docs) `/api/accounts/{account_handle}/sandboxes` 경로를 사용하거나, 에이전트가 <.localized_link href="/guides/features/agentic-coding/mcp">MCP</.localized_link>를 통해 사용하도록 할 수 있습니다..

macOS 샌드박스에서 빌드하는 에이전트 플러그인과 같이 대화형 로그인이 불가능한 도구는 대신 `account:sandboxes:write` 스코프가 포함된 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>으로 인증할 수 있습니다. 이 토큰은 계정 멤버가 수행할 수 있는 모든 작업, 즉 샌드박스 생성, 명령어 실행, 일시 중지, 재개, 아카이브 및 삭제를 수행할 수 있습니다. 통합 설정 및 통합을 제공하는 샌드박스에서의 명령어 실행은 계정 관리자에게만 허용됩니다.

### 브라우저에서 HTTP 애플리케이션 열기 {#https-ports}

HTTPS 샌드박스 URL이 구성된 서버에서 macOS 또는 Linux 샌드박스의 HTTP 포트를 노출합니다:

```bash
tuist sandbox expose <sandbox-id> 3200
```

명령어가 안정적인 HTTPS URL을 출력하고 종료됩니다. 브라우저에서 해당 URL을 열어 Tuist에 로그인하세요. 각 사용자는 해당 샌드박스에서 명령어를 실행할 권한이 필요하며, URL을 복사한다고 해서 접근 권한이 부여되지는 않습니다. HTTP 스트리밍과 WebSockets는 동일한 URL을 통해 작동합니다.

애플리케이션을 별도로 시작하고 계속 실행하세요. 포트를 노출한다고 해서 시작되거나, 일시 중지된 샌드박스가 재개되지는 않습니다(단,  [영구 샌드박스](#persistent) `wake=true`로 노출된 포트) 수명도 연장되지 않습니다. 수명이 끝나면 샌드박스가 일시 중지되고 애플리케이션이 중지되며, URL에서 해당 시점과 재개 방법을 확인할 수 있습니다. `tuist sandbox expose`는 샌드박스 만료 시점을 출력합니다. 계속 실행하려면 `tuist sandbox extend`를 실행하거나, 포워딩이 실행되는 동안 연장하려면 `tuist sandbox port-forward --keep-alive`를 실행하세요. 예를 들어, 설치된 `serve-sim`을 `tuist sandbox exec`로 포그라운드에서 시작하고, 명령어가 계속 실행되는 동안 CLI가 반환되기를 원한다면 `--wait`를 사용하세요. serve-sim의 자체 원격 액세스 인증을 활성화된 상태로 유지하세요. `--auth-token`을 사용하는 버전은 HTTPS URL에 일치하는 `#token=…` 프래그먼트가 필요합니다. Tuist는 로그인 과정에서 이 프래그먼트를 유지하고 애플리케이션의 인증 헤더와 쿠키를 전달하지만, serve-sim의 인증을 대체하지는 않습니다. URL 쿼리 문자열에 애플리케이션 비밀 정보를 포함하지 마세요.

```bash
tuist sandbox ports <sandbox-id>
tuist sandbox unexpose <sandbox-id> 3200
```

URL을 취소하면 애플리케이션은 계속 실행되고, 새 요청은 거부되며, 기존 스트림은 45초 이내에 닫힙니다. 해당 포트를 다시 노출하면 다른 URL이 생성됩니다. URL은 일시 중지/재개에서도 유지되지만, 실행 중이고 만료되지 않은 샌드박스만 도달할 수 있습니다. 브라우저 인증은 최대 1시간 동안 유효하며, 다시 로그인하려면 새로고침하세요. URL을 여는 데 사용된 Tuist 세션에서 로그아웃하거나, 샌드박스 액세스 권한을 잃거나, 조직의 SSO/MFA 요구 사항이 변경되면 인증이 무효화됩니다. 게이트웨이 재시작 후 스트림은 다시 연결되어야 합니다. 이는 재개 가능한 CLI TCP 포워딩과는 별개입니다.

프로그램은 로그인 대신 노출된 액세스 토큰을 사용하여 URL에 접근합니다. `tuist sandbox ports --json`와 API는 이를 `access_token`로 반환하고, 토큰이 `tuist_port_token` 쿼리 파라미터로 포함된 URL인 `access_url`도 함께 제공합니다. 토큰을 `X-Tuist-Port-Token` 헤더로 전송하거나 `access_url`를 엽니다. 이를 여는 브라우저는 토큰을 1시간 동안 쿠키에 보관합니다. Tuist는 요청이 애플리케이션에 도달하기 전에 토큰을 제거합니다. 각 토큰은 포트를 나열하거나 노출한 사용자에게 속하며, 해당 사용자가 샌드박스에 접근할 수 있는 동안에만 작동합니다. 조직을 떠나거나 작성자 전용 접근 권한을 갖거나 더 제한적인 게스트 권한을 부여받으면 토큰이 즉시 중지됩니다. OAuth 앱, 에이전트 등록, Amp 워크스페이스 연결, Claude Code 환경 또는 워크로드 신뢰 정책을 통해 받은 토큰도 해당 권한이 취소되거나 연결이 해제되면 중지됩니다. OAuth 앱의 경우 30초 이내에 중지됩니다. 토큰이나 `access_url`를 가진 누구나 포트에 접근할 수 있으므로 비밀로 취급해야 합니다. 모든 토큰을 취소하려면 `rotate_token=true`로 포트를 다시 노출하세요. 노출을 취소하면 토큰도 함께 취소됩니다.

로그인이나 토큰 없이 URL을 가진 모든 사람과 애플리케이션을 공유하려면 `visibility=public`으로 노출하세요. 다시 비공개로 만들려면 `visibility=members`로 다시 노출하세요. 공개 URL은 인터넷의 누구나 접근할 수 있으므로, 자체 인증 수단이 있거나 비공개 정보가 없는 경우에만 애플리케이션을 공개하세요.

튜이스트는 다른 웹사이트의 스크립트나 데스크톱 앱 창 등 다른 출처에서 샌드박스 URL로 전송하는 요청을 거부합니다. 클라이언트가 다른 출처에 있는 공개 URL은 `cross_origin=true`로 노출하세요. (`PUT .../ports/{port}?visibility=public&cross_origin=true`를 사용하거나 `expose_sandbox_port`에서 `cross_origin: true`를 설정하세요. 그러면 해당 요청은 튜이스트 로그인이나 토큰 없이 애플리케이션에 전달되며, 다른 출처에서 읽을 수 있는 데이터는 애플리케이션 자체의 CORS 헤더가 결정합니다. 멤버 URL은 이러한 요청을 허용하지 않습니다.

구조화된 결과를 얻으려면 `--json`을 사용하세요. API는 `PUT`(선택적 `visibility` 및 `rotate_token` 쿼리 매개변수 포함), `DELETE /api/accounts/{account_handle}/sandboxes/{sandbox_id}/ports/{port}`, `GET .../ports`를 제공합니다. MCP는 `expose_sandbox_port`를 제공합니다., `list_sandbox_ports` 및 `unexpose_sandbox_port`. 이 URL은 Amp의 포털을 대체하지 않으며 iframe에 임베드할 수 없습니다. 서비스 워커는 지원하지 않습니다.

### 샌드박스 내부의 Tuist {#tuist-in-sandbox}

macOS 샌드박스에는 Tuist CLI가 함께 제공됩니다. 프로젝트에서 mise(`mise.toml` 또는 `.tool-versions`를 통해 Tuist 버전을 고정하면), `tuist`가 해당 버전을 대신 실행하며, 명령어가 처음 필요로 할 때 설치됩니다. `tuist sandbox exec`로 시작하는 모든 명령어는 `PATH`의 첫 번째에 mise의 shim(`$HOME/.local/share/mise/shims`)을, 마지막에 이미지의 Tuist를 가지므로, 명령어와 Xcode 빌드 페이즈(예: scheme의 post-actions)에서 `tuist`와 다른 mise 도구들이 실행됩니다. 각 Mac에는 `/opt/tuist/agent-guide.md`에 코딩 에이전트를 위한 가이드도 포함되어 있으며, 이는 이미지의 Xcode 및 시뮬레이터, 저장소 위치, 준비된 스냅샷이 포함하는 내용을 바탕으로 생성됩니다. Mac에서 실행되는 Claude Code, Codex, Amp는 각자의 지시 파일에서 이를 찾습니다.

`tuist sandbox exec`로 시작하는 모든 명령어는 Tuist runner가 받는 것과 동일한 정보를 받으므로, 샌드박스의 빌드는 자격 증명을 전달하지 않고도 계정의 <.localized_link href="/guides/features/cache">캐시</.localized_link>를 사용합니다.

- `TUIST_URL` 및 샌드박스 호스트가 도달할 수 있는 경우(예: macOS), 동일한 랙에 있는 캐시의 `TUIST_CACHE_ENDPOINT`입니다.
- `TUIST_OIDC_TOKEN`은 해당 명령어에 대한 단기 ID 토큰입니다. Tuist CLI 4.218.0 이상은 이를 사용하여 자동으로 로그인하며, 4.215.0에서 4.217.x 버전에서는 동일한 명령어에서 먼저 `tuist auth login`을 실행해야 합니다.

토큰은 각 명령어에 대해 발급되며 해당 명령어가 실행되는 동안에만 Tuist 토큰으로 교환할 수 있으므로, 샌드박스는 장기 자격 증명을 보유하지 않습니다. 이 토큰은 명령어를 시작한 사람이나 토큰이 캐시에 대해 수행할 수 있는 작업 이상을 부여하지 않습니다. 캐시 쓰기 전용 토큰이 있는 계정 멤버는 읽기 액세스만 얻으며, 계정 토큰은 샌드박스가 캐시를 사용하려면 `account:sandboxes:write`와 함께 `ci`와 같은 캐시 스코프가 필요합니다. `--env`로 전달한 변수가 우선합니다.

## SSH로 연결 {#ssh}

일반 `ssh`와 Tuist 프로필의 SSH 키로 샌드박스에 연결할 수 있습니다. Tuist CLI는 필요 없습니다.

```bash
ssh tuist@tuist.run
```

처음 연결할 때는 수락하기 전에 ssh가 호스트 키 지문 `SHA256:6VIg9iEeqjM+pdowZfik8EWTGog+OE4N5V8KL7m6DBQ`를 표시하는지 확인하세요. 프로필에 키가 아직 없다면 터미널에 링크와 코드가 출력됩니다. 링크를 열고 Tuist에 로그인한 후 페이지에 동일한 코드가 표시되는지 확인하고 승인하세요. 그러면 페이지에 확인 코드가 표시됩니다. 이 코드를 터미널에 입력하면 동일한 SSH 세션이 계속됩니다. 본인 터미널에서 출력한 링크만 열고, 확인 코드는 절대 공유하지 마세요. 다음 위치에서 키를 추가할 수도 있습니다. **개인 설정 > SSH 키**, 및 해당 위치나 `ssh-key rm`으로 제거할 수 있습니다. 보안 키(`sk-` 키)는 지원되지 않습니다.

`ssh tuist@tuist.run`을 사용해 샌드박스 관리 프롬프트를 엽니다. `ssh tuist.run`은 로컬 사용자 이름을 전송하므로, 연결된 개인 계정이 있다면 샌드박스를 선택할 수 있습니다. 프롬프트에서 `ls`를 실행해 조직 핸들과 샌드박스 이름을 확인하세요.

| 명령 | 기능 |
| --- | --- |
| `ls` | 속해 있는 모든 계정의 샌드박스 목록 표시 |
| `new --account my-org` | `my-org`에 Linux 샌드박스 생성 |
| `ssh my-org+my-app` | `my-org`의 `my-app`에서 셸 열기 |
| `whoami` | 키로 로그인한 사용자 표시 |
| `ssh-key ls`, `ssh-key rm <fingerprint or name>` | 프로필의 SSH 키 목록 표시 또는 제거 |
| `help` | 명령 목록 표시 |

터미널에서 샌드박스를 나열하거나 생성할 수도 있습니다. 예를 들어 `ssh tuist@tuist.run ls --json`이나 `ssh tuist@tuist.run new --account my-org --macos` 명령을 사용할 수 있습니다..

`brisk-otter` 같은 자동 생성 이름 대신 `--name my-app`을 사용해 직접 이름을 지정할 수 있습니다. 해당 조직의 프로젝트에 연결된 저장소를 사용하려면 `--repository <owner/name>`을 추가하세요. Linux는 `/workspace/amp/repo`에 체크아웃된 저장소의 `[sandbox.linux]` 프리빌드로 시작됩니다. `--macos` 플래그를 사용하면 [준비된 Mac](#ready-macs) `~/work/<name>`에 체크아웃됩니다.

직접 연결하려면 `+` 앞에 조직 핸들을, 뒤에 샌드박스 이름, ID 또는 고유 ID 접두사(최소 4자)를 입력하세요. 연결된 개인 계정이 없다면 이름만 입력할 경우 샌드박스가 선택되지 않고 관리 프롬프트가 열립니다. 스크립트에서 `ls`와 함께 대상만 지정하면 파일 대신 샌드박스가 나열됩니다.

```bash
# Open a shell, resuming the sandbox if paused
ssh my-org+my-app@tuist.run

# Run one command and return its exit status
ssh my-org+my-app@tuist.run make test
```

Linux에서는 `/workspace`의 `user`로 로그인하고, macOS에서는 샌드박스 명령이 실행되는 사용자로 로그인합니다. 연결된 동안에는 샌드박스가 활성 상태를 유지합니다. 접근 권한은 CLI와 동일한 규칙을 따릅니다. 샌드박스에서 명령을 실행하려면 권한이 필요하며, 키를 제거하거나 조직을 탈퇴하거나 조직의 SSO 또는 2단계 인증 요구 사항이 변경되면 열려 있는 세션이 2분 이내에 종료됩니다. `scp` 및 `sftp`는 아직 지원되지 않습니다.

컴퓨터에서 개발 서버 포트와 같은 샌드박스 포트를 열려면 `-L`을 사용해 포워딩하세요:

```bash
ssh -L 3000:localhost:3000 my-org+my-app@tuist.run
```

그런 다음 `http://localhost:3000`을 엽니다. 샌드박스 자체의 포트만 포워딩할 수 있습니다. Linux에서는 포워딩된 연결이 1시간 후 종료되며, 클라이언트에서 자동으로 새 연결을 엽니다.

Mac에서 개인 SSH 키로 비공개 저장소를 복제하려면 `ssh -A`로 연결하세요. 연결된 동안 키가 노트북 외부로 유출되지 않고 노트북의 SSH 에이전트를 샌드박스에서 사용하므로 `git clone git@github.com:owner/repo.git` 명령이 정상적으로 작동합니다. 해당 샌드박스에서 명령을 실행할 수 있는 모든 사용자가 연결 중에 에이전트를 사용할 수 있으므로, 반드시 신뢰하는 샌드박스에만 포워딩해야 합니다. Linux 샌드박스는 아직 에이전트 포워딩을 지원하지 않습니다. 파일을 복사하려면 `ssh my-org+my-app@tuist.run 'cat > notes.txt' < notes.txt`와 같이 명령어로 파이프하세요..

OpenSSH 10 이상에서는 `ssh <name>.tuist.run`으로 연결할 수도 있습니다. SSH는 서버에 입력한 호스트 이름을 알려주지 않으므로, `User`를 설정하는 `Host *` 블록 위에 사용자 이름으로 전송하는 규칙을 한 번 추가하세요.:

```bash
tuist sandbox ssh-config >> ~/.ssh/config
ssh my-app.tuist.run
```

이 규칙은 나중에 생성하는 샌드박스를 포함하여 모든 샌드박스에 적용됩니다. `ssh -V`로 버전을 확인하세요..

SSH 키가 여러 개 있는 경우 ssh가 순서대로 키를 제안하며 Tuist는 프로필에 있는 첫 번째 키로 로그인합니다. 특정 키를 선택하려면 `~/.ssh/config`에 추가하세요.:

```text
Host tuist.run *.tuist.run
  IdentitiesOnly yes
  IdentityFile ~/.ssh/id_ed25519
```

## 코딩 에이전트를 위한 Mac 사이드카 {#coding-agents}

Linux에서 실행되는 코딩 에이전트(예: 클라우드 에이전트 세션)는 파일을 편집하는 동안 macOS 샌드박스에서 Apple 플랫폼 코드를 빌드, 테스트, 실행할 수 있습니다. 이를 *Mac 사이드카*: , 에이전트는 결과물을 확인할 때만 Mac에 접근합니다. Amp에서는 <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac 플러그인</.localized_link>을 설치하세요. Claude Code나 Cursor와 같은 다른 에이전트의 경우:

1. 에이전트를 Tuist <.localized_link href="/guides/features/agentic-coding/mcp">MCP 서버</.localized_link>에 연결하세요. `create_sandbox` 도구는 에이전트에게 Mac을 제어하는 방법을 알려줍니다.
2. 에이전트가 실행되는 곳에 Tuist CLI를 설치하세요. 예를 들어 환경 설정 스크립트에서 `mise use -g tuist@latest` 또는 `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist`를 실행합니다. (ARM에서는 `tuist-linux-aarch64`를 사용합니다.)
3. CLI를 인증하세요. MCP 서버의 로그인은 여기에 상속되지 않으므로, 계정 멤버로 `tuist auth login`을 실행하거나 `TUIST_TOKEN`을 `account:sandboxes:write` 스코프가 포함된 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>으로 설정하세요.
4. 네트워크 접근이 제한된 환경에서는 `tuist.dev`를 허용하세요. CLI는 이를 통해 Mac으로 파일을 업로드하므로 다른 도메인은 필요하지 않습니다.
5. 선택적으로 에이전트가 매번 확인 없이 Mac을 생성하고 삭제하도록 허용할 수 있습니다. 에이전트는 Mac이 계정의 제한에 포함되므로 `create_sandbox`를 호출하기 전에, 그리고 되돌릴 수 없으므로 `delete_sandbox`를 호출하기 전에 확인을 요청합니다. Claude Code에서는 MCP 서버를 등록한 이름(`tuist`)을 사용하여 `.claude/settings.json`에서 두 작업 모두 허용하세요.

   ```json
   {
     "permissions": {
       "allow": ["mcp__tuist__create_sandbox", "mcp__tuist__delete_sandbox"]
     }
   }
   ```

에이전트가 설정을 수행하게 하려면 다음 프롬프트를 제공하세요.

```text
Set up this environment so you can build and test this project on a Tuist macOS sandbox.

Read https://tuist.dev/en/docs/guides/features/sandboxes#coding-agents and follow its "Mac sidecar for coding agents" section. It's the current Tuist guide for this, so prefer it over anything you remember about Tuist.

You're done when you have created a Mac with create_sandbox, synced this repository to it with tuist sandbox sync, run the project's build there with tuist sandbox exec, and deleted the Mac.

Ask me before anything that needs my login or approval, such as tuist auth login. If a step fails or is blocked, stop and tell me which step you reached and the exact error, without secrets.
```

에이전트는 작업당 하나의 Mac을 생성하며, 이때 [Xcode](#xcode) 버전이 프로젝트에 고정되어 있습니다. `create_sandbox`는 선택할 수 있는 Xcode 버전을 나열하고 에이전트에게 `.xcode-version`과 같은 프로젝트의 고정 버전을 읽도록 지시합니다. 각 명령을 실행하기 전에 `tuist sandbox sync`를 실행합니다. Git이 무시하지 않는 파일은 커밋 여부와 관계없이 복사하며, 이후에는 변경된 파일만 복사합니다. Mac에는 이미 [Tuist](#tuist-in-sandbox), 프로젝트에 고정된 버전(고정된 경우)이 설치되어 있으며 계정의 캐시에 로그인되어 있고, 에이전트는 Mac의 가이드를 한 번 읽습니다. 그런 다음 에이전트는 `tuist sandbox exec`로 `xcodebuild`와 같은 명령을 실행하고, 시뮬레이터에서 앱을 실행한 뒤 MCP 서버의 `get_sandbox_screenshot` 또는 `tuist sandbox screenshot`으로 보여주고, `tuist sandbox cp`로 빌드된 앱과 같은 결과를 다시 복사하며, 작업이 완료되면 Mac을 삭제합니다. Mac은 마지막 명령 실행 후 10분 동안 실행 상태를 유지하므로 다음 작업이 즉시 시작됩니다. `tuist sandbox pause`를 사용하면 더 빨리 반환할 수 있습니다. 방치된 Mac은 일시 중지되고, 2시간의 수명이 끝나면 아카이브되며, 14일 후에 삭제됩니다. 에이전트는 긴 빌드 전에 수명을 연장합니다.

Tuist CLI 없이 MCP 서버만 있는 에이전트도 `start_sandbox_command`로 Mac에서 명령을 실행하고 `read_sandbox_command`로 결과를 확인할 수 있습니다. MCP 도구는 에이전트의 로컬 파일에 접근할 수 없으므로 Mac에 이미 있는 내용만 빌드합니다. 즉, 계정이 해당 저장소에 대해 Mac을 준비하고 Mac이 `repository`와 함께 생성된 경우 저장소의 기본 브랜치만 빌드하며, 그렇지 않은 경우에는 아무것도 빌드하지 않으므로 에이전트가 필요한 내용을 직접 클론합니다.

## 저장소를 위한 Mac 준비 {#ready-macs}

저장소를 위해 생성된 Mac은 빌드할 준비가 된 상태로 부팅될 수 있습니다. 기본 브랜치가 `~/work/<name>`에 클론되고, 사전 빌드 스크립트가 해당 위치에서 실행되며, 빌드 결과물이 준비됩니다. 저장소가 포함된 Mac을 요청하는 모든 에이전트는 MCP 서버의 `repository`를 사용한 `create_sandbox`, Amp용 <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac 플러그인</.localized_link>, 또는 `tuist sandbox create --repository owner/name` 중 어떤 것을 사용하든 Mac을 할당받습니다..

1. Tuist에 저장소 접근 권한 부여:
   - **GitHub**: 저장소를 Tuist 프로젝트 중 하나에 연결합니다(Project settings → Integrations). Tuist는 GitHub App 설치를 통해 저장소를 읽고 복제합니다.
   - **GitLab** (GitLab.com 또는 자체 관리): 계정의 <.localized_link href="/guides/features/runners/ci-providers/gitlab-ci">GitLab CI 연결</.localized_link>(Settings → Integrations)에 API 액세스 토큰을 추가합니다. GitLab에서 프로젝트 또는 그룹 액세스 토큰으로 생성하며, 역할은 **Reporter** 역할과 `read_api`, `read_repository` 스코프를 부여합니다. Tuist는 `tuist.toml`을 읽으며, 빌더 Mac은 해당 토큰을 사용하여 기본 브랜치를 복제합니다. 자세한 내용은 [GitLab 저장소](#gitlab-repositories).
2. 스크립트를 커밋하고 저장소의 기본 브랜치 루트에 있는 <.localized_link href="/references/tuist-toml#sandbox">`tuist.toml`</.localized_link>에서 스크립트 이름을 지정하세요.

   ```toml
   [sandbox.macos]
   prebuild = "scripts/sandbox-prebuild"
   boot = "scripts/sandbox-boot"
   ```

   두 경로 모두 저장소 루트를 기준으로 하는 상대 경로여야 하며 실행 가능해야 합니다. 둘 중 하나는 생략할 수 있습니다.
3. 선택적으로 [Xcode 및 macOS](#repository-toolchain) 버전을 고정하여 저장소의 Mac이 부팅되게 합니다.

**`prebuild`** Mac을 준비합니다. Tuist는 유휴 상태의 빌더 Mac에서 기본 브랜치의 클론을 사용해 `TUIST_SANDBOX_SNAPSHOT=1`이 설정된 상태로, 계정의 <.localized_link href="/guides/features/cache">캐시</.localized_link>에 로그인하여 최대 1시간 동안 이를 실행한 후 Mac의 디스크를 저장합니다. 여기서 도구와 종속성을 설치하고, 프로젝트를 생성한 뒤 빌드하세요.

```bash
#!/usr/bin/env bash
set -euo pipefail
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App \
  -destination "platform=iOS Simulator,name=iPhone 18 Pro"
```

이미지의 최신 Pro iPhone(Xcode 27.2의 iPhone 18 Pro)을 대상으로 빌드하세요. 준비된 각 Mac은 실행 즉시 해당 기기를 부팅하기 시작합니다. 사전 빌드에 시크릿을 포함하지 마세요. 스크립트가 디스크에 남긴 내용이 그대로 유지됩니다.

**`boot`** 저장소를 위해 생성된 모든 Mac에서, Mac을 사용하는 사람이나 에이전트의 권한으로, 첫 번째 명령 실행 전에 클론에서 실행되며, 콜드 부팅 이후에만 다시 실행됩니다(일시 중지된 Mac은 메모리를 유지합니다). 여기서 서비스를 시작하고 사용자의 자체 자격 증명이 필요한 서비스에 로그인하세요. 최대 2분 동안 실행되며, 출력은 첫 번째 명령의 출력 이전에 표시됩니다.

`prebuild`가 남긴 스냅샷은 저장소의 **사전 빌드**. 저장소를 위해 처음 생성된 Mac이나 아직 사전 빌드가 없는 Xcode용 Mac은 기본 상태로 부팅됩니다. 기본 브랜치를 클론하고 자체적으로 `prebuild`를 실행하는 동안, 빌더 Mac은 그 이후 Mac들을 위한 사전 빌드를 실행합니다. `tuist sandbox sync`를 포함한 이 Mac의 명령들은 해당 작업이 완료될 때까지 기다렸다가 스크립트의 출력을 표시합니다.

준비된 Mac으로의 첫 `tuist sandbox sync`는 사전 빌드 커밋과 다른 파일만 전송하므로 Xcode는 변경된 부분만 다시 빌드합니다. Tuist는 사전 빌드가 누락된 경우(새 `prebuild` 경로, 새 Xcode 또는 새 이미지)나 저장소에 대한 Mac이 생성되는 동안 기본 브랜치로의 커밋이 `prebuild` 스크립트를 변경한 경우 자체적으로 사전 빌드를 실행합니다. 기본 브랜치가 이동했다고 해서 실행하지는 않습니다. Mac을 기본 브랜치와 최신 상태로 유지하려면 <.localized_link href="/guides/features/sandboxes#prebuilds-from-ci">CI에서 사전 빌드 실행</.localized_link> 또는 <.localized_link href="/guides/features/sandboxes#prebuild-schedule">일정 설정</.localized_link>을 사용하세요. **Sandboxes → Prebuilds** 각 저장소의 사전 빌드 스크립트, 최신 사전 빌드의 커밋, 그리고 모든 사전 빌드의 출력, 소요 시간, Mac이 준비되는 데 걸린 시간을 나열합니다.

각 사전 빌드는 빌더 Mac에서 실행되며 일반적으로 5~10분 정도 소요됩니다. 저장소를 위해 생성된 Mac과 마찬가지로 일반 macOS 샌드박스 분으로 청구됩니다.

### GitLab 저장소 {#gitlab-repositories}

GitLab 프로젝트는 호스트 및 경로(예: `gitlab.com/group/subgroup/app` 또는 `gitlab.example.com/ios/app`) 또는 복제 URL로 지정합니다. 호스트는 계정의 GitLab CI 연결 중 하나여야 합니다. Tuist는 프로젝트를 읽기 위해 연결의 API 액세스 토큰이 필요하며, GitLab 러너 자체는 관여하지 않습니다.

GitHub와 다른 몇 가지 사항:

- **토큰은 빌더 Mac에만 전달됩니다.** 이 토큰은 읽을 수 있는 모든 프로젝트에 대해 장기적으로 유효한 자격 증명이므로, Tuist는 프리빌드를 실행하는 빌더 Mac(계정 관리자만 접근 가능)에만 토큰을 전달하며, 사용자나 에이전트를 위해 생성된 Mac에는 절대 전달하지 않습니다. 준비하는 프로젝트로 제한된 프로젝트 또는 그룹 액세스 토큰을 사용하면 이러한 노출을 최소화할 수 있습니다.
- **프리빌드가 없는 Mac은 복제본 없이 시작됩니다.** `tuist sandbox sync`가 체크아웃을 전송한 후에도 `boot`는 실행되지만, `prebuild`는 직접 실행하지 않습니다. 먼저 CI 등에서 프리빌드를 실행하세요.
- **프리빌드 예약 기능이 없습니다.** GitLab 프로젝트는 Tuist 프로젝트에 연결되지 않으므로 프리빌드를 [CI에서](#prebuilds-from-ci)예를 들어 예약된 파이프라인에서 실행하세요. `prebuild` 스크립트가 변경되면 Tuist가 여전히 프리빌드를 실행합니다.

### CI에서 사전 빌드 실행 {#prebuilds-from-ci}

기본 브랜치 병합 후, 야간, 또는 사전 빌드 스크립트 변경 후 등 적절한 시기에 CI에서 사전 빌드를 실행하세요. `--wait`를 사용하면 작업이 사전 빌드 스크립트의 출력을 인쇄하고 사전 빌드가 실패할 때 작업도 실패하므로, 잘못된 스크립트는 실패한 CI 작업으로 표시됩니다. 예를 들어 GitHub Actions에서 `account:sandboxes:write` 범위를 가진 계정 토큰을 사용할 때:

```yaml
name: Sandbox prebuild
on:
  push:
    branches: [main]
  schedule:
    - cron: "0 3 * * *"
jobs:
  prebuild:
    runs-on: ubuntu-latest
    steps:
      - uses: jdx/mise-action@v2
        with:
          mise_toml: |
            [tools]
            tuist = "latest"
      - run: tuist sandbox prebuilds create ${{ github.repository }} --account my-account --xcode 27.2 --wait
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```

GitLab CI에서는 프로젝트를 `$CI_SERVER_HOST/$CI_PROJECT_PATH`로 지정하고 예약된 파이프라인 등에서 기본 브랜치에서 작업을 실행합니다.

```yaml
# .gitlab-ci.yml
sandbox-prebuild:
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    - tuist sandbox prebuilds create "$CI_SERVER_HOST/$CI_PROJECT_PATH" --account my-account --xcode 27.2 --wait
```

`TUIST_TOKEN`을 마스킹된 CI/CD 변수로 설정합니다. Buildkite에서는 GitHub 및 GitLab의 저장소 모두에 작동하는 파이프라인의 저장소 URL을 전달합니다.

```yaml
# .buildkite/pipeline.yml
steps:
  - label: "Sandbox prebuild"
    if: build.branch == pipeline.default_branch
    command: tuist sandbox prebuilds create "$BUILDKITE_REPO" --account my-account --xcode 27.2 --wait
```

`tuist sandbox prebuilds` 및 `tuist sandbox create --repository`는 Tuist 4.220 이상이 필요합니다. 이러한 GitLab CI 및 Buildkite 예시와 같이 GitLab 프로젝트 또는 복제 URL을 지정하려면 Tuist 4.221 이상이 필요합니다. 계정 멤버 및 `account:sandboxes:write` 스코프가 있는 계정 토큰은 어디에서나 프리빌드를 시작할 수 있습니다:

| 위치 | 방법 |
| --- | --- |
| CLI | `tuist sandbox prebuilds create owner/name` 또는 `gitlab.com/group/app` (`--xcode 27.2`, `--os macos-26`, `--wait`) |
| API | `POST /api/accounts/<account>/sandboxes/prebuilds`를 `{"repository": "owner/name", "platform": "darwin"}`(또는 GitLab `<host>/<path>`)와 함께 사용하며, 선택적으로 `"xcode_version"` 및 `"os_version"`을 포함합니다. |
| MCP | `create_prebuild` |

Xcode나 macOS가 지정되지 않은 경우, 프리빌드는 리포지토리가 [고정한](#repository-toolchain)쌍으로 진행되며, 고정된 쌍이 없는 경우 기본 Xcode의 쌍으로 진행됩니다. 명시적 프리빌드는 최신 프리빌드가 최신 상태이거나 지난 1시간 내에 실패한 경우에도 실행됩니다. 동일한 스크립트 및 이미지에 대한 프리빌드가 실행 중일 때는 `prebuild_in_progress` 코드와 함께 `409` 응답을 반환합니다. 스크립트 출력과 함께 프리빌드를 다음에서 확인할 수 있습니다: **Sandboxes → Prebuilds**, `tuist sandbox prebuilds list` 및 `show <id>`, 또는 `GET /api/accounts/<account>/sandboxes/prebuilds/<id>`.

### 스케줄에 따른 프리빌드 {#prebuild-schedule}

대신 Tuist가 프리빌드를 최신 상태로 유지하게 하려면, 리포지토리에 연결된 프로젝트의 설정을 열고 **샌드박스 프리빌드** 스케줄을 선택하세요: 6시간마다, 매일 또는 매주. 리포지토리에 Mac이 사용 중인 동안, Tuist는 최신 프리빌드가 해당 기간만큼 지났고 기본 브랜치가 변경된 경우 새 프리빌드를 실행합니다. 리포지토리가 [고정한](#repository-toolchain) Xcode와 macOS의 프리빌드는 계정에서 Mac을 사용하는 동안 최신 상태로 유지되며, 다른 Xcode의 프리빌드는 해당 리포지토리와 이미지에 Mac이 사용 중인 동안에만 새로고침됩니다. 모든 프리빌드는 과금되므로 스케줄은 기본적으로 꺼져 있습니다. 계정의 여러 프로젝트가 리포지토리에 연결된 경우 가장 빈번한 스케줄이 적용됩니다. **Sandboxes → Prebuilds** 에서 각 리포지토리의 스케줄을 표시하고 이를 설정한 프로젝트로 연결되는 링크를 제공합니다.

프로젝트 업데이트 권한이 있는 사용자 및 에이전트는 다음을 통해서도 스케줄을 변경할 수 있습니다:

| 인터페이스 | 일일 스케줄 |
| --- | --- |
| CLI | `tuist project update account/project --sandbox-prebuild-interval-hours 24` |
| API | `PUT /api/projects/account/project`에 `{"sandbox_prebuild_interval_hours": 24}` 포함 |
| MCP | `account_handle`을 포함한 `update_project`, `project_handle` 및 `sandbox_prebuild_interval_hours: 24` |

6시간마다는 `6`, 매일은 `24`, 매주는 `168`, 스케줄된 재빌드를 비활성화하려면 `0`을 사용하세요. 필드를 생략하면 스케줄이 변경되지 않습니다. 스케줄은 연결된 리포지토리의 Linux 및 macOS 프리빌드에 적용됩니다. API의 프로젝트 응답이나 MCP의 `get_project`로 확인할 수 있으며, 비활성화된 스케줄은 `null`로 반환됩니다. 스케줄된 프리빌드에는 일반 샌드박스 사용 요금이 부과됩니다.

자동 macOS 프리빌드는 계정에서 Mac이 생성되거나 활성 상태가 아닌 지 24시간 후 일시 중지되며, Mac 사용이 재개되면 다시 활성화됩니다. Linux 샌드박스 사용은 macOS 스케줄을 활성 상태로 유지하지 않습니다. 프리빌드 워커 및 원격 실행은 샌드박스 사용으로 간주되지 않으므로, 프리빌드가 자체 스케줄을 계속 실행할 수 없습니다. Linux 프리빌드는 백그라운드 스케줄이 아닌 샌드박스 사용 시 수요에 따라 트리거됩니다. CI 작업을 포함한 명시적 프리빌드 요청은 비활성 상태와 관계없이 계속 실행되므로, 해당 CI 작업을 별도로 비활성화해야 과금을 중지할 수 있습니다.

### Xcode 및 macOS 고정 {#repository-toolchain}

리포지토리의 Mac이 부팅하는 각 Xcode 및 macOS에는 자체 프리빌드가 있습니다. 하나의 쌍을 리포지토리의 것으로 만들려면 동일한 테이블에 추가하세요:

```toml
[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
xcode = "27.2"
os = "macos-26"
```

`xcode`는 정확한 [Xcode](#xcode) 버전이고 `os`는 [macOS 릴리스](#macos-version), `xcode_version` 및 `os_version`이 취하는 값입니다. 둘 다 생략할 수 있습니다. `xcode`가 없으면 Mac이 기본 Xcode를 부팅하고, `os`가 없으면 해당 Xcode 이미지가 실행하는 macOS를 부팅합니다.

- **Xcode나 macOS 없이 리포지토리를 위해 생성된 Mac은 고정된 쌍을 부팅하며**,  `tuist sandbox prebuilds create owner/name`과 같이 지정 없이 시작된 프리빌드도 마찬가지입니다..
- **자체 Xcode나 macOS를 지정하는 Mac은 해당 버전을 사용합니다.** 해당 쌍의 프리빌드가 존재하면 이를 통해 부팅하고, 그렇지 않으면 첫 번째 명령 전에 프리빌드 스크립트 자체를 실행합니다.
- **Tuist가 제공하지 않는 조합은 거부되며**, 다른 툴체인을 부팅하는 대신 사용됩니다. 따라서 리포지토리에 대한 Mac이나 프리빌드를 생성하면 고정이 변경될 때까지 선택할 수 있는 쌍과 함께 실패합니다.

리포지토리의 `[sandbox.macos]` 설정은 해당 리포지토리에 대한 Claude Code 환경의 <.localized_link href="/guides/features/sandboxes/claude#remote-mac-snapshots">macOS 설정 스크립트</.localized_link>를 대체합니다. 프리빌드는 일반 macOS 샌드박스 시간을 사용합니다.

## Linux 및 macOS {#platforms}

**Linux** 샌드박스는 Ubuntu 24.04에서 실행됩니다. 모든 Linux 샌드박스는 16개의 vCPU를 보유하며 실행 머신의 유휴 코어를 활용해 버스팅하므로, 쉐이프에 따라 메모리가 결정됩니다.

- 2 GiB RAM (`--vcpus 1 --memory-gb 2`)
- 4 GiB RAM (`--vcpus 2 --memory-gb 4`, 기본값)
- 8 GiB RAM (`--vcpus 4 --memory-gb 8`)
- 16 GiB RAM (`--vcpus 8 --memory-gb 16`)
- 32 GiB RAM (`--vcpus 16 --memory-gb 32`)
- 44 GiB RAM (`--vcpus 16 --memory-gb 44`)

**macOS** 샌드박스는 Xcode가 설치된 Apple Silicon에서 실행됩니다.

- 8 vCPU, 8 GiB RAM (기본값)
- 8 vCPU, 16 GiB RAM
- 8 vCPU, 24 GiB RAM

### CPU 보장 {#guaranteed-cpu}

Linux 샌드박스는 메모리 GiB당 vCPU의 4분의 1을 보장받으며(예: 8 GiB당 2 vCPU), 실행 머신의 유휴 코어를 활용해 최대 16 vCPU까지 추가로 사용할 수 있습니다. 이는 주로 대기하다가 burst 형태로 빌드하는 에이전트에 적합합니다. 혼잡한 머신에서도 빌드에 더 안정적인 CPU가 필요한 경우, 샌드박스 생성 시 1, 2, 4 또는 8 vCPU를 보장하도록 설정할 수 있으며, 설정값과 메모리 보장값 중 더 큰 값이 적용됩니다.

| 위치 | 방법 |
| --- | --- |
| CLI | `tuist sandbox create --guaranteed-vcpus 4` |
| API 및 MCP `create_sandbox` | `"guaranteed_vcpus": 4` |

- **보장값은 하한선이지 상한선이 아닙니다.** 4 vCPU가 보장된 샌드박스도 코어가 유휴 상태일 때 16 vCPU까지 버스팅됩니다. 경합 발생 시 각 샌드박스는 보장값에 비례하여 CPU를 할당받습니다.
- **최소 보장값으로 과금됩니다.** 실행 중인 샌드박스는 사용한 CPU에 대해 과금되지만, 보장값보다 적게 과금되지는 않습니다.
- **샌드박스의 보장값은 수명 동안 유지됩니다.** 변경하려면 새 샌드박스를 생성하세요.
- **macOS 샌드박스는 항상 전체 쉐이프를 가지므로**, 보장값을 설정하지 않습니다.

### 메모리 버스팅 {#memory-bursting}

Linux 샌드박스의 shape는 보장되는 메모리 용량입니다. 프로세스에 더 많은 메모리가 필요할 때 머신에 여유가 있다면 샌드박스는 최대 16GiB까지 확장되며, 버스팅 종료 후 약 25초 이내에 메모리를 머신에 반환합니다. 이 상한값은 사용자가 지정할 수 없습니다.

- **과금은 shape의 메모리와 실제 사용량 중 더 큰 값을 기준으로 이루어집니다**, , 이는 VM이 실제로 확보한 메모리로 측정됩니다. 유휴 파일 캐시는 먼저 해제되므로 과금 대상에서 제외됩니다.
- **실행 중인 명령은 메모리 확보를 위해 일시 중지되거나 종료되지 않습니다.** 머신의 메모리가 부족해지면 shape 할당량보다 더 많은 메모리를 사용 중인 유휴 샌드박스가 먼저 일시 중지됩니다.
<!-- TODO: confirm how shapes of 16 GiB and more burst. -->

### Xcode 선택 {#xcode}

각 macOS 샌드박스는 생성 시 선택한 하나의 macOS 릴리스에서 하나의 Xcode를 실행합니다. 샌드박스는 <.localized_link href="/guides/features/runners/images#macos">Tuist Runners</.localized_link>와 동일한 이미지를 동일한 기본값으로 제공하며, 샌드박스는 해당 Xcode와 릴리스를 사용하는 러너 프로필이 실행되는 이미지를 부팅하므로, 에이전트는 CI와 동일한 툴체인 및 시뮬레이터로 빌드합니다:

{{runner_macos_releases_table}}

`xcode_version`로 선택 (CLI의 `--xcode`), 러너 프로필과 마찬가지로 정확한 버전을 사용합니다:

| 위치 | 방법 |
| --- | --- |
| CLI | `tuist sandbox create --xcode 26.1.1` |
| API 및 MCP `create_sandbox` | `"xcode_version": "26.1.1"` |
| Amp용 Tuist Mac 플러그인 | `xcode`와 함께 `tuist_mac_start` |
| Amp orb | orb 유형 `macos-xcode-26-1-1`(<.localized_link href="/guides/features/sandboxes/amp#xcode">Amp</.localized_link> 참조)) |
| Claude Code 및 Claude Managed Agents | 환경의 `xcode_version` 또는 Managed Agents 세션별 설정(<.localized_link href="/guides/features/sandboxes/claude#xcode">Claude</.localized_link>) |
| Gemini Managed Agents | 환경의 `xcode_version`(<.localized_link href="/guides/features/sandboxes/gemini#connect">Gemini</.localized_link> 참조) |

- **버전을 지정하지 않으면**, Mac은 러너 프로필과 마찬가지로 기본 릴리스의 기본 Xcode를 가져오거나, 해당 리포지토리의 Xcode를 가져옵니다 [고정한](#repository-toolchain) Xcode를 사용합니다.
- **Tuist가 제공하지 않는 버전은 거부되며**, 오류 메시지에서 선택 가능한 버전 목록을 확인할 수 있습니다.
- **Tuist는 저장소의 `.xcode-version` 파일을 읽지 않습니다..** 버전은 여러분 또는 Mac을 요청한 에이전트가 선택하거나 저장소가 [`tuist.toml`](#repository-toolchain)설정 파일에 고정합니다. MCP 도구와 Tuist Mac 플러그인은 에이전트에게 프로젝트에 고정된 버전을 사용하도록 지시합니다.
- **샌드박스는 생성 후 계속 동일한 Xcode를 유지합니다.** 다른 Xcode로 빌드하려면 새 샌드박스를 생성하세요. `xcodebuild -version`으로 Mac에서 실행 중인 Xcode 버전을 확인할 수 있습니다.

### macOS 버전 선택 {#macos-version}

하나의 Xcode가 여러 macOS 릴리스에서 제공될 수 있으므로 Xcode만으로는 Mac이 실행할 macOS가 결정되지 않습니다. `os_version`으로 (릴리스를 선택하세요(CLI에서는 `--os`). 러너 프로필과 동일한 `macos-26`(macOS 26 Tahoe) 또는 `macos-27`(macOS 27 Golden Gate)과 같은 이름을 사용합니다:

| 위치 | 방법 |
| --- | --- |
| CLI | `tuist sandbox create --xcode 27.2 --os macos-26` |
| API 및 MCP `create_sandbox` | `"xcode_version": "27.2", "os_version": "macos-26"` |
| 저장소의 Mac 및 프리빌드 | 설정 파일의 `os` [`tuist.toml`](#repository-toolchain) |

- **릴리스를 지정하지 않으면**, Mac은 해당 Xcode를 제공하는 경우 기본 릴리스를 실행하고, 그렇지 않은 경우 해당 Xcode를 제공하는 유일한 릴리스를 실행합니다
- **Tuist가 제공하지 않는 조합은 거부되며**, 그리고 오류는 실행하는 Xcode와 함께 각 릴리스를 나열하며, 이는 [위 표](#xcode) 위 표와 같이
- **실행합니다. 샌드박스는 생성 후 계속 동일한 macOS를 유지합니다.** `sw_vers`로 Mac에서 실행 중인 버전을 확인할 수 있습니다.

## 네트워크 접근 제한 {#egress}

Linux 샌드박스는 기본적으로 인터넷에 연결됩니다. 연결 대상을 제한하려면 송신 허용 목록을 지정하세요. IPv4 주소 또는 CIDR, 그리고 도메인을 사용할 수 있습니다. 빈 허용 목록은 Tuist만 허용합니다. 그 외 모든 것은 거부되며, [알아두어야 할](#egress-limits) 몇 가지 제한 사항이 있습니다.

| 작업 | CLI | API | MCP |
| --- | --- | --- | --- |
| 허용 목록이 있는 샌드박스 생성 | `tuist sandbox create --egress-allow api.github.com --egress-allow '*.githubusercontent.com' --egress-allow 203.0.113.0/24`, 또는 `--no-internet` | `POST .../sandboxes` 요청에 `"egress": {"domains": ["api.github.com", "*.githubusercontent.com"], "cidrs": ["203.0.113.0/24"]}` 또는 `"egress": {}` 지정 | `egress`가 포함된 `create_sandbox` |
| 샌드박스 허용 목록 변경 | `tuist sandbox egress set <sandbox-id> --allow github.com` (또는 `--no-internet`) | `PUT .../sandboxes/{sandbox_id}/egress`에 `{"egress": {...}}` 지정 | `update_sandbox_egress` |
| 샌드박스 인터넷 연결 개방 | `tuist sandbox egress open <sandbox-id>` | `DELETE .../sandboxes/{sandbox_id}/egress` | `egress: null`을 사용한 `update_sandbox_egress` |
| 연결된 대상 확인 | `tuist sandbox egress log <sandbox-id>` (`--since-hours`, `--new`) | `GET .../sandboxes/{sandbox_id}/egress/log` (`since`) | `get_sandbox_egress_log` |

대시보드에서, **샌드박스 → 네트워크** 는 최대 30일 동안 허용 목록이 설정된 계정의 모든 샌드박스를 대상으로 합니다.  **개요**  탭에서는 계정  [정책](#egress-policies) 상단에 시간 경과에 따른 시도 결과를 (차단됨, 차단 예정 또는 허용됨) 차트로 보여줍니다.  **대상** 탭은 페이지당 25개씩 모든 대상지를 나열하며, 각 대상지는 발생한 모든 결과(차단됨, 차단 예정 또는 허용됨)의 시도와 이를 요청한 샌드박스를 보여줍니다. 이 목록은 검색, 결과별 필터링 및 정렬이 가능합니다. 대상지 페이지는 결과별 시도 내역을 차트로 표시하고, 해당 대상지에 접근한 샌드박스 목록과 이름인 경우 연결한 주소 및 포트를 나열합니다. **네트워크** 탭은 샌드박스 자체 페이지에서 허용 목록과 최신순 트래픽 로그를 보여주며, 검색, 결과 및 유형별 필터링, 정렬이 가능합니다. 각 행은 한 번의 조회 또는 연결을 나타냅니다. 15초 내에 수백 번의 요청을 생성하는 샌드박스는 반복 항목이 하나의 행으로 합산되며, 해당 횟수가 다음과 같이 표시됩니다. **×40**. 허용 목록을 변경하려면 CLI, API 또는 MCP를 사용하세요.

- **도메인은 정확한 이름이거나 `*.` 뒤에 도메인이 붙은 형태입니다.** `api.github.com`은 해당 이름만 허용합니다. `*.githubusercontent.com`은 `githubusercontent.com`과 `raw.githubusercontent.com` 같은 하위 도메인을 허용합니다. 샌드박스 호스트는 각 연결이 요청하는 사이트를 확인하고 해당 사이트에 직접 연결하므로, 허용된 도메인이 주소를 공유하는 다른 사이트까지 열리지 않습니다. 도메인은 443 포트에서 HTTPS와 80 포트에서 HTTP를 엽니다. HTTP/3은 거부되므로 클라이언트는 대신 TCP를 통한 HTTPS를 사용합니다.
- **주소나 CIDR은 해당 위치에 있는 모든 대상을 허용합니다.** Tuist는 해당 연결이 요청하는 사이트를 확인하지 않으므로, 여러 사이트가 주소를 공유하는 경우 도메인을 사용하는 것이 좋습니다.
- **다른 이름과 주소는 거부됩니다.** 다른 주소나 사이트로의 연결은 즉시 실패하며, 다른 이름에 대한 조회는 해당 이름이 존재하지 않는다고 응답하므로 이름이 호스트를 떠나지 않습니다.
- **Tuist는 계속 작동합니다.** 샌드박스는 항상 Tuist 서버와 계정의 캐시에 접근하므로, 허용 목록 설정과 관계없이 `tuist` 명령과 Tuist 캐시가 정상 작동합니다. [포트 URL](#https-ports) 및 [SSH](#ssh) 네트워크가 아닌 호스트를 통해 샌드박스에 접근하므로 계속 작동합니다.
- **변경 사항은 즉시 적용됩니다.** 실행 중인 샌드박스는 몇 초 내에 새 허용 목록을 적용하고 더 이상 허용되지 않는 대상에 대한 열린 연결을 종료합니다. 이전에 허용 목록이 없었거나 관찰만 했던 경우, 모든 웹 연결이 닫히고 다시 연결됩니다. 일시 중지되거나 보관된 샌드박스는 재개될 때 적용됩니다. 허용 목록은 일시 중지, 재개, 보관 상태에서도 유지됩니다.
- **[스냅샷](#snapshots) 승계합니다.** 스냅샷에서 생성된 샌드박스는 스냅샷이 생성될 당시 해당 샌드박스가 사용하던 허용 목록을 그대로 가져오며, 스냅샷에서 생성할 때는 자체 허용 목록을 전달할 수 없습니다.
- **IPv4만 지원됩니다.** 샌드박스는 IPv6 주소를 지원하지 않습니다. 허용 목록에는 최대 500개의 항목을 지정할 수 있습니다.
- **샌드박스의 허용 목록을 변경하거나 트래픽 로그를 읽는 데는 샌드박스에서 명령을 실행하는 것과 동일한 접근 권한이 필요합니다.** 참조 [액세스](#security-access). 네트워크 페이지에는 여전히 모든 구성원에게 계정의 대상 및 해당 대상에 도달한 샌드박스가 표시됩니다.
- **계정은 1분당 최대 60번까지** 샌드박스의 허용 목록과 [정책](#egress-policies) 함께 변경할 수 있으며, 하루에 이 둘을 합쳐 50MB까지 변경할 수 있습니다. 이는 매우 긴 허용 목록에서만 도달하는 용량입니다. 이를 초과하면 대기 시간이 포함된 `rate_limited` 오류가 발생합니다.
- **macOS 샌드박스는 아직 허용 목록을 지원하지 않습니다.**

### 허용 목록이 막지 못하는 것 {#egress-limits}

Tuist는 연결이 요청하는 사이트 이름은 읽지만, 이후 데이터는 복호화하지 않습니다. 이로 인해 코드가 데이터를 외부로 전송할 수 있는 몇 가지 방법이 남습니다.

- **허용된 사이트를 통해** `github.com`에 연결된 코드는 자격 증명이 있는 모든 저장소에 푸시할 수 있습니다.
- **허용된 사이트 뒤에서** 일부 콘텐츠 전송 네트워크는 다른 사이트를 요청한 연결을 통해 자신들의 사이트 중 하나로 향하는 암호화된 요청을 처리합니다. 대부분은 이를 거부하지만, 이는 해당 네트워크의 결정에 달려 있습니다.
- **허용된 주소나 CIDR에 있는 모든 대상**

허용 목록과 상관없이, 코드가 접근해서는 안 되는 비밀 정보는 샌드박스 밖에 두세요.

### 관찰 모드로 허용 목록 구성 {#egress-observe}

패키지 관리자 및 빌드 도구는 레지스트리와 CDN 등 예상보다 더 많은 호스트에 연결됩니다. 관찰 모드를 사용하면 이러한 호스트를 찾을 수 있습니다. 샌드박스는 인터넷 연결을 유지하며, 로그에는 허용 목록이 적용되었을 때 차단되었을 대상이 기록됩니다.

1. 허용 목록 또는 `--no-internet`과 함께 `--egress-observe`(API 및 MCP: `egress` 내 `"mode": "observe"`)를 사용하여 샌드박스를 생성하세요. 또는 `tuist sandbox egress set <sandbox-id> --observe`를 사용하여 실행 중인 샌드박스를 전환할 수 있습니다..
2. 작업을 한 번 실행합니다.
3. `tuist sandbox egress log <sandbox-id>`를 실행하세요. 이 명령은 샌드박스가 조회한 각 이름과 연결한 각 주소를 `allowed`, `would block` 또는 `denied`하며, 도달한 모든 것을 적용하는 `tuist sandbox egress set` 명령을 출력합니다. API와 MCP는 이를 `suggested_egress`로 응답합니다..

- **로그는 연결 내용 자체가 아닌 연결 기록만 저장합니다.** 이름 또는 주소, 포트, 프로토콜, 판정 결과 및 횟수만 유지하며, 전송된 데이터는 절대 저장하지 않습니다.
- **로그는 허용 목록이 있는 샌드박스를 대상으로 하며,**, 적용 또는 관찰 상태 모두 포함되고 30일 동안 보관됩니다. 조회 및 연결 기록은 발생 후 약 15초 후에 표시됩니다.

### 허용 목록을 정책으로 재사용 {#egress-policies}

정책은 계정 내 모든 Linux 샌드박스가 사용할 수 있는 이름이 지정된 허용 목록입니다. 예를 들어 CI 작업에 필요한 호스트에 대해 `ci-github`를 사용할 수 있습니다. 하나의 정책을 계정의 기본값으로 설정할 수 있으며, Linux 샌드박스는 생성 시 다른 정책이나 자체 허용 목록을 지정하지 않는 한 이 기본 정책을 따릅니다. Claude, Gemini, Devin 세션 및 Amp orb의 Linux 샌드박스도 다음 경우가 아닌 한 이 기본 정책을 적용받습니다. [해당 에이전트에 대해 다른 정책을 선택하는 경우](#egress-agents).

| 작업 | CLI | API | MCP |
| --- | --- | --- | --- |
| 정책 목록 조회 | `tuist sandbox egress policies list` | `GET .../sandboxes/egress-policies` | `list_sandbox_egress_policies` |
| 정책 생성 | `tuist sandbox egress policies create ci-github --allow api.github.com --allow '*.githubusercontent.com'` (`--no-internet`, `--observe`, `--default`) | `name`을 포함한 `POST .../sandboxes/egress-policies`, `egress` 및 `default` | `create_sandbox_egress_policy` |
| 정책 변경 | `tuist sandbox egress policies update ci-github --allow github.com` (`--default`, `--no-default`, `--name`) | `PATCH .../sandboxes/egress-policies/{policy}` | `update_sandbox_egress_policy` |
| 정책 삭제 | `tuist sandbox egress policies delete ci-github` | `DELETE .../sandboxes/egress-policies/{policy}` | `delete_sandbox_egress_policy` |
| 정책으로 샌드박스 생성 | `tuist sandbox create --egress-policy ci-github` | `POST .../sandboxes`에 `"egress_policy": "ci-github"` 포함 | `create_sandbox`에 `egress_policy` 포함 |
| 샌드박스를 정책으로 전환 | `tuist sandbox egress set <sandbox-id> --policy ci-github` | `PUT .../sandboxes/{sandbox_id}/egress`에 `{"egress_policy": "ci-github"}` 포함 | `update_sandbox_egress`에 `egress_policy` 포함 |

대시보드에서, **샌드박스 → 네트워크** 정책을 나열하며, 관리자는 여기서 정책을 생성, 수정, 삭제할 수 있습니다. **네트워크** 탭은 샌드박스 페이지에서 해당 샌드박스가 따르는 정책을 보여줍니다.

- **샌드박스는 정책을 적용받을 때 해당 정책의 규칙을 복사합니다.** 정책을 수정하면 이후에 생성되거나 해당 정책으로 전환된 샌드박스에만 적용되므로, 실행 중인 작업은 변경되지 않습니다. 정책을 삭제해도 해당 정책을 사용하던 샌드박스는 기존 규칙을 유지합니다.
- **스냅샷은 정책을 따릅니다.** 정책을 따르던 샌드박스의 스냅샷으로 생성된 샌드박스는 생성 시점의 정책 규칙을 적용받으며, 정책이 삭제된 후에는 스냅샷에 복사된 규칙을 적용받습니다.
- **샌드박스 자체의 규칙을 설정하면 정책과의 연결이 해제됩니다.** 샌드박스의 허용 목록을 직접 변경하면 더 이상 정책을 따르지 않게 됩니다.
- **관리자만 정책을 생성, 수정, 삭제할 수 있습니다.** 멤버는 정책 목록을 조회하고 자신의 샌드박스에 적용할 수 있습니다. 정책 이름은 소문자, 숫자, 대시만 사용할 수 있으며, 하나의 계정에는 최대 100개의 정책을 보유할 수 있습니다.
- **`"egress": null`은 인터넷을** API로 생성할 때 유지하며, 계정에 기본 정책이 있더라도 마찬가지입니다. macOS 샌드박스는 기본 정책을 따르지 않습니다.

### 에이전트 세션 정책 {#egress-agents}

연결한 각 에이전트는 새 세션의 Linux 샌드박스에 대해 자체 정책을 가질 수 있습니다. 관리자는 다음에서 이를 선택합니다. **설정 → 통합**, 각 Claude 또는 Gemini 환경 옆, Devin 아래, 또는 Amp의 orb 제공자 아래에서 선택할 수 있습니다. Claude Code 환경의 경우 `PATCH .../sandboxes/agent-environments/{agent_environment_id}`를 사용하여 `egress_policy_id`를 설정합니다. 자체 정책이 없는 에이전트는 계정의 기본 정책을 적용받으며, 정책이 삭제된 에이전트도 마찬가지입니다.

세션은 정책과 상관없이 항상 Tuist와 자체 에이전트에 필요한 호스트에 연결할 수 있습니다.

| 에이전트 | 항상 허용 |
| --- | --- |
| Claude Code | `api.anthropic.com`(Git 트래픽도 포함) |
| Claude Managed Agents | `api.anthropic.com` 및 세션에서 GitHub 저장소를 지정할 때 `github.com` |
| Gemini Managed Agents | `generativelanguage.googleapis.com` |
| Devin | `*.devin.ai` 및 Devin이 세션에 할당한 게이트웨이 |
| Amp orb | `ampcode.com`, `tunnel.ampcode.com`, `static.ampcode.com` 및 `github.com` |

- **`github.com`은 GitHub 전체를 의미하므로**, 세션의 저장소뿐만 아니라 모든 저장소를 포함합니다. 따라서 여기에 연결할 수 있는 에이전트는 자격 증명이 있는 다른 저장소에도 푸시할 수 있습니다.
- **그 외 모든 항목은 정책에 포함되어야 합니다.**, 예를 들어 패키지 레지스트리나 다른 Git 호스트가 이에 해당합니다. 다음을 사용하여 [관찰 모드](#egress-observe) 를 통해 정책을 적용하기 전에 세션이 연결하는 대상을 확인할 수 있습니다.
- **Devin은 자체 정책을 설정할 수 있습니다.** 세션의 <.localized_link href="/guides/features/sandboxes/devin#network-policy">Devin 네트워크 정책</.localized_link>이 설정한 정책을 대체합니다.
- **기존 세션은 기존 규칙을 유지합니다.** 새로 선택한 정책은 이후에 시작되는 세션에 적용됩니다. 저장소의 스냅샷을 준비하는 설정 스크립트 및 사전 빌드는 정책 없이 실행됩니다.

## 영구 샌드박스 {#persistent}

영구 샌드박스는 계속 사용하는 Linux 머신입니다. 수명 제한이 없어 사용하지 않을 때는 절전 상태로 전환되고 다시 사용할 때 깨어납니다. 장기 개발 환경이나 며칠 동안 같은 머신을 반복 사용하는 <.localized_link href="/guides/features/sandboxes/t3-code">T3 Code</.localized_link>와 같은 에이전트에 사용하세요..

| 작업 | CLI | API | MCP |
| --- | --- | --- | --- |
| 생성하기 | `tuist sandbox create --persistent` | `{"persistent": true}`와 함께 `POST /api/accounts/{account_handle}/sandboxes` | `persistent: true`와 함께 `create_sandbox` |
| 한 달간 절전 상태 후 삭제 | `tuist sandbox create --persistent --retention-days 30` | `{"persistent": true, "retention_days": 30}` | `persistent: true, retention_days: 30`과 함께 `create_sandbox` |
| 절전 모드를 허용하는 서버 실행 | `tuist sandbox exec <sandbox-id> --background -- <command>` | `{"background": true}`와 함께 `POST .../sandboxes/{sandbox_id}/commands` | `background: true`가 설정된 `start_sandbox_command` |
| URL이 열릴 때 깨우기 | `tuist sandbox expose <sandbox-id> <port> --wake` | `PUT .../sandboxes/{sandbox_id}/ports/{port}?wake=true` | `wake: true`가 설정된 `expose_sandbox_port` |

- **유휴 상태 시 절전 모드** 실행 중인 명령어, exec 또는 SSH 세션이 없으면 다른 샌드박스처럼 일시 중지됩니다. 몇 시간 동안 일시 중지되면 파일과 메모리가 가능할 때 오브젝트 스토리지로 이동하여, 절전 상태에서는 호스트 디스크를 차지하지 않습니다.
- **모든 명령어로 절전 모드 해제** 일시 중지된 샌드박스는 1초 이내에 다시 시작됩니다. 스토리지에 저장된 샌드박스는 여유 공간이 있는 모든 호스트에서 복원되며, 중앙값 기준 약 15초, 90번째 백분위수 기준 약 45초가 소요됩니다. 메모리가 저장되었을 때 실행 중인 프로세스를 유지하며, 그렇지 않은 경우 파일과 함께 부팅됩니다.
- **백그라운드 명령은 샌드박스를 깨어 있는 상태로 유지하지 않습니다.** `background: true`로 개발 서버나 에이전트 서버와 같은 장기 실행 서버를 시작하세요. 타임아웃이 없고, 24시간 제한에서 취소되지 않으며, 샌드박스가 절전 모드로 전환되는 것을 막지 않습니다. 프로세스는 샌드박스와 함께 절전 모드로 전환되고, 메모리가 저장되어 있다면 깨어날 때 계속 실행됩니다. Tuist 자격 증명을 받지 않으므로 계정의 캐시를 사용할 수 없습니다. 백그라운드 명령은 영구 샌드박스에만 사용되며 `timeout_ms`를 받지 않습니다..
- **노출된 포트로 샌드박스를 깨울 수 있습니다.** `wake=true`로 포트를 노출하면, 해당 URL로의 요청은 샌드박스가 절전 상태라고 응답하는 대신 샌드박스를 깨웁니다. 샌드박스가 재개되거나 복원되는 동안 요청은 대기합니다. 백그라운드 명령과 함께 사용하여 샌드박스가 깨어날 때 애플리케이션이 실행 중이도록 하세요. URL에 접근할 수 있는 모든 사람이 샌드박스를 깨울 수 있으며, 포트가 공개되어 있다면 인터넷의 모든 사람이 포함됩니다. 실행되는 시간 동안 비용이 청구됩니다.
- **비활성화로 인한 삭제 없음**, 직접 삭제하거나 계정을 삭제할 때만 삭제됩니다. 단, 생성 시 `retention_days`를 설정했다면 해당 일수 동안 실행되지 않으면 삭제됩니다. 오류가 발생한 샌드박스 역시 30일 후 삭제됩니다.
- **최대 24시간 연속 실행** 24시간 동안 일시 중지 없이 실행된 영구 샌드박스는 명령어가 취소되고 Amp Orb처럼 파일과 함께 일시 중지됩니다. 다음 명령어가 실행되면 절전 모드가 해제됩니다.
- **일주일 미사용 시 더 먼 스토리지로 이동** 7일 동안 절전 상태를 유지하면 아카이브가 중복 복사본과 함께 오브젝트 스토리지로 이동하며, 절전 모드를 해제하는 데 시간이 조금 더 걸릴 수 있습니다.
- **수명 제한 없음**, 따라서 `lifetime_seconds`가 필요 없으며 연장할 수 있는 것도 없습니다. 명령어는 자체 시간 초과를 유지합니다.
- **Linux만 지원.** Mac의 메모리는 저장한 호스트에서만 복원할 수 있으므로, macOS 샌드박스는 수명 제한을 유지합니다.
- **절전 상태 시 스토리지 비용 발생** 참조 [요금](#pricing).

## 스냅샷 {#snapshots}

스냅샷은 샌드박스의 파일을 저장하므로, 이를 사용하여 새로운 샌드박스를 생성할 수 있습니다. 프로젝트를 한 번 설정한 후 각 에이전트 작업에 새로운 복사본을 제공할 수 있습니다. 스냅샷은 샌드박스의 디스크를 저장하지만 메모리는 저장하지 않으므로, 새로운 샌드박스의 프로세스는 처음부터 시작됩니다.

| 작업 | CLI | API | MCP |
| --- | --- | --- | --- |
| 샌드박스 스냅샷 생성 | `tuist sandbox snapshots create <sandbox-id>` (`--name`, `--expires-in-hours`) | `POST /api/accounts/{account_handle}/sandboxes/{sandbox_id}/snapshots`, 선택적으로 `name` 및 `expires_in_seconds` 포함 | `create_sandbox_snapshot` |
| 스냅샷으로 샌드박스 생성 | `tuist sandbox create --snapshot <snapshot-id>` | `POST /api/accounts/{account_handle}/sandboxes`에 `{"snapshot_id": "<id>"}` 포함 | `snapshot_id`를 사용한 `create_sandbox` |
| 스냅샷 나열 또는 보기 | `tuist sandbox snapshots list`, `show <snapshot-id>` | `GET .../sandboxes/snapshots`, `GET .../sandboxes/snapshots/{snapshot_id}` | `list_sandbox_snapshots`, `get_sandbox_snapshot` |
| 스냅샷 삭제 | `tuist sandbox snapshots delete <snapshot-id> --yes` | `DELETE .../sandboxes/snapshots/{snapshot_id}` | `delete_sandbox_snapshot` |

- **샌드박스는 계속 실행됩니다.** 실행 중인 Linux 샌드박스는 디스크가 저장되는 동안 잠시 일시 중지되며, 프로세스는 계속 실행됩니다. 실행 중인 Mac은 재시작되므로 프로세스가 중지됩니다.
- **스냅샷은 샌드박스가 실행되는 호스트에 저장됩니다.** 해당 호스트의 디스크 공간이 부족하면 서버는 최대 25초간 공간을 확보합니다. 여전히 공간이 부족하면 요청이 `host_disk_full` 오류로 실패하고 샌드박스는 변경되지 않습니다. 몇 분 후 다시 시도하세요.
- **새 샌드박스는 스냅샷의 플랫폼, 이미지, 디스크 크기 및 [이그레스 허용 목록](#egress).** 여전히 형태와 수명을 선택할 수 있습니다.
- **스냅샷으로 생성된 샌드박스에는 항상 파일이 그대로 유지됩니다.** 스냅샷의 상태는 스토리지에 업로드되는 동안(보통 몇 분 이내)에는 `saving`이며, 모든 호스트에서 복원할 수 있게 되면 `ready`가 됩니다. `saving` 상태에서는 스냅샷을 저장한 호스트만 복원할 수 있습니다. 해당 호스트에 여유 공간이 없으면 생성 작업이 최대 25초간 대기한 후 `snapshot_host_busy`로 실패합니다. 새 스냅샷으로 여러 샌드박스를 생성하기 전에는 `ready` 상태가 될 때까지 기다리세요. 그 외의 다른 실패는 `snapshot_restore_failed`를 반환합니다. 어느 경우에도 빈 샌드박스가 대신 생성되지 않습니다.
- **스냅샷은 기본적으로 1주일 동안 보관됩니다.** `expires_in_seconds`를 설정하여 1시간에서 30일 동안 보관할 수 있습니다. 하나의 계정은 최대 20개의 스냅샷을 보유할 수 있습니다.
- **CLI, API 또는 MCP로 생성한 샌드박스만 스냅샷을 생성할 수 있습니다**, 해당 샌드박스에서 명령어를 실행할 수 있는 사용자에 한합니다. 스냅샷으로 샌드박스를 생성하는 것은 스냅샷이 생성된 샌드박스 내부에 접근하는 것과 동일한 규칙을 따르며, 여기에는 [생성자 전용 접근도](#creator-only).

## 요금 {#pricing}

샌드박스는 실행 중일 때만 비용이 청구됩니다. 일시 중지 및 아카이브된 샌드박스와 해당 디스크는 무료입니다. 단, [영구 샌드박스](#persistent) 가 스토리지에 절전 상태로 저장된 경우는 예외입니다. 스냅샷은 당분간 무료입니다.

- **macOS**: $분당 0.05로, 샌드박스 크기에 관계없이 macOS 러너 분과 동일하게 과금됩니다. Mac은 최대 2개의 샌드박스를 호스팅하므로 더 작은 크기도 동일한 비용이 청구됩니다.
- **Linux**: Linux 러너 요금표를 기준으로 하며, vCPU시간당 $0.048에 메모리 GiB시간당 $0.006이 추가됩니다. Linux 샌드박스는 사용된 CPU에 대해 과금되지만 최소 [보장](#guaranteed-cpu)금액 이하로는 청구되지 않으며 해당 크기의 메모리 비용이 청구됩니다. VM에 더 많은 메모리가 할당된 경우 더 많이 과금될 수 있습니다. 2 vCPU / 8 GiB 시간당 비용은 2 vCPU / 8 GB Linux 러너의 1시간 비용인 $0.144와 동일합니다.
- **<.localized_link href="/guides/features/simulators">클라우드 시뮬레이터 및 에뮬레이터</.localized_link>**: $각 iOS 시뮬레이터 또는 Android 에뮬레이터는 부팅부터 삭제될 때까지 분당 0.02의 비용이 청구됩니다. 이를 실행하는 Mac 또는 Linux 머신은 과금되지 않습니다. iOS 시뮬레이터 1분은 무료 macOS 시간 0.4분을 사용하므로, 무료 macOS 시간 100분으로 시뮬레이터 250분을 사용할 수 있습니다. 에뮬레이터 1분은 무료 Linux 시간을 동일한 비율로 사용합니다. 사용량 페이지에서는 시뮬레이터가 별도의 카드로 표시됩니다.
- **영구 샌드박스 스토리지**: 사용자의 [영구 샌드박스](#persistent) 아카이브는 총 10GiB까지 무료이며, 이를 초과하는 저장 크기에 대해 GiB월당 $0.03이 청구됩니다. 한 달 동안 20GiB씩 두 개의 샌드박스를 절전 상태로 유지하면 (40 − 10) × $0.03 = $0.90이 청구됩니다.

샌드박스는 계정의 매월 무료 <.localized_link href="/guides/features/runners">러너</.localized_link> 시간, 즉 macOS 100분과 Linux 2,500분을 러너와 공유합니다. Mac 1분 사용 시 무료 macOS 1분이 차감됩니다. Linux 사용량은 분당 $0.0024로 환산되어 무료 Linux 시간이 차감됩니다. 샌드박스 사용량은 청구서에 러너 컴퓨팅으로 표시되며, 계정의 사용량 페이지에서 월별로 확인할 수 있습니다.

무료 계정이 할당량을 모두 소모하면, Tuist는 다음 사용량 확인 시점에 실행 중인 명령을 취소하고 샌드박스를 일시 중지합니다. 일시 중지된 샌드박스는 평소와 동일하게 파일을 보관 [보존 기간](#security-retention). 다음 달이나 업그레이드 후 샌드박스를 다시 생성하고 재개할 수 있습니다.

tuist.dev의 무료 할당량은 1인당 1개입니다. 인증된 각 Amp 크리에이터는 UTC 기준 매월 하나의 Tuist 계정에서만 무료로 Orb를 실행할 수 있으며, 이는 해당 월에 Orb를 처음 실행한 계정에 적용됩니다. 같은 달에 다른 무료 계정에서 실행하는 Orb는 일시 중지되며 생성하거나 재개할 수 없습니다. 유료 계정과 활성 러너 트라이얼은 예외로 적용됩니다. 다른 계정을 사용해야 하는 경우, 해당 계정을 업그레이드하거나 지원팀에 문의하여 결제 검토를 받으세요.

각 계정은 분당 최대 10개의 샌드박스를 생성할 수 있습니다. [문의하거나](mailto:contact@tuist.dev) 더 높은 제한이 필요할 때.

## 멤버별 샌드박스 제한 {#member-limit}

조직의 샌드박스 제한은 모든 멤버의 총합에 적용됩니다. 특정 멤버가 제한을 모두 소진하는 것을 방지하기 위해, 조직 관리자는 각 멤버가 동시에 실행할 수 있는 샌드박스 수를 제한할 수도 있습니다:

- **대시보드**: Settings → Sandboxes. 활성화 **멤버별 실행 중인 샌드박스 제한**, 숫자를 입력하고 저장합니다.
- **CLI**: `tuist sandbox settings update --member-limit on --running-per-member 2`. `tuist sandbox settings`로 현재 설정을 확인할 수 있습니다.
- **API 및 MCP**: `member_limit_enabled` 및 `running_sandboxes_per_member`와 함께 `PATCH /api/accounts/{account_handle}/sandboxes/settings`를 사용하거나, `update_sandbox_settings` 도구를 사용합니다.

제한은 Linux 샌드박스와 Mac을 합산하여 계산됩니다. 일시 중지 및 아카이브된 샌드박스는 계산되지 않으므로, 제한에 도달한 멤버는 하나를 일시 중지하거나 삭제하여 새로 시작할 수 있습니다. 샌드박스는 대시보드, CLI, API 또는 MCP, Tuist가 시작한 에이전트 세션, 또는 확인된 이메일이 계정과 일치하는 Amp Orb를 통해 생성한 멤버의 할당량에서 차감됩니다. Amp는 Orb 시작 후 약 1분이 지나야 Tuist에게 누가 시작했는지 알리므로, 그전까지는 생성자를 알 수 없는 Orb들이 한 멤버의 제한을 공유합니다. 시작할 수 없는 Orb는 조직의 제한에 도달했을 때와 마찬가지로 공간을 기다립니다. 계정 토큰으로 생성된 샌드박스 및 Claude Code 세션은 특정 멤버에 연결할 수 없으므로 조직의 제한만 적용됩니다. 제한에 도달한 멤버는 `member_limit` 오류를 받습니다. 제한을 해제하면 해당 수치는 다음번을 위해 유지됩니다.

이 제한은 각 멤버가 동시에 실행할 수 있는 샌드박스 수를 제한합니다. 월간 지출 한도를 제한하는 것은 아니며, 월간 지출은 조직이 하나의 계정으로 통합 결제합니다.

## 샌드박스 접근 권한을 생성자로 제한 {#creator-only}

기본적으로 조직의 모든 멤버는 조직의 모든 샌드박스에서 명령을 실행할 수 있습니다. 조직 관리자는 이 권한을 각 샌드박스의 생성자로 제한할 수 있습니다.

- **대시보드**: Settings → Sandboxes. 활성화 **샌드박스 접근 권한을 생성자로 제한**.
- **CLI**: `tuist sandbox settings update --creator-only on`.
- **API 및 MCP**: `creator_only_access`를 사용한 `PATCH /api/accounts/{account_handle}/sandboxes/settings` 또는 `update_sandbox_settings` 도구.

활성화 상태에서는 샌드박스 생성자만 해당 샌드박스에서 명령을 실행하고, 파일을 읽고 쓰며, 포트를 포워딩하거나 노출하고, 터미널을 열고, 시뮬레이터를 사용하고, 자신의 [허용 목록을](#egress) 또는 트래픽 로그를 읽을 수 있습니다. CLI, API, MCP를 통해서도 동일하게 적용됩니다. 여기에는 관리자도 포함됩니다. 멤버와 관리자는 여전히 모든 샌드박스를 나열하고, 보고, 일시 중지하고, 재개하고, 보관하고, 삭제할 수 있지만, 다른 사람이 생성한 샌드박스 내부에는 접근할 수 없습니다. 계정 토큰으로 생성된 샌드박스는 동일한 토큰을 사용해야만 접근할 수 있습니다. 토큰이 기록되기 전에 생성된 샌드박스나 Amp orb 또는 Claude Code 세션이 자체 자격 증명으로 생성하여 생성자가 명시되지 않은 샌드박스는, 설정이 켜져 있는 동안 아무도 내부에 접근할 수 없습니다. 통합을 제공하는 샌드박스는 자체 규칙을 따르며, 관리자만 내부에 접근할 수 있습니다. 거부된 요청은 `forbidden` 오류를 반환합니다.

## 설정 시간 및 총비용 측정 {#measure-value}

하나의 저장소와 일반적인 빌드 또는 테스트 명령으로 시작합니다. 호환되는 공유 캐시를 사용하거나  [준비된 Mac](#ready-macs). 다음 사례를 별도로 기록합니다:

- **저장소 스냅샷이 없는 새 샌드박스:** 용량 대기, 부팅, 체크아웃, 설정 및 컴파일을 포함한 요청부터 첫 번째 성공적인 빌드까지의 시간.
- **일치하는 저장소 스냅샷이 있는 새 Mac:** 동일한 종단 간 시간과 스냅샷 커밋 및 준비 비용이 추가됩니다. 스냅샷이 없으면 대신 첫 사용 경로를 따릅니다.
- **재개된 세션:** 보존된 파일 및 빌드 결과물과 함께 재개부터 성공적인 빌드까지의 시간입니다. 이는 콜드 스타트 결과가 아닙니다.
- **기존 세션의 소스 변경:** 대표적인 편집 후 동기화 및 빌드 시간으로, 관찰된 캐시 히트, 미스 및 전송이 가능한 경우 포함됩니다.

각 사례를 반복하고 실패 및 용량 거부를 기록에 포함하여 샘플 수, 중앙값, 관찰된 가장 느린 시간을 보고합니다. 스냅샷 상태와 캐시 상태를 명확히 유지합니다. 보존된 빌드 결과물, 복원된 스냅샷 출력, 원격 캐시 다운로드는 모두 다른 형태의 재사용입니다. 빠른 반복 빌드가 빠른 첫 사용을 보장하지는 않습니다.

실행 중인 샌드박스 사용량, 사전 빌드, 캐시 트래픽 및 나머지 CI 요금을 포함하여 동일한 워크로드에 대한 총 요금을 비교합니다.  [결제 약관](#pricing)  및 계정의 사용량 페이지를 참조합니다. Linux CPU 보장은 최소 결제 기준이기도 합니다. 일시 중지된 샌드박스는 실행 컴퓨팅 요금이 발생하지 않지만, 이것만으로 총 청구 금액이 낮아지는 것은 아닙니다. <.localized_link href="/guides/features/cache">캐시 가이드</.localized_link>의 빌드 시스템별 필수 조건을 유지합니다. Linux 또는 macOS VM이 툴체인 간 기능 동일성을 의미하지는 않습니다.

## 보안 {#security}

### 격리 {#security-isolation}

- 각 샌드박스는 자체 커널을 가진 독립적인 가상 머신입니다. 샌드박스 간 또는 CI 작업과 파일 시스템, 메모리, 프로세스를 공유하지 않습니다.
- 샌드박스는 Tuist가 관리하는 전용 머신에서 실행되며, <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>와 동일한 풀을 사용합니다..
- 기본 정책 [적용할 수 있습니다](#egress-policies) 정책 삭제 [이그레스 허용 목록](#egress)Linux 샌드박스를 지정한 주소와 도메인 또는 Tuist로만 제한합니다. 허용 목록에는 [제한 사항](#egress-limits)이 있으므로, 에이전트가 접근할 수 있는 대상을 CI 작업과 동일하게 취급하세요.
- 샌드박스는 서로 접근하거나, 실행 중인 호스트, Tuist의 내부 서비스에 접근할 수 없습니다.

### 암호화 {#security-encryption}

- **전송 중:** CLI, API 또는 MCP를 통해 샌드박스로 보내거나 받는 모든 데이터는 TLS를 통해 전송됩니다.
- **디스크 및 메모리:** Linux 및 macOS에서 샌드박스의 디스크와 일시 중지된 샌드박스의 메모리는 각 머신의 암호화된 볼륨에 저장됩니다. 각 머신은 자체 키를 가지며, Tuist 서버는 머신이 시작될 때 이 키를 해제합니다.
- **Linux 아카이브 및 스냅샷** 업로드되기 전 머신에서 계정 키로 암호화되므로, 어디에 저장되든 암호화된 상태를 유지합니다.
- **macOS 아카이브 및 스냅샷** 스토리지의 자체 암호화 설정을 따릅니다. Linux와 마찬가지로 계정용 키가 곧 제공될 예정입니다.
- **통합 자격 증명**, Amp 제공자 토큰이나 Claude 또는 Gemini 환경 키와 같은 항목은 암호화되어 저장되며 다시 표시되지 않습니다.

계정에서 아티팩트를 자체 S3 버킷에 저장하는 경우, 샌드박스 아카이브도 동일한 방식으로 암호화되어 해당 버킷에 저장되며, 버킷의 자체 설정이 추가로 적용됩니다.

### 데이터 보관 {#security-retention}

- **명령어 기록** (명령어, 작업 디렉터리, 상태 및 종료 코드)은 완료 후 7일간 보관됩니다. Tuist는 명령어에 전달한 환경 변수를 저장하지 않습니다.
- **명령어의 stdin, stdout 및 stderr** 샌드박스 자체 디스크에 유지되며 샌드박스 삭제 시 함께 삭제됩니다.
- **30일 동안 일시 중지되거나 오류가 발생한 샌드박스는 삭제됩니다.**, 디스크 및 아카이브와 함께. [영구 샌드박스](#persistent) 삭제할 때까지 일시 중지 상태인 동안에는 기간에 관계없이 유지되며, 오류가 발생한 경우 30일 후 삭제됩니다. Amp orb는 Amp의 정책을 따릅니다. Linux orb는 Amp가 삭제할 때까지 유지되고, macOS orb는 7일 후 삭제됩니다.
- **스냅샷은 기본적으로 1주일 동안 보관됩니다.** 참조 [스냅샷](#snapshots).
- **샌드박스를 삭제하면 디스크, 메모리 및 아카이브도 삭제됩니다.** 사용이 끝난 샌드박스는 삭제하여 보관된 데이터를 빠르게 제거하세요.

### 액세스 {#security-access}

- 샌드박스는 계정에 속하며, 관리자가 [접근 권한을 생성자로 제한하지 않는 한](#creator-only)계정 토큰이 명령어를 실행하거나 출력을 읽으려면 `account:sandboxes:write` 스코프가 필요합니다.
- 샌드박스의 허용 목록과 [허용 목록을](#egress) 또는 트래픽 로그를 읽을 수 있습니다. 관리자만 통합을 연결할 수 있습니다. 통합의 세션은 통합이 연결된 계정의 샌드박스에만 접근할 수 있습니다.
- 인프라 액세스 권한을 가진 소수의 Tuist 엔지니어가 서비스를 운영하거나 문제를 조사하는 동안 샌드박스 데이터에 접근할 수 있습니다.

취약점을 보고하려면 다음 주소로 이메일을 보내주세요: [incidents@tuist.dev](mailto:incidents@tuist.dev)기타 보안 관련 문의는 다음 주소로 이메일을 보내주세요: [contact@tuist.dev](mailto:contact@tuist.dev).
