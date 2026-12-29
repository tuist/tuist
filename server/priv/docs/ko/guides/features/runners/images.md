---
{
  "title": "이미지",
  "titleTemplate": ":title · 러너 · 기능 · 가이드 · Tuist",
  "description": "Tuist Runners에 사전 설치된 항목: Xcode, 시뮬레이터 및 Metal 툴체인이 포함된 macOS 이미지와 Docker 및 Android SDK가 포함된 Ubuntu 이미지."
}
---
# 이미지 {#images}

모든 Tuist Runners 작업은 러너 이미지로 부팅된 새로운 가상 머신에서 시작됩니다. <.localized_link href="/guides/features/runners/profiles">프로필</.localized_link>에서 플랫폼, macOS의 Xcode 버전, Linux의 Ubuntu 릴리스 등 사용할 이미지를 선택합니다. 작업이 종료되면 가상 머신이 폐기되므로, 작업 중 설치한 모든 내용은 다음 작업에 남아있지 않습니다.

이 이미지는 워크플로에 중요한 부분에서 GitHub 호스팅 러너를 따릅니다. 동일한 사용자, 홈 및 워크스페이스 경로, `ImageOS`, 비밀번호 없는 `sudo`, 그리고 대부분의 iOS, macOS 및 Linux 워크플로에서 기대하는 도구들이 포함되어 있습니다. GitHub 이미지보다 의도적으로 작게 구성되어 있으므로, 각 플랫폼별 차이점은 아래에 나열되어 있습니다.

## 이미지 선택 {#choosing-an-image}

- **Xcode, Apple SDK 또는 시뮬레이터:** 프로젝트 빌드에 사용하는 Xcode 버전에 고정된 macOS 프로필.
- **Docker, Android 빌드 및 에뮬레이터, 또는 기타 Linux 도구:** Ubuntu 24.04의 Linux 프로필.
- **아직 Ubuntu 24.04를 지원하지 않는 의존성:** Ubuntu 22.04의 Linux 프로필.
- **자체 Linux 툴체인 사전 설치:** <.localized_link href="/guides/features/runners/custom-images">커스텀 이미지</.localized_link>의 Linux 프로필(얼리 액세스).

macOS에서는 이미지가 아닌 Xcode를 선택합니다. 각 Xcode 버전은 자체 이미지로 제공되며, `26.4.1`로 고정된 프로필은 항상 Xcode 26.4.1로 빌드된 이미지에서 실행됩니다. 두 개의 Xcode 버전을 실행하려면 각 버전에 대한 프로필을 생성하세요.

## macOS {#macos}

macOS 러너는 Apple 실리콘(arm64) 가상 머신이며 **macOS 26 Tahoe** 또는 **macOS 27 Golden Gate**, 중 프로필의 **운영 체제** 이름에 해당하는 것으로 실행됩니다. 새 계정이 기본적으로 받는 `macos` 프로필을 포함한 새 프로필은 Golden Gate를 기본값으로 사용합니다. 선택 기능이 생기기 전에 생성된 프로필은 Tahoe에서 실행됩니다. 각 Xcode는 macOS 릴리스별로 별도로 빌드되므로, 프로필에서 선택할 수 있는 Xcode 버전은 운영 체제에 따라 다릅니다. 러너 이름에는 정확한 macOS 버전이 포함되며, 예를 들어 `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-…`와 같고, 작업의 **작업 설정** 단계에 표시됩니다.

### Xcode {#xcode}

각 이미지에는 **정확히 하나의 Xcode가**, 포함되어 있으며, `xcode-select`로 선택되므로 `xcodebuild`와 `xcrun`은 설정 단계 없이 이를 사용합니다. 이는 작업 시간에 여러 Xcode 버전 간 전환할 수 있도록 여러 버전을 제공하는 GitHub 호스팅 이미지와의 주요 차이점입니다. 사용 가능한 버전:

{{runner_macos_xcode_versions}}

각 macOS 릴리스는 다음 Xcode 버전을 제공합니다. <.localized_link href="/guides/features/sandboxes#xcode">macOS 샌드박스</.localized_link>도 동일한 이미지와 동일한 기본값을 제공합니다:

