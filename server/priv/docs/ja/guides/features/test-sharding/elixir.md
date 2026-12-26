---
{
  "title": "Elixirのテストシャーディング",
  "titleTemplate": ":title · テストシャーディング · 機能 · ガイド · Tuist",
  "description": "Tuist Test Shardingを使用して、Elixirプロジェクトのテストを複数のCIランナーに分散します。"
}
---
# Elixirのテストシャーディング {#elixir-test-sharding}

Tuist Hexパッケージには、Elixirプロジェクトのテストをシャーディングするための組み込みサポートが含まれています。過去のタイミングデータに基づいてバランスの取れたシャードプランを作成するためにTuistサーバーを使用し、プロジェクトを一度だけコンパイルするため、各ランナーはすぐにテストの実行に移ることができます。

> [!IMPORTANT]
> **前提条件**
>
> - CIのシャーディングジョブを設定する前に、<.localized_link href="/guides/get-started/elixir-project">共有のElixirセットアップ</.localized_link>を完了させてください。

## 仕組み {#how-it-works}

テストシャーディングは2つのフェーズからなるワークフローに従います。

1. **ビルドフェーズ:** Tuistはテスト用にプロジェクトをコンパイルし、テストファイルを列挙して、 **シャードプラン** をサーバー上に作成します。サーバーは過去30日間のテストのタイミングデータを使用して、各シャードの所要時間がほぼ同等になるようにテストを分散します。ビルドフェーズはビルドをアップロードし、 **シャードマトリクス** を出力します。CIシステムはこれを使用して並列ランナーを起動します。
2. **テストフェーズ:** 各CIランナーは **シャードインデックス**, を受け取り、ビルドをダウンロードして、そのシャードに割り当てられたテストのみを実行します。

> [!NOTE]
> 登録済みのTuist Linuxランナーでは、シャードビルドにローカルアーティファクトストレージを使用できます。このようなビルドを使用するすべてのシャードは、同じサイトの登録済みランナーで実行する必要があります。ワークフローを他のランナーに移動する場合は、ローカルストレージを無効にしてビルドを再実行してください。

テストはファイル単位で分散されます。ファイル内のすべてのテストは同じシャードで実行されます。Tuistがまだ確認していないテストには推定値が使用されるため、プロジェクトの最初のプランは後続のプランよりもバランスが劣ります。

## ビルドフェーズ {#build-phase}

`tuist.test.build`タスクを使用してテストシャーディングを準備します。

```sh
MIX_ENV=test mix compile --warnings-as-errors
MIX_ENV=test mix tuist.test.build --shard-max 5
```

共有セットアップでインストールされたエイリアスを使用して、
シャーディングタスクを呼び出す前にコンパイルを実行してください。クリーンなチェックアウト時、Mixは
`tuist.test.build`を検出する際に依存関係をコンパイルすることがあり、Tuistの依存関係キャッシュがそれらを復元する機会を得られないことがあります。
明示的なコンパイルは、シャーディングタスクと同じテスト環境で実行されます。

このタスク:
1. テスト環境でプロジェクトをコンパイルします
2. 過去のタイミングデータを使用してTuistサーバー上にシャードプランを作成します
3. シャードで再度コンパイルされないようにビルドをアップロードします
4. CIシステム用のシャードマトリクスを出力します

### ビルドオプション {#build-options}

| オプション | 説明 |
|--------|-------------|
| `--shard-max <N>` | シャードの最大数（デフォルト: 2） |
| `--shard-min <N>` | シャードの最小数 |
| `--shard-total <N>` | 範囲ではなく正確なシャード数 |
| `--shard-max-duration <MS>` | シャードあたりの目標最大時間（ミリ秒） |
| `--shard-reference <REF>` | シャードがプランを検索するための名前 |
| `--no-upload` | ビルドをアップロードせずにシャードを計画し、各シャードが個別にコンパイルを実行します |

その他のすべての引数は `mix compile` に転送されます.

シャードリファレンスはCIの環境変数（`GITHUB_RUN_ID`, `CI_PIPELINE_ID`, `CIRCLE_WORKFLOW_ID`, `BUILDKITE_BUILD_ID`）から自動的に派生するか、`TUIST_SHARD_REFERENCE` 環境変数で明示的に設定できます。これらのプロバイダー以外では、ビルドフェーズと1回のパイプライン実行のシャードで共有される値に設定する必要があります。GitHub Actionsでは、リファレンスに実行試行回数も含まれます。失敗したジョブのみを再実行する場合は、シャードジョブで新しいリファレンスを派生させるのではなく、元のビルドジョブのリファレンスを渡してください。

## テストフェーズ {#test-phase}

`TUIST_SHARD_INDEX` が設定されている場合、パッケージはサーバーからシャードの割り当てを取得し、ビルドをダウンロードして、コンパイルせずに割り当てられたテストファイルのみを実行します。コールドランナーでは、タスクを呼び出す前にSDKをブートストラップし、そのパスをロードしてください。

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix do deps.compile tuist_ex --include-children + deps.loadpaths --no-compile --no-deps-check + tuist.test
```

MixのワーカープロセスでSDKをコンパイルしても、親プロセスにはロードされません。明示的な `deps.loadpaths` ステップにより、ビルドをダウンロードする前にタスク検出が残りの依存関係をコンパイルするのを防ぎます。この単一コマンド形式は、プロジェクトのテスト準備エイリアスを維持します。そのセットアップコマンドがコンパイルをトリガーする場合は、以下の個別のセットアップシーケンスを使用してください。

渡したテストファイルやディレクトリにより、シャードはさらに絞り込まれます。シャード内かつ選択範囲内のファイルのみが実行されます。テストが存在しないシャードは正常に終了します。

すべてのシャードの結果はダッシュボードに1回のテスト実行として集約され、その **シャード** セクションに各シャードの所要時間が表示されます。

テストより前にセットアップを実行する必要がある場合は、まずアプリケーションを起動せずにビルドをダウンロードしてください。

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix do deps.compile tuist_ex --include-children + deps.loadpaths --no-compile --no-deps-check + tuist.test --prepare-only
```

