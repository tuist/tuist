---
{
  "title": "镜像",
  "titleTemplate": ":title · 运行器 · 功能 · 指南 · Tuist",
  "description": "Tuist Runners 上的预装内容：包含 Xcode、模拟器和 Metal 工具链的 macOS 镜像，以及包含 Docker 和 Android SDK 的 Ubuntu 镜像。"
}
---
# 镜像 {#images}

每个 Tuist Runners 任务都在从运行器镜像启动的全新虚拟机中开始。你的<.localized_link href="/guides/features/runners/profiles">配置</.localized_link>决定了使用的镜像：包括平台、macOS 上的 Xcode 版本以及 Linux 上的 Ubuntu 版本。任务结束后虚拟机会被销毁，因此任务中安装的任何内容都不会保留到下一个任务。

这些镜像在影响工作流的关键方面与 GitHub 托管的运行器保持一致：相同的用户、主目录和工作区路径、`ImageOS`、无密码 `sudo` 以及大多数 iOS、macOS 和 Linux 工作流所需的工具。它们有意设计得比 GitHub 的镜像更精简，因此以下列出了各平台的具体差异。

## 选择镜像 {#choosing-an-image}

- **Xcode、Apple SDK 或模拟器：** 将 macOS 配置固定为你的项目构建所使用的 Xcode 版本。
- **Docker、Android 构建和模拟器，或其他 Linux 工具：** 使用 Ubuntu 24.04 的 Linux 配置。
- **尚不支持 Ubuntu 24.04 的依赖：** 使用 Ubuntu 22.04 的 Linux 配置。
- **预装专属 Linux 工具链：** 在<.localized_link href="/guides/features/runners/custom-images">自定义镜像</.localized_link>上配置的 Linux 运行环境（早期访问）。

在 macOS 上，你选择的是 Xcode 版本而非镜像：每个 Xcode 版本都有独立的镜像，固定为 `26.4.1` 的配置始终在基于 Xcode 26.4.1 构建的镜像上运行。如需运行两个 Xcode 版本，请为每个版本创建一个配置。

## macOS {#macos}

macOS 运行器是运行以下系统的 Apple 芯片 (arm64) 虚拟机： **macOS 26 Tahoe** 或 **macOS 27 Golden Gate**, 具体取决于配置的 **操作系统** 名称。新配置（包括每个新账户默认获得的 `macos` 配置）默认使用 Golden Gate。在提供选择之前创建的配置在 Tahoe 上运行。每个 Xcode 都是针对每个 macOS 版本单独构建的，因此配置可选择的 Xcode 版本取决于其操作系统。运行器名称包含具体的 macOS 版本，例如 `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-…`，并显示在任务的 **设置任务** 步骤。

### Xcode {#xcode}

每个镜像包含 **恰好一个 Xcode**, ，通过 `xcode-select` 进行选择，因此 `xcodebuild` 和 `xcrun` 无需设置步骤即可使用它。这是与 GitHub 托管镜像的主要区别，后者提供多个 Xcode 版本以便在任务运行时切换。可用版本：

{{runner_macos_xcode_versions}}

每个 macOS 版本提供以下 Xcode 版本。<.localized_link href="/guides/features/sandboxes#xcode">macOS 沙盒</.localized_link>提供相同的镜像，并采用相同的默认配置：

{{runner_macos_releases_table}}

- **路径。** Xcode 位于 `/Applications/Xcode_<version>.app`。对于包含补丁版本的版本，`/Applications/Xcode_<major>.<minor>.app` 指向同一个包，因此 `Xcode_26.4.app` 会解析为 `Xcode_26.4.1.app`。硬编码 GitHub 风格路径或使用该路径调用 `xcode-select -s` 的工作流仍可正常运行。
- **模拟器。** 随该 Xcode 附带的 iOS、tvOS、watchOS 和 visionOS 模拟器运行时已下载到镜像中，因此首次运行 `xcodebuild test` 时无需再次获取。
- **Metal 工具链。** 从 Xcode 26 开始，Metal 编译器不再随 Xcode 捆绑提供，需要单独下载。每个镜像都包含与其 Xcode 匹配的 Metal 工具链，并安装在任务运行的用户下，因此 `xcrun metal` 以及包含 `.metal` 源文件的项目无需运行 `xcodebuild -downloadComponent MetalToolchain` 即可构建.
- **Beta 版与发布候选版** 预发布配置（例如 `27.3-rc`）会跟踪对应版本的最新 Beta 版或发布候选版。当 Apple 推出新版本时，镜像将重新构建，配置会自动切换至新版本，无需你进行任何更改。每个版本同一时间仅提供一个预发布版本：一旦发布候选版推出，原 Beta 版的配置就会自动迁移至发布候选版。

