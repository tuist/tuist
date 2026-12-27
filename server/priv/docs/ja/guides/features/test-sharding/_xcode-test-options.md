### テストオプション {#test-options}

| フラグ | 環境変数 | 説明 |
|------|---------------------|-------------|
| `--shard-index <N>` | `TUIST_SHARD_INDEX` | 実行するシャードの0始まりのインデックス |
| `--shard-plan-id <IDENTIFIER>` | `TUIST_SHARD_PLAN_ID` | ビルドフェーズから出力されるシャードプランの正確な識別子。生成されたプロバイダーの出力にはこの値が自動的に含まれます。 |
| `--shard-reference <REF>` | `TUIST_SHARD_REFERENCE` | シャードプランの一意の識別子（サポートされているCIプロバイダーでは自動導出） |
| `--shard-archive-path <PATH>` | `TUIST_TEST_SHARD_ARCHIVE_PATH` | ローカルで管理されたシャードアーカイブへのパス。Tuistはリモートストレージからテストプロダクトをダウンロードする代わりに、このアーカイブを展開します。 |

Tuistは`.xctestproducts`バンドルをダウンロードし、該当するシャードに割り当てられたテストのみが含まれるようにフィルタリングします。
