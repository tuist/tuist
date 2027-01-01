---
{
  "title": "원격 빌드",
  "titleTemplate": ":title · 기능 · 가이드 · Tuist",
  "description": "코드를 먼저 푸시할 필요 없이 Linux 및 클라우드 에이전트를 포함한 모든 머신에서 Tuist 러너로 앱을 빌드하고 테스트하세요."
}
---
# 원격 빌드 {#remote-builds}

원격 빌드는 여러분의 머신에 머무는 동안 계정의 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> 중 하나에서 빌드나 테스트를 실행합니다. CLI는 커밋되지 않은 변경 사항을 포함하여 현재 체크아웃 상태를 그대로 전송하므로 먼저 푸시할 필요가 없습니다. 그런 다음 터미널로 로그를 스트리밍하고 클라우드 시뮬레이터에서 시도해 볼 수 있는 앱과 같이 빌드에서 생성된 결과를 반환합니다.

활용 방법:

- **에이전트.** Linux 컨테이너의 코딩 에이전트가 Mac이나 툴체인 없이도 코드를 변경하고, 앱을 빌드한 뒤 테스트해 볼 수 있습니다.
- **여러분의 머신에서 실행할 수 없는 빌드.** Linux에서 iOS 앱을 빌드하거나, 설치하지 않은 Xcode 버전으로 빌드할 수 있습니다.
- **로컬 머신 확보.** 빌드가 다른 곳에서 실행되는 동안 자신의 컴퓨터를 다른 작업에 사용할 수 있습니다.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Build and test an Apple project on macOS runners with tuist xcodebuild --remote, and install the app on a cloud simulator."
    link="/guides/features/remote-builds/xcode"
/>
  <.home_card
    title="Gradle"
    details="Run Gradle tasks of an Android project on Linux runners with tuist gradle --remote, and get the APK back as a Preview."
    link="/guides/features/remote-builds/gradle"
/>
</.home_cards>

체크아웃에서 `tuist exec -- npm test`와 같은 다른 명령어를 실행하려면 대신 <.localized_link href="/guides/features/sandboxes#cli-run-checkout">샌드박스</.localized_link>를 사용하세요.

## 원격 빌드 실행 방식 {#how-it-runs}

각 원격 빌드는 계정의 새 러너에서 실행되는 작업입니다.

