---
{
  "title": "イメージ",
  "titleTemplate": ":title · Runners · Features · Guides · Tuist",
  "description": "Tuist Runnersにプリインストールされているもの: Xcode、シミュレーター、Metalツールチェーンを備えたmacOSイメージと、DockerおよびAndroid SDKを備えたUbuntuイメージ。"
}
---
# イメージ {#images}

Tuist Runnersのジョブはすべて、ランナーイメージから起動された新規の仮想マシンで開始されます。<.localized_link href="/guides/features/runners/profiles">プロファイル</.localized_link>で、プラットフォーム、macOSのXcodeバージョン、LinuxのUbuntuリリースなどのイメージを選択します。仮想マシンはジョブ終了時に破棄されるため、ジョブ中にインストールした内容は次のジョブには引き継がれません。

これらのイメージは、ワークフローに影響する点においてGitHub-hosted runnersに準拠しています。ユーザー、ホーム、ワークスペースのパス、`ImageOS`、パスワード不要の`sudo`、そしてiOS、macOS、Linuxのほとんどのワークフローで想定されるツールが同じです。GitHubのものより意図的に小さく構成されているため、プラットフォームごとの差異を以下に示します。

## イメージの選択 {#choosing-an-image}

- **Xcode、Apple SDK、またはシミュレーター:** プロジェクトのビルドに使用するXcodeバージョンに固定したmacOSプロファイル。
- **Docker、Androidのビルドとエミュレーター、またはその他のLinuxツール:** Ubuntu 24.04上のLinuxプロファイル。
- **まだUbuntu 24.04に対応していない依存関係がある場合:** Ubuntu 22.04上のLinuxプロファイル。
- **独自のLinuxツールチェーンをプリインストール:** <.localized_link href="/guides/features/runners/custom-images">カスタムイメージ</.localized_link>上のLinuxプロファイル（アーリーアクセス）。

macOSでは、イメージではなくXcodeを選択します。各Xcodeバージョンは独自のイメージを持ち、`26.4.1`に固定されたプロファイルは常にXcode 26.4.1でビルドされたイメージ上で実行されます。2つのXcodeバージョンを実行するには、それぞれ用のプロファイルを作成します。

## macOS {#macos}

macOSランナーは、Appleシリコン（arm64）の仮想マシンであり、 **macOS 26 Tahoe** または **macOS 27 Golden Gate**, を実行します。プロファイルの **オペレーティングシステム** の名前に応じて選択されます。新規アカウントに付与される`macos`プロファイルを含む新しいプロファイルは、デフォルトでGolden Gateです。選択肢が存在する前に作成されたプロファイルはTahoeで実行されます。各Xcodeは各macOSリリース用に個別にビルドされるため、プロファイルが選択できるXcodeバージョンはオペレーティングシステムに依存します。ランナー名には正確なmacOSバージョンが含まれており（例: `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-…`）、ジョブの **Xcode** 各イメージには

### 正確に1つのXcode {#xcode}

各イメージには **正確に1つのXcodeが含まれており、**, `xcode-select`で選択されるため、`xcodebuild`や`xcrun`はセットアップなしで使用できます。これは、ジョブ実行時に複数のXcodeバージョンを切り替えて使用できるGitHubホストのイメージとの主な違いです。利用可能なバージョン:

{{runner_macos_xcode_versions}}

各macOSリリースで提供されるXcodeバージョンは以下の通りです。<.localized_link href="/guides/features/sandboxes#xcode">macOSサンドボックス</.localized_link>でも、同じイメージとデフォルト設定が利用できます：

{{runner_macos_releases_table}}

- **シミュレーター。** Xcodeは`/Applications/Xcode_<version>.app`にあります。パッチコンポーネントを含むバージョンの場合、`/Applications/Xcode_<major>.<minor>.app`は同じバンドルを指すため、`Xcode_26.4.app`は`Xcode_26.4.1.app`に解決されます。GitHubスタイルのパスをハードコードしたり、`xcode-select -s`を呼び出したりするワークフローも引き続き動作します。
- **Metalツールチェーン。** そのXcodeに付属するiOS、tvOS、watchOS、およびvisionOSシミュレータランタイムはイメージにダウンロードされているため、最初の`xcodebuild test`でそれらをフェッチする必要はありません。
- **ベータ版。** Xcode 26以降、MetalコンパイラはXcodeにバンドルされなくなったため、個別にダウンロードする必要があります。各イメージには、そのXcodeに対応するMetalツールチェーンが含まれており、ジョブが実行されるユーザー用にインストールされているため、`xcrun metal`や`.metal`ソースを含むプロジェクトは、`xcodebuild -downloadComponent MetalToolchain`を実行せずにビルドできます。.
- **ベータ版とリリース候補版** プレリリースプロファイル（例: `27.3-rc`）は、対象リリースの最新のベータ版またはリリース候補版を追跡します。Appleが新しいバージョンをリリースすると、イメージが再ビルドされ、プロファイルはユーザー側での設定変更なしに自動的に移行されます。各リリースでは同時に1つのプレリリースのみが提供されます。リリース候補版が公開されると、ベータ版のプロファイルはリリース候補版へと移行します。

