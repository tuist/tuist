---
{
  "title": "Elixirプロジェクト",
  "titleTemplate": ":title · はじめに · ガイド · Tuist",
  "description": "Tuistを一度設定するだけで、Elixirの依存関係キャッシュ、ビルドとテストのインサイト、不安定なテストの検出、オプションのテストシャーディングが利用できます。"
}
---
# Elixirプロジェクト {#elixir-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/elixir-project
```

:::

Tuistを一度設定すれば、引き続き`mix compile`と`mix test`を使用できます。`tuist_ex` Hexパッケージはサポートされている依存関係をキャッシュし、ビルドとテスト実行をダッシュボードに報告します。

## 前提条件

- Mixで構築された、Elixir 1.18以降のElixirプロジェクト。
- Tuistアカウント。

## Tuistの設定 {#set-up-tuist}

ユーザーとして`https://tuist.dev/mcp`の<.localized_link href="/guides/features/agentic-coding/mcp#configuration">Tuist MCPエンドポイント</.localized_link>に接続します。`list_accounts`を呼び出し、`can_create_projects: true`を持つ目的のアカウントを選択します。新しいチームアカウントが必要な場合は、合意された`handle`で`create_organization`を呼び出します。既存のプロジェクトを再利用するには`list_projects`を、`account_handle`で`create_project`を呼び出します。, `project_handle`と`build_system: "mix"`を指定し、`get_project`で確認します。アカウント/プロジェクトの作成もMix統合もTuist CLIを必要としません。ダッシュボードも代替手段として利用可能です。

MCPの設定にはユーザー認証とプロジェクト作成の権限が必要です。読み取り専用のワークスペースIDやビルド/CIトークンでは不十分です。<.localized_link href="/guides/get-started#account-and-project">アカウント設定の手順</.localized_link>で、ユーザーの同意、ヘッドレス認証、ワークスペースの信頼について説明しています。MCPのサインインはMixを認証しません。以下で説明するように、認可されたワークロードIDまたはスコープ付きの`TUIST_TOKEN`を別途指定してください。

パッケージを`mix.exs`の依存関係に追加します。:

<!-- @snippet: ../_tuist-ex-dependency -->

取得してプロジェクトを設定します。

```bash
mix deps.get
mix tuist.setup --project account/project
```

セットアップにより、プロジェクトハンドルで`mix.exs`が更新され、依存関係キャッシュが有効になり、コンパイルとテストのエイリアスがインストールされます。他の設定や、Phoenixのデータベースセットアップなどの標準的なテスト準備は保持されます。カスタムエイリアスを安全に統合できない場合は、ファイルを変更せずに停止します。

チームとCIが同じセットアップを使用できるように、更新された`mix.exs`をコミットします。コピーするスクリプトや評価コードはありません。認可された`TUIST_TOKEN`またはサポートされているOpenID Connect IDが指定されている場合、ログインはスキップされ、コンパイルとテストは自動的に認証されます。資格情報が指定されていない対話型ユースの場合は、デフォルトでブラウザを開く`mix tuist.login`を実行します。メール/パスワードログインおよびCIの資格情報については、<.localized_link href="/guides/install-hex-package#authenticate">認証</.localized_link>を参照してください。

次に、いつものコマンドを実行します。

```bash
mix compile
mix test
```

ビルドは **ビルド**, 、テスト実行は **テスト**, 、依存関係キャッシュのアクティビティは **Mixキャッシュ**. これらは3つすべてに共通する設定です。不安定なテストの検出は報告された実行を使用します。リトライとCIシャーディングはオプションです。

### MCPによる検証 {#verify}

`account_handle`と`project_handle`を指定して`list_mix_builds`を呼び出し、返された`build_id`で`get_mix_build`を呼び出します。同じアカウント/プロジェクトに対して`list_test_runs`を、返された`test_run_id`で`get_test_run`を呼び出します。新しいID、タイムスタンプ、コミット、およびMix環境をこの実行と照合します。レポートが読み取り可能になるまで時間がかかる場合があります。ビルドを再送信するのではなく、制限時間内で読み取りをリトライしてください。ノーオペレーションのコンパイルではレポートが生成されないことがあります。