{{runner_macos_releases_table}}

- **경로.** Xcode는 `/Applications/Xcode_<version>.app`에 있습니다. 패치 구성 요소가 있는 버전의 경우 `/Applications/Xcode_<major>.<minor>.app`이 동일한 번드를 가리키므로 `Xcode_26.4.app`은 `Xcode_26.4.1.app`으로 해결됩니다. GitHub 스타일 경로를 하드코딩하거나 이를 사용하여 `xcode-select -s`를 호출하는 워크플로도 계속 작동합니다.
- **시뮬레이터.** 해당 Xcode와 함께 제공되는 iOS, tvOS, watchOS 및 visionOS 시뮬레이터 런타임이 이미지에 다운로드되므로, 첫 `xcodebuild test` 실행 시 이를 별도로 가져올 필요가 없습니다.
- **Metal 툴체인.** Xcode 26부터 Metal 컴파일러는 Xcode에 기본 포함되지 않으므로 별도로 다운로드해야 합니다. 모든 이미지에는 해당 Xcode에 맞는 Metal 툴체인이 포함되어 있으며, 작업이 실행되는 사용자에 대해 설치되므로 `xcrun metal` 및 `.metal` 소스가 있는 프로젝트는 `xcodebuild -downloadComponent MetalToolchain`을 실행하지 않고도 빌드할 수 있습니다..
- **베타 및 릴리스 후보.** 사전 릴리스 프로필(예: `27.3-rc`)은 해당 릴리스의 최신 베타 또는 릴리스 후보를 추적합니다. Apple에서 새 버전을 릴리스하면 이미지가 재빌드되고, 프로필은 별도의 변경 없이 해당 버전으로 이동합니다. 각 릴리스는 한 번에 하나의 사전 릴리스만 제공합니다. 릴리스 후보가 릴리스되면 베타 프로필은 릴리스 후보로 이동합니다.

### 사전 부팅된 시뮬레이터 {#pre-booted-simulators}

작업에서 사용하는 대부분의 시뮬레이터는 이미지가 빌드될 때 한 번 부팅되었다가 종료되었으므로, 작업 중에 시뮬레이터를 부팅하면 새 시뮬레이터가 첫 부팅 시 수행하는 일회성 설정을 건너뛸 수 있습니다. 이 시뮬레이터들은 다른 시뮬레이터와 마찬가지로 종료된 상태로 시작되며, 작업에서 부팅하지 않는 한 CPU나 메모리를 사용하지 않습니다. 작업에서 직접 생성하는 시뮬레이터(예: `xcrun simctl create`로 생성)는 여전히 첫 부팅 시 해당 설정을 수행합니다.

{{runner_macos_prebooted_simulators}}

### 사전 설치된 소프트웨어 {#macos-software}

- **Apple 도구:** Xcode(이미지당 하나), 시뮬레이터 런타임, Metal 툴체인, `xcodes`, `xcbeautify`
- **Swift 및 iOS 도구:** SwiftLint, SwiftFormat, SwiftGen, LicensePlist, Mint, Carthage, CocoaPods, fastlane
- **디바이스:** `libimobiledevice`, `ideviceinstaller`, `ios-deploy`
- **언어 및 런타임:** Bundler가 포함된 `rbenv`를 통한 Ruby(2.7 및 최신 3.x 릴리스 두 개, 최신 버전이 기본값), npm, Yarn, pnpm이 포함된 Node.js 24, Go, Java 21(Temurin, `JAVA_HOME`으로 설정))
- **패키지 및 버전 관리자:** Homebrew, mise
- **버전 관리:** Git, Git LFS, Git Credential Manager, GitHub CLI(`gh`))
- **유틸리티:** `jq`, `yq`, `curl`, `wget`, `zip`/`unzip`, CMake, GCC, AWS CLI
- **CI 에이전트:** GitHub Actions 러너, Buildkite 에이전트, Bitrise 에이전트 및 CLI, GitLab 작업 실행기
- **기타:** Rosetta 2, `safaridriver` 활성화됨

