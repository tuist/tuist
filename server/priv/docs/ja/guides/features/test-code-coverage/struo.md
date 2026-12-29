---
{
  "title": "Struoコードカバレッジ",
  "titleTemplate": ":title · コードカバレッジ · 機能 · ガイド · Tuist",
  "description": "Struoテストターゲットの行カバレッジと各テストが実行したコードをアップロードし、ファイルごと、ターゲットごと、コミットごとに追跡できます。"
}
---
# Struoコードカバレッジ {#struo-code-coverage}

コードカバレッジは、テストがコードのどの行を実行したかを示します。Struoはターゲットの各テストを個別に測定し、実行したすべてのターゲットのカバレッジをアップロードします。そしてTuistは、コミットの実行結果をプロジェクト全体、各ターゲット、各ファイルの1つの数値に集約します。ダッシュボードの **コードカバレッジ** ページには、コミットごとのカバレッジと、各ブランチのトレンドが表示されます。

> [!IMPORTANT]
> **要件**
>
> - <.localized_link href="/guides/get-started/struo-project">Struoの始め方</.localized_link>を完了し、`infrastructure(...)` 呼び出しでTuistプロジェクトを設定します。
> - Struo 4.4.0以降
> - テストごとのカバレッジをサポートするテストターゲットの種類（ [サポートされているターゲット](#supported-targets))
> - `origin`リモートを持つGitリポジトリに配置されたワークスペース、およびワークスペースのルートからStruoを実行すること。ワークスペースのルートはリポジトリのサブディレクトリでもかまいません。

## セットアップ {#setup}

### ターゲットのカバレッジを有効にする {#turn-coverage-on}

`struo.star` で、計測したいテストターゲットに `coverage_per_test = True` を設定し、`coverage_sources` にカバレッジをカウントするプロダクトのソースを指定します。:

```python
cargo_workspace(
    name = "Crates",
    srcs = ["Cargo.toml", "Cargo.lock", "crates/*/Cargo.toml", "crates/*/src/**/*"],
    manifest = "Cargo.toml",
    lockfile = "Cargo.lock",
    coverage_per_test = True,
    coverage_sources = ["crates/*/src/**/*.rs"],
)
```

Cargo、SwiftPM、Xcode、Nx、Turborepoなどのワークスペースの種類は、生成するテストターゲットにオプトインを転送します。Cargoワークスペースは、生成された各テストに対して、そのテストバイナリがコンパイルする `coverage_sources` のみを転送するため、1つのリストでワークスペース全体を記述できます。

`coverage_sources` はターゲットのカバレッジが測定される対象範囲です。この範囲外のファイルはアップロードされず、選択によってテストがスキップされることもありません。テストコードは対象外にしてください。

同じリポジトリ内の他のプロダクトのファイルが保存されたカバレッジに含まれないようにするには、`struo.star` の `coverage(paths = ...)` 呼び出しで、このワークスペースのファイルをリストアップします。パターンはワークスペースのルートからの相対パスで、先頭に `!` を付けると除外されます。Tuistはリポジトリのルートを基準にファイルを識別するため、`luft/` 内のワークスペースは `luft/crates/core/src/lib.rs` を出力します。:

```python
coverage(paths = ["crates/**", "!crates/*/tests/fixtures/**"])
```

### 完全な実行をレポートする {#report-a-full-run}

すべてのテストを実行し、そのカバレッジをレポートします。

```sh
struo test --all --coverage-report
```

Struoは、測定対象のターゲットの各テストを独自のプロセスで実行し、ターゲットのネイティブコレクターでカバレッジを収集し、カバレッジと各テストが実行したコードを含む1回の実行をターゲットごとにTuistに公開します。`--all` を使用すると、他のビルドシステムで `tuist coverage complete` が行うのと同様に、コミットのカバレッジを完了としてマークするため、コミットが **コードカバレッジ** ページに表示されます。テストの出力と終了コードは変更されません。レポートに問題がある場合は警告が表示されますが、実行が失敗することはありません。

デフォルトブランチのすべてのコミットでこれを実行します。これらの完全な実行は、<.localized_link href="/guides/features/selective-testing/struo">選択的テスト</.localized_link>が比較対象とするベースラインでもあります。

## サポートされているターゲット {#supported-targets}

`coverage_per_test` は、Go、pytest、RSpec、Minitest、Jest、Vitest、Rust libtest、JVMおよびAndroidホストテスト、ExUnit、CTest、Zig、Bazel、ShellSpec、およびAppleホストテストバンドルで利用できます。各種類の [Struoのドキュメント](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-code-coverage#coverage-assisted-selection) には、コレクターと前提条件が記載されています。たとえば、Rustテストではツールチェーンの `llvm-tools` コンポーネントと、Linuxでは `strace` が必要です。.

## 仕組み {#how-it-works}

### Tuistが保存するもの {#what-tuist-stores}

- **ターゲット。** 各Struoテストターゲットは、ダッシュボード上のターゲットであり、独自のカバレッジを持ちます。実行のスキームは、ターゲットのコレクターと設定を識別するバージョン管理されたスコープ（`struo.coverage.v2.<digest>`）であり、実行は同じ方法で測定された実行とのみ比較されます。
- **行。** 各ファイルの実行可能な行と、各行が実行された回数。測定対象のコミットにおけるファイルのGit blobも含まれます。
- **関数。** LLVMベースのコレクター（Rust）の場合、各ファイルの関数とその最初の行、呼び出し回数、カバーされた行が含まれます。名前はデマングルされ、ジェネリック関数は `tuist cargo test` の場合と同様に、どのくらいの型のインスタンス化であっても1回としてカウントされます。どのテストからも呼び出されなかった関数も0%で表示されます。
- **テストごとのエビデンス。** 各テストが実行したファイル。<.localized_link href="/guides/features/selective-testing/struo">選択的テスト</.localized_link>はこれから判断します。Rustの場合、これには実行したテストファイル（`tests.rs`, `src/**/tests/`, `tests/`, `benches/`, `examples/`）が含まれます。これらは行なしのテストコードとして保存され、`tuist cargo test` と同様にカバレッジの数値からは除外されます。

大きなレポートはオブジェクトストレージに保存されます。サーバーのインラインしきい値を超えるカバレッジまたはエビデンスは、Tuistが署名したURLに圧縮してアップロードされ、実行はそれを保持する代わりにアップロードを参照します。

### Git履歴 {#git-history}

各レポート実行では、Tuistの履歴ウィンドウ内のコミット、チェックアウトされたブランチのヘッド、およびコミットのファイルがアップロードされます。ファイルはTuistが既知のコミットからのGitの生差分、あるいは最初のコミットの場合はツリー全体として送信されるため、1コミットあたり数キロバイト程度です。これによりコミットがブランチ上に配置され、Tuistは選択のためにコミット同士を比較できます。

### カバレッジがレポートされない場合 {#when-coverage-isnt-reported}

Struoは、クリーンなコミットでターゲット全体を計測したテスト実行からのみカバレッジをレポートします。

- **失敗したテスト。** 失敗を含む実行はカバレッジを公開しません。
- **未コミットの変更。** 追跡対象ファイルへの未コミットの変更を含むチェックアウトでは、コミット以外のコードが計測されてしまうため、カバレッジはレポートされません。
- **部分的な実行。** 一部のテストに絞り込まれた実行は、絞り込んだターゲットについて何も報告しません。
- **選択的実行。** `--coverage-selection` を指定した実行では、対象のテストとその決定はレポートされますが、カバレッジはレポートされません。Tuistは、スキップされたテストのカバレッジをベースラインから引き継ぎます。

無視されたテスト、またはStruoが追跡できないプロセスを起動するテストは、それ自体のカバレッジは計測されません。ターゲットの残りの部分については引き続き報告されますが、そのテストのみが実行する行はカバーされたとはみなされず、<.localized_link href="/guides/features/selective-testing/struo">テスト選択</.localized_link>では常にそのテストが実行されます。Struoはこの対象となるテストの数を出力します。どのテストも計測できなかったターゲットについては何も報告されません。

## カバレッジの参照 {#querying}

ダッシュボードの **コードカバレッジ** ページには、各コミットの数値、関連するターゲットとファイル、そして各ファイルに含まれる関数が表示されます。同じデータは、<.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol サーバー</.localized_link>を通じてエージェントからも利用できます。.
