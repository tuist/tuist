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

에이전트도 여러분과 마찬가지로 `tuist xcodebuild --remote` 또는 `tuist gradle --remote`를 사용해 원격 빌드를 시작합니다. 빌드를 시작하려면 계정 관리자 권한이나 `account:remote_builds:write` 스코프가 필요합니다. 이 스코프는 러너 프로필, 시크릿, 볼륨을 관리하지 않고 계정의 원격 빌드를 시작, 추적, 취소할 수 있으며, 특정 프로젝트로 제한된 토큰은 해당 프로젝트의 빌드만 추적하고 취소할 수 있습니다. 이 스코프로 시작하는 빌드는 계정의 [빌드 시크릿](#secrets). <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link> 및 <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code sessions</.localized_link> 등 계정에 연결된 환경은 로그인할 때 이를 받으므로 별도의 토큰이 필요하지 않습니다.

다른 도구도 CLI와 동일한 엔드포인트를 사용할 수 있습니다. `createRemoteBuild`는 빌드를 대기열에 추가하고 `getRemoteBuild`는 해당 작업과 Preview를 반환합니다. 자세한 내용은 [API 레퍼런스](https://tuist.dev/api/docs).

<.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link>의 `start_remote_build` 도구는 프로젝트의 연결된 저장소에 이미 푸시된 커밋을 빌드하거나 테스트합니다. 커밋되지 않은 변경 사항은 전송할 수 없습니다. 연결된 Amp orbs 및 Claude Code sessions의 에이전트는 자체 ID 토큰으로 이를 호출할 수 있습니다. `get_runner_job` 및 `list_runner_job_logs`로 빌드를 팔로우하세요. 이 방식으로 시작된 Gradle 빌드는 최신 Tuist 릴리스와 APK를 공유합니다.

## 빌드 시크릿 {#secrets}

비공개 의존성에는 비공개 패키지 저장소의 토큰과 같은 자격 증명이 필요합니다. 이러한 자격 증명은 계정의 빌드 시크릿으로 저장하며, 원격 빌드에서는 환경 변수로 전달됩니다.

```bash
tuist runner secret set GITHUB_TOKEN          # prompts for the value without echoing it
printf %s "$TOKEN" | tuist runner secret set GITHUB_TOKEN
tuist runner secret list                      # names only; values never leave Tuist
tuist runner secret delete GITHUB_TOKEN
```

빌드는 시작한 사용자가 시크릿을 관리할 수 있을 때만 시크릿을 전달받습니다. 즉, 계정 관리자이거나 `account:runners:write` 스코프와 모든 프로젝트 접근 권한을 가진 토큰인 경우입니다. 특정 프로젝트로 제한된 토큰은 시크릿이 전체 계정에 속하므로 절대 전달받지 않습니다. 빌드는 시작한 사용자가 전송한 스크립트를 실행하므로, 시크릿을 포함해 빌드를 시작할 수 있는 사용자는 누구나 시크릿을 읽을 수 있습니다. `account:remote_builds:write` 스코프로 에이전트가 시작하는 빌드(Amp orbs 및 Claude Code 세션 포함)는 시크릿 없이 실행됩니다. 계정이 공개 상태여도 계정 멤버만 시크릿 이름을 조회할 수 있습니다.

시크릿 값은 작업 로그에서 마스킹됩니다. 이름은 문자나 밑줄로 시작해야 하며, 문자, 숫자, 밑줄만 포함할 수 있고, Tuist가 자체적으로 설정하는 `TUIST_`로 시작할 수 없습니다. 값은 최대 32KB를 저장할 수 있으며, 계정당 최대 100개의 시크릿을 저장할 수 있습니다.
