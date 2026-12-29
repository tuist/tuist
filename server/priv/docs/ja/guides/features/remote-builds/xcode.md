---
{
  "title": "Xcode",
  "titleTemplate": ":title · リモートビルド · 機能 · ガイド · Tuist",
  "description": "LinuxまたはMacからtuist xcodebuild --remoteを使用してTuistのmacOSランナーでAppleプロジェクトをビルド・テストし、アプリをPreviewとして取得してクラウドシミュレーターで実行できます。"
}
---
# Xcodeのリモートビルド {#xcode-remote-builds}

`tuist xcodebuild build --remote`は、アカウントのTuist macOSランナーのいずれかでXcodeスキームをビルドし、`tuist xcodebuild test --remote`はそこでテストを実行します。未コミットの変更を含め、チェックアウトをそのまま送信するため、事前にプッシュする必要はありません。コマンドはビルドログをターミナルにストリーミングします。スキームがアプリをビルドすると、そのアプリはプライベートなPreviewとして共有され、クラウドシミュレーターにインストールできます。

リモートビルドにはMacが不要なため、以下の環境から実行できます。

- **Linuxマシンとクラウドエージェント** Linuxコンテナ内のエージェントが、Macを所有することなく、コードを変更し、iOSアプリをビルドしてシミュレーターで試すことができます。
- **Mac** 自身のマシンに必要なXcodeバージョンがない場合やリソースが不足している場合にランナーでビルドするか、マシンを他の作業のために空けておけます。

## 必要条件 {#requirements}

- アカウントに少なくとも1つのmacOSランナープロファイルが設定された<.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>。
- GitHubリポジトリに接続されたTuistプロジェクト。フルハンドルは`tuist.toml`の`project`または`Tuist.swift`の`fullHandle`から読み取られます。.
- LinuxまたはmacOS上のリポジトリのGitチェックアウト。
- プロジェクトにアクセスできるアカウント管理者、または`account:remote_builds:write`あるいは`account:runners:write`スコープを持つアカウントトークン。接続されたAmpワークスペースおよびClaude Code環境の<.localized_link href="/guides/features/remote-builds#agents">エージェント</.localized_link>はこれを持っています。アカウントのすべてのメンバーは、リモートビルドのジョブとログを閲覧できます。

## クイックスタート {#quick-start}

リポジトリのルートから、アプリのスキームをビルドします。

```bash
tuist xcodebuild build -scheme App --remote
```

`--remote`はLinuxではデフォルトであり、Macでは必須です（指定しないと`tuist xcodebuild`はローカルでビルドします）。リポジトリに複数のワークスペースやプロジェクトが含まれる場合は、コマンドを実行する場所からの相対パスで`-workspace`または`-project`を渡します。

```bash
tuist xcodebuild build -workspace ios/App.xcworkspace -scheme App --remote
```

コマンドはコミットと変更をアップロードしてジョブをキューに追加し、実行中にジョブのログを出力して、Previewとジョブへのリンクを表示して終了します。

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

`tuist simulator install <simulator> --preview <id>`を使用して、Previewをクラウドシミュレーターにインストールします。ジョブが失敗するとコマンドは0以外のステータスで終了し、コンパイラエラーはローカルチェックアウト内のファイルを指し示します。

テストも同様に実行します。

```bash
tuist xcodebuild test -scheme AppTests --remote
tuist xcodebuild test -scheme AppTests --remote -only-testing AppTests/LoginTests
```

`-destination`を指定しない場合、テストはランナーのXcodeで利用可能な最初のiPhoneシミュレーターで実行されます。結果は<.localized_link href="/guides/features/test-insights">Test Insights</.localized_link>に表示され、コマンドはテスト実行へのリンクを出力します。

## ランナーで実行される処理 {#what-runs}

各リモートビルドは、新規のmacOSランナー上でジョブとして実行されます。

