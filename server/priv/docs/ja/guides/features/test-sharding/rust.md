---
{
  "title": "Rustのテストシャーディング",
  "titleTemplate": ":title · テストシャーディング · 機能 · ガイド · Tuist",
  "description": "過去のテスト実行時間を利用して、CargoのテストターゲットをCIワーカーに分散します。"
}
---
# Rustのテストシャーディング {#rust-test-sharding}

Tuistは、過去のターゲットの実行時間を利用して、CargoのテストターゲットをCIワーカーに分散します。ユニットテストターゲット、統合テストターゲット、および各ライブラリのdoctestは個別のモジュールとして扱われます。1つのターゲット内のテストはまとめて実行されます。

> [!IMPORTANT]
> **要件**
>
> - <.localized_link href="/guides/features/test-insights/rust">Rust Test Insights</.localized_link>を構成し、プランニングジョブとワーカーでCLIを認証します。
> - ワークスペース内で `-p <package>` を使用して、1つのパッケージを選択します。複数パッケージのシャーディングはサポートされていません。
> - すべてのジョブで、同じリビジョン、Rustツールチェーン、パッケージ選択、機能、およびテストフィルターを使用します。

## プランの作成 {#create-a-plan}

`--no-run` にシャード数を追加して、テストを実行せずにターゲットをコンパイルおよび列挙します。

```sh
TUIST_SHARD_REFERENCE=my-ci-run tuist cargo test -p store --no-run --shard-max 4
```

このコマンドは、`shard_plan_id` と0から始まる `shards` 配列を含むJSONを出力します。GitHub Actionsでは、`shard-plan-id` と `shards` が `GITHUB_OUTPUT` にも書き込まれます。明示的な参照がない場合、TuistはサポートされているCI環境から参照を導出します。

| オプション | 説明 |
| --- | --- |
| `--shard-max N` | 最大シャード数 |
| `--shard-min N` | 最小シャード数 |
| `--shard-total N` | 利用可能なターゲットまでの正確な数 |
| `--shard-max-duration N` | ターゲットの最大シャード実行時間（ミリ秒） |

`--shard-total` を単独で使用するか、`--shard-min` と `--shard-max` を組み合わせて使用します。過去の実行時間がない場合、プランナーはデフォルトのターゲット見積もりを使用します。シャードオプションを指定しない通常の `--no-run` は、ビルドのみのコマンドのままです。

## 各シャードの実行 {#execute-each-shard}

各ワーカーでプランIDとシャードインデックスを設定し、同じCargoテスト引数を使用します。

```sh
TUIST_SHARD_PLAN_ID=<plan-id> TUIST_SHARD_INDEX=0 tuist cargo test -p store
```

代わりに、プランIDを渡すのではなく、`TUIST_SHARD_REFERENCE` をプランニングジョブの参照に設定します。Tuistは割り当てを取得し、それらのターゲットのみを実行するようにCargoに指示します。無効または互換性のない割り当ての場合、すべてのテストを実行するのではなくコマンドが失敗します。空の割り当てではテストは実行されません。ワーカーからの結果はTest Insightsのプランにリンクされ、<.localized_link href="/guides/features/test-insights/flaky-tests/rust#quarantining">隔離</.localized_link>は各シャード内で適用されます。

## 制限事項 {#limits}

これはターゲットレベルのシャーディングであり、ビルド済み成果物の配布ではありません。各ワーカーにはソースのチェックアウトが必要で、自身のターゲットをビルドします。<.localized_link href="/guides/features/cache/rust">Cargoコンパイルキャッシュ</.localized_link>は、条件を満たすコンパイル出力を再利用できます。Tuistはテスト実行ファイルをアップロードせず、他のRustテストランナーも必要としません。

シャーディングには1つの選択されたパッケージが必要です。複数パッケージのコマンドを絞り込むと、Cargoの統合された依存関係機能が変更される可能性があるため、Tuistは異なる機能グラフでテストを実行する代わりにそれを拒否します。複数パッケージのシャーディングがサポートされるまで、各パッケージを個別にプランニングしてください。

シャーディングには標準のlibtestハーネスとキャプチャされたデフォルト出力が必要です。quiet、verbose、代替フォーマット、未キャプチャ出力、およびカスタムハーネスコマンドは拒否されます。Cargoがターゲットを一意に識別できない場合は、`-p <package>` で正確なワークスペースパッケージを選択します。依存パッケージ、バージョン修飾セレクター、パッケージ/ターゲット名のグロブ、およびCargoのnightly `-C` オプションはシャーディングではサポートされていません。プランニングと実行でテスト選択を同一に保ちます。
