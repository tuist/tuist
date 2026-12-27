---
{
  "title": "Struoのテストシャーディング",
  "titleTemplate": ":title · テストシャーディング · 機能 · ガイド · Tuist",
  "description": "Tuistを通じてStruoのテストバッチを計画し、CIワーカーに分散して、統合されたテスト実行を確認します。"
}
---
# Struoのテストシャーディング {#struo-test-sharding}

<a id="once-test-sharding"></a>

テストスイートが1台のマシンでは処理しきれなくなった場合、StruoはTuistに検出したテストバッチをCIワーカーに分散するよう依頼できます。ワーカーはStruoを通じて割り当てられたタスクを実行し、Tuistはそれらのレポートを1つのテスト実行として統合します。

> [!重要]
> **前提条件**
>
> - <.localized_link href="/guides/get-started/struo-project">Struoを使い始める</.localized_link>を完了していること.
> - 使用 [Struo 1.0.0](https://github.com/tuist/struo/releases/tag/1.0.0) 以降（`struo query test-plan --shards` と `struo test --shard-plan` が必要）.
> - 選択したテストターゲットの完全な検出が完了していること、およびワーカーで同じチェックアウトとテスト環境が利用可能であること。

Tuist CLIのラッパーは不要です。StruoはネイティブのTuistプロバイダーと認証情報を使用します。

## テストの検出 {#discover-your-tests}

計画前に検出を確立するために、選択したテストを実行します。

```bash
struo test MyTests --format json
```

利用可能なバッチの粒度はランナーによって異なります。ファイルやケースのバッチをサポートするテストターゲットもあれば、ターゲットレベルに留まるものもあります。検出とバッチ処理の機能については、 [Struoのテストガイド](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-test-sharding) を参照してください。

## ホストされたプランの作成 {#create-a-hosted-plan}

プランニングジョブでは、このCI実行で共有されているリファレンスを使用します。

```bash
struo query test-plan --shards 4 --reference "$CI_EXECUTION_ID" --format json
```

レスポンスには、ホストされたプランIDと実際のワーカーインデックスが含まれています。

```json
{"shard_plan_id":"<UUID>","shards":[0,1,2,3]}
```

`shards` からCIマトリクスを構築します。4つのエントリが含まれていると想定しないでください。空のプランは空のIDと配列を返すため、ワーカーを起動する必要はありません。`--target` を渡してプランを絞り込むか、`--changed-path` を繰り返してStruoのグラフベースの選択を使用します。

リファレンスのデフォルトは `TUIST_SHARD_REFERENCE` または検出されたCI実行です。環境にサポートされているCI識別子がない場合は、明示的に渡します。

## 各シャードの実行 {#execute-each-shard}

各ワーカーに返されたプランIDとそれぞれのインデックスを渡します。

```bash
struo test --shard-plan "$SHARD_PLAN_ID" --shard-index "$SHARD_INDEX" --jobs 4
```

あるいは、`TUIST_SHARD_PLAN_ID` と `TUIST_SHARD_INDEX` を設定します。ワーカーは正確なUUIDにバインドされたプランをダウンロードし、割り当てられたバッチのみを実行します。空の割り当ては何も実行しません。結果の欠落、プロセスの失敗、および中断された作業はパーティションを完了できません。

これはテストプランを分散するものであり、事前コンパイルされたテストビルドアーカイブではありません。ワーカー上で必要なソース、ツール、および検出を準備してください。共有キャッシュを使用すると、対象となるビルド作業の繰り返しを回避できます。

## 再実行と結果 {#reruns-and-results}

再実行の場合は、`--shard-attempt` を増やすか、`TUIST_SHARD_ATTEMPT` を設定します。それ以外の場合、StruoはGitHubの実行試行回数を使用し、デフォルトは1になります。`--shard-report-revision` のデフォルトは0で、同じ試行内でレポートを修正する際に増やすことができます。これらのカウンターは、テストの再試行とは別のものです。

開く **Tests → Shards** を開いて、プラン、バランス、およびレポートされたワーカーを確認し、次に統合されたテスト実行を開いて個々の結果を確認します。Struoのスケジューリングユニットは **バッチ**; としてラベル付けされますが、ケースはネイティブのターゲット、スイート、およびテスト名を保持します。

レポートの詳細とカバレッジの制限については、<.localized_link href="/guides/features/test-insights/struo">Struoのテストインサイト</.localized_link>を参照してください。
