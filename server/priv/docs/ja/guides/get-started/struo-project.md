---
{
  "title": "Struoプロジェクト",
  "titleTemplate": ":title · はじめに · ガイド · Tuist",
  "description": "StruoをTuistに接続して、キャッシュの共有、ビルドとテストのリアルタイムインサイト、テストのシャーディング、アプリケーションのプレビューを利用できます。"
}
---
# Struoプロジェクト {#struo-project}

<a id="once-project"></a>

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/struo-project
```

:::

[Struo](https://struo.run/?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) キャッシュ可能なスクリプトとビルドグラフを実行します。Tuistに接続すると、キャッシュされた成果物をマシン間で共有し、実行状況をリアルタイムで追跡し、チームが試せるアプリケーションを公開できます。既存のプロジェクトソースとビルド定義はそのまま利用できます。統合設定はリポジトリのルートに配置される `struo.star` に記述します。

## 前提条件

- [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) 以降がインストールされており、ワークスペースまたはキャッシュ可能なスクリプトが必要です。 [インストールガイド](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started)、またはmiseでバージョンを固定してください:

  ```bash
  mise use -g github:tuist/struo@4.4.0
  ```

- Tuistアカウント。Struoの統合にTuist CLIは必要ありません。

## struo.toml からのアップグレード {#upgrading-from-struo-toml}

Struo 4.4.0 では、リポジトリのルートに配置する単一の `struo.star` を使用するように `struo.toml` が置き換えられました。`struo.toml` ファイルは警告なしに無視されるため、それを含むプロジェクトは更新時に Tuist との接続を失います。更新前に、すべての `struo.toml` の設定とターゲットをルートの `struo.star` へ移動してください。詳細については [リポジトリ全体で単一の struo.star を使用](https://struo.run/changelog/2026-12-24-one-struo-star?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) サブフォルダでターゲットを宣言する方法については

## Onceからのアップグレード {#upgrading-from-once}

Struo は Once の新しい名称です。`once.toml` ファイルの設定とターゲットをリポジトリのルートに配置する単一の `struo.star` へ移動し、mise のピンを `github:tuist/once` から `github:tuist/struo` へ更新し、`once` コマンドを `struo` へ置き換えてください。スクリプトのヘッダーを `# once` から `# struo` へ、シバンを `#!/usr/bin/env -S struo exec -- bash` へ更新します。`STRUO_CACHE_PROVIDER` などの `ONCE_*` 環境変数は `STRUO_*` に変更してください。Tuist の認証情報には引き続き `TUIST_TOKEN` を使用します。.

ignoreファイルの`.once/`エントリを`.struo/`に変更します。出力は現在`.struo/out/`に保存され、共有ローカルコンテンツキャッシュは`$XDG_CACHE_HOME/struo/cas`（デフォルトでは`~/.cache/struo/cas`）を使用します。キャッシュキーとローカルストレージは新しい名前を使用するため、アップグレード後は古いキャッシュエントリが移行されるのではなく、ローカルキャッシュが空の状態（コールドスタート）になります。`struo auth login --provider tuist`で再度サインインしてください。.

