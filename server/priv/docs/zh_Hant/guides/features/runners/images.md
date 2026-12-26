---
{
  "title": "映像檔",
  "titleTemplate": ":title · Runners · 功能 · 指南 · Tuist",
  "description": "Tuist Runners 預先安裝的內容：包含 Xcode、模擬器與 Metal 工具鏈的 macOS 映像檔，以及包含 Docker 與 Android SDK 的 Ubuntu 映像檔。"
}
---
# 映像檔 {#images}

每個 Tuist Runners 工作都從啟動於 runner 映像檔的全新虛擬機器開始。你的<.localized_link href="/guides/features/runners/profiles">設定檔</.localized_link>會選擇映像檔：包括平台、macOS 上的 Xcode 版本，以及 Linux 上的 Ubuntu 版本。當工作結束時，虛擬機器會被捨棄，因此工作中安裝的任何內容在下一個工作都會消失。

這些映像檔在工作流程重要的部分遵循 GitHub 託管的 runner：相同的使用者、家目錄和工作區路徑、`ImageOS`、無密碼 `sudo`，以及大多數 iOS、macOS 和 Linux 工作流程預期的工具。它們刻意比 GitHub 的映像檔更小，因此各平台的差異列在下方。

## 選擇映像檔 {#choosing-an-image}

- **Xcode、Apple SDK 或模擬器：** 鎖定專案建置所用 Xcode 版本的 macOS 設定檔。
- **Docker、Android 建置與模擬器，或其他 Linux 工具：** Ubuntu 24.04 上的 Linux 設定檔。
- **尚未支援 Ubuntu 24.04 的相依性：** Ubuntu 22.04 上的 Linux 設定檔。
- **預先安裝您專屬的 Linux 工具鏈：** 在<.localized_link href="/guides/features/runners/custom-images">自訂映像檔</.localized_link>上使用 Linux 設定檔（搶先體驗）。

在 macOS 上，你選擇的是 Xcode 而非映像檔：每個 Xcode 版本都是獨立的映像檔，鎖定 `26.4.1` 的設定檔永遠會在以 Xcode 26.4.1 建置的映像檔上執行。若要執行兩個 Xcode 版本，請為每個版本建立設定檔。

## macOS {#macos}

macOS runner 是執行 **macOS 26 Tahoe** 或 **macOS 27 Golden Gate**, ，取決於設定檔的 **作業系統** 名稱。新設定檔（包括每個新帳戶取得的 `macos` 設定檔）預設為 Golden Gate。在可選擇之前建立的設定檔會在 Tahoe 上執行。每個 Xcode 都是針對每個 macOS 版本獨立建置的，因此設定檔可選擇的 Xcode 版本取決於其作業系統。runner 的名稱包含確切的 macOS 版本，例如 `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-…`，並出現在工作的 **設定工作** 步驟中。

### Xcode {#xcode}

每個映像檔包含 **恰好一個 Xcode**, ，透過 `xcode-select` 選取，因此 `xcodebuild` 和 `xcrun` 無需設定步驟即可使用它。這是與 GitHub 託管映像檔的主要區別，後者提供多個 Xcode 版本以便在工作時切換。可用版本：

{{runner_macos_xcode_versions}}

每個 macOS 版本提供以下 Xcode 版本。<.localized_link href="/guides/features/sandboxes#xcode">macOS 沙箱</.localized_link>提供相同的映像檔，並採用相同的預設值：

{{runner_macos_releases_table}}

- **路徑。** Xcode 位於 `/Applications/Xcode_<version>.app`。對於包含修補程式碼版本的版本，`/Applications/Xcode_<major>.<minor>.app` 指向相同的套件，因此 `Xcode_26.4.app` 會解析為 `Xcode_26.4.1.app`。硬編碼 GitHub 樣式路徑或使用該路徑呼叫 `xcode-select -s` 的工作流程仍可正常運作。
- **模擬器。** 隨該 Xcode 附帶的 iOS、tvOS、watchOS 和 visionOS 模擬器執行時間已下載至映像檔中，因此第一次執行 `xcodebuild test` 時無需下載它們。
- **Metal 工具鏈。** 從 Xcode 26 開始，Metal 編譯器不再與 Xcode 捆綁，必須單獨下載。每個映像檔都包含與其 Xcode 相符的 Metal 工具鏈，並安裝在執行工作的使用者環境中，因此 `xcrun metal` 以及包含 `.metal` 原始檔的專案無需執行 `xcodebuild -downloadComponent MetalToolchain` 即可建置。.
- **Beta 版與候選發布版** 預先發布設定檔（例如 `27.3-rc`）會追蹤該版本最新的 Beta 版或候選發布版。當 Apple 發布新版本時，映像檔會重新建置，設定檔也會自動移轉至新版本，你無需進行任何變更。每個版本同一時間只提供一個預先發布版本：一旦其候選發布版發布，原本使用 Beta 版的設定檔就會移轉至候選發布版。

