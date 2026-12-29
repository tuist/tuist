---
{
  "title": "映像檔",
  "titleTemplate": ":title · Runners · 功能 · 指南 · Tuist",
  "description": "Tuist Runners 預先安裝內容：配備 Xcode、模擬器及 Metal 工具鏈嘅 macOS 映像檔，以及配備 Docker 及 Android SDK 嘅 Ubuntu 映像檔。"
}
---
# 映像檔 {#images}

每個 Tuist Runners 作業都喺從執行器映像檔啟動嘅全新虛擬機器中開始。你嘅 <.localized_link href="/guides/features/runners/profiles">設定檔</.localized_link> 會選擇映像檔：包括平台、macOS 上嘅 Xcode 版本，以及 Linux 上嘅 Ubuntu 版本。作業結束時虛擬機器會被丟棄，因此作業安裝嘅任何內容喺下一個作業中都會消失。

映像檔喺對工作流程重要嘅方面跟隨 GitHub 託管嘅執行器：相同嘅使用者、主目錄同工作區路徑、`ImageOS`、無密碼 `sudo`，以及大部分 iOS、macOS 同 Linux 工作流程預期嘅工具。佢哋刻意設計得比 GitHub 嘅細，因此以下列出咗每個平台嘅差異。

## 選擇映像檔 {#choosing-an-image}

- **Xcode、Apple SDK 或模擬器：** 鎖定至你專案建置所用 Xcode 版本嘅 macOS 設定檔。
- **Docker、Android 建置同模擬器，或其他 Linux 工具：** Ubuntu 24.04 上嘅 Linux 設定檔。
- **尚未支援 Ubuntu 24.04 嘅相依套件：** Ubuntu 22.04 上嘅 Linux 設定檔。
- **預先安裝你專屬嘅 Linux 工具鏈：** 喺<.localized_link href="/guides/features/runners/custom-images">自訂映像</.localized_link>上使用 Linux profile（早期存取）。

喺 macOS 上，你選擇嘅係 Xcode 版本，而唔係映像檔：每個 Xcode 版本都有自己嘅映像檔，鎖定至 `26.4.1` 嘅設定檔永遠會喺使用 Xcode 26.4.1 建置嘅映像檔上執行。若要執行兩個 Xcode 版本，請為每個版本建立一個設定檔。

## macOS {#macos}

macOS 執行器係運行以下系統嘅 Apple Silicon (arm64) 虛擬機器： **macOS 26 Tahoe** 或 **macOS 27 Golden Gate**, 取決於設定檔嘅 **作業系統** 名稱。新設定檔（包括每個新帳戶獲得嘅 `macos` 設定檔）預設使用 Golden Gate。喺可以選擇之前建立嘅設定檔會喺 Tahoe 上執行。每個 Xcode 都係針對每個 macOS 版本獨立建置，因此設定檔可選擇嘅 Xcode 版本取決於其作業系統。執行器嘅名稱包含確實嘅 macOS 版本，例如 `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-…`，並出現喺作業嘅 **設定作業** 步驟。

### Xcode {#xcode}

每個映像檔包含 **剛好一個 Xcode**, ，並透過 `xcode-select` 選取，因此 `xcodebuild` 同 `xcrun` 無需設定步驟即可使用佢。呢個係同 GitHub 託管映像檔嘅主要區別，後者會提供多個 Xcode 版本以便喺作業時切換。可用版本：

{{runner_macos_xcode_versions}}

每個 macOS 版本都提供以下 Xcode 版本。<.localized_link href="/guides/features/sandboxes#xcode">macOS 沙盒</.localized_link>提供相同嘅映像，預設設定亦都一樣：

{{runner_macos_releases_table}}

- **路徑。** Xcode 位於 `/Applications/Xcode_<version>.app`。對於包含修補程式元件嘅版本，`/Applications/Xcode_<major>.<minor>.app` 會指向同一個套件，因此 `Xcode_26.4.app` 會解析為 `Xcode_26.4.1.app`。硬編碼 GitHub 樣式路徑或使用該路徑呼叫 `xcode-select -s` 嘅工作流程仍可正常運作。
- **模擬器。** 隨該 Xcode 提供嘅 iOS、tvOS、watchOS 同 visionOS 模擬器執行時間已下載至映像檔中，因此首次執行 `xcodebuild test` 時無需下載佢哋。
- **Metal 工具鏈。** 由 Xcode 26 開始，Metal 編譯器唔再隨 Xcode 內建，需要另外下載。每個映像檔都包含與其 Xcode 匹配嘅 Metal 工具鏈，並安裝喺作業執行嘅使用者下，因此 `xcrun metal` 同包含 `.metal` 原始碼嘅專案無需執行 `xcodebuild -downloadComponent MetalToolchain` 即可建置.
- **Beta 版同發佈候選版** 預先發佈設定（例如 `27.3-rc`）會追蹤該版本最新嘅 Beta 版或發佈候選版。當 Apple 推出新版本時，映像檔會重新建構，設定亦會自動切換至新版本，你無需作出任何更改。每個版本同時只提供一個預先發佈版本：當發佈候選版推出後，對應 Beta 版嘅設定就會切換至發佈候選版。

