---
{
  "title": "Xcodeの不安定なテスト",
  "titleTemplate": ":title · 不安定なテスト · テストインサイト · 機能 · ガイド · Tuist",
  "description": "Tuistを使って、Xcodeプロジェクトの不安定なテストを検出、管理、隔離します。"
}
---
# Xcodeの不安定なテスト {#xcode-flaky-tests}

> [!IMPORTANT]
> **要件**
>
> - <.localized_link href="/guides/features/test-insights/xcode">Xcodeのテストインサイト</.localized_link>が設定されていること。Tuistは、各テスト実行でアップロードされたテストインサイトイベントから不安定なテストを検出します。

<!-- @snippet: ./_intro -->

![不安定なテストページ](/images/guides/features/test-insights/flaky-tests-page.png)

## 不安定なテストの検出方法 {#how-it-works}

Tuistは次の2つの方法で不安定なテストを検出します。

### テストのリトライ {#test-retries}

リトライ機能を有効にしてテストを実行すると、Tuistは各試行の結果を分析します。テストが一部の試行で失敗し、他の試行で成功した場合、それは不安定なテストとしてマークされます。

`tuist xcodebuild test` を介して `-retry-tests-on-failure` または `-test-iterations` を渡します:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -retry-tests-on-failure \
  -test-iterations 3
```

![不安定なテストケースの詳細](/images/guides/features/test-insights/flaky-test-case-detail.png)

<!-- @snippet: ./_xcode-cross-run -->

<!-- @snippet: ./_managing -->

## 不安定なテストの隔離 {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

隔離されたテストは、次の2つのモードのいずれかにあります。

- **ミュート**: テストは引き続き実行されますが、`tuist xcodebuild test` が失敗をマスクします。失敗は引き続き不安定なテスト検出器にフィードされるため、ビルドを中断せずにテストの監視を続けることができます。積極的に調査しているテストにはこのモードを選択してください。
- **スキップ**: xcodebuild は `-skip-testing <identifier>` を受け取るため、テストは開始されません。新しい結果は生成されず、再度有効にするまで不安定なテストダッシュボードから除外されます。テストが壊れている、遅い、または非常に不安定で実行してもCI時間を無駄にするだけの場合は、このモードを選択してください。

<!-- @snippet: ./_quarantined-passing -->

### テストの実行 {#running-tests}

`tuist xcodebuild test` は両方のモードを自動的に適用するパススルーラッパーです。xcodebuild を呼び出すのと同じように使用します。

```sh
tuist xcodebuild test -scheme MyScheme
```

スキップされたテストは `-skip-testing <identifier>` として xcodebuild の呼び出しに追加され、開始されません。ミュートされたテストは通常通り実行されます。失敗した場合、その失敗は結果のビルドステータスでマスクされます。

#### 隔離のバイパス {#bypassing-quarantine}

`tuist xcodebuild test` は `--skip-quarantine` を受け付け、ミュートおよびスキップされたテストを含むすべてを実行します。

```sh
tuist xcodebuild test --skip-quarantine -scheme MyScheme
```

#### xcodebuild の直接呼び出し {#calling-xcodebuild-directly}

`tuist xcodebuild test` を経由できない場合は、`tuist test case list` を使用して、隔離されたテストを `-skip-testing` 引数に自分で展開してください。:

```sh
xcodebuild test \
  -scheme MyScheme \
  $(tuist test case list --quarantined --skip-testing)
```

これは `tuist xcodebuild test` 以外を使用する場合の安全なデフォルト動作です。ミュートされたテストの失敗マスクはそのコマンドを経由した場合にのみ発生するため、両方のモードをスキップすることで誤ったCI失敗を回避できます。より細かい制御が必要な場合は、代わりに `tuist xcodebuild test` を経由してください。

## 新規テストのストレステスト {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

テストケースは、プロジェクトのデフォルトブランチまたはそれにマージされたコミットで、過去90日間にCIで実行されていない場合に新規とみなされます。マージキューを使用する場合、キューで実行されたテストケースはキューのコミットがマージされると認識され、キューによってドロップされた場合は新規のままとなります。コミットは、TuistがCIで収集する <.localized_link href="/guides/features/test-insights/xcode#git-history">Git履歴</.localized_link> を通じて照合されます。

<!-- @snippet: ./_stress-modes -->

パススルー引数より前に渡すか、`TUIST_TEST_STRESS_NEW_TESTS` を設定してCIレーンごとにモードを変更します。

```sh
tuist xcodebuild test --stress-new-tests report -scheme MyScheme
```

<!-- @snippet: ./_stress-reruns -->

再実行時は、初回パスでビルドされたものが再利用されます。

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