도구 버전은 이미지가 빌드될 때 Homebrew에서 가져오며, 이미지는 정기적으로 재빌드됩니다. 러너의 정확한 버전을 확인하려면 단계에서 출력하면 됩니다. 예를 들어 `swiftlint version` 또는 `xcodebuild -version`을 실행하세요..

### 환경 {#macos-environment}

- **사용자 및 경로.** 작업은 `runner` 사용자로 실행되며, 홈 디렉터리는 `/Users/runner`, 작업 공간은 `/Users/runner/work`입니다. GitHub 호스트 러너와 동일한 경로이므로 이를 하드코딩한 액션도 그대로 작동합니다.
- **`sudo`.** 비밀번호 없음. VM은 오직 해당 작업에만 할당됩니다.
- **Homebrew.** 접두사(`/opt/homebrew`)는 `runner`가 소유하므로 `sudo` 없이 `brew install <formula>`이 작동합니다.. `HOMEBREW_NO_AUTO_UPDATE`가 설정되어 있습니다.
- **셸.** 단계는 로그인 셸에서 실행되므로 Homebrew, `rbenv`, Node.js가 `PATH`에 포함됩니다.. `LANG`은 `en_US.UTF-8`입니다..
- **`ImageOS`** GitHub 호스트 러너와 마찬가지로 `macos26`이며, 이를 통해 사전 빌드된 바이너리를 선택하는 설정 액션에 사용됩니다.
- **인증서.** Apple의 WWDR(G3) 및 Developer ID(G2) 중간 인증서가 서명 및 공증화를 위해 시스템 신뢰 저장소에 포함되어 있습니다.
- **개인정보 보호 권한.** GitHub 호스트 이미지와 마찬가지로 두 가지 macOS 개인정보 보호 승인이 미리 부여됩니다. `create-dmg`와 `osascript`에 필요한 Apple Events를 통한 Finder 스크립팅, 그리고 UI 테스트에서 오디오를 녹음하는 앱에 필요한 iOS 시뮬레이터의 마이크 접근 권한입니다. 시뮬레이터 내부의 권한(`simctl privacy` 등)은 여전히 작업의 책임 하에 있습니다.
- **디스크.** 각 작업은 최소 100GB의 여유 디스크 공간으로 시작됩니다.

### 미포함 {#macos-not-included}

- **Tuist CLI.** 작업 중에 mise 등을 사용해 설치하면 프로젝트에서 버전을 제어할 수 있습니다.
- **기타 Xcode 버전.** `xcode-select` 대신 Xcode 버전별 프로필을 사용하세요..
- **Docker.** macOS 러너에는 Docker 데몬이 없습니다. Linux 프로파일을 사용하세요. <.localized_link href="/guides/features/runners/docker">Docker</.localized_link>를 참조하세요..
- **GitHub이 macOS에 번들로 제공하는 툴체인** iOS 빌드에 거의 필요하지 않는 기타 Java 버전, Android SDK, .NET, Rust, Python 버전 또는 브라우저 등이 있습니다. Homebrew, mise 또는 setup action을 사용해 단계별로 설치하세요.

## Linux {#linux}

Linux 러너는 다음 환경의 x86_64 (amd64) 가상 머신입니다: **Ubuntu 24.04** 또는 **Ubuntu 22.04**, 프로파일에 따라 선택됩니다. 릴리스 선택 방법은 <.localized_link href="/guides/features/runners/profiles#linux">프로파일</.localized_link>을 참조하세요.

### 사전 설치된 소프트웨어 {#linux-software}

