### ビルドオプション {#build-options}

| フラグ | 環境変数 | 説明 |
|------|---------------------|-------------|
| `--shard-max <N>` | `TUIST_TEST_SHARD_MAX` | シャードの最大数。`--shard-max-duration` と併用してシャード数の上限を設定します |
| `--shard-min <N>` | `TUIST_TEST_SHARD_MIN` | シャードの最小数 |
| `--shard-total <N>` | `TUIST_TEST_SHARD_TOTAL` | シャードの正確な数（`--shard-min` とは相互排他/`--shard-max`）。スイート粒度の場合、最後のシャードがキャッチオールとなります |
| `--shard-max-duration <MS>` | `TUIST_TEST_SHARD_MAX_DURATION` | シャードあたりの目標最大時間（ミリ秒） |
| `--shard-granularity <LEVEL>` | `TUIST_TEST_SHARD_GRANULARITY` | `module`（デフォルト）はテストモジュール全体をシャードに分散し、`suite` は個々のテストクラスを分散してより細かい粒度でバランスを取ります |
| `--shard-reference <REF>` | `TUIST_SHARD_REFERENCE` | シャードプランの一意な識別子（サポートされているCIプロバイダーでは自動生成） |
| `--shard-archive-path <PATH>` | `TUIST_TEST_SHARD_ARCHIVE_PATH` | テスト成果物をリモートストレージにアップロードする代わりに、Tuistが最適化されたシャードアーカイブを書き出すパス |
