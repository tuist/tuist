---
{
  "title": "Struo 测试分片",
  "titleTemplate": ":title · 测试分片 · 功能 · 指南 · Tuist",
  "description": "通过 Tuist 规划 Struo 测试批次，将其分发到 CI 工作节点，并检查合并后的测试运行。"
}
---
# Struo 测试分片 {#struo-test-sharding}

<a id="once-test-sharding"></a>

当测试套件规模超出单机处理能力时，Struo 可请求 Tuist 将发现的测试批次分发到各个 CI 工作节点。工作节点通过 Struo 执行分配的任务，Tuist 随后将它们的报告合并为一次完整的测试运行。

> [!IMPORTANT]
> **前提条件**
>
> - 完成 <.localized_link href="/guides/get-started/struo-project">Struo 入门</.localized_link>.
> - 使用 [Struo 1.0.0](https://github.com/tuist/struo/releases/tag/1.0.0) 或更高版本，并包含 `struo query test-plan --shards` 和 `struo test --shard-plan`.
> - 确保已对选定的测试目标完成完整的发现，并且工作节点上具有相同的代码检出和测试环境。

无需 Tuist CLI 封装。Struo 使用其原生的 Tuist 提供程序和凭据。

## 发现测试 {#discover-your-tests}

在规划之前，运行选定的测试以建立发现：

```bash
struo test MyTests --format json
```

可用的批次粒度取决于运行器。部分测试目标支持文件或用例批次；其他则保持目标级别。请遵循 [Struo 测试指南](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-test-sharding) 了解发现和批次功能。

## 创建托管计划 {#create-a-hosted-plan}

在规划作业中，使用此次 CI 执行共享的引用：

```bash
struo query test-plan --shards 4 --reference "$CI_EXECUTION_ID" --format json
```

响应包含一个托管计划 ID 和实际的工作节点索引：

```json
{"shard_plan_id":"<UUID>","shards":[0,1,2,3]}
```

根据 `shards` 构建 CI 矩阵，而不是假设它包含四个条目。空计划会返回空 ID 和数组，因此无需启动工作节点。传递 `--target` 可缩小计划范围，或重复使用 `--changed-path` 以使用 Struo 基于图的选择。

引用默认为 `TUIST_SHARD_REFERENCE` 或检测到的 CI 运行。当环境没有受支持的 CI 标识符时，请显式传递该引用。

## 执行每个分片 {#execute-each-shard}

为每个工作节点分配返回的计划 ID 及其自身的索引：

```bash
struo test --shard-plan "$SHARD_PLAN_ID" --shard-index "$SHARD_INDEX" --jobs 4
```

或者，设置 `TUIST_SHARD_PLAN_ID` 和 `TUIST_SHARD_INDEX`。工作节点将下载精确绑定 UUID 的计划，并仅执行分配给它们的批次。空分配不会运行任何内容；缺失结果、进程失败和中断的工作无法通过分区检查。

此操作分发的是测试计划，而非预编译的测试构建归档。请在工作节点上准备好所需的源代码、工具和发现；共享缓存可以避免重复符合条件的构建工作。

## 重新运行和结果 {#reruns-and-results}

若要重新运行，请增加 `--shard-attempt`，或设置 `TUIST_SHARD_ATTEMPT`。否则，Struo 会使用 GitHub 运行尝试次数，然后默认为 1。`--shard-report-revision` 默认为 0，在同一尝试中修正报告时可增加。这些计数器与测试的重试次数是分开的。

打开 **测试 → 分片** 以检查计划、均衡情况和已报告的工作节点，然后打开合并的测试运行查看单个结果。Struo 的调度单元标记为 **批次**; ，用例保留其原生目标、套件和测试名称。

有关报告详情和覆盖率限制，请参阅 <.localized_link href="/guides/features/test-insights/struo">Struo 测试洞察</.localized_link>。