1. **チェックアウト。** ジョブは、あなたのチェックアウトがあるコミットを、CIがリポジトリをチェックアウトするパスにチェックアウトし、未追跡ファイルを含む未コミットの変更を適用します。ランナーはリポジトリをクローンしません。CLIがコミット自体をアップロードするため、プライベートリポジトリやローカルマシンにのみ存在するコミットでもビルドが機能します。
2. **キャッシュ。** ジョブはリポジトリのXcodeコンパイルキャッシュとTuistモジュールキャッシュ、および [指定したキャッシュボリューム](#ci-caches)をアタッチします。変更がレビューされていないため、これらを読み取りはしますが保存はしません。
3. **セットアップ。** まず [prepareスクリプト](#prepare)、ワークスペースまたはプロジェクトのディレクトリに`Tuist.swift`がある場合は`tuist install`と`tuist generate`を, 、`Project.swift`、または`Workspace.swift`. `tuist`は、リポジトリがmiseでピン留めしているバージョン、またはピン留めしていない場合はランナー自身のバージョンです。
4. **ビルド。** スキーム、`-configuration`を渡さない場合は`Debug`構成、およびビルド用の汎用iOS Simulatorデスティネーションを指定して`tuist xcodebuild`を実行します。
5. **Preview。** ビルドによってiOSシミュレーターアプリが生成されると、そのアプリはPreviewとして共有されます。このPreviewは非公開であり、通知は送信されません。

ジョブは最大60分間実行できます。アップロードされたソースは、ビルドから約1日後に削除されます。

## フォロー、デタッチ、キャンセル {#jobs}

ジョブのフォロー中にキャンセルするにはCtrl-Cを押します。ジョブをキューに登録してすぐに戻るには、`--detach`を渡します。:

```bash
tuist xcodebuild build -scheme App --remote --detach
```

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076

Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076
Terminal   tuist runner job logs 4000000000000076 --follow
```

その後、任意のマシンから<.localized_link href="/guides/features/remote-builds#jobs">`tuist runner job`コマンド</.localized_link>を使用して、フォローまたは停止できます。.

## エージェントからリモートビルドを利用する {#agents}

次のようなプロンプトをコーディングエージェントに与えて、アプリをビルドし、シミュレーターで表示させます。

```text
Build the iOS app with `tuist xcodebuild build -scheme App --remote`
from the repository root. It prints a Preview ID when the build succeeds.
Create a simulator with `tuist simulator create --preview <id>`, launch
the app with `tuist simulator launch`, and take a screenshot with
`tuist simulator screenshot`. If the build fails, fix the error it
points to and build again. You're done when you've shown me a
screenshot of the app and deleted the simulator.
```

## 設定 {#configuration}

リモートビルドは設定なしで動作します。リポジトリのルートにある`tuist.toml`で、Xcodeバージョンの選択、ランナーの準備、CIキャッシュのアタッチが可能です。CLIはこのファイルをビルドと一緒に送信するため、コミット前の変更が適用されます。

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

| キー | 説明 |
| --- | --- |
| `[sandbox.macos] xcode` | Xcodeのバージョン。例: `"26.3"` |
| `[sandbox.macos] os` | macOSのリリース。例: `"macos-26"` |
| `[remote.macos] prepare` | スクリプト [ランナーを準備する](#prepare) |
| `[[remote.macos.caches]]` | [CIキャッシュ](#ci-caches) アタッチする |

ビルドは、アカウントの最初のmacOSランナープロファイル上で、名前によって指定されたピン留めされたXcodeおよびmacOSリリースで実行されます。ファイルでどちらもピン留めされていない場合は、最初のプロファイルで実行されます。`prepare`のデフォルトは`[sandbox.macos] boot`であり、これは<.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link>の準備も行います。.

### ランナーの準備 {#prepare}

prepareスクリプトは、XcodeとTuist以外にビルドに必要なもの（リポジトリのmiseツール、Ruby gems、CocoaPods、コードジェネレーターなど）をインストールします。これはキャッシュがアタッチされた後に、`PATH`にmiseのシムがある状態で実行されるため、`mise install`でインストールされるツールもその後のステップで実行されます。

```bash
#!/bin/bash
set -euo pipefail
mise install
bundle install
bundle exec pod install
```

リポジトリのルートからの相対パスを指定し、実行可能にします（`chmod +x`）。スクリプトが失敗すると、ビルドも失敗します。

### CIキャッシュの再利用 {#ci-caches}

XcodeのコンパイルキャッシュとTuistのモジュールキャッシュは常にアタッチされます。CIがTuist Runnersに保持している他のキャッシュを再利用するには、CIの<.localized_link href="/guides/features/runners/cache-volumes">キャッシュボリューム</.localized_link>ステップで使用しているのと同じキーと、それぞれが保持するパスをリストアップします。キャッシュは最大16個、各パスは最大8個までです。パスはリポジトリのルートからの相対パス、または`~/`で始まります。キーはTuist自身のキャッシュが使用する`tuist-`で始まることはできません。`size`には`"20gb"`や`"500mb"`などの値を指定します。.

CIが<.localized_link href="/guides/features/projects/best-practices">`tuist/install`</.localized_link>で依存関係をインストールする場合、使用するキーと、パスとしてのパッケージの`.build`ディレクトリをリストアップすると、リモートビルドはCIと同じようにそこからパッケージをインストールします。キーは`install-v1-<job>`で、パッケージのディレクトリがリポジトリのルートでない場合はそれに続き、ステップで`cache-key`が設定されていない限りその形式になります。:

```toml
[[remote.macos.caches]]
key = "install-v1-build"
paths = [".build"]
```

リモートビルドはキャッシュボリュームを読み取るだけで保存することはないため、リポジトリのブランチやプルリクエストに対するCIのビルドによってのみウォームアップされます。キャッシュの問題でビルドが失敗することはありません。ジョブは警告をログに記録し、キャッシュなしでビルドを実行します。

> [!NOTE]
> macOS 27のランナーはまだキャッシュボリュームをアタッチしないため、そこでのビルドはキャッシュなしで開始されます。これらを使用するには、`[sandbox.macos]`でmacOS 26で実行されるXcodeをピン留めしてください。

### ビルドシークレット {#secrets}

プライベートなSwiftパッケージとCocoaPodsリポジトリには認証情報が必要です。アカウントの<.localized_link href="/guides/features/remote-builds#secrets">シークレット</.localized_link>として保存し、プロジェクトのリモートビルドで利用できるようにします。ビルドはこれらを環境変数として受け取り、prepareスクリプトで読み取ることができます。たとえば、Gitにプライベートパッケージへのアクセス権を付与する際などに使用します:

```bash
git config --global url."https://x-access-token:${GITHUB_TOKEN}@github.com/".insteadOf "https://github.com/"
```

## コマンドリファレンス {#reference}

```bash
tuist xcodebuild build|test -scheme <scheme> [xcodebuild options] \
  [--remote] [--detach] [--no-preview] [--path <directory>]
```

| オプション | 説明 |
| --- | --- |
| `-scheme` | ビルドまたはテストするスキーマ。必須。 |
| `-workspace`, `-project` | カレントディレクトリからの相対パスで指定するワークスペースまたはプロジェクト。 |
| `-configuration` | ビルド設定。デフォルトは`Debug`. |
| `-destination` | 宛先。デフォルトはiOS Simulator。 |
| `-only-testing` | 実行するテスト。繰り返し指定可能。テスト専用。 |
| `--remote` | Tuistランナーでビルド。Linuxでのデフォルト。 |
| `--detach` | ジョブをキューに登録し、フォローせずに戻ります。 |
| `--no-preview` | アプリをプレビューとして共有しない。 |
| `--path` | `tuist.toml`があるディレクトリ。デフォルトはカレントディレクトリ。 |

ビルドのデフォルトは`generic/platform=iOS Simulator`、テストは利用可能な最初のiPhone Simulatorです。他の`xcodebuild`オプションはまだサポートされていないため、コマンドはそれらを指定したエラーで停止します。
