---
{
  "title": "CLIでプレビューを実行する",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "Tuist CLIを使用して、モバイルアプリ、macOSアプリケーション、およびコマンドラインのプレビューを実行します。"
}
---
# CLIでプレビューを実行する

まず <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link>をインストールし、次に共有されたプレビューリンクを実行します。プレビューを生成したビルドシステムは必要ありません:

```bash
tuist run {url}
```

Tuistは、お使いのオペレーティングシステム、CPUアーキテクチャ、およびターゲットに適した互換性のあるビルドを選択します。プライベートプレビューには認証とプロジェクトへのアクセスが必要です。

## モバイルアプリケーション {#mobile-applications}

接続されているデバイスまたはシミュレーターを選択してください:

```bash
tuist run --device "My device" {url}
```

AndroidデバイスとエミュレーターはADB経由で接続されている必要があります。プレビューページからAPKをダウンロードし、そのソースからのインストールを許可しているAndroidデバイスにインストールすることもできます。Apple向けビルドはターゲットプラットフォームと一致し、署名要件を満たしている必要があります。IPAの場合、ターゲットデバイスでプレビューリンクを開いてインストールします。

## コマンドラインプレビュー {#command-line-previews}

`--` の後に引数を渡します:

```bash
tuist run {url} -- --help
tuist run {url} -- build --configuration Release
```

`--` 以降はすべて、`--verbose` を含めてそのまま転送されます, 、`--quiet`、および `--path`。子引数はTuistコマンドの分析対象から除外されます。

プレビューは、現在の作業ディレクトリ、環境、およびターミナルの入出力を使用して実行され、実行可能ファイルの終了ステータスを返します。インストール済みのCLIを置き換えたり、`PATH`に追加したりすることはありません。CLI配布物は実行後もTuistのローカル `previews` キャッシュに保持されるため、生成されたプロジェクトはそれらを参照し続けることができます。そのキャッシュを削除すると、それらの参照先も削除されます。

デスクトップおよびCLIプレビューはサンドボックス内ではなく、現在のユーザーとして実行されます。信頼できる作成者やプルリクエストからのビルドのみを実行してください。

## バージョンを選択 {#select-a-version}

`tuist run` は、`latest` を指定したアプリ名、ブランチ名、またはコミットハッシュも受け付けます:

```bash
tuist run App@latest # Latest App preview associated with the project's default branch
tuist run App@my-feature-branch # Latest App preview associated with a branch
tuist run App@00dde7f56b1b8795a26b8085a781fb3715e834be # Preview associated with a commit
```

これらのセレクターには、対応するGitメタデータが公開されている必要があります。Gitメタデータを省略するワークフローの場合は、代わりに特定のプレビューURLを使用してください。

アクセスと整理については、次を参照してください: <.localized_link href="/guides/features/previews#visibility">公開範囲とトラック</.localized_link>.