### プリブートされたシミュレータ {#pre-booted-simulators}

ジョブで最も使用されるシミュレータは、イメージのビルド時に一度ブートされてシャットダウンされているため、ジョブ内でシミュレータをブートすると、新しいシミュレータが初回ブート時に行う一度限りのセットアップをスキップできます。これらは他のすべてのシミュレータと同様にシャットダウンされた状態で開始され、ジョブでブートしない限りCPUやメモリを使用しません。ジョブ自身で作成するシミュレータ（例: `xcrun simctl create`を使用）は、初回ブート時に引き続きそのセットアップを行います。

{{runner_macos_prebooted_simulators}}

### プリインストールソフトウェア {#macos-software}

- **Appleツール:** Xcode（各イメージに1つ）、Simulator ランタイム、Metal ツールチェーン、`xcodes`, `xcbeautify`
- **Swift および iOS ツール:** SwiftLint, SwiftFormat, SwiftGen, LicensePlist, Mint, Carthage, CocoaPods, fastlane
- **デバイス:** `libimobiledevice`, `ideviceinstaller`, `ios-deploy`
- **言語とランタイム:** `rbenv` を介した Ruby（2.7 および最新の2つの 3.x リリース、最新がデフォルト）と Bundler、npm、Yarn、pnpm を含む Node.js 24、Go、Java 21（Temurin、`JAVA_HOME` として設定)
- **パッケージおよびバージョンマネージャー:** Homebrew, mise
- **バージョン管理:** Git, Git LFS, Git Credential Manager, GitHub CLI（`gh`)
- **ユーティリティ:** `jq`, `yq`, `curl`, `wget`, `zip`/`unzip`, CMake, GCC, AWS CLI
- **CIエージェント:** GitHub Actionsランナー、Buildkiteエージェント、BitriseエージェントおよびCLI、GitLabジョブエグゼキューター
- **その他:** Rosetta 2, `safaridriver` 有効

ツールのバージョンはイメージのビルド時に Homebrew から取得され、イメージは定期的に再ビルドされます。ランナー上の正確なバージョンを確認するには、ステップ内で出力します。たとえば `swiftlint version` や `xcodebuild -version` などです。.

### 環境 {#macos-environment}

- **ユーザーとパス。** ジョブは `runner` として実行され、ホームは `/Users/runner`、ワークスペースは `/Users/runner/work` です。これは GitHub ホストランナーと同じパスであるため、それらをハードコードしているアクションも正常に動作します。
- **`sudo`.** パスワードなし。VM はジョブ専用のものです。
- **Homebrew** プレフィックス（`/opt/homebrew`）は `runner` が所有しているため、`brew install <formula>` は `sudo` なしで動作します。. `HOMEBREW_NO_AUTO_UPDATE` が設定されています。
- **シェル** ステップはログインシェルで実行されるため、Homebrew、`rbenv`、Node.js が `PATH` に含まれています。. `LANG` は `en_US.UTF-8` です。.
- **`ImageOS`** GitHub ホストランナーと同様に `macos26` であり、これを使用して事前ビルド済みバイナリを選択するセットアップアクションに対応しています。
- **証明書** Apple の WWDR (G3) および Developer ID (G2) 中間証明書は、署名と公証のためにシステム信頼ストアに格納されています。
- **プライバシー権限** GitHub ホストイメージと同様に、2 つの macOS プライバシー承認が事前に付与されています。`create-dmg` と `osascript` に必要な Apple Events を介した Finder のスクリプティング、および UI テストで音声を録音するアプリに必要な iOS Simulator のマイクへのアクセスです。Simulator 内の `simctl privacy` などの権限は、ジョブの責任範囲となります。
- **ディスク** 各ジョブは少なくとも 100 GB の空きディスク領域で開始されます。

### 含まれないもの {#macos-not-included}

- **Tuist CLI** ジョブ内でインストールします。たとえば mise を使用することで、プロジェクトがバージョンを管理できます。
- **その他の Xcode バージョン** `xcode-select` の代わりに Xcode バージョンごとのプロファイルを使用してください。.
- **Docker** macOSランナーにはDockerデーモンがありません。Linuxプロファイルを使用してください。詳細は<.localized_link href="/guides/features/runners/docker">Docker</.localized_link>を参照してください。.
- **GitHubがmacOSにバンドルしているツールチェーン** iOSビルドではほとんど必要とされない、他のJavaバージョン、Android SDK、.NET、Rust、Pythonのバージョン、ブラウザなどです。これらは、ステップ内でHomebrew、mise、またはsetupアクションを使用してインストールしてください。

