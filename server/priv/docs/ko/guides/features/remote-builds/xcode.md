---
{
  "title": "Xcode",
  "titleTemplate": ":title · 원격 빌드 · 기능 · 가이드 · Tuist",
  "description": "Linux 또는 Mac에서 tuist xcodebuild --remote를 사용하여 Tuist의 macOS 러너에서 Apple 프로젝트를 빌드하고 테스트하며, 클라우드 시뮬레이터에서 실행할 앱을 Preview로 받아옵니다."
}
---
# Xcode 원격 빌드 {#xcode-remote-builds}

`tuist xcodebuild build --remote`는 계정의 Tuist macOS 러너 중 하나에서 Xcode 스킴을 빌드하고, `tuist xcodebuild test --remote`는 해당 러너에서 테스트를 실행합니다. 커밋되지 않은 변경 사항을 포함한 체크아웃 상태를 그대로 전송하므로 먼저 push할 필요가 없습니다. 명령어는 빌드 로그를 터미널로 스트리밍합니다. 스킴이 앱을 빌드하면, 클라우드 시뮬레이터에 설치할 수 있는 비공개 Preview로 앱을 공유합니다.

원격 빌드에는 Mac이 필요하지 않으므로 다음 환경에서 실행할 수 있습니다.

- **Linux 머신 및 클라우드 에이전트.** Linux 컨테이너의 에이전트는 Mac 없이도 코드를 변경하고, iOS 앱을 빌드한 뒤 시뮬레이터에서 테스트해 볼 수 있습니다.
- **Mac.** 사용 중인 머신에 필요한 Xcode 버전이 없거나 리소스가 부족할 때 러너에서 빌드하거나, 다른 작업을 위해 머신을 비워둘 수 있습니다.

## 필수 조건 {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>에 계정의 macOS 러너 프로필이 최소 하나 이상 구성되어 있어야 합니다.
- GitHub 저장소에 연결된 Tuist 프로젝트. 전체 핸들은 `tuist.toml`의 `project` 또는 `Tuist.swift`의 `fullHandle`에서 읽습니다..
- Linux 또는 macOS에서 체크아웃된 Git 저장소.
- 프로젝트에 접근할 수 있는 계정 관리자 또는 `account:remote_builds:write`나 `account:runners:write` 스코프를 가진 계정 토큰. 연결된 Amp 작업 공간 및 Claude Code 환경의 <.localized_link href="/guides/features/remote-builds#agents">에이전트</.localized_link>는 이를 보유하고 있습니다. 계정의 모든 멤버는 원격 빌드의 작업 및 로그를 읽을 수 있습니다.

## 빠른 시작 {#quick-start}

저장소 루트에서 앱의 스킴을 빌드합니다.

```bash
tuist xcodebuild build -scheme App --remote
```

`--remote`는 Linux에서 기본값이며, Mac에서는 필수입니다. 이 옵션 없이 `tuist xcodebuild`를 실행하면 로컬에서 빌드됩니다. 저장소에 둘 이상의 워크스페이스나 프로젝트가 있는 경우, 명령어를 실행하는 위치를 기준으로 한 상대 경로를 사용하여 `-workspace` 또는 `-project`를 전달합니다.

```bash
tuist xcodebuild build -workspace ios/App.xcworkspace -scheme App --remote
```

명령어는 커밋과 변경 사항을 업로드하고, 작업을 대기열에 추가한 뒤, 실행 중 작업 로그를 출력하고 Preview 및 작업 링크를 표시하며 종료됩니다.

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076
Running build App on Tuist Runners
Checking out https://github.com/acme/app.git at 06daaaa0c591c2f3454062608f24bbc1eec0c8dc
Applied the local changes (1 files)
...
Build Succeeded
Sharing App.app as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076

