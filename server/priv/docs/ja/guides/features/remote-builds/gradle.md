---
{
  "title": "Gradle",
  "titleTemplate": ":title · リモートビルド · 機能 · ガイド · Tuist",
  "description": "tuist gradle --remote を使用して、Tuist の Linux ランナーで Android プロジェクトの Gradle タスクを実行し、APK を Preview として取得します。"
}
---
# Gradle のリモートビルド {#gradle-remote-builds}

`tuist gradle <tasks> --remote` は、Android SDK を備えたアカウントの Tuist Linux ランナーのいずれかで、指定したタスクを使用してプロジェクトの Gradle ラッパーを実行します。チェックアウト状態（未コミットの変更を含む）をそのまま送信するため、事前にプッシュする必要はありません。コマンドは Gradle の出力をターミナルにストリーミングします。ビルドが APK を書き出すと、その APK は Android スマホにインストールできる非公開の Preview として共有されます。

## 要件 {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> with at least one Linux runner profile on the account.
- GitHub リポジトリに接続された Tuist プロジェクト。完全なハンドルは `tuist.toml` の `project` から読み取られます。.
- Linux または macOS 上の、Gradle ラッパー（`gradlew`）を含むリポジトリの Git チェックアウト。
- アカウント管理者、またはプロジェクトにアクセスできる `account:remote_builds:write` または `account:runners:write` スコープを持つアカウントトークン。接続された Amp ワークスペースおよび Claude Code 環境の <.localized_link href="/guides/features/remote-builds#agents">エージェント</.localized_link> はこれを持っています。

## クイックスタート {#quick-start}

Gradle ラッパーのあるディレクトリ、またはその下の任意のディレクトリから、実行するタスクを渡します。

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

すべての引数は入力したとおりにラッパーに渡されるため、テストやその他のタスクも同じように実行されます。

```bash
tuist gradle :app:testDebugUnitTest --remote
tuist gradle :app:lintDebug -Pci=true --info --remote
```

`--remote` は必須です。ローカルでビルドするには `./gradlew` を実行してください。ジョブが失敗するとコマンドは 0 以外のステータスで終了し、Gradle の出力内のパスはローカルのチェックアウトを指します。

## ランナーで実行されること {#what-runs}

1. **チェックアウト。** ジョブは現在のチェックアウトのコミットをチェックアウトし、未追跡ファイルを含む未コミットの変更を適用します。ランナーがリポジトリをクローンすることはありません。
2. **キャッシュ。** ジョブは、CI が `tuist-gradle` <.localized_link href="/guides/features/runners/cache-volumes">キャッシュボリューム</.localized_link>に保持している Gradle キャッシュとラッパー配布物、および [リストしたものを](#configuration)アタッチします。これらを読み取り、保存することはありません。プロジェクトで <.localized_link href="/guides/features/cache/gradle-cache">Tuist Gradle プラグイン</.localized_link> を適用すると、Gradle はリモートビルドキャッシュも読み取ります。
3. **JDK。** Temurin JDK 17、または指定したバージョンをインストールします。ただし、ランナーイメージにJDKが含まれており、かつバージョンを指定していない場合は除きます。Tuistは各バージョンの正確なリリースを固定し、展開前にチェックサムを検証します。
4. **セットアップ。** 準備スクリプトが存在する場合は実行します。
5. **ビルド。** コマンドを実行した場所に最も近いラッパーのディレクトリで、指定した引数を使用して `./gradlew` を実行します。Tuist Gradle プラグインを使用すると、ビルドとそのテストは <.localized_link href="/guides/features/build-insights/gradle">Build Insights</.localized_link> および <.localized_link href="/guides/features/test-insights">Test Insights</.localized_link> に表示されます。.
6. **Preview。** ビルドが `app-debug.apk` のような署名済み APK を 1 つだけ書き出した場合、その APK は通知を送信しない非公開の Preview として共有されます。テスト用や未署名の APK は対象外です。フレーバーごとなど複数の APK を書き出した場合は、Preview を取得するために 1 つのバリアントをビルドしてください。

ジョブは最大 60 分間実行できます。Android App Bundle（`.aab`）は共有されず、クラウド上の Android デバイスで Preview を実行する機能はまだ提供されていません。

## 設定 {#configuration}

リモート Gradle ビルドは設定なしで動作します。リポジトリのルートにある `tuist.toml` で、ランナープロファイルと JDK の選択、ランナーの準備、および追加の CI キャッシュのアタッチが可能です。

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

| キー | 説明 |
| --- | --- |
| `[remote.linux] profile` | ビルドに使用する Linux ランナープロファイル |
| `[remote.linux] java` | Temurin JDKのメジャーバージョン: `"8"`, `"11"`、または `"16"` から `"27"`。ランナーイメージにJDKが含まれていない場合のデフォルトは `"17"` |
| `[remote.linux] prepare` | Gradle より前に実行される、リポジトリのルートからの相対パスのスクリプト |
| `[[remote.linux.caches]]` | <.localized_link href="/guides/features/remote-builds/xcode#ci-caches">Xcode リモートビルド</.localized_link>と同様にアタッチする CI キャッシュ |

`profile`を指定しない場合、ビルドはアカウントの最初のLinuxプロファイル（名前順）で実行されます。このプロファイルはTuistのイメージ（Android SDKを含む）を使用します。`prepare`のデフォルトは`[sandbox.linux] boot`です。プロジェクトのリモートビルドで利用する可能性のある<.localized_link href="/guides/features/remote-builds#secrets">アカウントシークレット</.localized_link>は環境変数として渡されます。たとえば、プライベートMavenリポジトリの読み取りなどに使用されます。

## コマンドリファレンス {#reference}

```bash
tuist gradle <tasks and options> --remote [--detach] [--no-preview] [--path <directory>]
```

| オプション | 説明 |
| --- | --- |
| `--remote` | Tuistのランナーでビルドします。必須。 |
| `--detach` | ジョブをキューに追加し、追跡せずに戻ります。 |
| `--no-preview` | APKをPreviewとして共有しない。 |
| `--path` | `tuist.toml`とラッパーがあるディレクトリ。デフォルトは現在のディレクトリです。 |
