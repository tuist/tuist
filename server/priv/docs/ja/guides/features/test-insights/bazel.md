---
{
  "title": "Bazel Test Insights",
  "titleTemplate": ":title · Test Insights · 機能 · ガイド · Tuist",
  "description": "TuistダッシュボードでBazelのテスト分析を追跡し、テストのパフォーマンスと信頼性を監視します。"
}
---
# Bazel Test Insights {#bazel-test-insights}

> [!IMPORTANT]
> **必要条件**
>
> - <.localized_link href="/guides/get-started/bazel-project">Bazelプロジェクトを始める</.localized_link>で説明されているように、`tuist bazel setup` で接続されたBazelワークスペース.

`tuist bazel setup` は `.bazelrc.tuist` でケースごとのレポートを構成するため、通常の `bazel test` は他のすべてのビルドシステムと同じダッシュボードに個々のテストケースをレポートします。

```bash
bazel test //app:tests
```

<.localized_link href="/guides/features/test-insights/flaky-tests/bazel">隔離</.localized_link>も適用するには、代わりにTuistのラッパーを介してテストを実行します。`--` 以降の引数は `bazel test` に転送されます。:

```bash
tuist bazel test -- //app:tests
```

## 追跡される内容 {#what-is-tracked}

Tuistは `test.xml` レポートを解析し、Bazelが各テストターゲット用に生成する `test.log` 出力をキャプチャして、共有のテスト実行モデルに集約します。各実行は以下の内容を記録します。

- 個々のテストケースの合格、失敗、スキップのステータスと、所要時間。
- テストターゲット、クラス、およびスイートの構造。
- Bazelが不安定なテストの再試行を行うように構成されている場合の、再試行回数。
- ターゲットの `test.log` からキャプチャされた失敗の出力。.

各 **テスト実行**, **テストケース**, および個別のテストページは、他のビルドシステムの場合と同様に、Bazelでも同じように機能します。

## ケースごとのJUnitレポートの出力 {#per-case-junit-reports}

ケースごとの行は、テストターゲットがBazelから提供される `$XML_OUTPUT_FILE` パスにJUnitの `test.xml` を書き出すことに依存します。ランナーがこれを書き出さない場合、Bazelはターゲットにちなんで名付けられた合成された1ケースのレポートにフォールバックし、Tuistはターゲットごとに1つの行を表示します（ **Bazelターゲット** テストケースリスト内）と表示され、生の `test.log` は実行ページで引き続き利用できます。

ほとんどのBazelテストルールはすでに実際の `test.xml` を生成します。:

- `java_test` および `kt_jvm_test`: JUnitが組み込まれています。
- `cc_test` とGoogleTest: 最新のgtestに対してコンパイルされている場合、ランナーがJUnitを書き出します。古いセットアップでは `--gtest_output=xml:$XML_OUTPUT_FILE` が必要です。.
- `py_test`: `--junitxml=$XML_OUTPUT_FILE` を指定してpytestを使用するか、`rules_python` のpytestランナーを使用します。
- `go_test`: `go test -json` を `gotestsum --junitfile=$XML_OUTPUT_FILE` にパイプするか、JUnitを出力するヘルパーでラップします。

`rules_rust` および `rules_rs` からの `rust_test` は標準の `libtest` ハーネスを実行しますが、これは安定版RustではJUnitを書き出しません。テストターゲットを、`libtest` の出力を解析して `$XML_OUTPUT_FILE` にJUnitを書き出すスクリプトでラップします。これにより、Tuistでケースごとの行が保持され、同じ実行が単一のBazelテストターゲットのままになります。

## テストの識別 {#test-identity}

ケースはターゲットラベル、クラス名（フォールバックとしてスイート名）、およびテスト名によって識別されます。これにより、異なるクラス内の同名のメソッドが個別に保持されます。異なる囲みスイート名を使用していた古いレポートは、古い識別子の下でその履歴を保持します。古い識別子に適用された状態の変更は新しい識別子に再適用する必要があり、コマンドは失敗が古い識別子に一致したときに警告を出すため、どのポリシーを移動すべきかがわかります。

## CIコンテキストの提供 {#providing-ci-context}

TuistはBazelのビルドメタデータからgitのコミットとブランチの情報を読み取るため、同じコミットでの実行を環境間で比較できます。ほとんどの継続的インテグレーションシステムはすでにこれらを設定しています。設定されていない場合は、明示的に渡します。

```bash
tuist bazel test -- \
  --build_metadata=CI=true \
  --build_metadata=GIT_COMMIT="$GIT_COMMIT" \
  --build_metadata=GIT_BRANCH="$GIT_BRANCH" //app:tests
```

同じ `--build_metadata` フラグは、<.localized_link href="/guides/features/build-insights/bazel#custom-metadata">Bazel build insights</.localized_link>ページで呼び出しにタグを付けるために説明されているものであり、1つのフラグセットで両方の画面をカバーします。

## 不安定なテストと隔離 {#flaky-tests-and-quarantine}

再試行、実行をまたいだ不安定さの検出、およびケースごとの隔離（ミュートとスキップ）はすべて `tuist bazel test` を介して機能します。完全なワークフローについては、<.localized_link href="/guides/features/test-insights/flaky-tests/bazel">Bazelの不安定なテスト</.localized_link>を参照してください。

## データ保持 {#data-retention}

Tuistは、テスト実行を生成したBazelの呼び出し、そのログ、および保留中のテスト取り込みレコードを90日間保持します。テストケースとその実行履歴は他のすべてのビルドシステムと同じモデルを使用し、その期間の対象外です。完全なポリシーについては、<.localized_link href="/guides/server/data-retention">データ保持</.localized_link>を参照してください。