### 預先啟動嘅模擬器 {#pre-booted-simulators}

作業使用嘅大部分模擬器喺建置映像檔時已啟動过一次並關閉，因此喺你嘅作業中啟動模擬器可以跳過新模擬器喺首次啟動時嘅一次性設定。佢哋同其他模擬器一樣以關閉狀態啟動，除非你嘅作業啟動佢哋，否則唔會使用任何 CPU 或記憶體。你嘅作業自行建立嘅模擬器（例如使用 `xcrun simctl create`）仍會喺首次啟動時進行該設定。

{{runner_macos_prebooted_simulators}}

### 預裝軟件 {#macos-software}

- **Apple 工具：** Xcode（每個映像檔一個）、模擬器執行環境、Metal 工具鏈、`xcodes`, `xcbeautify`
- **Swift 及 iOS 工具：** SwiftLint、SwiftFormat、SwiftGen、LicensePlist、Mint、Carthage、CocoaPods、fastlane
- **裝置：** `libimobiledevice`, `ideviceinstaller`, `ios-deploy`
- **語言及執行環境：** 透過 `rbenv` 嘅 Ruby（2.7 及最新兩個 3.x 版本，最新者為預設）連同 Bundler、Node.js 24 連同 npm、Yarn 同 pnpm、Go、Java 21（Temurin，設為 `JAVA_HOME`)
- **套件及版本管理器：** Homebrew、mise
- **版本控制：** Git、Git LFS、Git Credential Manager、GitHub CLI（`gh`)
- **實用工具：** `jq`, `yq`, `curl`, `wget`, `zip`/`unzip`、CMake、GCC、AWS CLI
- **CI agent：** GitHub Actions runner、Buildkite agent、Bitrise agent 同 CLI、GitLab job executor
- **其他：** Rosetta 2、啟用 `safaridriver`

工具版本喺建立映像檔時來自 Homebrew，而映像檔會定期重新建立。要喺 runner 上查看確實版本，可以喺 step 入面印出嚟，例如 `swiftlint version` 或 `xcodebuild -version`.

### 環境 {#macos-environment}

- **用戶同路徑。** Job 以 `runner` 身分執行，home 目錄為 `/Users/runner`，工作區為 `/Users/runner/work`，同 GitHub-hosted runner 嘅路徑一樣，所以硬編碼呢啲路徑嘅 action 都可以正常運作。
- **`sudo`.** 無需密碼。VM 只屬於你嘅 job。
- **Homebrew。** prefix（`/opt/homebrew`）由 `runner` 擁有，所以 `brew install <formula>` 無需 `sudo` 都可以執行. 已設定 `HOMEBREW_NO_AUTO_UPDATE`。
- **Shell。** Step 喺 login shell 入面執行，所以 Homebrew、`rbenv` 同 Node.js 都喺 `PATH` 入面. `LANG` 為 `en_US.UTF-8`.
- **`ImageOS`** 為 `macos26`，同 GitHub-hosted runner 一樣，俾 setup action 用嚟揀選預先編譯好嘅 binary。
- **憑證。** Apple 嘅 WWDR (G3) 同 Developer ID (G2) 中繼憑證已加入系統信任儲存區，用嚟簽名同公證。
- **私隱權限。** 預先授予兩項 macOS 私隱權限，同 GitHub-hosted 映像檔一樣：透過 Apple Events 控制 Finder（`create-dmg` 同 `osascript` 需要），以及 iOS 模擬器存取麥克風（喺 UI 測試入面錄製聲音嘅 app 需要）。模擬器內部嘅權限，例如 `simctl privacy`，仍然由你嘅 job 負責。
- **磁碟。** 每個 job 開始時都有至少 100 GB 嘅可用磁碟空間。

### 不包含 {#macos-not-included}

- **Tuist CLI。** 喺 job 入面安裝佢，例如用 mise，咁你嘅專案就可以控制版本。
- **其他 Xcode 版本。** 每個 Xcode 版本使用一個 profile，而唔係用 `xcode-select`.
- **Docker。** macOS runner 冇 Docker daemon。請用 Linux profile；詳情請睇 <.localized_link href="/guides/features/runners/docker">Docker</.localized_link>.
- **GitHub 喺 macOS 內建嘅 Toolchain** 呢啲係 iOS build 好少用到嘅，例如其他 Java 版本、Android SDK、.NET、Rust、Python 版本或瀏覽器。你可以喺 step 入面用 Homebrew、mise 或 setup action 安裝。