- **복제본이 아닌 여러분의 소스 코드.** CLI는 현재 있는 커밋과 추적되지 않은 파일을 포함한 커밋되지 않은 변경 사항의 패치를 업로드합니다. 러너는 저장소를 복제하지 않으므로 비공개 저장소와 여러분의 머신에만 존재하는 커밋에 대해 빌드가 작동합니다. 업로드된 소스는 빌드 후 약 하루 뒤에 삭제됩니다.
- **CI의 캐시, 읽기 전용.** 작업은 CI가 Tuist Runners에 유지하는 캐시를 연결하여 캐시 히트 상태로 시작합니다. 변경 사항이 아직 검토되지 않았으므로 캐시를 읽기만 하고 저장하지는 않습니다.
- **멤버 전용 Previews.** 빌드가 생성하는 Preview에는 커밋되지 않은 작업이 포함되어 있으므로, 프로젝트가 공개 상태이더라도 해당 프로젝트에 접근 권한이 있는 멤버만 열 수 있습니다.
- **여러분의 설정.** 저장소의 스크립트가 러너를 준비하고, 계정의 [빌드 시크릿](#secrets) 을 통해 비공개 의존성에 접근할 수 있습니다.

작업은 최대 60분 동안 실행될 수 있으며, 계정의 Runners 대시보드에서 CI 작업과 함께 표시됩니다.

## 팔로우, 분리 및 취소 {#jobs}

빌드 명령은 작업이 종료될 때까지 팔로우하며, Ctrl-C를 누르면 취소됩니다. `--detach`를 전달하면 작업이 대기열에 추가되고 대시보드 링크 및 작업 ID와 함께 즉시 반환됩니다. 그런 다음 모든 머신에서 작업을 팔로우하거나 중지할 수 있습니다.

| 명령어 | 설명 |
| --- | --- |
| `tuist runner job show <job>` | 작업의 상태 및 결과 표시 |
| `tuist runner job logs <job> --follow` | 작업의 로그를 출력하고 종료될 때까지 계속 출력 |
| `tuist runner job cancel <job>` | 작업 취소 |

## 에이전트, API 및 MCP {#agents}

에이전트도 여러분과 마찬가지로 `tuist xcodebuild --remote` 또는 `tuist gradle --remote`를 사용해 원격 빌드를 시작합니다. 빌드를 시작하려면 계정 관리자 권한이나 `account:remote_builds:write` 스코프가 필요합니다. 이 스코프는 러너 프로필, 시크릿, 볼륨을 관리하지 않고 계정의 원격 빌드를 시작, 추적, 취소할 수 있으며, 특정 프로젝트로 제한된 토큰은 해당 프로젝트의 빌드만 추적하고 취소할 수 있습니다. 이 스코프로 시작하는 빌드는 계정의 [비밀](#secrets). <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link> 및 <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code sessions</.localized_link> 등 계정에 연결된 환경은 로그인할 때 이를 받으므로 별도의 토큰이 필요하지 않습니다.

다른 도구도 CLI와 동일한 엔드포인트를 사용할 수 있습니다. `createRemoteBuild`는 빌드를 대기열에 추가하고 `getRemoteBuild`는 해당 작업과 Preview를 반환합니다. 자세한 내용은 [API 레퍼런스](https://tuist.dev/api/docs).

<.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link>의 `start_remote_build` 도구는 프로젝트의 연결된 저장소에 이미 푸시된 커밋을 빌드하거나 테스트합니다. 커밋되지 않은 변경 사항은 전송할 수 없습니다. 연결된 Amp orbs 및 Claude Code sessions의 에이전트는 자체 ID 토큰으로 이를 호출할 수 있습니다. `get_runner_job` 및 `list_runner_job_logs`로 빌드를 팔로우하세요. 이 방식으로 시작된 Gradle 빌드는 최신 Tuist 릴리스와 APK를 공유합니다.

## 빌드 시크릿 {#secrets}

비공개 의존성에는 비공개 패키지 저장소의 토큰과 같은 자격 증명이 필요합니다. 자격 증명은 볼트에 비밀로 저장하고, 원격 빌드가 환경 변수로 수신하는 프로젝트에 볼트를 연결하세요. 다음 위치에서 두 작업 모두 수행할 수 있습니다: **설정 > 볼트** 또는 CLI를 사용합니다:

```bash
tuist secret vault create ios
tuist secret set GITHUB_TOKEN --vault ios            # prompts for the value without echoing it
printf %s "$TOKEN" | tuist secret set GITHUB_TOKEN --vault ios
tuist secret vault connect ios --project app
tuist secret list                                    # the vaults, their secrets and what receives them
tuist secret delete GITHUB_TOKEN --vault ios --yes
```

저장된 모든 비밀은 유출될 수 있으므로 최소한으로 저장하세요. 빌드에 필요한 항목만 읽을 수 있고 만료되는 자격 증명을 선호하고, 더 이상 사용하지 않게 되면 삭제하세요. **마지막 사용** 시각이 볼트 페이지에 표시되어 어떤 항목이 이에 해당하는지 확인할 수 있습니다.

볼트는 연결하기 전까지는 아무것도 접근할 수 없습니다. 명령어를 다시 실행하여 더 많은 프로젝트에 연결하거나, `--all-projects`를 사용하여 나중에 생성될 프로젝트를 포함한 모든 프로젝트에 연결하세요. 동일한 프로젝트에 연결된 두 볼트는 동일한 이름의 비밀을 보유할 수 없습니다.

빌드는 호출자가 업로드한 소스를 실행하므로, 빌드를 시작하는 사람은 누구나 빌드가 수신하는 비밀을 읽을 수 있습니다. 따라서 계정의 비밀을 관리할 수 있는 권한으로 로그인한 사용자가 시작한 빌드만 비밀을 수신합니다. 다른 멤버, 에이전트 및 계정 토큰이 시작한 빌드는 비밀 없이 실행되며, 로그에 해당 내용이 표시됩니다.

비밀 값은 작업 로그에 마스킹됩니다. 이름은 문자 또는 밑줄로 시작해야 하며, 문자, 숫자, 밑줄만 포함할 수 있고, Tuist 자체에서 설정하는 `TUIST_`로 시작할 수 없습니다. `PATH`와 같이 빌드 실행 내용을 변경할 수 있는 이름은, `BASH_ENV` 및 `LD_`로 시작하는 이름도 거부됩니다. 값은 최대 32KB까지 저장할 수 있으며, 계정당 최대 100개의 비밀을 저장할 수 있습니다.

GitHub Actions 작업은 계정 시크릿을 전달받지 않으며, 대신 GitHub 자체의 시크릿을 사용합니다. 반면 <.localized_link href="/guides/features/workflows#secrets">Workflows</.localized_link>는 해당 저장소에 연결된 볼트에서 시크릿을 사용할 수 있습니다.

### 비밀을 안전하게 보호하세요 {#secrets-reach}

볼트 외부의 세 가지 요소도 비밀에 접근할 수 있는 사람을 결정합니다:

- 원격 빌드는 저장소의 CI 작업이 저장하는 <.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">캐시 볼륨</.localized_link>을 로드합니다. 모든 브랜치에서 캐시 볼륨을 저장할 수 있으면, 브랜치의 코드가 비밀을 보유한 빌드에 포함될 수 있습니다. 기본 브랜치만 저장하도록 허용하세요.
- 여러분의 로그인으로 로컬 머신에서 CLI를 사용하는 에이전트는 여러분과 동일한 권한을 가지며, 해당 에이전트의 빌드는 여러분의 빌드와 동일한 비밀을 수신합니다. 에이전트에게 연결된 Amp 또는 Claude Code 환경이나 계정 토큰과 같은 고유한 ID를 부여하세요.
- `[remote.linux] profile`이 계정 이미지를 사용하는 Linux 빌드는 해당 이미지의 내용을 실행합니다. 관리자로 MCP 서버에 연결된 에이전트를 포함하여 이미지나 프로필을 변경할 수 있는 사람은 누구나 해당 빌드에서 실행되는 비밀에 접근할 수 있습니다.

### 접근 및 활동 {#secrets-access}

계정 관리자, 다음 권한이 있는 역할, **비밀 보기** 또는 **비밀 관리** 권한이 있는 역할 및 `account:secrets:read` 또는 `account:secrets:write` 범위를 가진 모든 프로젝트의 계정 토큰만 계정의 볼트를 보거나 변경할 수 있습니다. 값은 다시 표시되지 않으며, Tuist는 계정 자체의 키로 값을 암호화합니다.

로그인한 사용자만 대시보드나 CLI를 통해 비밀을 추가하거나 볼트를 연결할 수 있습니다. 환경 변수는 빌드 실행 내용을 변경할 수 있으므로, 환경 변수를 추가할 수 있는 에이전트나 유출된 토큰은 빌드의 다른 비밀도 읽을 수 있습니다. 계정 토큰과 MCP 클라이언트는 여전히 기존 비밀의 값을 변경(예: 순환)하거나 연결을 해제하거나 삭제할 수 있습니다.

볼트가 모든 프로젝트에 연결된 경우, 한 프로젝트에서 연결을 해제하려고 하면 거부되거나 해당 프로젝트의 빌드가 계속 비밀을 수신하게 됩니다. `--all-projects`를 사용하여 연결을 해제한 후, 필요한 프로젝트에만 다시 연결하세요.

**설정 > 볼트** 페이지에서는 각 볼트를 변경한 사람, 어떤 작업이 비밀을 수신했는지, 어떤 작업이 거부되었는지에 대한 로그도 유지됩니다. Tuist는 작업이 비밀을 수신하기 전에 전달을 기록합니다. 로그는 볼트나 비밀이 삭제되어도 유지되며, `tuist secret events`(스크립트의 경우 `--json` 추가), `GET /api/accounts/{account_handle}/vault-events` 및 MCP 서버에서도 확인할 수 있습니다.

비밀을 수신한 작업의 터미널이나 화면을 열려면 비밀을 변경할 수 있는 권한이 필요합니다. 작업에 참여하는 사람은 누구나 비밀을 읽을 수 있기 때문입니다.