- **빌드 툴체인:** `build-essential` (GCC, G++, make), autoconf, automake, libtool, `pkg-config`, CMake, Ninja, m4, bison, flex, gettext
- **개발 헤더:** OpenSSL, libffi, zlib, bzip2, readline, SQLite, ncurses, libxml2, libxslt, libyaml, libcurl, uuid
- **Java:** OpenJDK 21(headless), `JAVA_HOME` 및 `JAVA_HOME_21_X64`가 설정되어 있으며 GitHub의 Ubuntu 이미지와 동일합니다
- **Python:** Python 3(`pip` 및 `venv` 포함, Ubuntu 릴리스 버전); `pip`는 GitHub의 Ubuntu 이미지와 동일하게 `--break-system-packages` 없이 시스템 Python에 설치됩니다
- **컨테이너:** Buildx 및 Compose가 포함된 Docker CLI. 데몬은 작업과 함께 실행됩니다 (<.localized_link href="/guides/features/runners/docker">Docker</.localized_link> 참조)
- **Kubernetes:** `kubectl`, Helm
- **Android:** `/usr/local/lib/android/sdk`에 위치한 Android SDK. 커맨드라인 도구, platform-tools, API 34 이상의 모든 platform 및 build-tools 릴리스가 포함되며 라이선스가 수락된 상태입니다.
- **버전 관리:** Git, Git LFS, OpenSSH 클라이언트, GitHub CLI (`gh`)
- **데이터베이스 클라이언트:** PostgreSQL, MariaDB, Redis (`redis-cli`), SQLite
- **아카이브:** `tar`, `zip`/`unzip`, `xz`, `bzip2`, `p7zip`, `zstd`
- **유틸리티:** `curl`, `wget`, `jq`, ripgrep, `fd`, `tree`, `less`, `vim`, HTTPie, `netcat`, `dig`, `ip`, `ping`, `file`
- **CI 에이전트:** GitHub Actions 러너, Buildkite 에이전트, Bitrise 에이전트 및 CLI, GitLab 작업 실행기

### 환경 {#linux-environment}

- **사용자 및 경로.** 작업은 `docker` 그룹에 속하며 비밀번호 없는 `sudo` 권한을 가진 `runner`(UID 1000) 사용자로 실행되며, 홈 디렉토리는 `/home/runner`입니다..
- **`ImageOS`** `ubuntu24` 또는 `ubuntu22`이며, GitHub 호스팅 러너와 일치합니다.
- **Android.** `ANDROID_HOME` 및 `ANDROID_SDK_ROOT`는 SDK를 가리킵니다. 에뮬레이터는 사전 설치되어 있지 않습니다. <.localized_link href="/guides/features/runners/android-emulators">Android 에뮬레이터</.localized_link>를 참조하세요.
- **로캘.** `LANG` 및 `LC_ALL`은 `C.UTF-8`로 설정되어 있으며, `DEBIAN_FRONTEND`는 `noninteractive`이므로 `sudo apt-get install` 실행 시 프롬프트가 표시되지 않습니다.

### 미포함 {#linux-not-included}

Linux 이미지는 GitHub가 미리 설치하는 모든 언어 툴체인 대신 빌드 기본 요소만 포함합니다. 작업에 필요한 도구는 일반적인 설정 액션(`actions/setup-java`, `actions/setup-node`, `actions/setup-go`, `ruby/setup-ruby`), mise, 또는 `apt-get`을 사용해 설치하세요.:

- **기타 언어 런타임** 다른 Java 버전, Node.js, Go, Ruby, .NET 및 Rust 등.
- **Android NDK** 필요한 버전은 `"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" "ndk;<version>"` 명령어로 설치하세요.. 존재하지 않는 NDK를 참조하는 대신 빌드가 명확히 실패하도록 `ANDROID_NDK_HOME`은 설정하지 않은 상태로 둡니다.
- **브라우저** `kubectl`, Helm, `gh`를 제외한 기타 클라우드 CLI.

매번 설치하는 대신 작업 간에 툴체인을 유지하려면 <.localized_link href="/guides/features/runners/cache-volumes">캐시 볼륨</.localized_link>에 저장하세요..

## 이미지 업데이트 {#image-updates}

이미지는 Apple이 새로운 Xcode나 베타 버전을 출시하거나, CI 에이전트가 업데이트되거나, 이미지 자체가 변경될 때 다시 빌드됩니다. 작업은 항상 완전하고 검증된 이미지에서 실행됩니다. 새 이미지는 전체 클러스터에 점진적으로 배포되며, 작업 실행 중에는 절대 변경되지 않습니다.

워크플로에 필요한 도구가 누락되어 있다면, [저희에게 문의하거나](mailto:contact@tuist.dev) 또는 [디스코드 커뮤니티](https://discord.gg/VDX5Tq8x99).