### 預先啟動的模擬器 {#pre-booted-simulators}

工作使用的大多數模擬器在建置映像檔時都已啟動過一次並關閉，因此在工作啟動它們時，會略過新模擬器在首次啟動時的一次性設定。它們像其他模擬器一樣以關閉狀態啟動，除非你的工作啟動它們，否則不會消耗 CPU 或記憶體。如果你的工作自行建立模擬器（例如使用 `xcrun simctl create`），該模擬器在首次啟動時仍會進行該設定。

{{runner_macos_prebooted_simulators}}

### 預先安裝的軟體 {#macos-software}

- **Apple 工具：** Xcode (每個映像檔一個)、模擬器執行環境、Metal 工具鏈、`xcodes`, `xcbeautify`
- **Swift 與 iOS 工具：** SwiftLint、SwiftFormat、SwiftGen、LicensePlist、Mint、Carthage、CocoaPods、fastlane
- **裝置：** `libimobiledevice`, `ideviceinstaller`, `ios-deploy`
- **語言與執行環境：** 透過 `rbenv` 安裝的 Ruby (2.7 及最新兩個 3.x 版本，以最新版為預設) 搭配 Bundler、Node.js 24 搭配 npm、Yarn 和 pnpm、Go、Java 21 (Temurin，設為 `JAVA_HOME`))
- **套件與版本管理工具：** Homebrew、mise
- **版本控制：** Git、Git LFS、Git Credential Manager、GitHub CLI (`gh`))
- **工具程式：** `jq`, `yq`, `curl`, `wget`, `zip`/`unzip`、CMake、GCC、AWS CLI
- **CI agent：** GitHub Actions runner、Buildkite agent、Bitrise agent 和 CLI、GitLab job executor
- **其他：** Rosetta 2、已啟用 `safaridriver`

工具版本在建置映像檔時取自 Homebrew，且映像檔會定期重新建置。若要查看執行器上的確切版本，請在步驟中列印，例如 `swiftlint version` 或 `xcodebuild -version`.

### 環境 {#macos-environment}

- **使用者與路徑** 作業以 `runner` 身分執行，家目錄為 `/Users/runner`，工作區為 `/Users/runner/work`，與 GitHub 託管的執行器路徑相同，因此硬編碼這些路徑的 action 也能正常運作。
- **`sudo`.** 無需密碼。虛擬機器僅屬於你的作業。
- **Homebrew。** 前綴目錄 (`/opt/homebrew`) 由 `runner` 擁有，因此 `brew install <formula>` 無需 `sudo` 即可執行. 已設定 `HOMEBREW_NO_AUTO_UPDATE`。
- **Shell。** 步驟在登入 shell 中執行，因此 Homebrew、`rbenv` 和 Node.js 會加入 `PATH`. `LANG` 為 `en_US.UTF-8`.
- **`ImageOS`** 為 `macos26`，與 GitHub 託管的執行器相同，供依據此值挑選預先建置二進位檔的 setup action 使用。
- **憑證。** Apple 的 WWDR (G3) 與 Developer ID (G2) 中繼憑證已加入系統信任儲存區，用於簽章與公正。
- **隱私權權限。** 預先授予兩項 macOS 隱私權核准，與 GitHub 託管的映像檔相同：透過 Apple Events 撰寫 Finder 腳本 (`create-dmg` 和 `osascript` 需要)，以及 iOS 模擬器存取麥克風 (在 UI 測試中錄製音訊的 App 需要)。模擬器內部的權限 (例如 `simctl privacy`) 仍由你的作業自行負責。
- **磁碟。** 每個作業啟動時至少擁有 100 GB 的可用磁碟空間。

### 未包含 {#macos-not-included}

- **Tuist CLI。** 請在作業中安裝，例如使用 mise，讓你的專案控制版本。
- **其他 Xcode 版本。** 請為每個 Xcode 版本使用設定檔，而非使用 `xcode-select`.
- **Docker。** macOS runner 沒有 Docker daemon。請使用 Linux 設定檔；請參閱 <.localized_link href="/guides/features/runners/docker">Docker</.localized_link>.
- **GitHub 在 macOS 上內建的 Toolchain** 等 iOS 建置很少需要的工具，例如其他 Java 版本、Android SDK、.NET、Rust、Python 版本或瀏覽器。請在步驟中使用 Homebrew、mise 或 setup action 來安裝它們。