Next: tuist simulator install <simulator> --preview 01a27421-2de2-7a32-8ea2-fad6d475bd37
```

`tuist simulator install <simulator> --preview <id>`를 사용하여 클라우드 시뮬레이터에 Preview를 설치합니다. 작업이 실패하면 명령어는 0이 아닌 상태로 종료되며, 컴파일러 오류는 로컬 체크아웃의 파일을 가리킵니다.

동일한 방식으로 테스트를 실행합니다.

```bash
tuist xcodebuild test -scheme AppTests --remote
tuist xcodebuild test -scheme AppTests --remote -only-testing AppTests/LoginTests
```

`-destination`이 없으면 러너의 Xcode에서 사용 가능한 첫 번째 iPhone 시뮬레이터에서 테스트가 실행됩니다. 결과는 <.localized_link href="/guides/features/test-insights">Test Insights</.localized_link>에 표시되며, 명령어는 테스트 실행 링크를 출력합니다.

## 러너에서 실행되는 작업 {#what-runs}

각 원격 빌드는 새로운 macOS 러너에서 작업으로 실행됩니다.

1. **체크아웃.** 작업은 CI가 저장소를 체크아웃하는 경로에서 현재 체크아웃된 커밋을 체크아웃하고, 추적되지 않은 파일을 포함한 커밋되지 않은 변경 사항을 적용합니다. 러너는 저장소를 복제하지 않습니다. CLI가 커밋 자체를 업로드하므로, 비공개 저장소나 로컬 머신에만 존재하는 커밋에 대해서도 빌드가 작동합니다.
2. **캐시.** 작업은 저장소의 Xcode 컴파일 캐시와 Tuist 모듈 캐시, 그리고 [지정한 캐시 볼륨을](#ci-caches)첨부합니다. 변경 사항이 아직 검토되지 않았으므로 이를 읽기만 하고 저장하지는 않습니다.
3. **설정.** 사용자의 [prepare 스크립트를 실행하고,](#prepare), 그런 다음 워크스페이스나 프로젝트 디렉터리에 `Tuist.swift`이(가) 있으면 `tuist install` 및 `tuist generate`을(를) 사용합니다, `Project.swift` 또는 `Workspace.swift`. `tuist`는 저장소에서 mise로 고정된 버전이며, 고정된 버전이 없는 경우 러너 자체의 버전을 사용합니다.
4. **빌드.** 지정한 스킴, `-configuration`을 전달하지 않는 경우 `Debug` 구성, 그리고 빌드를 위한 일반 iOS 시뮬레이터 대상과 함께 `tuist xcodebuild`를 실행합니다.
5. **Preview.** 빌드 결과 iOS 시뮬레이터 앱이 생성되면 앱을 Preview로 공유합니다. 이 Preview는 비공개이며 알림이 전송되지 않습니다.

작업은 최대 60분 동안 실행될 수 있습니다. 업로드된 소스는 빌드 후 약 하루 뒤에 삭제됩니다.

## 팔로우, 분리 및 취소 {#jobs}

명령어가 작업을 추적하는 동안 Ctrl-C를 눌러 작업을 취소할 수 있습니다. 작업을 큐에 넣고 즉시 반환하려면 `--detach`를 전달하세요.:

```bash
tuist xcodebuild build -scheme App --remote --detach
```

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076

Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076
Terminal   tuist runner job logs 4000000000000076 --follow
```

그런 다음 <.localized_link href="/guides/features/remote-builds#jobs">`tuist runner job` 명령</.localized_link>으로 어떤 기기에서든 작업을 추적하거나 중지할 수 있습니다..

## 에이전트에서 원격 빌드 사용하기 {#agents}

코딩 에이전트에게 앱을 빌드하고 시뮬레이터에 표시하도록 다음과 같은 프롬프트를 제공하세요.

```text
Build the iOS app with `tuist xcodebuild build -scheme App --remote`
from the repository root. It prints a Preview ID when the build succeeds.
Create a simulator with `tuist simulator create --preview <id>`, launch
the app with `tuist simulator launch`, and take a screenshot with
`tuist simulator screenshot`. If the build fails, fix the error it
points to and build again. You're done when you've shown me a
screenshot of the app and deleted the simulator.
```

## 구성 {#configuration}

원격 빌드는 구성 없이도 작동합니다. 저장소 루트의 `tuist.toml`에서 Xcode 버전을 선택하고, 러너를 준비하고, CI 캐시를 연결할 수 있습니다. CLI는 빌드와 함께 이 파일을 전송하므로, 커밋하기 전에 변경 사항이 적용됩니다.

```toml
project = "acme/app"

[sandbox.macos]
xcode = "26.3"
boot = "scripts/prepare-mac"

[remote.macos]
prepare = "scripts/prepare-remote-build"

[[remote.macos.caches]]
key = "spm"
paths = ["~/Library/Caches/org.swift.swiftpm", ".build"]
size = "20gb"
```

