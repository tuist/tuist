---
{
  "title": "Bazelプロジェクト",
  "titleTemplate": ":title · はじめに · ガイド · Tuist",
  "description": "BUILDファイルを変更することなく、BazelワークスペースをTuistに接続して、CI全体で共有リモートキャッシュとビルドおよびテストのインサイトを活用できます。"
}
---
# Bazelプロジェクト {#bazel-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/bazel-project
```

:::

既存のBazelワークスペースをTuistに接続するには、以下の手順に従ってください。Tuistは [Remote Execution API](https://github.com/bazelbuild/remote-apis) をリモートキャッシュとしてBazelが接続できるキャッシュと、すべてのビルドとテストをダッシュボード上で可視化されたデータに変換するBuild Event Serviceストリームを公開しています。TuistがBazelに追加する機能の概要については、 [TuistでBazelを使う](https://tuist.dev/build-systems/bazel)を参照してください。別のBazelプロバイダーから移行する場合、 [BuildBuddy](https://tuist.dev/compare/buildbuddy) と [EngFlow](https://tuist.dev/compare/engflow) の比較記事に変更点の概要が記載されています。

以下の各セクションでは、まず現在の不足点を説明し、そのギャップを埋める機能について順を追って解説します。

## 前提条件

- Bazelワークスペース（ルートに `WORKSPACE` または `MODULE.bazel` があること）および `PATH` に含まれるBazel.
- <.localized_link href="/guides/install-tuist">Tuistコマンドラインインターフェース</.localized_link>.

## ワークスペースの接続

エージェント駆動のセットアップの場合は、`build_system: "bazel"` を指定して <.localized_link href="/guides/get-started#account-and-project">MCPアカウントとプロジェクトの作成</.localized_link> に従い、次に `get_bazel_integration_guide` を呼び出します。これにより、既存のプロジェクトが `tuist.toml` にバインドされ、`tuist bazel setup` を通じてBazelが構成され、MCP経由でキャッシュとビルドの証拠が検証されます。認可された `TUIST_TOKEN` またはサポートされているワークロードIDを使用すると、ブラウザでのログインを回避できます。セットアップとそのクレデンシャルヘルパーには引き続きTuist CLIが必要です。

代わりにインタラクティブなセットアップを行う場合は次のようにします:

Bazelワークスペースのルートから `tuist init` を実行します。Tuistは `WORKSPACE` / または `MODULE.bazel` を検出し、 **Bazelワークスペースを統合**. ブラウザで認証し、プロジェクトを所有するアカウントを選択します。

```bash
tuist init
```

MCPではなくCLIセットアップを選択する場合は、まずCLIを認証してから、非インタラクティブ形式を使用します:

```bash
tuist init --build-system bazel --name <project-handle> --account <account>
```

initが完了すると、Tuistは次のことを行います:

1. プロジェクトハンドルを含む `tuist.toml` をワークスペースのルートに書き込みます。
2. 最も近いTuistキャッシュリージョンに接続され、ワークスペースごとのクレデンシャルヘルパーを通じて認証される `.bazelrc.tuist` を `.bazelrc` と同じディレクトリに書き込みます。
3. `.bazelrc` に `try-import %workspace%/.bazelrc.tuist` 行を追加します.

`try-import` 行をコミットします。これはすべてのマシンで同一です。`.bazelrc.tuist` を `.gitignore` に追加します。クレデンシャルヘルパーのパスはユーザーごと、キャッシュリージョンは場所ごとに異なるため、共有しないでください。

以下の機能はすべて、ワークスペースが接続されると自動的に有効になります。

## リモートキャッシュ

Bazel独自のローカルディスクキャッシュは `~/.cache/bazel` （または `--disk_cache` が指す場所）に保存されます。ある開発者のマシンでのキャッシュヒットは他の誰にも届かず、CIジョブコンテナは実行のたびに空のキャッシュから開始されます。

Bazelの [Remote Execution API](https://github.com/bazelbuild/remote-apis) は、同じキャッシュを共有エンドポイントに拡張するためのプロトコルです。Tuistはこのプロトコルをサポートしています。`.bazelrc.tuist` が配置されると、Bazelは出力がすでに共有キャッシュにあるアクションをスキップし、代わりにそれらをダウンロードします。あるマシンでの作業は、同じリビジョンをビルドする他のすべてのマシンに利益をもたらします。

同じリビジョンに対して2回のクリーンビルド（ローカル、またはローカル1回とCI1回）を実行して確認します:

```bash
bazel clean
bazel build //...
```

2回目の実行のサマリーにキャッシュヒットが報告されるはずです。 **キャッシュ** ダッシュボードで を開き、経時的なヒット率を確認します。

## ビルドとテストのインサイト

BazelのビルドイベントストリームとテストごとのXMLレポートは、実行ごとに出力されます。1週間にわたるターゲットレベルのビルド時間の比較や、複数のCI実行で不安定になったテストの特定には、これらのイベントをどこかに収集・集約する必要があります。

Bazelが標準で出力するBuild Event Serviceプロトコルは、まさにこの用途のために設計されています。`tuist init`が生成する`.bazelrc.tuist`によってBESストリームがTuistに接続されるため、次回以降の`bazel build`および`bazel test`からビルドとテストのインサイトが即座に利用可能になります。追加の設定は不要です。開く **ビルド** と **テスト** をダッシュボードで開くと、データを確認できます。

## チームを巻き込む

プロジェクトに参加するメンバーが増えるほど、キャッシュヒットとインサイトは複利的に効果を発揮します。ダッシュボードのアカウント設定からチームメイトを組織に招待し、<.localized_link href="/guides/integrations/authentication/sso">シングルサインオン</.localized_link>（Google、Okta、Microsoft）を設定すれば、オンボーディングは一人一人に対する `tuist auth login` ではなく、クリック一つで完了します。.
