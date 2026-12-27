### 测试选项 {#test-options}

| 标志 | 环境变量 | 描述 |
|------|---------------------|-------------|
| `--shard-index <N>` | `TUIST_SHARD_INDEX` | 待执行分片的从 0 开始的索引 |
| `--shard-plan-id <IDENTIFIER>` | `TUIST_SHARD_PLAN_ID` | 构建阶段发出的确切分片计划标识符。自动生成的提供商输出会自动包含此值 |
| `--shard-reference <REF>` | `TUIST_SHARD_REFERENCE` | 分片计划的唯一标识符（在支持的 CI 提供商中自动派生） |
| `--shard-archive-path <PATH>` | `TUIST_TEST_SHARD_ARCHIVE_PATH` | 本地管理的分片归档路径；Tuist 将直接解压该归档，而非从远程存储下载测试产物 |

Tuist 会下载 `.xctestproducts` 包并对其进行过滤，仅保留分配给该分片的测试。