リネームによりTuistの互換性エンドポイントは変更されません。リアルタイムレポートは引き続き`once.events.v1`を使用し、既存の`/api/.../once`ルートもサポートされています。詳細は [アップストリームのリネームガイド](https://struo.run/changelog/2026-11-18-once-is-now-struo?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started).

## プロジェクトの接続 {#connect-the-project}

エージェント主導のセットアップの場合は、<.localized_link href="/guides/get-started#account-and-project">MCPアカウントとプロジェクトの作成</.localized_link>に従い、`build_system: "once"`（Struoの互換性値）を指定してから、以下の手動プロバイダーバインディングを使用します。認可された`TUIST_TOKEN`またはStruoがサポートするヘッドレスOIDC認証を指定します。MCP認証ではStruoにサインインされないため、ビルド認証情報がすでに利用可能な場合はブラウザもTuist CLIも必要ありません。

代わりにインタラクティブなセットアップを行う場合は、リポジトリのルートから次のコマンドを実行します:

```bash
struo connect --provider tuist --create
```

Struo は必要に応じてサインインを行い、個人アカウント配下に Tuist プロジェクトを作成し、プロバイダーのバインディングを `struo.star` に書き込みます。詳細については [プロジェクトの接続](https://struo.run/docs/guide/infrastructure/connect?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) を参照して、別のアカウントまたは既存のプロジェクトを選択してください。

既存のTuistプロジェクトの場合は、プロバイダーとキャッシュのバインディングを手動で設定します:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
    # url = "https://your-tuist-server.example.com",
)

use_infrastructure(cache = {"provider": "tuist"})
```

`acme`と`app`を自分のアカウントとプロジェクトのハンドルに置き換えます。認可されたビルド認証情報が提供されている場合はコマンドを直接実行し、そうでない場合はインタラクティブに認証を行います:

```bash
struo auth login --provider tuist
```

チームメンバーや CI が認証情報ではなく宛先を共有できるように、`struo.star` をコミットしてください。各開発者は各自のマシンでサインインします。

## 共有キャッシュ

ローカルキャッシュは、それを生成したマシンにのみ役立ちます。Tuistを設定すると、Struoは同じ作業を再度実行する代わりに、別の開発者やCIによって生成された一致する結果を復元できます。

通常通り、キャッシュ可能なスクリプトまたはグラフターゲットを実行します:

```bash
struo build MyApplication
```

ダッシュボードで **Struo Cache** を開いて、リモートキャッシュの動作を確認します。セットアップとクロスマシンでの再利用チェックについては、<.localized_link href="/guides/features/cache/struo">Struoキャッシュ</.localized_link>を参照してください。

## ビルドインサイト

Struoは実行開始時にダッシュボードのリンクを出力します。これを開くと、実行の進行に伴ってグラフ、アクションのステータス、キャッシュの判断を追跡できます。以下の **ビルド** ページを使用して、ローカルとCIのパフォーマンスを比較し、失敗したアクションを調査します。完全なプロセス出力についてはCIログを保持してください。生アクションログの取り込みは現在利用できません。

何が記録され、コーディングエージェントやGrafanaからどのようにアクセスするかについては、<.localized_link href="/guides/features/build-insights/struo">Struoビルドインサイト</.localized_link>を参照してください。

## テストインサイトとシャーディング

Struoのテストターゲットを実行します:

```bash
struo test
```

ダッシュボードで **テスト** 報告されたスイート、テストケース、実行時間、および失敗を確認できます。結果はテストターゲットのレポート機能に依存するため、テストプロセスを実行するアクションが自動的にケース単位のテストレポートになるわけではありません。

テストスイートが1台のマシンでは処理しきれなくなったら、ホスト型シャーディングプランを作成し、バッチをCIワーカーに分散させます。<.localized_link href="/guides/features/test-insights/struo">Struoテストインサイト</.localized_link>と<.localized_link href="/guides/features/test-sharding/struo">Struoテストシャーディング</.localized_link>も参照してください。.

## プレビューとバンドルサイズ

サポートされている Android、Apple シミュレータ、および macOS アプリケーションを公開するには、同じプロバイダーに成果物バインディングを追加します。Struo は `use_infrastructure` の呼び出しを 1 つしか受け付けないため、既存の呼び出しに `artifacts` を追加してください。

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo artifact publish MyApplication --track review
```

返されるリンクでプロジェクトのプレビューが開きます。処理には少し時間がかかる場合があります。署名の要件とビルド後の任意の公開については、<.localized_link href="/guides/features/previews/struo">Struoプレビュー</.localized_link>を参照してください。

バンドルサイズを追跡するには、ビルドされた`.app`に対してTuist CLIを個別に使用します。, `.ipa`, `.xcarchive`, `.apk`、または`.aab`です。<.localized_link href="/guides/features/bundle-insights">AppleまたはAndroidのバンドルインサイトガイド</.localized_link>に従ってください。Struoアーティファクトを公開しても、バンドルサイズレポートが自動的にアップロードされるわけではありません。

## 継続的インテグレーション

プロジェクトの操作が許可されたアカウントトークンを`TUIST_TOKEN`として使用するか、サポートされているCIプロバイダーのOpenID Connect IDを使用して認証します:

```bash
struo auth login --provider tuist --no-browser
struo build MyApplication
struo test
```

GitHub Actionsでは、ジョブに`id-token: write`と`contents: read`を許可します。例については、<.localized_link href="/guides/integrations/continuous-integration#struo">継続的インテグレーションでのStruo</.localized_link>を参照してください。個人開発者のログイン情報はCIの認証情報として使用できません。

## リモート実行

リモート実行が有効なアカウントは、TuistのLinuxワーカーで対象となるグラフコマンドアクションを実行することもできます。これはキャッシュ結果の共有や、CIワークフロー全体の実行とは別の機能です。ワーカーの要件とセットアップについては、<.localized_link href="/guides/features/runners/struo">Struoリモート実行</.localized_link>を参照してください。