## Linux {#linux}

Linux runner 是執行於以下系統的 x86_64 (amd64) 虛擬機器： **Ubuntu 24.04** 或 **Ubuntu 22.04**, ，由設定檔決定。請參閱<.localized_link href="/guides/features/runners/profiles#linux">設定檔</.localized_link>以了解如何選擇版本。

### 預先安裝的軟體 {#linux-software}

- **建置 Toolchain：** `build-essential` (GCC, G++, make)、autoconf、automake、libtool、`pkg-config`、CMake、Ninja、m4、bison、flex、gettext
- **開發標頭檔：** OpenSSL、libffi、zlib、bzip2、readline、SQLite、ncurses、libxml2、libxslt、libyaml、libcurl、uuid
- **Java：** OpenJDK 21 (headless)，已設定 `JAVA_HOME` 和 `JAVA_HOME_21_X64`，與 GitHub 的 Ubuntu 映像相同
- **Python：** Python 3 包含 `pip` 和 `venv` (Ubuntu 發行版版本)；`pip` 會安裝至系統 Python 而不使用 `--break-system-packages`，與 GitHub 的 Ubuntu 映像相同
- **容器：** Docker CLI，包含 Buildx 和 Compose；daemon 會與 job 同時執行（請參閱 <.localized_link href="/guides/features/runners/docker">Docker</.localized_link>)
- **Kubernetes：** `kubectl`、Helm
- **Android：** 位於 `/usr/local/lib/android/sdk` 的 Android SDK，包含 command-line tools、platform-tools，以及從 API 34 開始的每個 platform 和 build-tools 版本，已接受授權條款
- **版本控制：** Git、Git LFS、OpenSSH client、GitHub CLI (`gh`)
- **資料庫用戶端：** PostgreSQL、MariaDB、Redis (`redis-cli`)、SQLite
- **封存：** `tar`, `zip`/`unzip`, `xz`, `bzip2`, `p7zip`, `zstd`
- **工具程式：** `curl`, `wget`, `jq`、ripgrep、`fd`, `tree`, `less`, `vim`、HTTPie、`netcat`, `dig`, `ip`, `ping`, `file`
- **CI agent：** GitHub Actions runner、Buildkite agent、Bitrise agent 和 CLI、GitLab job executor

### 環境 {#linux-environment}

- **使用者與路徑** Job 以 `runner` (UID 1000) 身份執行，家目錄為 `/home/runner`，屬於 `docker` 群組，並具備免密碼的 `sudo` 權限.
- **`ImageOS`** 為 `ubuntu24` 或 `ubuntu22`，與 GitHub 託管的 runner 一致。
- **Android** `ANDROID_HOME` 和 `ANDROID_SDK_ROOT` 指向 SDK。模擬器未預先安裝；請參閱<.localized_link href="/guides/features/runners/android-emulators">Android 模擬器</.localized_link>.
- **區域設定** `LANG` 和 `LC_ALL` 為 `C.UTF-8`，且 `DEBIAN_FRONTEND` 為 `noninteractive`，因此 `sudo apt-get install` 不會提示。

### 未包含 {#linux-not-included}

Linux 映像檔涵蓋建置基礎，而非 GitHub 預先安裝的每個語言工具鏈。使用常見的設定動作安裝工作所需項目 (`actions/setup-java`, `actions/setup-node`, `actions/setup-go`, `ruby/setup-ruby`)、mise 或 `apt-get`:

- **其他語言執行環境** 例如其他 Java 版本、Node.js、Go、Ruby、.NET 和 Rust。
- **Android NDK。** 使用 `"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" "ndk;<version>"` 安裝所需版本. `ANDROID_NDK_HOME` 保持未設定狀態，讓建置在找不到 NDK 時能明確失敗，而非指向不存在的 NDK。
- **瀏覽器** 以及 `kubectl`、Helm 和 `gh` 之外的雲端 CLI.

若要在工作之間保留工具鏈，而非每次都重新安裝，請將其放在<.localized_link href="/guides/features/runners/cache-volumes">快取磁碟區</.localized_link>上.

## 映像檔更新 {#image-updates}

當 Apple 發布新版 Xcode 或測試版、更新 CI 代理程式，或我們變更映像檔本身時，會重新建置映像檔。工作一律在完整且經過測試的映像檔上執行：新映像檔會逐漸推播至整個叢集，且在工作執行期間絕不會變更。

若工作流程缺少所需工具， [請聯絡我們](mailto:contact@tuist.dev) 或至 [Discord 社群](https://discord.gg/VDX5Tq8x99).
