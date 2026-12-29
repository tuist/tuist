---
{
  "title": "Gradle",
  "titleTemplate": ":title · 원격 빌드 · 기능 · 가이드 · Tuist",
  "description": "tuist gradle --remote를 사용하여 Tuist의 Linux 러너에서 Android 프로젝트의 Gradle 작업을 실행하고, APK를 Preview로 받아보세요."
}
---
# Gradle 원격 빌드 {#gradle-remote-builds}

`tuist gradle <tasks> --remote`는 Android SDK가 포함된 Tuist Linux 러너 중 하나에서 전달한 작업과 함께 프로젝트의 Gradle 래퍼를 실행합니다. 커밋되지 않은 변경 사항을 포함하여 현재 체크아웃 상태를 그대로 전송하므로 먼저 푸시할 필요가 없습니다. 명령어는 Gradle의 출력을 터미널로 스트리밍합니다. 빌드에서 APK를 생성하면 Android 기기에 설치할 수 있는 비공개 프리뷰로 공유됩니다.

## 필수 조건 {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>에 계정의 Linux 러너 프로필이 최소 하나 이상 있어야 합니다.
- GitHub 저장소에 연결된 Tuist 프로젝트. 전체 핸들은 `tuist.toml`의 `project`에서 읽습니다..
- Linux 또는 macOS에서 Gradle 래퍼(`gradlew`)가 포함된 저장소의 Git 체크아웃.
- 프로젝트에 접근할 수 있는 계정 관리자 또는 `account:remote_builds:write` 혹은 `account:runners:write` 범위의 계정 토큰. 연결된 Amp 워크스페이스 및 Claude Code 환경의 <.localized_link href="/guides/features/remote-builds#agents">에이전트</.localized_link>는 이를 갖추고 있습니다.

## 빠른 시작 {#quick-start}

Gradle 래퍼가 있는 디렉터리 또는 그 하위 디렉터리에서 실행할 작업을 전달합니다.

```bash
tuist gradle :app:assembleDebug --remote
```

```text
✔ Sent 06daaaa0c5 (4.1 MB) and 2 changed files (612 bytes)
✔ Queued job 4000000000000091
Running gradle :app:assembleDebug on Tuist Runners
Applied the local changes (2 files)
Tuist cache volume attached (warm=true)
openjdk version "17.0.13" 2024-10-15
...
BUILD SUCCESSFUL in 41s
Sharing app-debug.apk as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000091/jobs/4000000000000091
```

모든 인수는 입력한 그대로 래퍼에 전달되므로, 테스트 및 기타 작업도 동일한 방식으로 실행됩니다.

```bash
tuist gradle :app:testDebugUnitTest --remote
tuist gradle :app:lintDebug -Pci=true --info --remote
```

`--remote`는 필수입니다. 로컬에서 빌드하려면 `./gradlew`를 실행하세요. 작업이 실패하면 명령어가 0이 아닌 상태로 종료되며, Gradle 출력의 경로는 로컬 체크아웃을 가리킵니다.

## 러너에서 실행되는 작업 {#what-runs}

1. **체크아웃.** 작업은 현재 체크아웃된 커밋을 체크아웃하고 추적되지 않은 파일을 포함하여 커밋되지 않은 변경 사항을 적용합니다. 러너는 저장소를 복제하지 않습니다.
2. **캐시.** 작업은 CI가 `tuist-gradle` <.localized_link href="/guides/features/runners/cache-volumes">캐시 볼륨</.localized_link>에 보관하는 Gradle 캐시 및 래퍼 배포본과 [지정한 항목을](#configuration). 이를 읽고 저장하지는 않습니다. 프로젝트에 <.localized_link href="/guides/features/cache/gradle-cache">Tuist Gradle 플러그인</.localized_link>이 적용되면 Gradle은 원격 빌드 캐시도 읽습니다.
3. **JDK.** Temurin JDK 17 또는 지정한 버전을 설치합니다. 단, 러너 이미지에 JDK가 포함되어 있고 버전을 지정하지 않은 경우는 제외됩니다. Tuist는 각 버전의 정확한 릴리스를 고정하고 압축 해제 전 체크섬을 검증합니다.
4. **설정.** 준비 스크립트가 있는 경우 실행합니다.
5. **빌드.** 명령을 실행한 위치에서 가장 가까운 래퍼 디렉터리에서 인수를 사용하여 `./gradlew`를 실행합니다. Tuist Gradle 플러그인을 사용하면 빌드 및 테스트가 <.localized_link href="/guides/features/build-insights/gradle">빌드 인사이트</.localized_link> 및 <.localized_link href="/guides/features/test-insights">테스트 인사이트</.localized_link>에 표시됩니다..
6. **프리뷰.** 빌드에서 `app-debug.apk`와 같이 서명된 APK가 정확히 하나만 생성되면, 알림을 보내지 않는 비공개 프리뷰로 APK를 공유합니다. 테스트 및 서명되지 않은 APK는 포함되지 않습니다. flavor당 하나씩 여러 개가 생성된 경우, 프리뷰를 얻으려면 하나의 변형(variant)을 빌드하세요.

작업은 최대 60분 동안 실행될 수 있습니다. Android App Bundle(`.aab`)은 공유되지 않으며, 아직 클라우드 Android 기기에서 프리뷰를 실행할 수 없습니다.

## 구성 {#configuration}

원격 Gradle 빌드는 구성 없이도 작동합니다. 저장소 루트의 `tuist.toml`에서 러너 프로필과 JDK를 선택하고, 러너를 준비하고, 추가 CI 캐시를 첨부할 수 있습니다.

```toml
project = "acme/app"

[remote.linux]
profile = "linux-large"
java = "21"
prepare = "scripts/prepare-remote-build"

[[remote.linux.caches]]
key = "npm"
paths = ["~/.npm"]
```

| 키 | 설명 |
| --- | --- |
| `[remote.linux] profile` | 빌드할 Linux 러너 프로필 |
| `[remote.linux] java` | Temurin JDK 메이저 버전: `"8"`, `"11"` 또는 `"16"`에서 `"27"`까지. 러너 이미지에 JDK가 없는 경우 기본값은 `"17"`입니다. |
| `[remote.linux] prepare` | Gradle 이전에 실행되는 저장소 루트 기준 상대 경로 스크립트 |
| `[[remote.linux.caches]]` | <.localized_link href="/guides/features/remote-builds/xcode#ci-caches">Xcode 원격 빌드</.localized_link>와 같이 첨부할 CI 캐시 |

`profile`이 지정되지 않으면 빌드는 Android SDK가 포함된 Tuist 이미지를 사용하는 이름 기준 첫 번째 Linux 프로필에서 실행됩니다. `prepare`의 기본값은 `[sandbox.linux] boot`입니다. 프로젝트의 원격 빌드에서 사용할 수 있는 <.localized_link href="/guides/features/remote-builds#secrets">계정 시크릿</.localized_link>은 환경 변수로 전달되며, 예를 들어 비공개 Maven 저장소를 읽는 데 사용됩니다.

## 명령어 레퍼런스 {#reference}

```bash
tuist gradle <tasks and options> --remote [--detach] [--no-preview] [--path <directory>]
```

| 옵션 | 설명 |
| --- | --- |
| `--remote` | Tuist 러너에서 빌드합니다. 필수 항목입니다. |
| `--detach` | 작업을 대기열에 추가하고 추적하지 않고 반환합니다. |
| `--no-preview` | APK를 Preview로 공유하지 않습니다. |
| `--path` | `tuist.toml` 및 래퍼가 있는 디렉터리입니다. 기본값은 현재 디렉터리입니다. |
