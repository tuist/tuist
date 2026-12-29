---
{
  "title": "Elixir",
  "titleTemplate": ":title · 選択的テスト · 機能 · ガイド · Tuist",
  "description": "各テストが以前の mix test --cover 実行で実行したコードに基づき、Elixirプロジェクトで変更の影響を受けないテストをスキップします。"
}
---
# Elixirの選択的テスト {#selective-testing-for-elixir}

Hexパッケージは、変更の影響を受けないテストをスキップできます。`mix test` の実行前に、最近のフル実行以降の変更がどのテストに影響するかを、各テストが過去の実行で実行したコードに基づいてTuistに問い合わせ、該当するテストのみを実行します。

## 要件 {#requirements}

- `mix test` をパッケージ経由でルーティングする<.localized_link href="/guides/get-started/elixir-project">共通のElixirセットアップ</.localized_link>
- <.localized_link href="/guides/features/test-code-coverage/elixir">コードカバレッジ</.localized_link>をCI実行で取得するには、`--cover`または`coverage: [enabled: true]`を使用します。すべてのテストを実行するテスト実行は、各テストが実行したコードも記録します。これが、各テスト実行が選択の基準とするものです
- Gitリポジトリ内のプロジェクト
- **十分な頻度でのフルテスト実行** すべてのテストを実行するテスト実行がベースラインとなり、選択的テスト実行はそのコミット履歴内の直近のものと比較します。Hexパッケージ1.8.0以降では、プロジェクトの<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>がどのCI実行をベースラインとするかを決定します。デフォルトでは、デフォルトブランチでのすべてのテスト実行が対象です。それより前のバージョンでは、次のように自分で設定します [すべてのテストを自分で実行する](#running-every-test-yourself) で説明しています。

## セットアップ {#setup}

カバレッジ戦略を設定し、`mix.exs`の`tuist`オプションでカバレッジを有効にします:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true]
    ]
  ]
end
```

次にテストを実行します。

```sh
mix test
```

ローカルでの `mix test` は、Tuistを使用しない場合と同様にすべてのテストを実行します。ローカルでも選択的テストを有効にするには、`local: true` を設定します。:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage, local: true],
      coverage: [enabled: true]
    ]
  ]
end
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL=1` を設定すると、その実行限りでローカルの選択的テストが有効になり、`TUIST_TEST_SELECTIVE_TESTING_LOCAL=0` を設定すると、プロジェクトの設定に関わらず無効になります。テストをスキップした実行では、スキップしたテスト数が出力に表示されます。

### CIでのブランチルール {#branch-rules-on-ci}

CIでは、プロジェクトの<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>が、各テスト実行でテストを選択するかすべて実行するか、および各テストの実行内容を記録するかどうかを決定するため、どのブランチでも同じ`mix test`が機能します。デフォルトでは、デフォルトブランチでのテスト実行はすべてのテストを実行し、その証拠の更新が必要な場合に各テストの実行内容を記録し、他のすべてのブランチでは選択的テストを行います。ルールの変更は **プロジェクト設定 → テスト選択** ダッシュボードで行います。<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>には、デフォルトブランチに直接プッシュするチーム、リリースブランチ、およびマージキューの例が記載されています。

このルールにはHexパッケージ1.8.0以降が必要です。それより前のバージョンでは、CI上のすべてのテスト実行が選択的テストを行うため、次のように自分ですべてのテストを実行してください [すべてのテストを自分で実行する](#running-every-test-yourself) で説明しています。

### 追跡ファイル {#tracked-files}

テストが読み込むフィクスチャなど、カバレッジには表示されないもののテストに影響を与えるファイルがあります。追跡ファイルの変更は、すべてのテストを実行させます。Tuistはデフォルトで、リポジトリのどの階層でもこれらを追跡します:

- `mix.exs` と `mix.lock`
- `config/**` と `test_helper.exs`
- `priv/repo/migrations/**` (マイグレーションはすべてのデータベーステストが実行されるスキーマを変更するため)
- `.tool-versions`, `mise.toml` と `.mise.toml`

`tracked_files` に、`mix.exs` からの相対グロブとして独自のパターンを追加します。`!` で始まるパターンは、Tuistがデフォルトで追跡するものを含め、ファイルを除外します:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage, tracked_files: ["test/fixtures/**", "!config/dev.exs"]],
      coverage: [enabled: true]
    ]
  ]