コンパイルを無効にして、別のプロセスでセットアップを実行します。たとえば、Ectoプロジェクトでは次のようにしてデータベースを作成およびマイグレーションできます。

```sh
MIX_ENV=test mix run --no-start --no-compile --no-deps-check -e 'Mix.Tasks.Ecto.Create.run([]); Mix.Tasks.Ecto.Migrate.run([])'
```

その他のプロジェクト固有の準備はすべてこのフェーズで行います。コンパイルエイリアスは、ブートストラップ作業を行う前に `--no-compile` も尊重する必要があります。Mixはリストエイリアスの最後のタスクにのみフラグを転送するため、それより前の無条件の `deps.compile` は引き続き実行されます。<.localized_link href="/guides/features/cache/elixir-advanced#manual-compile-integration">手動コンパイル統合</.localized_link>のガード付きエイリアスを参照してください。.

次に、シャードを実行する前に、コンパイルせずに復元されたSDKをロードします。これにより、ソースがダウンロードされたビルドよりも新しい場合に、タスク検出がパス依存関係をコンパイルするのも防ぎます。

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix do deps.loadpaths --no-compile --no-deps-check + tuist.test --no-download
```

両方のコマンドには同じシャードリファレンスが必要です。`--prepare-only` はアップロードされたビルドを必要とし、`--no-download` は準備されたアプリケーションアーティファクトがない場合に失敗します。`--no-download` は、リトライ時を含め、プロジェクトのテスト準備エイリアスを明示的にスキップし、セットアップステップをスキップしたときに通知を出力します。通常の実行では、`--no-compile --no-deps-check` を転送してもエイリアスが保持されます。データベースマイグレーションを別のプロセスに保持することで、マイグレーション回帰テストがそれらのモジュール自体をロードする際のモジュール再定義警告も回避できます。

異なる環境をテストする場合は、`--scheme clickhouse-current` や `--scheme clickhouse-floor` などの安定した `--scheme` ラベルを渡します。異なるラベルの結果は、同じ構成の不安定な再実行としては扱われません。

### シャードに必要なもの {#what-the-shards-need}

アップロードされるビルドは `_build/test` ディレクトリです。各シャードランナーにはまだ次のものが必要です。
- ビルドフェーズと同じチェックアウト
- 同じElixirおよびErlang/OTPのバージョン
- `mix deps.get` による依存関係のソース

アンブレラプロジェクトのルートからのシャーディングは、まだサポートされていません。どちらのフェーズも、いずれかのアプリケーション内で実行してください。

## 継続的インテグレーション {#continuous-integration}

### GitHub Actions {#github-actions}

GitHub Actionsでは、ビルドフェーズがシャードインデックスをステップの `matrix` 出力に書き込みます。マトリクス戦略を使用してシャードを並列実行します。

```yaml
name: Tests
on: [pull_request]

env:
  MIX_ENV: test
  TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}

jobs:
  build:
    name: Build test shards
    runs-on: ubuntu-latest
    outputs:
      matrix: ${{ steps.build.outputs.matrix }}
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          elixir-version: '1.18'
          otp-version: '27'
      - run: mix deps.get
      - run: mix compile --warnings-as-errors
      - id: build
        run: mix tuist.test.build --shard-max 5

  test:
    name: "Shard #${{ matrix.shard }}"
    needs: build
    runs-on: ubuntu-latest
    strategy:
      fail-fast: false
      matrix:
        shard: ${{ fromJson(needs.build.outputs.matrix).shard }}
    env:
      TUIST_SHARD_INDEX: ${{ matrix.shard }}
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          elixir-version: '1.18'
          otp-version: '27'
      - run: mix deps.get
      - run: mix do deps.compile tuist_ex --include-children + deps.loadpaths --no-compile --no-deps-check + tuist.test --prepare-only
      # Ecto example: keep all project-specific test preparation here.
      # The project's compile alias must honor --no-compile (see above).
      - run: mix run --no-start --no-compile --no-deps-check -e 'Mix.Tasks.Ecto.Create.run([]); Mix.Tasks.Ecto.Migrate.run([])'
      - run: mix do deps.loadpaths --no-compile --no-deps-check + tuist.test --no-download
```

### その他のプロバイダー {#other-providers}

GitHub Actions以外では、ビルドフェーズがプランを `.tuist-shard-matrix.json` に書き込みます:

```json
{
  "reference": "gitlab-1234",
  "shard_count": 2,
  "shards": [
    {
      "index": 0,
      "test_targets": ["MyApp.AccountsTest", "MyApp.CheckoutTest"],
      "estimated_duration_ms": 41000
    },
    {
      "index": 1,
      "test_targets": ["MyAppWeb.PageControllerTest"],
      "estimated_duration_ms": 39500
    }
  ]
}
```

`shard_count` を使用して並列ジョブを設定し、各ジョブに `0` から `shard_count - 1` までの `TUIST_SHARD_INDEX` を割り当てます。Tuistがリファレンスを派生しないプロバイダーでは、すべてのジョブに同じ `TUIST_SHARD_REFERENCE` も指定します.