## Linux {#linux}

Linux runner 係運行於 **Ubuntu 24.04** 或 **Ubuntu 22.04**, ，由 profile 決定。請參閱 <.localized_link href="/guides/features/runners/profiles#linux">Profiles</.localized_link> 了解如何選擇版本。

### 預裝軟件 {#linux-software}

- **Build toolchain：** `build-essential` (GCC, G++, make)、autoconf、automake、libtool、`pkg-config`、CMake、Ninja、m4、bison、flex、gettext
- **開發標頭檔：** OpenSSL、libffi、zlib、bzip2、readline、SQLite、ncurses、libxml2、libxslt、libyaml、libcurl、uuid
- **Java：** OpenJDK 21 (headless)，已設定 `JAVA_HOME` 同 `JAVA_HOME_21_X64`，同 GitHub 嘅 Ubuntu 映像一樣
- **Python：** Python 3 附有 `pip` 同 `venv`（Ubuntu 發行版嘅版本）；`pip` 會喺唔使用 `--break-system-packages` 嘅情況下安裝到系統 Python，同 GitHub 嘅 Ubuntu 映像一樣
- **容器：** 附帶 Buildx 同 Compose 嘅 Docker CLI；daemon 會同 job 一齊運行（請參閱 <.localized_link href="/guides/features/runners/docker">Docker</.localized_link>)
- **Kubernetes：** `kubectl`、Helm
- **Android：** 位於 `/usr/local/lib/android/sdk` 嘅 Android SDK，包含 command-line tools、platform-tools，以及 API 34 及以上所有 platform 同 build-tools 版本，並已接受授權
- **版本控制：** Git、Git LFS、OpenSSH client、GitHub CLI (`gh`)
- **資料庫客戶端：** PostgreSQL、MariaDB、Redis (`redis-cli`)、SQLite
- **封存工具：** `tar`, `zip`/`unzip`, `xz`, `bzip2`, `p7zip`, `zstd`
- **實用工具：** `curl`, `wget`, `jq`、ripgrep、`fd`, `tree`, `less`, `vim`、HTTPie、`netcat`, `dig`, `ip`, `ping`, `file`
- **CI agent：** GitHub Actions runner、Buildkite agent、Bitrise agent 同 CLI、GitLab job executor

### 環境 {#linux-environment}

- **用戶同路徑。** Job 會以 `runner`（UID 1000）身份運行，home 目錄為 `/home/runner`，屬於 `docker` 群組，並可使用免密碼 `sudo`.
- **`ImageOS`** 係 `ubuntu24` 或 `ubuntu22`，同 GitHub-hosted runner 一致。
- **Android。** `ANDROID_HOME` 同 `ANDROID_SDK_ROOT` 指向 SDK。模擬器未預先安裝；請參閱 <.localized_link href="/guides/features/runners/android-emulators">Android 模擬器</.localized_link>.
- **區域設定。** `LANG` 同 `LC_ALL` 設為 `C.UTF-8`，`DEBIAN_FRONTEND` 設為 `noninteractive`，所以 `sudo apt-get install` 唔會提示。

### 不包含 {#linux-not-included}

Linux 映像涵蓋基本構建需求，而非 GitHub 預先安裝的所有語言工具鏈。請使用常用嘅設定 action（`actions/setup-java`, `actions/setup-node`, `actions/setup-go`, `ruby/setup-ruby`）、mise 或 `apt-get`:

- **其他語言執行環境** 例如其他 Java 版本、Node.js、Go、Ruby、.NET 同 Rust。
- **Android NDK。** 請使用 `"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" "ndk;<version>"` 安裝所需版本. `ANDROID_NDK_HOME` 會保持未設定狀態，令構建喺缺少 NDK 時明確失敗，而唔會指向唔存在嘅 NDK。
- **瀏覽器** 以及 `kubectl`、Helm 同 `gh` 以外嘅雲端 CLI.

若果想喺工作之間保留工具鏈而唔係每次都重新安裝，請將佢放喺 <.localized_link href="/guides/features/runners/cache-volumes">快取磁碟區</.localized_link>.

## 映像更新 {#image-updates}

當 Apple 發佈新版 Xcode 或測試版、更新 CI agent，或者我哋更改映像本身時，映像都會重新構建。工作永遠喺完整且經過測試嘅映像上運行：新映像會逐步推送到集群，並且喺工作運行期間絕不會更改。

如果你嘅工作流程缺少所需工具， [請聯絡我哋](mailto:contact@tuist.dev) 或者喺 [Discord 社群](https://discord.gg/VDX5Tq8x99).
