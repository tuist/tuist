---
{
  "title": "生成されたXcodeプロジェクト",
  "titleTemplate": ":title · 不安定なテスト · テストインサイト · 機能 · ガイド · Tuist",
  "description": "Tuistで生成されたXcodeプロジェクトにおいて、不安定なテストを検出、管理、隔離します。"
}
---
# 生成されたXcodeプロジェクト {#generated-xcode-project-flaky-tests}

> [!重要]
> **前提条件**
>
> - <.localized_link href="/guides/features/test-insights/xcode">Xcodeテストインサイト</.localized_link>が設定されていること（自動生成されたスキームには`tuist inspect test`ポストアクションが含まれています。カスタムスキームには手動で追加する必要があります）。

<!-- @snippet: ./_intro -->

![不安定なテストページ](/images/guides/features/test-insights/flaky-tests-page.png)

## 不安定なテストの検出方法 {#how-it-works}

Tuistは不安定なテストを次の2つの方法で検出します。

### テストのリトライ {#test-retries}

リトライ機能を使用してテストを実行すると、Tuistは各試行の結果を分析します。テストが一部の試行で失敗し、他の試行で成功した場合、それは不安定なテストとしてマークされます。

`tuist test`に`-retry-tests-on-failure`または`-test-iterations`を渡します:

```sh
tuist test MyScheme -- -retry-tests-on-failure -test-iterations 3
```

![不安定なテストケースの詳細](/images/guides/features/test-insights/flaky-test-case-detail.png)

<!-- @snippet: ./_xcode-cross-run -->

<!-- @snippet: ./_managing -->

## 不安定なテストの隔離 {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

隔離されたテストは、次の2つのモードのいずれかにあります。

- **ミュート**: テストは引き続き実行されますが、`tuist test`は失敗をマスクします。失敗は引き続き不安定なテスト検出器にフィードされるため、ビルドを失敗させることなくテストを監視し続けることができます。現在調査中のテストに対してこのモードを選択してください。
- **スキップ**: xcodebuildは`-skip-testing <identifier>`を受け取るため、テストは開始されません。新しい結果は生成されず、再度有効にするまで不安定なテストダッシュボードから削除されます。テストが壊れている、遅い、または非常に不安定で実行してもCI時間を無駄にするだけの場合は、このモードを選択してください。

<!-- @snippet: ./_quarantined-passing -->

### テストの実行 {#running-tests}

`tuist test`は両方のモードを自動的に適用します。

```sh
tuist test
```

スキップされたテストは`-skip-testing`としてxcodebuildに渡され、開始されません。ミュートされたテストは通常通り実行されます。失敗した場合、その失敗は結果のビルドステータスでマスクされます。

隔離を完全にバイパスして、ミュートおよびスキップされたテストを含むすべてを実行するには:

```sh
tuist test --skip-quarantine
```

## 新しいテストのストレステスト {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

テストケースは、プロジェクトのデフォルトブランチまたはその後マージされたコミットにおいて、過去90日間にCIで実行されていない場合に新規とみなされます。マージキューの場合、キューで実行されたテストケースはキューのコミットがマージされると認識され、キューによってドロップされた場合は新規のままとなります。コミットは、TuistがCI上で収集する<.localized_link href="/guides/features/test-insights/xcode#git-history">Git履歴</.localized_link>を通じて照合されます。

<!-- @snippet: ./_stress-modes -->

どちらのモードでも、<.localized_link href="/guides/features/selective-testing/generated-xcode-project">選択的テスト</.localized_link>は、次回の実行時に不安定な新規テストケースを含むテストターゲットをスキップしません。ターゲットは再度実行され、すべてのリランに合格するまで、ゲートによってテストケースのストレステストが繰り返されます。

パススルー引数の前に渡すか、`TUIST_TEST_STRESS_NEW_TESTS`を設定してCIレーンごとにモードを変更します。

```sh
tuist test --stress-new-tests report
```

<!-- @snippet: ./_stress-reruns -->

リランは、最初のパスでビルドされたものを再利用します。

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
