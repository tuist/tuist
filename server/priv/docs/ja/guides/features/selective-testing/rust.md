---
{
  "title": "Rust",
  "titleTemplate": ":title · 選択的テスト · 機能 · ガイド · Tuist",
  "description": "過去のテスト実行で記録されたテストごとのコードカバレッジを使用して、変更の影響を受けないCargoテストをスキップします。"
}
---
# Rustの選択的テスト {#selective-testing-for-rust}

`tuist cargo test` は、変更の影響を受けないテストをスキップできます。直近のフル実行以降の変更がどのテストに影響するかを、過去の各テスト実行で記録されたコードカバレッジに基づいてTuistに問い合わせ、該当するテストのみを実行します。

## 要件 {#requirements}

- <.localized_link href="/guides/get-started/rust-project">Rustプロジェクトのセットアップ</.localized_link>
- CI実行で<.localized_link href="/guides/features/test-code-coverage/rust">コードカバレッジ</.localized_link>を有効にします。全テストを実行する際に各テストのカバレッジも記録され、これがすべての実行における選択の基準となります。
- Rustの標準テストハーネス（libtest）で、デフォルトのキャプチャ出力を使用したテスト
- Gitリポジトリ内のプロジェクト
- **十分な頻度でのフルテスト実行** 全テストの実行がベースラインとなり、選択的実行はコミット履歴内の直近のベースラインと比較します。Tuist CLI 4.221.0-rc.1以降では、プロジェクトの<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>がどのCI実行をベースラインとするかを決定します。デフォルトでは、デフォルトブランチでの全実行が対象です。それより前のバージョンでは、次のように自分で設定してください。 [全テストを手動で実行する](#running-every-test-yourself) で説明しています。

## セットアップ {#setup}

ワークスペースのルートにある `Cargo.toml` のcoverageの隣に、カバレッジ戦略を設定します:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

代わりに `tuist.toml` でTuistを設定する場合は、そこに `strategy = "coverage"` を指定した `[selective_testing]` を追加します。

その後、通常通りテストを実行します:

```sh
tuist cargo test --workspace
```

ローカル実行では、Tuistを使用しない場合と同様に全テストが実行されます。ローカルでも選択的テストを有効にするには、`local = true`を追加します。:

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
local = true
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`）を指定すると、設定に関わらず、その実行でのローカル選択のオン/オフを切り替えられます。

### CIでのブランチルール {#branch-rules-on-ci}

CIでは、プロジェクトの<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>が、各実行で選択的テストを行うか全テストを実行するか、および各テストの実行結果を記録するかを決定します。これにより、どのブランチでも同じ `tuist cargo test` コマンドが機能します。デフォルトでは、デフォルトブランチでの実行は全テストを実行し、ベースラインの更新が必要な場合に各テストの実行結果を記録します。それ以外のブランチでは選択的テストが行われます。ルールの変更は **プロジェクト設定 → テスト選択** ダッシュボードで行います。<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>には、デフォルトブランチに直接プッシュするチーム、リリースブランチ、マージキュー向けの設定例が記載されています。

このルールにはTuist CLI 4.221.0-rc.1以降が必要です。それより前のバージョンでは、CIでの全実行が選択的テストとなるため、次のように全テストを手動で実行してください。 [全テストを手動で実行する](#running-every-test-yourself) で説明しています。

### 追跡ファイル {#tracked-files}

フィクスチャやテストが読み込むリソースなど、カバレッジには表示されないがテストに影響を与えるファイルがあります。それらを `tracked_files` に、ワークスペースルートからの相対パスのグロブとしてリスト化します。いずれかのファイルが変更されると、すべてのテストが実行されます。`!` で始まるパターンは、Tuistがデフォルトで追跡するファイルを含め、ファイルを除外します。

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
tracked_files = ["tests/fixtures/**", "!**/*.md"]
```

> [!NOTE]
> **デフォルトは任意の場所でマッチし、独自のパターンはワークスペース内でマッチします**
>
> - **Tuistのデフォルト** リポジトリの任意の深さでマッチします: `Cargo.toml`, `Cargo.lock`、ビルドスクリプト（`build.rs`）、Cargo設定ファイル（`.cargo/config`, `.cargo/config.toml`）およびツールチェーンの固定ファイル（`rust-toolchain`, `rust-toolchain.toml`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/Cargo.lock` は、ワークスペース、その上位の任意のディレクトリ、およびリポジトリ内の他のすべてのプロジェクトのロックファイルにマッチします。
> - **独自のパターン**, 除外パターンを含め、ワークスペースルートからの相対パスです。ワークスペースが `cli/` にある場合、, `tests/fixtures/**` は `cli/tests/fixtures/**` を追跡し、`!**/*.md` は `cli/` 以下のMarkdownファイルの追跡のみを停止します。
>
> そのため、除外パターンでは、別のプロジェクトのファイルがデフォルトにマッチするのを防ぐことはできません。その場合は [カバレッジパス](#monorepos) を使用します。

### モノレポ {#monorepos}

デフォルトの追跡ファイルは任意の深さでマッチするため、他のプロジェクトを含むリポジトリでは、別のプロジェクトの `Cargo.lock` や `mise.toml` の変更がすべてのテストを実行させてしまいます。自分のプロジェクトに属するファイルを <.localized_link href="/guides/features/test-code-coverage/rust#coverage-paths">カバレッジパス</.localized_link> で指定してください。:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
paths = ["**", "../shared/**"]

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

`tracked_files` と同様に、パターンはワークスペースルートからの相対パスです。Tuistは以下の2つのステップでこれらを適用します:

1. **まずパス。** パスの外にある変更ファイルは破棄されます。これらはテストを選択せず、すべてのテストを実行することもありません。
2. **残ったファイルに対する追跡ファイル。** Tuistのデフォルトを含む追跡ファイルのパターンは、残った変更ファイルに対してマッチングされます。

`paths` はデフォルトの動作を無効にするのではなく、デフォルトがどのファイルを参照するかを決定します。`paths = ["**"]` を持つ `cli/` のワークスペースの場合、`server/mise.toml` の変更は最初のステップで除外されますが、`cli/Cargo.lock` の変更はデフォルトの `**/Cargo.lock` に一致し、すべてのテストが実行されます。独自のファイルの追跡を停止するには、`!` パターンを [`tracked_files`](#tracked-files).

リポジトリ内のワークスペースの `path` 依存関係の `src` ディレクトリは、自動的に paths に追加されます。paths 外のコードを実行するテストは、そのコードが変更されても選択されないため、テストが実行する共有コードをリストアップしてください。`paths` を指定しない場合、リポジトリ全体が対象となります。

### 全テストを手動で実行する {#running-every-test-yourself}

> [!WARNING]
> **これらの設定はブランチルールより優先されます**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE`およびカバレッジ設定内の`scope`は、プロジェクトのブランチルールによる決定よりも優先されます。これらは、ブランチルールを無視する4.221.0-rc.1より前のTuist CLIで使用する場合や、特定のジョブの動作を意図的に変更したい場合に利用します。

デフォルトブランチのCIジョブなど全テストを実行すべき実行では、`--no-selective-testing`（または`TUIST_TEST_SELECTIVE_TESTING=0`）を使用して選択的テストをオフにします。).

