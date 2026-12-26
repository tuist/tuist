---
{
  "title": "Rustプロジェクト",
  "titleTemplate": ":title · はじめに · ガイド · Tuist",
  "description": "RustプロジェクトをTuistに接続して、doctestを含むビルドとテストを追跡し、不安定なテストを見つけます。"
}
---
# Rustプロジェクト {#rust-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/rust-project
```

:::

## 前提条件

- CargoでビルドされたRustプロジェクト。
- Tuist CLIとTuistアカウント。

Tuistは既存のCargoプロジェクトで動作します。Rustの依存関係を追加したり、プロジェクトのビルド方法を変更したりする必要はありません。

## プロジェクトの接続

<.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link>とRustをインストールします。<.localized_link href="/guides/get-started#account-and-project">MCPアカウントとプロジェクトのセットアップ</.localized_link>を通じて、`build_system: "cargo"`を指定してプロジェクトを作成または再利用します。ダッシュボードの **Cargo (Rust)** オプションも代替手段です。返されたプロジェクトハンドルをワークスペースのルートにある`Cargo.toml`に追加します。:

```toml
[workspace.metadata.tuist]
project = "account/project"
# url = "https://your-tuist-server.example.com"
```

Cargoは`metadata`テーブルを無視するため、プロジェクトのビルド方法が変わることはありません。`[workspace]`テーブルを持たない単一のクレートには、代わりに`[package.metadata.tuist]`を使用してください。このテーブルは`tuist.toml`ファイルと同じ設定を受け付けます。たとえば、リポジトリに他のビルドシステムのプロジェクトも含まれている場合は、代わりにそちらを使用できます。両方が存在する場合は、`tuist.toml`が優先されます。

ブラウザログインなしで実行するために、承認された`TUIST_TOKEN`またはサポートされているワークロードIDを指定します。MCP認証はCargoのTuistラッパーを認証しません。認証情報を指定せずにインタラクティブに使用する場合は、`tuist auth login`が代替手段となります。個人ログインではなく、スコープ付きのCI認証情報を使用してください。<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>を参照してください。設定ファイルを追加する代わりに`TUIST_PROJECT`を設定し、セルフホストサーバーを使用している場合は`TUIST_URL`を設定することもできます。

```sh
tuist cargo build --workspace
tuist cargo check --all-targets
tuist cargo test --workspace
```

features、ツールチェーン、テストフィルターなど、通常Cargoに渡すのと同じ引数を使用します。Tuistがレポートをアップロードできない場合でも、Cargoは通常の出力と終了コードを保持します。

## Cargoコマンドをそのまま入力

で [miseのコマンドラッパー](https://mise.jdx.dev/dev-tools/shims.html#command-wrappers) を有効にして、これを`mise.toml`に追加します。:

```toml
[wrappers.cargo]
command = "tuist"
args = ["cargo"]
```

ラッパーを追加した後、`mise reshim`を実行します。その後、`cargo build`を, 、`cargo check`、および`cargo test`を通常通り使用できます。MiseがこれらをTuistを介して実行します。

> [!TIP] コーディングエージェント
> これはコーディングエージェントを使用する際に便利です。`tuist`プレフィックスを追加するようにリマインドされることなく、`cargo build`や`cargo test`を実行し続けることができます。

## コンパイルキャッシュ

`tuist cargo build`は、対象となるコンパイル、依存関係、ビルドスクリプトの実行を、ローカルおよびKuraのリモートキャッシュを通じて自動的にキャッシュします。追加のツールやキャッシュ設定は必要ありません。このキャッシュは実験的な機能であり、AppleシリコンMacで検証されていますが、まだすべてのコンパイルをカバーしているわけではありません。サポートされているコンパイル、認証、および再利用の確認方法については、<.localized_link href="/guides/features/cache/rust">Rust cache</.localized_link>を参照してください。

## ビルドインサイト

開く **ビルド** をダッシュボードで開き、ビルドにかかる時間やローカルビルドとCIの比較を確認します。ビルドを選択すると、コンパイルに最も時間がかかったクレートを見つけ、その警告とエラーを調査できます。

コンパイラのタイミングはクレート単位であり、個々のソースファイル単位ではありません。ビルドレポートの読み方について詳しくは、<.localized_link href="/guides/features/build-insights/rust">Rust Build Insights</.localized_link>を参照してください。

## テストインサイト

通常通りテストを実行します。

```sh
tuist cargo test --workspace
```

開く **テスト** をダッシュボードで開き、doctestを含む合格、失敗、無視されたテストを確認します。Cargoはスイートの所要時間を報告しますが、安定版libtestはテストごとのタイミングを公開しません。

doctestのみを実行するには:

```sh
tuist cargo test --doc
```

詳細は、<.localized_link href="/guides/features/test-insights/rust">Rust Test Insights</.localized_link>および<.localized_link href="/guides/features/test-insights/flaky-tests/rust">Rust Flaky Tests</.localized_link>を参照してください。.

## 商標 {#trademarks}

RustおよびCargoはRust Foundationの商標です。TuistはRust ProjectまたはRust Foundationと提携しておらず、推奨もしていません。本ガイドで使用されているRustロゴは© Rust Foundationであり、 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) また、ページテーマに合わせた単色で表示されます。