### 预启动模拟器 {#pre-booted-simulators}

任务使用的大多数模拟器在构建镜像时已启动过一次并随后关闭，因此在任务中启动模拟器可以跳过新模拟器首次启动时的一次性设置。它们像其他所有模拟器一样以关闭状态启动，除非你的任务启动它们，否则不会占用 CPU 或内存。如果你的任务自行创建模拟器（例如使用 `xcrun simctl create`），该模拟器仍会在首次启动时进行相应设置。

{{runner_macos_prebooted_simulators}}

### 预装软件 {#macos-software}

- **Apple 工具：** Xcode（每个镜像一个）、模拟器运行时、Metal 工具链、`xcodes`, `xcbeautify`
- **Swift 和 iOS 工具：** SwiftLint、SwiftFormat、SwiftGen、LicensePlist、Mint、Carthage、CocoaPods、fastlane
- **设备：** `libimobiledevice`, `ideviceinstaller`, `ios-deploy`
- **语言和运行时：** 通过 `rbenv` 安装的 Ruby（2.7 和最新的两个 3.x 版本，最新为默认），附带 Bundler，Node.js 24 附带 npm、Yarn 和 pnpm，Go，Java 21（Temurin，设为 `JAVA_HOME`)
- **包和版本管理器：** Homebrew、mise
- **版本控制：** Git、Git LFS、Git Credential Manager、GitHub CLI（`gh`)
- **实用工具：** `jq`, `yq`, `curl`, `wget`, `zip`/`unzip`、CMake、GCC、AWS CLI
- **CI 代理：** GitHub Actions runner、Buildkite agent、Bitrise agent 和 CLI、GitLab job executor
- **其他：** Rosetta 2、已启用 `safaridriver`

工具版本在构建镜像时来自 Homebrew，并且镜像会定期重建。要查看运行器上的确切版本，请在步骤中打印它，例如 `swiftlint version` 或 `xcodebuild -version`.

### 环境 {#macos-environment}

- **用户和路径。** 作业以 `runner` 用户身份运行，主目录为 `/Users/runner`，工作区为 `/Users/runner/work`，与 GitHub 托管的运行器路径相同，因此硬编码这些路径的 action 可以正常工作。
- **`sudo`.** 无密码。虚拟机专属于你的作业。
- **Homebrew。** 前缀（`/opt/homebrew`）归 `runner` 所有，因此 `brew install <formula>` 无需 `sudo` 即可运行. 已设置 `HOMEBREW_NO_AUTO_UPDATE`。
- **Shell。** 步骤在登录 shell 中运行，因此 Homebrew、`rbenv` 和 Node.js 都在 `PATH` 中. `LANG` 为 `en_US.UTF-8`.
- **`ImageOS`** 为 `macos26`，与 GitHub 托管的运行器一致，供根据该值选择预编译二进制文件的 setup action 使用。
- **证书。** Apple 的 WWDR (G3) 和 Developer ID (G2) 中间证书位于系统信任存储中，用于签名和公证。
- **隐私权限。** 预先授予了两项 macOS 隐私批准，与 GitHub 托管的镜像相同：通过 Apple Events 编写 Finder 脚本（`create-dmg` 和 `osascript` 需要），以及 iOS 模拟器对麦克风的访问权限（UI 测试中录制音频的应用需要）。模拟器内部的权限（如 `simctl privacy`）仍由你的作业负责。
- **磁盘。** 每个作业启动时至少有 100 GB 的可用磁盘空间。

### 不包含 {#macos-not-included}

- **Tuist CLI。** 在作业中安装它，例如使用 mise，以便你的项目控制版本。
- **其他 Xcode 版本。** 为每个 Xcode 版本使用一个 profile，而不是使用 `xcode-select`.
- **Docker。** macOS runner 没有 Docker 守护进程。请使用 Linux profile；请参阅 <.localized_link href="/guides/features/runners/docker">Docker</.localized_link>.
- **GitHub 在 macOS 上捆绑的工具链** iOS 构建很少需要这些工具，例如其他 Java 版本、Android SDK、.NET、Rust、Python 版本或浏览器。请在步骤中使用 Homebrew、mise 或 setup action 安装它们。

