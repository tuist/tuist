### 測試選項 {#test-options}

| 旗標 | 環境變數 | 說明 |
|------|---------------------|-------------|
| `--shard-index <N>` | `TUIST_SHARD_INDEX` | 待執行分片嘅零基索引 |
| `--shard-plan-id <IDENTIFIER>` | `TUIST_SHARD_PLAN_ID` | 建構階段發出嘅確切分片計劃識別碼。產生嘅提供者輸出會自動包含呢個值。 |
| `--shard-reference <REF>` | `TUIST_SHARD_REFERENCE` | 分片計劃嘅唯一識別碼（喺支援嘅 CI 提供者中自動推導） |
| `--shard-archive-path <PATH>` | `TUIST_TEST_SHARD_ARCHIVE_PATH` | 本機管理嘅分片封存路徑；Tuist 會解壓縮呢個封存，而唔係從遠端儲存空間下載測試產品 |

Tuist 會下載 `.xctestproducts` 套件並進行過濾，只保留分配畀該分片嘅測試。
