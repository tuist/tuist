---
{
  "title": "Rust 测试洞察",
  "titleTemplate": ":title · 测试洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 仪表板中跟踪 Cargo 测试结果，包括 Rust 文档测试。"
}
---
# Rust 测试洞察 {#rust-test-insights}

Tuist 会报告 `cargo test` 产生的各项测试结果，包括单元测试、集成测试和文档测试。无需额外的 Rust 依赖或测试运行器。

> [!IMPORTANT]
> **前提条件**
>
> - 请遵循 <.localized_link href="/guides/get-started/rust-project">Rust 项目设置</.localized_link>.

## 上报测试运行 {#report-your-test-runs}

```sh
tuist cargo test --workspace
```

配置好 mise Cargo 包装器后，你可以继续输入 `cargo test`。Cargo 仍会使用其常规参数、输出和退出代码来编译并运行测试。上报失败不会改变测试结果。

你可以像往常一样选择包或过滤测试：

```sh
tuist cargo test -p store
tuist cargo test authentication
```

## Tuist 跟踪的内容 {#what-is-tracked}

- 已完成测试套件中通过、失败和忽略的测试。
- 单元测试、集成测试和文档测试。
- 整个测试套件的耗时，以及 Tuist 在独立进程中运行每个测试时各自的耗时。
- 可用的分支、提交、CI 和运行器元数据。

被过滤的测试以及失败后未执行的测试永远不会被报告为通过。结果会显示在仪表板的 **测试** 分类下。

## 持续集成 {#continuous-integration}

Tuist 能够识别 GitHub Actions、GitLab CI、Bitrise、CircleCI、Buildkite 和 Codemagic，并将每次运行链接到其对应的 CI 任务。在任何其他 CI 系统中，当设置了 `CI` 环境变量时，运行会被视为 CI 运行。大多数 CI 系统会默认设置该变量；在未默认设置的系统（如 Fly.io Machines）中，你需要手动设置。不稳定测试检测仅比较 CI 运行。

如果任务检出的是提交而不是分支，Git 就没有可命名的分支，因此其运行没有分支信息。在 Tuist 识别的 CI 系统中，分支信息来自提供商。在其他系统中，请使用 `TUIST_GIT_BRANCH` 指定分支名称:

```sh
CI=true TUIST_GIT_BRANCH=main tuist cargo test --workspace
```

## 包、模块和测试用例 {#test-hierarchy}

Tuist 按 Cargo 包和目标对结果进行分组。Rust 模块路径用于对目标内的各个测试进行分组：

| 仪表板标签 | Rust 含义 | 示例 |
| --- | --- | --- |
| 模块 | Cargo 包和目标 | `store::api` |
| 测试套件 | Rust 模块路径 | `api::authentication` |
| 测试用例 | 单个测试 | `rejects_invalid_token` |

文档测试使用单独的模块，例如 `store::doctest/store`。其名称包含源位置，因此移动示例可能会改变其标识。

## 文档测试与耗时 {#cargo-test}

文档测试使用你常规的测试命令运行，包括 `compile_fail`, 、`should_panic` 和 `no_run` 示例。要仅运行文档测试：

```sh
tuist cargo test --doc
```

Tuist 会记录在独立进程中运行的每个测试的耗时，这适用于收集代码覆盖率，或因隔离和选择性测试跳过部分测试的测试目标。在其他情况下，稳定版 libtest 仅报告整个测试套件的耗时，而不报告单个测试的耗时。缺失的耗时数据不会计入各用例的耗时历史和耗时分析，但测试结果仍会计入可靠性和运行次数统计。

## 上报限制 {#reporting-limits}

各项结果是从 Cargo/libtest 的默认输出中收集的。使用 `--no-run` 的命令, 、`--list`、静默或 Cargo 详细输出、替代格式或未捕获的测试输出会正常运行，但不会进行单项测试上报。自定义测试工具、不完整的摘要、模糊的目标归属以及过大的报告不会被上传。

如果工作区包具有同名的集成目标，请使用 `-p <package>` 选择其中一个。上报支持精确的工作区包名称；依赖包、带版本限定符的选择器和通配符会正常执行但不会被上报。绝对文档测试路径会被省略，以避免将检出路径包含在测试标识中。

Tuist 会在收集结果时流式输出。这可能会影响自动颜色检测。如果后台进程在 Cargo 退出后仍保持输出管道打开，可能会导致报告被忽略，但这不会改变 Cargo 的退出状态。

## 可靠性与选择 {#reliability-and-selection}

使用<.localized_link href="/guides/features/test-insights/flaky-tests/rust">不稳定测试检测与隔离</.localized_link>来排查不稳定测试并将其静音或跳过。<.localized_link href="/guides/features/test-sharding/rust">测试分片</.localized_link>可将整个 Cargo 构建目标分配到多个 CI 工作节点。开启<.localized_link href="/guides/features/test-code-coverage/rust">代码覆盖率</.localized_link>以跟踪测试运行的行覆盖率。基于覆盖率的测试选择和单次构建分发不适用于普通 Cargo 测试运行。

## 故障排除 {#troubleshooting}

如果测试运行未显示在仪表板中，请启用调试输出以查看报告未发送的原因：

```sh
TUIST_DEBUG=1 tuist cargo test --workspace
```
