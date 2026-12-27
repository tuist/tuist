---
{
  "title": "Hexパッケージのインストール",
  "titleTemplate": ":title · Guides · Tuist",
  "description": "ElixirプロジェクトにTuistのHexパッケージをインストールし、設定する方法について説明します。"
}
---
# Hexパッケージのインストール {#install-the-hex-package}

Tuistは [Hex](https://hex.pm/packages/tuist_ex) パッケージである`tuist_ex`を提供しており、Elixirプロジェクトに統合して<.localized_link href="/guides/features/build-insights/elixir">ビルドインサイト</.localized_link>や<.localized_link href="/guides/features/test-insights/elixir">テストインサイト</.localized_link>などの機能を有効にします。このガイドでは、そのインストールと設定手順を説明します。

このパッケージにはElixir 1.18以降が必要です。Tuist CLIは必要ありません。

## 1. プロジェクトの作成 {#create-the-project}

MCPを使用してプロジェクトを作成または再利用します。`list_accounts`で認可されたアカウントを選択し、必要に応じて`create_organization`でチームアカウントを作成し、`account_handle`を指定して`create_project`を実行します。, `project_handle`と`build_system: "mix"`を指定してプロジェクトを作成します。作成前に`list_projects`で確認し、`get_project`で結果を確認してください。MCPの認証と権限については<.localized_link href="/guides/get-started#account-and-project">アカウントとプロジェクトの設定</.localized_link>に従ってください。Tuist CLIは不要です。ダッシュボードを使用することもできます。ハンドル`account/project`で、Mixプロジェクトをそれに接続します。

## 2. パッケージの追加 {#add-the-package}

`mix.exs`の依存関係に`tuist_ex`を追加します:

<!-- @snippet: ./_tuist-ex-dependency -->

次に、パッケージを取得します。

```bash
mix deps.get
```

`runtime: false`を指定すると、Tuistが実行中のアプリケーションに含まれなくなります。<.localized_link href="/guides/get-started/elixir-project#set-up-tuist">Elixirの始め方</.localized_link>に進んで、キャッシュ、ビルドインサイト、テストインサイトをまとめて設定してください。以下のセクションでは、認証と設定の詳細について説明します。

## 3. チームとCIの認証 {#authenticate}

各チームメンバーは、自分のマシンでTuistの機能にアクセスするために、次のコマンドを実行します。

```bash
mix tuist.login
```

認可済みの`TUIST_TOKEN`またはサポートされているOpenID Connect IDがすでに提供されている場合、ログインコマンドは不要です。コンパイルとテストは自動的に認証されます。Tuist MCP接続は、ローカルのMixタスクに認証情報を提供しません。

短いサインインコードが表示され、ブラウザが開いてコードを入力し、認証を待ちます。ブラウザを使用せずにログインするには、認証情報を渡します。

```bash
mix tuist.login --email person@example.com --password secret
```

セルフホストまたはローカルのTuistサーバーを使用する場合は、`mix.exs`にベースURLを設定するか、`--url`で渡します。:

```bash
mix tuist.login --url http://localhost:8080
```

ホスト名の表記は統一してください。たとえば、`localhost`用に保存されたログインは、`127.0.0.1`用に保存されたログインとは別物です。.

GitHub Actions、CircleCI、および<.localized_link href="/guides/server/authentication#bitrise">信頼ポリシー</.localized_link>と`TUIST_OIDC_ACCOUNT`を設定したBitriseでは、継続的インテグレーション環境でログインステップは不要です。タスクが初めてレポートを送信する際、プロバイダーのOpenID ConnectトークンがTuistトークンと交換されます。GitHub ActionsおよびCircleCIでは、<.localized_link href="/guides/integrations/gitforge/github">GitHubリポジトリをTuistプロジェクトに接続</.localized_link>し、GitHub Actionsではジョブに`id-token: write`権限を付与してください。

```yaml
jobs:
  test:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          elixir-version: '1.18'
          otp-version: '27'
      - run: mix deps.get
      - run: mix test
```

Fly.io Machinesなどの他のOpenID Connect IDプロバイダーを使用する場合は、 **ワークロードID** セクションでワークロードID信頼ポリシーを設定します。このポリシーは、 **「設定」→「認証」** ページで設定し、そのアカウントが所有する現在および将来のすべてのプロジェクトへのCIアクセスを許可します。`TUIST_OIDC_ACCOUNT`をプロジェクトを所有するTuistアカウントに設定し、ポリシーのオーディエンスを持つ新しく発行されたIDトークンを`TUIST_OIDC_TOKEN`として渡します。アカウントトークンや有効な保存済みログインがない場合、統合機能によって自動的に交換されます。`mix tuist.login`はCI外でもこれを受け付けます。自動交換は、同じサーバー、アカウント、および渡されたIDトークンに対してのみ、期限切れでないセッションを再利用します。IDを変更すると新しい交換がトリガーされ、空のIDが渡された場合は以前のセッションを再利用せずに失敗します。Tuistセッションはリフレッシュトークンなしで1時間持続するため、長時間実行されるワークロードでは、セッションが期限切れになる前に新しいIDトークンを発行し、`mix tuist.login`を再度実行してください。<.localized_link href="/guides/server/authentication#workload-identity-trust-policies">ワークロードIDの設定</.localized_link>と<.localized_link href="/guides/server/authentication#flyio-machines">Fly.ioの例</.localized_link>に従ってください。.

フォークからのプルリクエストはOpenID Connectトークンを取得できないため、実行結果はレポートされず、通常通り合格または失敗します。他のプロバイダーでは、`TUIST_TOKEN`環境変数をアカウントトークンに設定します。<.localized_link href="/guides/server/authentication#continuous-integration">CI認証ガイド</.localized_link>に従ってトークンを作成してください。

## 4. `mix test`と`mix compile`の継続的な使用 {#aliases}

<.localized_link href="/guides/get-started/elixir-project#set-up-tuist">共通セットアップ</.localized_link>により、コンパイルとテストのエイリアスが自動的にインストールされます。`mix test test/my_app_test.exs:12 --trace`は、同じ出力と終了コードで実行をレポートし、コンパイル統合は`mix test`または`mix phx.server`によってトリガーされたビルドをカバーします。何もすることがないコンパイルはレポートされません。

タスクは、独自の名前で呼び出した場合も機能します。Mixは、そのように入力されたタスクを`dev`環境で開始するため、テスト環境では2番目のプロセスでタスクを最初からやり直す必要があります。それをスキップするには、タスクを優先する環境に追加します。

```elixir
def cli do
  [preferred_envs: ["tuist.test": :test, "tuist.test.build": :test]]
end
```

## 設定リファレンス {#configuration-reference}

`mix.exs`のプロジェクトオプションの`tuist`配下で、以下のオプションが利用可能です。:

| オプション | 型 | デフォルト | 説明 |
| --- | --- | --- | --- |
| `project` | `String` | なし（必須） | `account/project`形式のプロジェクト識別子。 |
| `url` | `String` | `"https://tuist.dev"` | TuistサーバーのベースURL。 |
| `cache` | `boolean`またはキーワードリスト | 無効 | セットアップにより依存関係のキャッシュが有効になります。除外項目や追加の入力については、<.localized_link href="/guides/features/cache/elixir">Elixirキャッシュ</.localized_link>を参照してください。 |
| `test_retries` | `integer` | `0` | 失敗したテストを再試行する回数。<.localized_link href="/guides/features/test-insights/flaky-tests/elixir#test-retries">テストの再試行</.localized_link>を参照してください。. |
| `tags` | `String`のリスト | `[]` | すべてのビルドに付与するタグ。<.localized_link href="/guides/features/build-insights/elixir#custom-metadata">カスタムメタデータ</.localized_link>を参照してください。. |
| `values` | マップ | `%{}` | すべてのビルドに付与するキーと値のデータ。 |

環境変数は`mix.exs`より優先されます:

| 変数 | 説明 |
| --- | --- |
| `TUIST_PROJECT` | `account/project`形式のプロジェクト識別子。 |
| `TUIST_URL` | TuistサーバーのベースURL。 |
| `TUIST_TOKEN` | 保存されているログインの代わりに使用する認証用トークン。 |
| `TUIST_OIDC_TOKEN` | 新規に発行されたOpenID Connect IDトークンで、Tuistトークンと交換されます。audienceはGitHub Actionsの場合`tuist`である必要があり、その他のプロバイダーではアカウントのワークロードIDと一致する必要があります。`mix tuist.login`で使用されるほか、アカウントトークンや有効な保存済みログイン情報が利用できない場合のフォールバックとして使用されます。 |
| `TUIST_OIDC_ACCOUNT` | プロジェクトを所有するTuistアカウントのハンドル。アカウントのワークロードIDを介してトークンを交換する際に必要です。既存のワークロードIDの中から選択するものであり、これ単体ではアクセスを許可しません。 |
| `TUIST_TEST_RETRIES` | 失敗したテストを再試行する回数。 |
| `TUIST_TAGS` | ビルドに付与するカンマ区切りのタグ。 |
| `TUIST_VALUES` | ビルドに付与するカンマ区切りの`key=value`ペア。 |
| `TUIST_DEBUG` | レポートを送信できなかった理由を出力するには`1`に設定します。 |

レポート機能は`mix test`や`mix compile`の終了コードを変更することはありません。レポートを送信できない場合、`TUIST_DEBUG=1`が設定されていない限り、タスクは何も出力しません。

## 次のステップ {#next-steps}

パッケージをインストールして設定すると、以下の機能を使用できます。

- ローカルおよびCIビルド間でコンパイル済みの依存関係を再利用する<.localized_link href="/guides/features/cache/elixir">依存関係のキャッシュ</.localized_link>。
- コンパイル時間、警告、ビルドのボトルネックを追跡する<.localized_link href="/guides/features/build-insights/elixir">ビルドインサイト</.localized_link>。
- 各テストの詳細までテストパフォーマンスを追跡する<.localized_link href="/guides/features/test-insights/elixir">テストインサイト</.localized_link>。
- 断続的に失敗するテストを検出して追跡する<.localized_link href="/guides/features/test-insights/flaky-tests/elixir">不安定なテスト</.localized_link>。
- テストをCIランナーに分割して実行する<.localized_link href="/guides/features/test-sharding/elixir">テストシャーディング</.localized_link>。
