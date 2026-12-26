---
{
  "title": "Struo 测试洞察",
  "titleTemplate": ":title · 测试洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 仪表盘中检查 Struo 测试套件、单个结果、失败情况和耗时。"
}
---
# Struo 测试洞察 {#struo-test-insights}

<a id="once-test-insights"></a>

Struo 将测试结果报告给 Tuist，以便你可以在本地和 CI 运行中跟踪测试套件、调查失败原因并找出耗时较长的测试，而无需从各个 worker 收集报告。

> [!IMPORTANT]
> **前提条件**
>
> - 完成 <.localized_link href="/guides/get-started/struo-project">Struo 入门</.localized_link>.
> - 使用报告结构化结果的测试目标。可用的详细信息取决于目标类型和测试运行器。

## 报告测试运行 {#report-your-test-runs}

运行整个套件或选择一个目标：

```bash
struo test
struo test MyTests
```

Struo 流式传输原生测试事件，并将完成的结果发布到 Tuist 的共享测试模型中。 **测试** 和 **测试运行** 显示测试运行；单个用例也具有共享测试历史。<.localized_link href="/guides/features/test-sharding/struo">托管分片运行</.localized_link> 会将每个 worker 的一份报告发布到一个组合运行中，而不是再次计算其诊断事件流。

## 跟踪的内容 {#what-is-tracked}

- 报告的测试目标、套件和单个用例。
- 通过、失败和跳过的结果，以及运行器提供的耗时。
- 托管分片报告中由运行器提供的失败消息。
- 当测试失败并随后通过时，记录有序的重试尝试和不稳定结果。
- Struo 提供的分支、提交和 CI 上下文。

测试标识使用原生目标、套件和用例名称。分片批次 ID 是调度单元，而不是测试名称。

普通的 `struo test` 报告会保留结果和重试尝试，但目前不在共享测试历史中包含失败消息。托管分片报告可以包含失败消息，但这两种报告路径都不提供源代码位置。请保留 CI 日志，以便获取 Tuist 中不可用的诊断信息。

并非每个测试目标都提供相同的详细信息。有些运行器报告单个用例，有些仅报告摘要；精确的文件或用例执行是一项独立的功能。请参阅 [Struo 的测试生态系统覆盖范围](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-test-insights#understand-current-ecosystem-coverage) ，然后再依赖单个用例的分析或细粒度调度。

## 不稳定测试 {#flaky-tests}

Tuist 使用报告的尝试次数和 CI 历史来识别不一致的结果。报告尝试并不等同于启用重试：请在支持重试的运行器中配置重试。请参阅 <.localized_link href="/guides/features/test-insights/flaky-tests/struo">Struo 不稳定测试</.localized_link> 了解检测机制和当前的隔离边界。

## 选择与代码覆盖率 {#selection-and-code-coverage}

Struo 通过 `--changed-path` 从本地图中保守地筛选测试。配置了 `coverage_per_test = True` 的测试目标还可以使用 `struo test --all --coverage-report` 上传覆盖率，并通过 `--coverage-selection` 将图的选择范围缩小至受变更影响的测试。请参阅 <.localized_link href="/guides/features/test-code-coverage/struo">Struo 代码覆盖率</.localized_link> 和 <.localized_link href="/guides/features/selective-testing/struo">Struo 选择性测试</.localized_link>。常规测试报告或分片计划不会填充代码覆盖率面板。

## 故障排除 {#troubleshooting}

如果缺少某次运行，请检查有效的缓存提供程序是否命名了你的 Tuist 项目，并使用 `struo auth login --provider tuist` 重新进行身份验证。实时报告是尽力而为的，当报告服务不可用时，不会将原本成功的测试命令转为失败。

运行摘要和结构化测试失败并非完整的进程日志。此服务器目前不会摄取 Struo 的原始操作日志流；请保留 CI 日志，以获取未包含在结构化结果中的输出。
