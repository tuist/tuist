---
{
  "title": "Gradleプラグインをインストールする",
  "titleTemplate": ":title · ガイド · Tuist",
  "description": "プロジェクトへのTuist Gradleプラグインのインストールと設定方法を解説します。"
}
---
# Gradleプラグインをインストールする {#install-the-gradle-plugin}

Tuistは、Gradleプロジェクトに統合して<.localized_link href="/guides/features/cache/gradle-cache">リモートビルドキャッシュ</.localized_link>や<.localized_link href="/guides/features/build-insights/gradle">ビルドインサイト</.localized_link>などの機能を有効にするGradleプラグインを提供しています。このガイドでは、プラグインのインストールと設定手順を解説します。

このプラグインにはGradle 8.12.1以降が必要です。

## 1. Tuistを初期化する {#initialize-tuist}

Gradleプロジェクトのルートで以下のコマンドを実行します。

::: code-group

```bash [Mise]
mise x tuist@latest -- tuist init
```

```bash [Global Tuist (Homebrew)]
tuist init
```
<!-- -->
:::

このコマンドを実行すると、認証、Tuistプロジェクトの作成または選択、Gradleプロジェクトの設定生成が対話形式で進められます。

## 2. プラグインを適用する {#apply-the-plugin}

`tuist init`を実行した後、コマンドの出力に従ってTuistプラグインを`settings.gradle.kts`に追加する必要があります。

<!-- @snippet: ./_gradle-plugin-block -->

## 3. チームと継続的インテグレーションを認証する {#authenticate}

`tuist init`はローカル環境で認証を行いますが、チームメンバーや<.localized_link href="/guides/integrations/continuous-integration">継続的インテグレーション</.localized_link>環境では個別に認証が必要です。

各チームメンバーは、自身のマシンでTuistの機能にアクセスするために、以下を実行する必要があります。

```bash
tuist auth login
```

セルフホストまたはローカルのTuistサーバーを使用する場合は、`tuist.toml`で設定したものと同じベースURLを渡します。:

```bash
tuist auth login --url http://localhost:8080
tuist auth whoami --url http://localhost:8080
```

ホスト名の表記は統一してください。たとえば、`localhost`用に保存されたログイン情報は、`127.0.0.1`用に保存されたものとは別物として扱われます。.

自動ランナーの場合は、<.localized_link href="/guides/server/authentication#continuous-integration">継続的インテグレーションの認証ガイド</.localized_link>に従って、環境の認証を設定してください。

GitHub ActionsおよびCircleCI、ならびに<.localized_link href="/guides/server/authentication#bitrise">信頼ポリシー</.localized_link>と`TUIST_OIDC_ACCOUNT`を設定したBitriseでは、プラグインがCIプロバイダーの<.localized_link href="/guides/server/authentication#oidc-tokens">OpenID Connectトークン</.localized_link>を使用して独自に認証を行うため、CI側に`TUIST_TOKEN`シークレットもTuist CLIも必要ありません。GitHub ActionsとCircleCIでは、リポジトリをTuistプロジェクトに接続し、ジョブにIDトークンを付与します。GitHub Actionsの場合は`permissions: id-token: write`となります。:

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v5
        with:
          distribution: temurin
          java-version: "21"
      - run: ./gradlew build
