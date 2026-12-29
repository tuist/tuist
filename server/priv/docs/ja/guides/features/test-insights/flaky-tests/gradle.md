---
{
  "title": "Gradleの不安定なテスト",
  "titleTemplate": ":title · 不安定なテスト · テストインサイト · 機能 · ガイド · Tuist",
  "description": "Tuistを使用して、Gradleプロジェクトの不安定なテストを検出、管理、隔離します。"
}
---
# Gradleの不安定なテスト {#gradle-flaky-tests}

> [!IMPORTANT]
> **要件**
>
> - <.localized_link href="/guides/features/test-insights/gradle">Gradleのテストインサイト</.localized_link>が設定されていること。

<!-- @snippet: ./_intro -->

![不安定なテストページ](/images/guides/features/test-insights/flaky-tests-page.png)

## 不安定なテストの検出方法 {#how-it-works}

Tuistは以下の2つの方法で不安定なテストを検出します。

### テストの再試行 {#test-retries}

再試行機能を使用してテストを実行すると、Tuistは各試行の結果を分析します。テストが一部の試行で失敗し、他の試行で成功した場合、それは不安定なテストとしてマークされます。

次のものを使用できます： [Test Retryプラグイン](https://github.com/gradle/test-retry-gradle-plugin) または同様のメカニズムを使用して、失敗したテストを再実行します。Tuistは、一部の試行で成功し、他の試行で失敗するテストを検出します。

プラグインを`build.gradle.kts`に追加します:

```kotlin
plugins {
    id("org.gradle.test-retry") version "1.6.2"
}

tasks.test {
    retry {
        maxRetries = 3
        maxFailures = 5
        failOnPassedAfterRetry = false
    }
}
```

![不安定なテストケースの詳細](/images/guides/features/test-insights/flaky-test-case-detail.png)

### 実行間検出 {#cross-run-detection}

テストの再試行がなくても、Tuistは同じコミットおよび同じGradleプロジェクトに対する異なるCI実行の結果を比較することで、不安定なテストを検出できます。テストがあるCI実行で成功したが、同じコミットとプロジェクトの別の実行で失敗した場合、失敗した実行は不安定なものとしてマークされます。

Gradleプロジェクトは比較キーの一部です。同じテストでもプロジェクト間で決定的に異なる動作をすることがあるためです。たとえば、異なる依存関係でコンパイルされた共有テストクラスや、異なるモジュールフィクスチャで実行される場合などです。異なるGradleプロジェクトに対する同じコミットの2つの実行は、別々の実行バリアントとして扱われ、互いに不安定なものとしてフラグを立てることはありません。

これは、再試行で検出されるほど一貫して失敗するわけではないが、それでも断続的なCIの失敗を引き起こす不安定なテストを捉えるのに特に役立ちます。

<!-- @snippet: ./_managing -->

## 不安定なテストの隔離 {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

隔離されたテストは、以下の2つのモードのいずれかにあります。

- **ミュート**: テストは引き続き実行されますが、プラグインが`ignoreFailures = true`を設定し、隔離されていない失敗に対してのみビルドを再失敗させます。失敗は引き続き不安定なテスト検出器にフィードされるため、ビルドを中断せずにテストを監視し続けることができます。積極的に調査しているテストにはこれを選択してください。
- **スキップ**: プラグインがGradleの`excludeTestsMatching`を介してテストをフィルタリングするため、テストは開始されません。新しい結果は生成されず、再度有効にするまで不安定なテストダッシュボードから削除されます。テストが壊れている、遅い、または非常に不安定で実行してもCI時間を無駄にするだけの場合は、これを選択してください。

<!-- @snippet: ./_quarantined-passing -->

### 隔離の有効化 {#enabling-quarantine}

隔離は **CIでは自動的に有効化され** （`CI`環境変数が設定されている場合）、ローカルビルドでは無効化されます。プラグインは、各テストタスクの前にTuistサーバーから隔離されたテストのリストを取得します。ミュートされたテストは通常通り実行され、失敗はマスクされます。スキップされたテストはフィルタリングされます。

`settings.gradle.kts`でこれを明示的に制御できます:

```kotlin
tuist {
    testQuarantine {
        enabled = true  // or false to disable
    }
}
```

`enabled`が設定されていない場合、デフォルトで自動検出（CIでは有効、ローカルでは無効）になります。

## 新しいテストのストレステスト {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

テストケースは、プロジェクトのデフォルトブランチまたはそこにマージされたコミットにおいて、過去90日間にCIで実行されていない場合に新しいものとみなされます。マージキューを使用している場合、キューで実行されたテストケースは、キューのコミットがマージされると認識され、キューから削除された場合は新しいままとなります。コミットは、TuistがCIで収集する<.localized_link href="/guides/features/test-insights/gradle#git-history">Git履歴</.localized_link>を通じて照合されます。

<!-- @snippet: ./_stress-modes -->

`settings.gradle.kts`で宣言するか、`TUIST_TEST_STRESS_NEW_TESTS`を設定してCIレーンごとにモードを変更します。

```kotlin
tuist {
    stressNewTests {
        mode = "report" // or "enforce"
    }
}
```

隔離とは異なり、このゲートにはCIを認識するデフォルト動作はありません。`mode`が設定されていない場合、どこでも実行されません。

<!-- @snippet: ./_stress-reruns -->

各再実行は、その1つのテストケースにフィルタリングされたネストされたGradleビルドであるため、すべての再実行で新しいテストJVMが使用されます。

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
