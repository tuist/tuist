---
{
  "title": "Struoテストインサイト",
  "titleTemplate": ":title · テストインサイト · 機能 · ガイド · Tuist",
  "description": "Tuistダッシュボードで、Struoのテストスイート、個別の結果、失敗、および実行時間を確認できます。"
}
---
# Struoテストインサイト {#struo-test-insights}

<a id="once-test-insights"></a>

Struoはテスト結果をTuistに報告します。これにより、ローカルおよびCI実行をまたいでテストスイートを追跡し、失敗を調査して、個々のワーカーからレポートを収集することなく遅いテストを特定できます。

> [重要]
> **前提条件**
>
> - <.localized_link href="/guides/get-started/struo-project">Struoの始め方</.localized_link>を完了させてください.
> - 構造化された結果を報告するテストターゲットを使用します。利用可能な詳細は、ターゲットの種類とテストランナーによって異なります。

## テスト実行を報告する {#report-your-test-runs}

スイート全体を実行するか、ターゲットを選択します:

```bash
struo test
struo test MyTests
```

Struoはネイティブのテストイベントをストリーミングし、完了した結果をTuistの共有テストモデルに公開します。 **テスト** および **テスト実行** で実行内容が表示されます。個別のケースにも共有テスト履歴があります。<.localized_link href="/guides/features/test-sharding/struo">ホスト型シャーディング実行</.localized_link>は、診断イベントストリームを再カウントするのではなく、ワーカーごとに1つのレポートを結合された実行として公開します。

## 追跡対象 {#what-is-tracked}

- 報告されたテストターゲット、スイート、および個別のケース。
- 合格、失敗、スキップされた結果。ランナーから提供された場合は実行時間を含む。
- ホスト型シャーディングレポートでランナーから提供される失敗メッセージ。
- テストが失敗した後に合格した場合の、順序付けされた再試行と不安定なテストの結果。
- Struoから提供されるブランチ、コミット、およびCIコンテキスト。

テストIDはネイティブのターゲット、スイート、およびケース名を使用します。シャーディングバッチIDはテスト名ではなくスケジューリング単位です。

通常の`struo test`レポートは結果と再試行を保持しますが、現在共有テスト履歴に失敗メッセージを含めていません。ホスト型シャーディングレポートには失敗メッセージを含めることができますが、どちらのレポートパスもソースロケーションを提供しません。Tuistで利用できない診断情報については、CIログを保持してください。

すべてのテストターゲットが同じ詳細を提供するわけではありません。個別のケースを報告するランナーもあれば、サマリーのみを報告するランナーもあります。正確なファイルまたはケースの実行は別の機能です。以下を参照してください: [Struoのテストエコシステムのカバレッジ](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-test-insights#understand-current-ecosystem-coverage) ケース別の分析やきめ細かいスケジューリングに依存する前に。

## 不安定なテスト {#flaky-tests}

Tuistは報告された試行とCI履歴を使用して、一貫性のない結果を特定します。試行の報告は再試行の有効化と同じではありません。再試行をサポートするランナーで再試行を設定してください。検出と現在の隔離境界については、<.localized_link href="/guides/features/test-insights/flaky-tests/struo">Struoの不安定なテスト</.localized_link>を参照してください。

## 選択とコードカバレッジ {#selection-and-code-coverage}

Struoは`--changed-path`を用いて、ローカルグラフから慎重にテストを選択します。`coverage_per_test = True`が設定されたテストターゲットは、`struo test --all --coverage-report`でカバレッジをアップロードできるほか、`--coverage-selection`を使用して、変更の影響を受ける可能性のあるテストへとグラフの選択範囲を絞り込むこともできます。詳細は<.localized_link href="/guides/features/test-code-coverage/struo">Struoのコードカバレッジ</.localized_link>および<.localized_link href="/guides/features/selective-testing/struo">Struoでの選択的テスト</.localized_link>を参照してください。通常のテストレポートやシャードプランでは、コードカバレッジダッシュボードにデータが反映されません。

## トラブルシューティング {#troubleshooting}

実行が見つからない場合は、有効なキャッシュプロバイダーがTuistプロジェクトを指定していることを確認し、`struo auth login --provider tuist`で再度認証してください。ライブレポートはベストエフォートであり、レポートサービスが利用できない場合でも、他に問題のないテストコマンドが失敗になることはありません。

実行のサマリーと構造化されたテストの失敗は、完全なプロセスログではありません。このサーバーは現在Struoの生のアクションログストリームを取り込んでいません。構造化された結果に含まれない出力については、CIログを保持してください。