## Linux {#linux}

Linuxランナーは、x86_64 (amd64)仮想マシンであり、 **Ubuntu 24.04** または **Ubuntu 22.04**, がプロファイルによって選択されます。リリースの選択方法については、<.localized_link href="/guides/features/runners/profiles#linux">プロファイル</.localized_link>を参照してください。

### プリインストールソフトウェア {#linux-software}

- **ビルドツールチェーン:** `build-essential` (GCC, G++, make)、autoconf、automake、libtool、`pkg-config`、CMake、Ninja、m4、bison、flex、gettext
- **開発用ヘッダー:** OpenSSL、libffi、zlib、bzip2、readline、SQLite、ncurses、libxml2、libxslt、libyaml、libcurl、uuid
- **Java:** OpenJDK 21 (headless)。`JAVA_HOME` と `JAVA_HOME_21_X64` が設定されており、GitHub の Ubuntu イメージと同じ環境です。
- **Python:** Python 3（`pip` および `venv` 付き、Ubuntu リリースのバージョン）。`pip` は GitHub の Ubuntu イメージと同様、`--break-system-packages` なしでシステム Python にインストールされます。
- **コンテナ:** BuildxおよびComposeを備えたDocker CLI。デーモンはジョブと並行して実行されます (<.localized_link href="/guides/features/runners/docker">Docker</.localized_link>)
- **Kubernetes:** `kubectl`、Helm
- **Android:** `/usr/local/lib/android/sdk`に配置されたAndroid SDK。コマンドラインツール、platform-tools、およびAPI 34以降のすべてのplatformおよびbuild-toolsリリースが含まれ、ライセンスは承認済みです。
- **バージョン管理:** Git、Git LFS、OpenSSHクライアント、GitHub CLI (`gh`)
- **データベースクライアント:** PostgreSQL、MariaDB、Redis (`redis-cli`)、SQLite
- **アーカイブ:** `tar`, `zip`/`unzip`, `xz`, `bzip2`, `p7zip`, `zstd`
- **ユーティリティ:** `curl`, `wget`, `jq`、ripgrep、`fd`, `tree`, `less`, `vim`、HTTPie、`netcat`, `dig`, `ip`, `ping`, `file`
- **CIエージェント:** GitHub Actionsランナー、Buildkiteエージェント、BitriseエージェントおよびCLI、GitLabジョブエグゼキューター

### 環境 {#linux-environment}

- **ユーザーとパス。** ジョブは`runner` (UID 1000)として実行され、ホームは`/home/runner`、`docker`グループに所属し、パスワードなしで`sudo`を使用できます。.
- **`ImageOS`** OSバージョンは`ubuntu24`または`ubuntu22`であり、GitHubホストランナーと一致します。
- **Android。** `ANDROID_HOME` および `ANDROID_SDK_ROOT` は SDK を指しています。エミュレーターはプリインストールされていないため、<.localized_link href="/guides/features/runners/android-emulators">Android エミュレーター</.localized_link>を参照してください。.
- **ロケール。** `LANG`と`LC_ALL`は`C.UTF-8`に、`DEBIAN_FRONTEND`は`noninteractive`に設定されているため、`sudo apt-get install`はプロンプトを表示しません。

### 含まれないもの {#linux-not-included}

Linuxイメージは、GitHubがプリインストールするすべての言語ツールチェーンではなく、ビルドの基本的な環境を提供します。ジョブに必要なものは、通常のセットアップアクション（`actions/setup-java`, `actions/setup-node`, `actions/setup-go`, `ruby/setup-ruby`）、mise、または`apt-get`でインストールしてください。:

- **その他の言語ランタイム** その他の Java バージョン、Node.js、Go、Ruby、.NET、Rust など。
- **Android NDK。** 必要なバージョンは `"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" "ndk;<version>"` でインストールしてください。. `ANDROID_NDK_HOME` は未設定のままにしているため、存在しないNDKを参照するのではなく、ビルドが明確に失敗するようになっています。
- **ブラウザ** および `kubectl`、Helm、`gh` 以外のクラウドCLI.

ツールチェーンを毎回インストールするのではなく、ジョブ間で保持するには、<.localized_link href="/guides/features/runners/cache-volumes">キャッシュボリューム</.localized_link>に保存します。.

## イメージの更新 {#image-updates}

イメージは、Appleが新しいXcodeやベータ版をリリースしたとき、CIエージェントが更新されたとき、およびイメージ自体が変更されたときに再ビルドされます。ジョブは常に完全でテスト済みのイメージで実行されます。新しいイメージはフリートに徐々にロールアウトされ、ジョブの実行中に変更されることはありません。

ワークフローで必要なツールがない場合は、 [お問い合わせ](mailto:contact@tuist.dev) または [コミュニティDiscord](https://discord.gg/VDX5Tq8x99).