レポートはフェイルオープンです。成功した`mix test`はテストがパスしたことを証明するものであり、Tuistがレポートを受け入れたことを証明するものではありません。レポートがない場合は、`TUIST_DEBUG=1`を使用し、シークレットを出力せずに選択したプロジェクトとビルドの資格情報を確認します。意図的に失敗する使い捨てのテストが失敗として報告されることを確認し、それを復元して新しい成功した実行を検証します。期限切れまたは拒否された資格情報には、ブラウザ自動化へのフォールバックではなく、更新または適切な権限が必要です。

ビルドの詳細では`local_hits`、, `remote_hits`、および`misses`が分離されています。すでに最新の状態の出力やローカルスナップショットはリモート転送を証明しません。チームの共有キャッシュをクリアせずに、<.localized_link href="/guides/features/cache/elixir#see-your-cache-hits">キャッシュ検証の手順</.localized_link>に従ってください。これらのレポートの読み取りにはMCPで十分ですが、 [HTTP API](https://tuist.dev/api/docs) も代替手段として利用できます。

## 依存関係のキャッシュ

Tuistは依存関係リストなしで、サポートされているHexおよびGitの依存関係を自動的に選択します。キャッシュミスは通常通りコンパイルされ、その結果が保存されます。キャッシュヒットはそれを復元します。ネイティブ/カスタムコンパイルおよびローカル依存関係はMixのまま残ります。

コンパイルは再現可能でなければなりません。追加のコンパイル時入力を宣言し、モデル化されていない入力や必須の副作用を持つ依存関係を除外してください。サポートされる入力、キャッシュの検証、およびカスタマイズについては、<.localized_link href="/guides/features/cache/elixir">Elixirキャッシュ</.localized_link>を参照してください。

## ビルドインサイト

ビルド時間、ファイル間の依存関係グラフ、およびそれらが時間とともにどのように変化するかは、ビルドグラフを最適化し、コンパイルが行われる環境で利用可能なすべてのコアを最大限に活用するために必要な情報を提供します。

`compile`エイリアスが設定されると、Tuistはすべてのビルドを報告します。かかった時間、警告とエラー、各ファイルのコンパイルにかかった時間、および依存するファイルです。次の **ビルド** を次の`mix compile`後にダッシュボードで開いて確認します。

## テストインサイト

Tuistはすべての`mix test`実行における各テストの結果と所要時間を記録するため、テストスイートが時間とともにどのように変化するかを確認し、遅いテストや遅くなったテストを見つけ、CIで実行が失敗した理由を理解できます。これらは次の **テスト** ダッシュボードでは、モジュール、`describe`ブロック、そしてテストに至るまで詳細を確認できます。

## 不安定なテスト

不安定なテストは、同じコードでパスしたり失敗したりします。Tuistは、CI上で同じコミットに対して失敗と成功が混在した場合、そのテストを不安定なテストとしてマークします。また、パッケージに失敗したテストを再試行させることで、1回の実行でそれらを検出することもできます。

```elixir
tuist: [project: "account/project", cache: true, test_retries: 2]
```

再試行でパスしたテストは不安定なテストとして報告され、実行は成功します。 **不安定なテスト** ページにそれらが一覧表示されます。

## テストのシャーディング

テストのシャーディングは、テストスイートをCIランナーに分散させます。Tuistは過去の各テストファイルの実行時間に基づいてシャードを均等化し、プロジェクトを一度だけコンパイルしてそのビルドをすべてのランナーで共有します。1つのコマンドでシャードを計画できます。

```bash
mix tuist.test.build --shard-max 4
```

その後、各ランナーは`TUIST_SHARD_INDEX`を設定して割り当てられた分を実行し、結果はダッシュボードに1回のテスト実行として集約されます。

```bash
TUIST_SHARD_INDEX=0 mix test
```

## チームを巻き込む

インサイトは、プロジェクトに接続している人数が増えるほど価値が高まります。ダッシュボードのアカウント設定からチームメンバーを組織に招待し、<.localized_link href="/guides/integrations/authentication/sso">シングルサインオン</.localized_link>（Google、Okta、Microsoft）を設定すれば、オンボーディングは`mix tuist.login`を一人ずつ実行するのではなく、クリック一つで完了します。.

CI環境では、個人アカウントでログインしないでください。GitHub ActionsとCircleCIはOpenID Connect経由で、Bitriseは<.localized_link href="/guides/server/authentication#bitrise">トラストポリシー</.localized_link>経由で認証できます。その他のプロバイダーでは、スコープ付きの`TUIST_TOKEN`を設定してください。<.localized_link href="/guides/install-hex-package#authenticate">CI認証の手順</.localized_link>に従ってください。.