```

`TUIST_TOKEN`も`tuist auth login`によるログイン情報も存在しない場合、プラグインはTuistへの最初のリクエストでIDトークンを交換し、結果のセッションをビルド中のメモリに保持します。このセッションがディスクに書き込まれることはありません。別のプロバイダーからのワークロードIDは、<.localized_link href="/guides/server/authentication#workload-identity-trust-policies">ワークロードID信頼ポリシー</.localized_link>で説明されているように、`TUIST_OIDC_ACCOUNT`とともに`TUIST_OIDC_TOKEN`を通じて渡すことができます。.

## 設定キャッシュとIsolated Projects {#configuration-cache-and-isolated-projects}

このプラグインはGradleの設定キャッシュおよび [Isolated Projects](https://docs.gradle.org/current/userguide/isolated_projects.html)をサポートしています。プラグインは`settings.gradle.kts`に記述し、各サブプロジェクトに個別に適用する必要はありません。

Tuistはこれらの機能を自動的に有効化しません。オプトインするには、以下を`gradle.properties`に追加します。:

```properties
org.gradle.configuration-cache=true
org.gradle.unsafe.isolated-projects=true
```

ビルドスクリプトや他のプラグインもこれらの機能をサポートしている必要があります。設定キャッシュの保存時に、Gradleが互換性の問題を報告します。

## プレビューを公開する {#publish-previews}

Androidアプリケーションモジュールの場合、プラグインは`tuistShare<Variant>`タスクを登録します。

```bash
./gradlew :app:tuistShareDebug --track nightly
```

このタスクは単一の署名済みAPKをビルドして検証し、既存のTuist認証を使用して公開します。タスクの呼び出しがオプトインとなります。通常の`assemble`, `build`、およびテストタスクではプレビューは公開されません。CLIでのアップロードステップは不要です。対象条件、キャッシュの再生、および失敗時の動作については、<.localized_link href="/guides/features/previews/gradle">Gradleプレビュー</.localized_link>を参照してください。

## 設定リファレンス {#configuration-reference}

`settings.gradle.kts`の`tuist`拡張ブロックでは、以下のオプションが利用可能です。:

| オプション | 型 | デフォルト | 説明 |
| --- | --- | --- | --- |
| `project` | `String?` | `null`（任意） | `account/project`形式のプロジェクト識別子。設定されていない場合、プラグインは`tuist.toml`から読み取ります。. |
| `url` | `String?` | `null` | TuistサーバーのベースURL。設定されていない場合、デフォルトは`"https://tuist.dev"`または`tuist.toml`で定義された値になります。. |
| `uploadInBackground` | `Boolean?` | `null` | ビルドおよびテストインサイトをバックグラウンドでアップロードするかどうか。`null`（デフォルト）の場合、ローカルビルドではバックグラウンドで、継続的インテグレーションランナーではフォアグラウンドでアップロードが実行されます。 |
| `stressNewTests.mode` | `String?` | `null` | `"report"`または`"enforce"`。ビルドで追加されたテストケースを再実行し、不安定なテストとしてフラグを立てます。<.localized_link href="/guides/features/test-insights/flaky-tests/gradle#stress-testing-new-tests">新しいテストのストレステスト</.localized_link>を参照してください。未設定の場合は無効になります。 |
| `coverage.enabled` | `Boolean?` | `null` | JaCoCoでテストカバレッジを測定し、各テスト実行時にアップロードします。未設定の場合は無効になります。`TUIST_TEST_COVERAGE`環境変数でオーバーライドされます。<.localized_link href="/guides/features/test-code-coverage/gradle">Gradleコードカバレッジ</.localized_link>を参照してください。. |

`http://` URLを使用するローカルサーバーでは、安全でないプロトコルの許可をそのローカル設定内でのみ有効にしてください:

```kotlin
tuist {
    buildCache {
        allowInsecureProtocol = true
    }
}
```

ホスト型のサーバーやその他の `https://` サーバーに対しては、`allowInsecureProtocol` を有効にしないでください。

> [!NOTE]
> **Tuist.toml**
>
> `project`（およびオプションで `url`）の設定は、プロジェクトルートに配置する `tuist.toml` ファイルで行うことを推奨します。これにより、Tuist CLIとGradleプラグイン間で設定を共有できます。必要に応じて、`settings.gradle.kts` でこれらの値をオーバーライドすることも可能です。

```toml
project = "account/project"
url = "https://tuist.dev"
```

## HTTPプロキシ {#http-proxy}

ネットワークがHTTPプロキシ経由で送信トラフィックをルーティングする場合は、<.localized_link href="/guides/integrations/http-proxy">HTTPプロキシガイド</.localized_link>を参照してください。.

## 次のステップ {#next-steps}

プラグインのインストールと設定が完了したら、以下の機能を有効にできます:

- チームやCIランナー間でビルド成果物を共有する<.localized_link href="/guides/features/cache/gradle-cache">リモートビルドキャッシュ</.localized_link>
- Tuistダッシュボードでタスクの実行時間とキャッシュの動作を追跡する<.localized_link href="/guides/features/build-insights/gradle">ビルドインサイト</.localized_link>
- テストのパフォーマンスを追跡し、不安定なテストを検出する<.localized_link href="/guides/features/test-insights/gradle">テストインサイト</.localized_link>
- 不安定なテストを自動的に検出、追跡、隔離する<.localized_link href="/guides/features/test-insights/flaky-tests">不安定なテスト</.localized_link>
- コミット、プロジェクト、ファイルごとにテストのカバレッジを追跡する<.localized_link href="/guides/features/test-code-coverage/gradle">コードカバレッジ</.localized_link>