#### 各テストが実行した内容の記録 {#recording-what-each-test-executed}

Tuistは各テストが実行したコードに基づいて選択を行いますが、この情報はテストにスコープされたカバレッジを記録する実行でのみ取得されます。独自のスコープを指定しない場合、ブランチルールによってスコープが決定されます。それより前のCLIでは、カバレッジ戦略が設定されていれば、選択的テストをオフにする実行でもデフォルトでカバレッジがテストにスコープされます。その実行のカバレッジのみを報告するには、スコープを実行全体に設定します。

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
scope = "run"
```

どちらのスコープでも各テストは独立したプロセスで実行されます。runスコープでは、各テストの実行内容の記録を停止するだけです。`TUIST_TEST_COVERAGE` (`1`/`0`) はカバレッジのオン/オフを切り替え、`TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) は設定に関係なく1回の実行のスコープを設定するため、CIはデフォルトブランチでのみ記録できます。

| 実行内容 | コマンド |
| --- | --- |
| すべてのテストを実行し、各テストが実行した内容を記録します（デフォルトブランチ） | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --no-selective-testing --workspace` |
| すべてのテストを実行し、カバレッジをレポートします | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --no-selective-testing --workspace` |
| 選択し、カバレッジをレポートし、各テストが実行した内容を記録します | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --workspace` |
| 選択し、カバレッジをレポートします | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --workspace` |
| カバレッジなしで選択します | `TUIST_TEST_COVERAGE=0 tuist cargo test --workspace` |

コマンドは設定でカバレッジがオンになっていることを前提としています（`upload = true`); `TUIST_TEST_COVERAGE=1` は、オンになっていない場合に実行に対してオンにします。

記録なしで選択する実行は、そのことを出力で示します。Tuistの選択内容を更新しないため、パスしたテストは次回も同じ記録から再度決定され、最後の記録実行以降に追加されたテストは常に実行されます。カバレッジなしの実行は、テストが失敗した場合にも後続の選択のための痕跡を残しません。デフォルトブランチで記録実行を維持してください。これにより記録が更新され、選択で見逃したものを捕捉できます。

## 仕組み {#how-it-works}

