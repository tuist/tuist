---
{
  "title": "Bazelの不安定なテスト",
  "titleTemplate": ":title · 不安定なテスト · テストインサイト · 機能 · ガイド · Tuist",
  "description": "不安定なBazelテストを検出し、失敗をミュートし、隔離されたターゲットをスキップします。"
}
---
# Bazelの不安定なテスト {#bazel-flaky-tests}

> [!IMPORTANT]
> **前提条件**
>
> - <.localized_link href="/guides/features/test-insights/bazel">Bazelテストインサイト</.localized_link> configured through `tuist bazel setup`.

<!-- @snippet: ./_intro -->

## 不安定なテストの検出方法 {#how-it-works}

Tuistは、Bazelの `test.xml` レポートから個別のケースを使用して、CIにおけるリトライ間、および同じコミットとターゲット選択の実行間での一貫性のない結果を検出します。ローカル実行は引き続き表示されますが、テストケースを自動的に不安定としてフラグ立てすることはありません。

### テストのリトライ {#test-retries}

リトライはオプションであり、隔離とは独立しています。`--flaky_test_attempts=3` は、最大 **Bazelの合計3回の試行** までのテストごとの試行であり、3回の追加リトライではありません。`.bazelrc` の既存のリトライ設定を維持するか、明示的に渡します:

```sh
tuist bazel test -- --flaky_test_attempts=3 //app:tests
```

Tuistが結果を観測するには、リトライが実際に実行される必要があります。Bazelターゲットの不安定なテストのサマリーだけでは、どの個別のケースが不安定であったかを特定できません。

### 実行をまたいだ検出 {#cross-run-detection}

実行を比較するには、コミットとブランチのメタデータが必要です。ビルド環境がまだそれを公開していない場合は、提供してください:

```sh
tuist bazel test -- \
  --build_metadata=CI=true \
  --build_metadata=GIT_COMMIT="$GIT_COMMIT" \
  --build_metadata=GIT_BRANCH="$GIT_BRANCH" //app:tests
```

ケースは、ターゲットラベル、クラス名（フォールバックとしてスイート名）、およびテスト名によって識別されます。詳細は<.localized_link href="/guides/features/test-insights/bazel">Bazelテストインサイト</.localized_link>を参照してください。.

<!-- @snippet: ./_managing -->

## 不安定なテストの隔離 {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

`tuist bazel test` は、呼び出しごとに隔離ポリシーを取得し、基礎となる `bazel test` 実行に適用します。通常の `bazel test` もテスト結果を報告しますが、隔離は適用しません:

```sh
tuist bazel test -- //app:tests
```

`--` 以降の引数は `bazel test` に転送されます。`--path` を使用してプロジェクトと作業ディレクトリを選択し、`--bazel` を使用して `bazelisk` などの別の実行ファイルを選択します。`--config=ci` のような名前付きBazel設定はオプションであり、同じように機能します。

### ミュート {#mute}

主要な隔離ワークフローとして **ミュート** を利用します。ミュートされたケースは実行を継続し、その失敗は表示されたままとなり、正常な兄弟ケースも引き続き結果に影響します。Tuistは、レポートが失敗した各ターゲット内のすべての失敗をミュートされたケースに帰属させる場合にのみ、Bazelのテスト失敗の終了ステータスを成功に変更します。ビルドエラー、タイムアウト、中断された実行、不足または不完全なレポート、およびミュートセット外の失敗は、Bazelの失敗ステータスを維持します。

### スキップ {#skip}

スキップはBazelターゲットごとに機能します。Bazelはすべてのテストフレームワークで個別のケースをフィルタリングできないため、1つのケースをスキップすると、正常なケースを含むターゲット全体が除外されます。優先すべきは **ミュート** です。ターゲット全体を除外する意図がある場合を除きます。コマンドは除外されたすべてのターゲットラベルを出力するため、ビルドログには隔離ポリシーによって除外された内容が表示されます。

スキップされたターゲットが存在しない場合、Tuistは警告でその名前を出力し、その除外を行わずに実行します。古いケースを次の状態に戻してください: **有効** にして、ポリシーを完全に削除します。テストターゲットが残っていない場合、Bazelは通常の「テストが見つかりません」という終了ステータスを維持します。

<!-- @snippet: ./_quarantined-passing -->

### 隔離されたテストの再実行 {#running-quarantined-tests-again}

修正を調査または検証するには、隔離ポリシーをバイパスします:

```sh
tuist bazel test --no-quarantine -- --nocache_test_results //app:tests
```

ケースを次の状態に戻してください: **有効** にして、後続の通常の実行にターゲットを含めます。スキップされたケースは、明示的に含まれるまで新しい実行を生成しないため、成功した新しい実行に基づく自動化は、それらを回復する前に検証実行が必要です。

### 制限事項 {#limitations}

- 明示的な `--build_event_json_file` または `--target_pattern_file` は、アクティブな隔離と組み合わせることはできません。ターゲットパターンを直接渡してください。
- Tuistが隔離ポリシーを取得できない場合、コマンドはテストを実行する前に停止します。部分的なポリシーが適用されることはありません。意図的にポリシーなしで実行したい場合は、`--no-quarantine` を使用してください。
- 古いスイートベースのIDで記録されたミュートに一致する失敗はブロックのままとなり、コマンドは再適用するポリシーの名前を出力します。

Bazelの [テストフィルタ](https://bazel.build/docs/user-manual#test-filter), [コマンドオプション](https://bazel.build/reference/command-line-reference)、および [ビルドイベントの説明](https://bazel.build/remote/bep-glossary) 基盤となる動作に関する。

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