## Linux {#linux}

Linux runner 是运行在 **Ubuntu 24.04** 或 **Ubuntu 22.04**, 由 profile 选择。请参阅 <.localized_link href="/guides/features/runners/profiles#linux">Profiles</.localized_link> 了解如何选择发行版。

### 预装软件 {#linux-software}

- **构建工具链：** `build-essential` (GCC, G++, make)、autoconf、automake、libtool、`pkg-config`、CMake、Ninja、m4、bison、flex、gettext
- **开发头文件：** OpenSSL、libffi、zlib、bzip2、readline、SQLite、ncurses、libxml2、libxslt、libyaml、libcurl、uuid
- **Java：** OpenJDK 21 (headless)，已设置 `JAVA_HOME` 和 `JAVA_HOME_21_X64`，与 GitHub 的 Ubuntu 镜像一致
- **Python：** Python 3 及 `pip` 和 `venv`（Ubuntu 发行版自带版本）；`pip` 安装到系统 Python 中，无需使用 `--break-system-packages`，与 GitHub 的 Ubuntu 镜像一致
- **容器：** 包含 Buildx 和 Compose 的 Docker CLI；守护进程与任务并行运行（请参阅 <.localized_link href="/guides/features/runners/docker">Docker</.localized_link>)
- **Kubernetes：** `kubectl`、Helm
- **Android：** 位于 `/usr/local/lib/android/sdk` 的 Android SDK，包含命令行工具、platform-tools 以及从 API 34 开始的每个 platform 和 build-tools 版本，已接受许可协议
- **版本控制：** Git、Git LFS、OpenSSH 客户端、GitHub CLI (`gh`)
- **数据库客户端：** PostgreSQL、MariaDB、Redis (`redis-cli`)、SQLite
- **归档工具：** `tar`, `zip`/`unzip`, `xz`, `bzip2`, `p7zip`, `zstd`
- **实用工具：** `curl`, `wget`, `jq`、ripgrep、`fd`, `tree`, `less`, `vim`、HTTPie、`netcat`, `dig`, `ip`, `ping`, `file`
- **CI 代理：** GitHub Actions runner、Buildkite agent、Bitrise agent 和 CLI、GitLab job executor

### 环境 {#linux-environment}

- **用户和路径。** 任务以 `runner`（UID 1000）用户身份运行，主目录为 `/home/runner`，属于 `docker` 组，具有免密 `sudo` 权限.
- **`ImageOS`** 为 `ubuntu24` 或 `ubuntu22`，与 GitHub 托管的 runner 保持一致。
- **Android。** `ANDROID_HOME` 和 `ANDROID_SDK_ROOT` 指向 SDK。模拟器未预装；请参阅<.localized_link href="/guides/features/runners/android-emulators">Android 模拟器</.localized_link>.
- **区域设置。** `LANG` 和 `LC_ALL` 为 `C.UTF-8`，且 `DEBIAN_FRONTEND` 为 `noninteractive`，因此 `sudo apt-get install` 不会提示。

### 不包含 {#linux-not-included}

Linux 镜像涵盖基础构建环境，而非 GitHub 预装的所有语言工具链。请使用常规 setup action（`actions/setup-java`, `actions/setup-node`, `actions/setup-go`, `ruby/setup-ruby`）、mise 或 `apt-get` 安装作业所需内容:

- **其他语言运行时** 例如其他 Java 版本、Node.js、Go、Ruby、.NET 和 Rust
- **Android NDK。** 使用 `"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" "ndk;<version>"` 安装所需版本. `ANDROID_NDK_HOME` 保持未设置状态，以便在构建失败时明确报错，而不是指向不存在的 NDK。
- **浏览器** 以及 `kubectl`、Helm 和 `gh` 之外的云端 CLI.

若要在多个作业之间保留工具链，而不是每次都重新安装，请将其放入<.localized_link href="/guides/features/runners/cache-volumes">缓存卷</.localized_link>.

## 镜像更新 {#image-updates}

当 Apple 发布正式版或测试版 Xcode、更新 CI 代理，或我们调整镜像本身时，镜像会重新构建。作业始终在完整且经过测试的镜像上运行：新镜像会逐步推送到集群，且在作业运行期间不会发生任何更改。

如果工作流依赖的工具缺失， [请联系我们](mailto:contact@tuist.dev) 或在 [Discord 社区](https://discord.gg/VDX5Tq8x99).