| 키 | 설명 |
| --- | --- |
| `[sandbox.macos] xcode` | Xcode 버전, 예: `"26.3"` |
| `[sandbox.macos] os` | macOS 릴리스, 예: `"macos-26"` |
| `[remote.macos] prepare` | 다음을 수행하는 스크립트: [러너 준비](#prepare) |
| `[[remote.macos.caches]]` | [CI 캐시](#ci-caches) 연결 |

빌드는 계정의 첫 번째 macOS 러너 프로필에서 이름별로, 고정된 Xcode 및 macOS 릴리스와 함께 실행되거나, 파일에서 아무것도 고정하지 않은 경우 첫 번째 프로필에서 실행됩니다. `prepare`의 기본값은 `[sandbox.macos] boot`이며, 이는 <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>도 준비합니다..

### 러너 준비 {#prepare}

prepare 스크립트는 Xcode와 Tuist 외에 빌드에 필요한 것, 예를 들어 저장소의 mise 도구, Ruby gems, CocoaPods 또는 코드 생성기를 설치합니다. 캐시가 연결된 후, `PATH`에 mise의 shim이 포함된 상태로 실행되므로, `mise install`이 설치하는 도구도 그 이후 단계에서 실행됩니다.

```bash
#!/bin/bash
set -euo pipefail
mise install
bundle install
bundle exec pod install
```

저장소 루트 기준 상대 경로를 지정하고 실행 가능하게 만드세요(`chmod +x`). 스크립트가 실패하면 빌드도 실패합니다.

### CI 캐시 재사용 {#ci-caches}

Xcode 컴파일 캐시와 Tuist 모듈 캐시는 항상 연결됩니다. CI가 Tuist Runner에 보관하는 다른 캐시를 재사용하려면, CI의 <.localized_link href="/guides/features/runners/cache-volumes">캐시 볼륨</.localized_link> 단계에서 사용하는 것과 동일한 키와 각 키가 보유하는 경로를 나열하세요. 최대 16개의 캐시에 각각 최대 8개의 경로를 지정할 수 있습니다. 경로는 저장소 루트 기준 상대 경로이거나 `~/`로 시작해야 합니다. 키는 Tuist 자체 캐시에서 사용하는 `tuist-`로 시작할 수 없습니다. `size`는 `"20gb"` 또는 `"500mb"`와 같은 값을 가집니다..

CI가 <.localized_link href="/guides/features/projects/best-practices">`tuist/install`</.localized_link>으로 의존성을 설치할 때, 해당 단계에서 사용하는 키와 패키지의 `.build` 디렉터리를 경로로 나열하면, 원격 빌드도 CI와 동일한 방식으로 여기서 패키지를 설치합니다. 키는 `install-v1-<job>`이며, 저장소 루트가 아닌 경우 패키지의 디렉터리가 뒤에 옵니다. 단, 단계에서 `cache-key`를 설정한 경우는 예외입니다.:

```toml
[[remote.macos.caches]]
key = "install-v1-build"
paths = [".build"]
```

원격 빌드는 캐시 볼륨을 읽기만 하고 저장하지 않으므로, 저장소의 브랜치 및 풀 리퀘스트에 대한 CI 빌드만 이를 웜업합니다. 캐시 문제로 빌드가 실패하지는 않습니다. 작업은 경고를 기록하고 캐시 없이 빌드를 진행합니다.

> [!NOTE]
> macOS 27 러너는 아직 캐시 볼륨을 연결하지 않으므로, 해당 환경의 빌드는 캐시 없이 시작됩니다. 캐시를 사용하려면 `[sandbox.macos]`로 macOS 26에서 실행되는 Xcode 버전을 고정하세요.

### 빌드 시크릿 {#secrets}

비공개 Swift 패키지 및 CocoaPods 저장소에는 자격 증명이 필요합니다. 계정 <.localized_link href="/guides/features/remote-builds#secrets">시크릿</.localized_link>으로 저장하여 프로젝트의 원격 빌드에서 사용할 수 있게 하세요. 빌드는 이를 환경 변수로 전달받으며, prepare 스크립트에서 이를 읽어 Git이 비공개 패키지에 접근할 수 있도록 할 수 있습니다:

```bash
git config --global url."https://x-access-token:${GITHUB_TOKEN}@github.com/".insteadOf "https://github.com/"
```

## 명령어 레퍼런스 {#reference}

```bash
tuist xcodebuild build|test -scheme <scheme> [xcodebuild options] \
  [--remote] [--detach] [--no-preview] [--path <directory>]
```

| 옵션 | 설명 |
| --- | --- |
| `-scheme` | 빌드하거나 테스트할 스킴입니다. 필수 항목입니다. |
| `-workspace`, `-project` | 현재 디렉터리 기준 워크스페이스 또는 프로젝트입니다. |
| `-configuration` | 빌드 구성입니다. 기본값은 `Debug`입니다.. |
| `-destination` | 대상입니다. 기본값은 iOS 시뮬레이터입니다. |
| `-only-testing` | 실행할 테스트입니다. 반복 지정 가능합니다. 테스트에만 해당됩니다. |
| `--remote` | Tuist 러너에서 빌드합니다. Linux의 기본값입니다. |
| `--detach` | 작업을 큐에 넣고 추적 없이 반환합니다. |
| `--no-preview` | 앱을 미리보기로 공유하지 않습니다. |
| `--path` | `tuist.toml`이 있는 디렉터리입니다. 기본값은 현재 디렉터리입니다. |

빌드의 기본값은 `generic/platform=iOS Simulator`이고, 테스트의 기본값은 사용 가능한 첫 번째 iPhone 시뮬레이터입니다. 다른 `xcodebuild` 옵션은 아직 지원되지 않으며, 해당 옵션을 사용하면 오류와 함께 명령어가 중지됩니다.