`tuist cargo test` は独自のテストランナーを介してテストバイナリを実行します。カバレッジが有効な場合、または選択的テストでバイナリの一部のテストがスキップされる場合、そのバイナリの各テストは独立したプロセスで実行され、記録されるカバレッジは各テスト固有のものとなります。実行前に Tuist へ変更が影響を与えるテストを問い合わせ、その結果を出力します。

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 test binaries: store, store::integration
```

- Tuist が選択しなかったテストは、Cargo が名前フィルターで除外したテストを報告するのと同じ方法で、フィルター除外されたものとして報告されます。スキップされたテストのリストは、それがどれだけ長くても、Cargo のコマンドラインに渡されることはありません。
- 新しいテスト、前回失敗したテスト、変更されたテストファイル内のテスト、およびカバレッジが記録されていないテストは、常に実行されます。
- ドキュメントテストは常に実行されます。これらはカバレッジを記録しないため、Tuist はそれらが何に依存しているかを判断できません。
- テスト名フィルター、`--skip`, `--ignored` と `--include-ignored` は Cargo と同様に最初に適用されます。終了コード、出力順序、および fail-fast の動作は `cargo test` と同じです。.
- 選択は同じターゲットトリプルの実行と比較されます。`TUIST_SCHEME` でラベル付けされた実行は、同じラベルの実行と比較されます。
- <.localized_link href="/guides/features/test-sharding/rust">テストシャーディング</.localized_link>を使用すると、プランニングコマンド（`tuist cargo test --no-run --shard-*`）は一度だけ選択を行い、選択されたテストターゲットのみをプランニングし、各シャードは残りをスキップします。
- <.localized_link href="/guides/features/test-insights/flaky-tests/rust#quarantining">隔離されたテスト</.localized_link>は、これまで通りミュートまたはスキップされ続けます。

カバレッジが適用されない場合があります。その場合はすべてのテストが実行され、実行終了時にその理由を示す警告が表示されます。これは、最新のベースラインが存在しない場合や、`Cargo.toml` などテストに影響を与える可能性のあるファイルが変更された場合に発生します。, `Cargo.lock`、ビルドスクリプト、または [追跡対象のファイル](#tracked-files)、または Tuist がチェックアウトされたコミットのファイル、または比較対象のベースラインを持っていない場合（`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Coverage-based test selection not applied: tracked_file_changed (Cargo.lock). Every test ran.
```

チェックアウト内の未コミットの変更も変更としてカウントされ、それによってすべてのテストが実行される場合、警告には最大5件の変更がリストアップされます。どのテストのカバレッジにも含まれず、どのパターンでも追跡されていない変更ファイルは、テストを選択しません。選択処理によって実行が失敗することはありません。Tuist に接続できない場合は、警告が表示された上ですべてのテストが実行されます。

テスト実行の **選択的テスト** タブでは、各テストの選択結果とその理由、および変更されたファイルが表示されます。

> [!NOTE]
> **制限事項**
>
> - 選択は、Tuist がテスト出力を読み取れるコマンドにのみ適用されます。quiet (`-q`)、verbose (`-v`)、代替フォーマット (`--format json`, `--message-format`)、キャプチャされない出力 (`--nocapture`, `--show-output`)、およびフィルター、`--skip` 以外のテストハーネスのオプション, `--exact`, `--ignored`, `--include-ignored`, `--test-threads`、`--color` を指定すると、すべてのテストが実行されます。カスタムテストハーネス (`harness = false`) を持つターゲットは、常に全体が実行されます。
> - Cargo設定ファイル（`target.<triple>.runner`）または `CARGO_TARGET_<TRIPLE>_RUNNER` で設定した独自のターゲットランナーがTuistのランナーを置き換え、すべてのテストが実行されます。
> - カバレッジが有効な場合、または選択的テストでバイナリの一部のテストがスキップされる場合、各テストは `--exact` をテストごとに指定した場合と同様に、独立したプロセスで実行されます。同じバイナリの別のテストがそのプロセス内に残した状態（静的カウンターなど）に依存するテストは、単独で実行されたかのように動作します。
> - カバレッジは、テストが実行するコード、およびパッケージから起動するプログラム（`CARGO_BIN_EXE_<name>` など）のみを対象とします。実際の入力がフィクスチャ、リソース、ネットワーク、または環境であるテストは、カバレッジ対象のコードが変更されていなくても失敗する可能性があります。そのため、デフォルトブランチでの完全なテスト実行が重要になります。

> [テストカバレッジ]
> **テストカバレッジ**
>
> 選択的実行のカバレッジレポートには、スキップされたテストは含まれません。Tuistの<.localized_link href="/guides/features/test-code-coverage/rust">コードカバレッジ</.localized_link>は、代わりに以前の実行からそれらのカバレッジを引き継ぐため、コミット全体のカバレッジ数値が完全に保たれます。
