---
{
  "title": "Gradleテストインサイト",
  "titleTemplate": ":title · テストインサイト · 機能 · ガイド · Tuist",
  "description": "TuistダッシュボードでGradleのテスト分析を追跡し、テストパフォーマンスを監視します。"
}
---
# Gradleテストインサイト {#gradle-test-insights}

> [!IMPORTANT]
> **前提条件**
>
> - <.localized_link href="/guides/get-started/gradle-project">Gradleプロジェクトを始める</.localized_link>に記載のとおり、`dev.tuist` Gradleプラグインが適用されていること。.

TuistのGradleプラグインは、各テストタスクの実行後にテスト結果を自動的にアップロードし、テストパフォーマンスと不安定なテストの状況をTuistダッシュボードで直接可視化します。

プラグインが適用されると、テストインサイトは自動的に収集されます。追加の設定は不要です。

Tuistダッシュボードでテストインサイトにアクセスし、その推移を確認できます。

![テストインサイトを表示するダッシュボード](/images/guides/features/build-insights/tests-dashboard.png)

## 追跡対象 {#what-is-tracked}

このプラグインは、以下の情報を含むすべてのGradle `Test`タスクの結果を収集します。
- 各テストケースの合格/不合格ステータスと実行時間
- テストスイートとクラスの構造
- 実行をまたいだ不安定なテストの検出

テストが実行したコードもアップロードするには、<.localized_link href="/guides/features/test-code-coverage/gradle">コードカバレッジ</.localized_link>を有効にしてください。

## アップロード動作の設定 {#configure-upload-behavior}

デフォルトでは:
- ローカルビルドの場合、テスト結果はバックグラウンドでアップロードされます。
- CI実行の場合、短命なエージェントでのテレメトリ損失を防ぐため、テスト結果はフォアグラウンドでアップロードされます。

`settings.gradle.kts`の`tuist`ブロックで`uploadInBackground`を使用すると、この動作をオーバーライドできます。:

```kotlin
tuist {
    uploadInBackground = false // always upload in the foreground
}
```

### Git履歴 {#git-history}

CI環境では、プラグインはテスト実行のレポート時にチェックアウトのコミット履歴もアップロードします。これにはコミットSHA、その親、コミット日付、および実行とそのプルリクエストのベースブランチが含まれます。ファイルの内容、コミットメッセージ、作成者はアップロードされません。これにより、Tuistはどのコミットがデフォルトブランチにマージされたか（例えばマージキューがテストしたコミット）を把握できます。プラグインはチェックアウトが既に持つ履歴を読み取り、チェックアウトにベースブランチがない場合は、リモートに最新のコミットを問い合わせます（`git ls-remote`）。コードカバレッジ以外では、履歴のフェッチは行いません。コードカバレッジ有効時は、ファイルの内容を含めずに浅いチェックアウトを深くし、プルリクエストが分岐した場所を特定し、Tuistが既に持つコミットに到達させます。これにより、親コミットなしでコミットがアップロードされることはありません。

| 変数 | 効果 |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | Git履歴の読み取りやアップロードを行いません。 |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | リモートに接触せず、チェックアウトのみを読み取ります。 |
| `TUIST_GIT_BRANCH=<branch>` | CIプロバイダーやチェックアウトよりも優先して、実行のブランチ名を指定します。Tuistが認識しないCIシステムで、ブランチではなくコミットをチェックアウトし、実行にブランチ情報が含まれない場合に設定します。 |
