---
{
  "title": "はじめに",
  "titleTemplate": ":title · ガイド · Tuist",
  "description": "現在のアプリのビルド方法に合ったTuistのパスを選択してください: Xcode、生成されたXcodeプロジェクト、Gradle、Elixir、Rust、Bazel、またはStruo。"
}
---
# はじめに {#get-started}

現在のアプリのビルド方法に合ったパスを選択してください。それぞれのパスでは、インストール方法、キャッシュ、インサイト、テスト機能の有効化方法、およびセットアップのエンドツーエンドでの確認方法について説明します。これらは個別に導入することも、複数のプラットフォームでリリースする場合は組み合わせて使用することもできます。

ほとんどのパスでは<.localized_link href="/guides/install-tuist">Tuistコマンドラインインターフェース</.localized_link>を使用します。ElixirはHexパッケージを使用し、StruoはネイティブのTuistプロバイダーを通じて接続します。どちらの統合にもTuist CLIは必要ありません。

## MCPでアカウントとプロジェクトを作成する {#account-and-project}

エージェントは、Tuist CLIのインストールやダッシュボードの操作なしに、`https://tuist.dev/mcp` の<.localized_link href="/guides/features/agentic-coding/mcp#configuration">MCPエンドポイント</.localized_link>を通じてTuistをプロビジョニングできます。

1. MCP接続をユーザーとして認証します。接続されたワークスペースの読み取り専用ID、匿名登録、またはビルド/CIトークンではアカウントやプロジェクトを作成できません。MCP認証ガイドでは、ブラウザ認証とサポートされているヘッドレス `auth.md` クレームについて説明しています。ユーザーの同意と組織のSSOは引き続き適用されます。
2. `list_accounts` を呼び出し、`can_create_projects: true` を持つ目的の個人または組織アカウントを選択します。新しいチームアカウントが必要な場合は、合意された `handle` を指定して `create_organization` を呼び出すと、サインインしているユーザー用にアカウントが作成されます。これはユーザー登録の代わりではありません。重複して作成するのではなく、既存のアカウントを再利用してください。
3. `list_projects` を呼び出して目的のプロジェクトを確認します。存在しない場合は、`account_handle` を指定して `create_project` を呼び出します。, `project_handle`、および明示的な `build_system` を指定し、`get_project` で読み取ります。値は `xcode`、, `gradle`, `bazel`, `mix`, `cargo`、および `once` (Struo) です。ビルドシステムを明示的に選択することで、デフォルトでXcodeプロジェクトが作成されるのを防ぎます。
4. リポジトリを編集してビルドツールを実行し、以下の一致するネイティブ統合を設定します。MCPはホストされたリソースを管理しますが、チェックアウトを編集したりローカルビルドを実行したりすることはありません。GradleとBazelは、MCPを通じて `get_gradle_integration_guide` と `get_bazel_integration_guide` も公開しています。
5. 別の<.localized_link href="/guides/server/authentication#continuous-integration">ビルド認証</.localized_link>を用意し、MCPを通じて実際のビルド/テストレポートを確認します。MCPの認証情報はローカルビルドツールへのサインインには使用されません。サポートされているワークロードIDまたはスコープ付きの `TUIST_TOKEN` を使用すると、ブラウザログインを回避できます。CLIが必要かどうかはネイティブ統合によって決まります。

アカウント管理者は `connect_amp_workspace` を使用して、ビルド認証のためにAmpワークスペースを承認できます。これはオプションで1つのAmpプロジェクトに限定できます。これにより、キャッシュのアップロードを含むCIアクセスが次のものに付与されます。 **アカウント内の現在および将来のすべてのTuistプロジェクト**, そのため、管理者はその信頼接続を承認する必要があります。これはOrbアカウント/プロジェクトの管理権限を付与するものではありません。サポートされている環境と更新方法については、<.localized_link href="/guides/server/authentication#oidc-tokens">OpenID Connect認証</.localized_link>を参照してください。

## Xcodeプロジェクト {#existing-xcode-project}

既存のXcodeプロジェクトまたはワークスペースを維持し、Tuistの機能を1つずつ追加します。プロジェクトの生成は不要です。

<.localized_link href="/guides/get-started/existing-xcode-project">Xcodeプロジェクトから始める →</.localized_link>

## 生成されたXcodeプロジェクト {#generated-xcode-project}

TuistにSwiftマニフェストからXcodeプロジェクトを定義および生成させます。生成されたプロジェクトは、モジュラーXcodeプロジェクトの複雑さをグラフの簡潔で宣言的な記述に圧縮し、<.localized_link href="/guides/features/cache/module-cache">モジュールキャッシュ</.localized_link>と<.localized_link href="/guides/features/selective-testing/generated-xcode-project">選択的テスト</.localized_link>の厳格な要件となります。.

<.localized_link href="/guides/get-started/generated-xcode-project">生成されたプロジェクトから始める →</.localized_link>

## Gradleプロジェクト {#gradle-project}

`dev.tuist` Gradleプラグインを使用して、GradleプロジェクトをTuistのリモートキャッシュ、ビルドインサイト、およびテストインサイトに接続します。

<.localized_link href="/guides/get-started/gradle-project">Gradleプロジェクトから始める →</.localized_link>

## Elixirプロジェクト {#elixir-project}

`tuist_ex` Hexパッケージを使用して、ElixirプロジェクトをTuistのビルドインサイト、テストインサイト、不安定なテストの検出、およびテストシャーディングに接続します。

<.localized_link href="/guides/get-started/elixir-project">Elixirプロジェクトから始める →</.localized_link>

## Rustプロジェクト {#rust-project}

Tuist CLIを通じてCargoを実行し、ドキュメントテストを含むビルドと個々のテスト結果を報告し、不安定なテストを調査します。

<.localized_link href="/guides/get-started/rust-project">Rustプロジェクトから始める →</.localized_link>

## Bazelプロジェクト {#bazel-project}

BazelワークスペースをTuistのRemote Execution APIキャッシュおよびBuild Event Serviceに向けることで、チームやCI間でキャッシュヒットとインサイトを共有します。

<.localized_link href="/guides/get-started/bazel-project">Bazelプロジェクトから始める →</.localized_link>

## Struoプロジェクト {#struo-project}

<a id="once-project"></a>

Struoのキャッシュ可能なスクリプトとビルドグラフをTuistに接続し、共有キャッシュ、リアルタイムのビルドおよびテストインサイト、ホストされたテストシャーディング、およびアプリケーションプレビューを利用します。

<.localized_link href="/guides/get-started/struo-project">Struoプロジェクトから始める →</.localized_link>