end
```

> [!NOTE]
> **デフォルトはどこでもマッチし、独自のパターンはプロジェクト内でマッチします**
>
> - **Tuistのデフォルト** リポジトリの任意の階層でマッチします。`**/mix.lock` は、プロジェクトの `mix.lock`、それより上位のディレクトリにあるもの、およびリポジトリ内の他のすべてのプロジェクトのものとマッチします。
> - **独自のパターン**,  (除外パターンを含みます) は、`mix.exs` のディレクトリからの相対パスです。`server/` にあるプロジェクトの場合:, `test/fixtures/**` は `server/test/fixtures/**` を追跡し、`!**/mise.toml` は `server/` 配下の `mise.toml` ファイルの追跡のみを停止します。
>
> したがって、除外パターンでは他のプロジェクトのファイルがデフォルトにマッチするのを防ぐことはできません。その場合は [カバレッジパス](#monorepos) を使用します。

### モノレポ {#monorepos}

デフォルトの追跡ファイルはどの階層でもマッチするため、他のプロジェクトを含むリポジトリでは、他のプロジェクトの `mix.lock` や `mise.toml` の変更がすべてのテストを実行させてしまいます。<.localized_link href="/guides/features/test-code-coverage/elixir#coverage-paths">カバレッジパス</.localized_link>を使用して、自分のプロジェクトに属するファイルを指定してください:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true, paths: ["**", "../shared/**"]]
    ]
  ]
end
```

Tuistはこれらを2つのステップで適用します:

1. **まずパスを適用します。** パスの外にある変更ファイルは除外されます。これらはテストを選択せず、すべてのテストを実行させることもありません。
2. **次に残ったファイルに対して追跡ファイルを適用します。** Tuistのデフォルトを含む追跡ファイルのパターンが、残った変更ファイルに対してマッチングされます。

`paths`はデフォルトの動作をオフにするものではなく、デフォルトがどのファイルを参照するかを決定します。`server/`内のプロジェクトで`paths: ["**"]`を指定した場合、`atlas/mise.toml`への変更は最初のステップで除外されますが、`server/mise.toml`への変更はデフォルトの`**/mise.toml`に引き続きマッチし、すべてのテストが実行されます。独自のファイルの追跡を停止するには、`!`パターンを [`tracked_files`](#tracked-files).

リポジトリ内のパス依存関係の`lib`および`priv`ディレクトリは、自動的にパスに追加されます。パス外のコードを実行するテストは、そのコードが変更されても選択されないため、テストが実行する共有コードをリストアップしてください。`paths`を指定しない場合、リポジトリ全体が対象となります。

### すべてのテストを自分で実行する {#running-every-test-yourself}

> [!WARNING]
> **これらの設定はブランチルールより優先されます**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE`および`coverage`内の`scope`は、プロジェクトのブランチルールによる決定よりも優先されます。これらは、ルールを無視する1.8.0より前のHexパッケージで使用するか、特定のジョブの動作を意図的に変更する場合に使用します。

デフォルトブランチのCIジョブなど、すべてのテストを実行する必要がある実行では、`TUIST_TEST_SELECTIVE_TESTING=0` を設定して選択的テストを無効にします。.

#### 各テストの実行内容の記録 {#recording-what-each-test-executed}

Tuistは各テストが実行したコードに基づいて選択を行いますが、これはテストにスコープを限定したカバレッジで実行されたテスト実行のみが記録します。独自のスコープを指定しない場合、ブランチルールが選択します。それより前のHexパッケージでは、カバレッジ戦略が設定されている場合、選択をオフにするテスト実行でもデフォルトでカバレッジがテストにスコープ限定されます。テスト実行のカバレッジのみを報告するには、スコープをテスト実行に限定します。

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true, scope: :run]
    ]
  ]
end
```

記録を行うとテストモジュールが1つずつ実行されるため、シャーディングしない限り記録を行うテスト実行は時間がかかります。実行にスコープを限定したテスト実行は、スイートの並行性を維持します。`TUIST_TEST_COVERAGE` (`1`/`0`) はカバレッジを有効または無効にし、`TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`）は設定に関係なく1回の実行に対するスコープを設定するため、CIでデフォルトブランチのみを記録できます。

| 実行の動作 | コマンド |
| --- | --- |
| すべてのテストを実行し、各テストの実行内容を記録します（デフォルトブランチ） | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| すべてのテストを実行し、カバレッジをレポートします | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| 選択的テストを行い、カバレッジをレポートして各テストの実行内容を記録します | `TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| 選択的テストを行い、カバレッジをレポートします | `TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| カバレッジなしで選択的テストを行います | `TUIST_TEST_COVERAGE=0 mix test` |

コマンドは設定でカバレッジがオンになっている（`coverage: [enabled: true]`、または`--cover`を渡す）ことを前提としています。明示的な`--cover`は常にカバレッジを収集します。

記録なしで選択的テストを行う実行は、そのことを出力に表示します。Tuistの選択基準を更新しないため、パスしたテストは次回も同じ記録から再判断され、前回の記録実行以降に追加されたテストは常に実行されます。カバレッジなしの実行は、テストが失敗した場合にも後続の選択のための痕跡を残しません。デフォルトブランチでは記録を行う実行を維持してください。これにより記録が更新され、選択的テストで見落とされたものを捕捉できます。

## 仕組み {#how-it-works}

すべての`mix test`実行は、テストを実行する前にTuistに変更がどのテストに影響するかを問い合わせ、その決定内容を出力します。

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 modules: MyApp.BillingTest, MyApp.MailerTest
```

- 選択されたテストがないテストモジュールは実行から除外されます。他のモジュール内では、Tuistが選択しなかったテストはフィルターによって除外されます。
- 新しいテスト、前回失敗したテスト、変更されたテストファイル内のテスト、およびカバレッジが記録されていないテストは常に実行されます。
- <.localized_link href="/guides/features/test-sharding/elixir">テストシャーディング</.localized_link>を使用する場合, `mix tuist.test.build`は一度だけ選択を行い、選択されたテストのみを計画するため、各シャードはそれらのテストのみを実行します。
- 隔離されたテストは、これまでと同様にスキップされ続けます。
- Umbrellaのルートは選択されません。各アプリケーション内で選択を実行してください。

カバレッジが適用されない場合があり、その理由が出力に表示されます。その場合、すべてのテストが実行されます。これは、最近のベースラインがない場合や、 [追跡ファイル](#tracked-files) が変更された場合、またはTuistがチェックアウトされたコミットやベースラインのファイルを持っていないため比較できない場合（`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: coverage-based test selection not applied: tracked_file_changed (mix.lock), so every test runs.
```

どのテストのカバレッジにも含まれず、どのパターンでも追跡されていない変更ファイルは、テストを選択しません。選択処理によって実行が失敗することはありません。Tuistに接続できない場合は、警告が表示された上ですべてのテストが実行されます。

テスト実行の **選択的テスト** タブでは、ダッシュボード上で各テストの決定内容とその理由、変更されたファイルが表示され、 **設定** タブでは、その実行で使用されたすべての追跡ファイルパターンが表示されます。

> [!NOTE]
> **制限事項**
>
> カバレッジはテストが実行するコードのみを把握します。実際の入力がフィクスチャ、データベース、ネットワーク、または環境であるテストは、カバレッジ対象のコードが変更されなくても失敗する可能性があるため、デフォルトブランチでの完全な実行が重要になります。

> [!TIP]
> **テストカバレッジ**
>
> 選択的実行では、スキップされたテストは除外されます。Tuistの<.localized_link href="/guides/features/test-code-coverage/elixir">コードカバレッジ</.localized_link>は、代わりに以前の実行からそれらのカバレッジを引き継ぐため、コミット全体のカバレッジ数値は完全なまま保たれます。
