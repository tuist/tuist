---
{
  "title": "Elixir 不稳定测试",
  "titleTemplate": ":title · 不稳定测试 · 测试洞察 · 功能 · 指南 · Tuist",
  "description": "检测并管理使用 Mix 构建的 Elixir 项目中的不稳定测试。"
}
---
# Elixir 不稳定测试 {#elixir-flaky-tests}

> [!IMPORTANT]
> **前提条件**
>
> - 完成<.localized_link href="/guides/get-started/elixir-project">共享的 Elixir 设置</.localized_link>以报告你的测试运行

<!-- @snippet: ./_intro -->

![Phoenix 应用的不稳定测试](/images/guides/features/elixir/flaky-tests.png)

## 不稳定检测的工作原理 {#how-it-works}

Tuist 通过两种方式检测不稳定测试：

### 测试重试 {#test-retries}

ExUnit 默认只运行每个测试一次，因此间歇性失败的测试与完全损坏的测试看起来一样。启用重试后，Hex 包会重新运行失败的测试，最多运行你设置的次数。如果在重试时通过，该测试会被报告为不稳定，并且如果所有失败的测试最终都通过，则本次运行成功。

重试默认关闭。在 `mix.exs` 中现有的 Tuist 选项里添加 `test_retries` 即可启用：

```elixir
tuist: [project: "account/project", cache: true, test_retries: 2]
```

或者对于单次运行，使用标志或环境变量：

```bash
mix test --retries 2
TUIST_TEST_RETRIES=2 mix test
```

标志优先于环境变量，环境变量优先于 `mix.exs`.

只有失败的测试会重新运行，方式与 `mix test --failed` 相同，仪表盘会显示测试的每次尝试及其耗时。由于 `--max-failures` 导致 ExUnit 提前停止的运行不会重试。所有失败测试都超时的运行也不会重试，因为每次重试都会再次等待超时。使用 `--warnings-as-errors` 时也会跳过重试，因为 `mix test` 不再强制执行此选项；在 umbrella 项目的根目录下也会跳过重试；请在其中一个应用内部运行测试以进行重试。

![一个不稳定的 ExUnit 测试及其历史记录](/images/guides/features/elixir/flaky-test-case.png)

### 跨运行检测 {#cross-run-detection}

即使没有测试重试，Tuist 也可以通过比较同一 commit 的不同 CI 运行结果来检测不稳定测试。如果某个测试在一次 CI 运行中通过，但在同一 commit 和 scheme 标签（`--scheme`）的另一次运行中失败，则失败的执行会被标记为不稳定。

这对于捕获那些失败频率不足以被重试机制捕获，但仍会导致 CI 间歇性失败的不稳定测试特别有用。

<!-- @snippet: ./_managing -->

## 隔离不稳定测试 {#quarantining}

隔离可以防止不稳定测试在修复期间阻塞 CI。在仪表盘的测试页面中，将其状态更改为 **静音** 或 **跳过**, 或在 **自动化** 下配置自动化，以便在测试变为不稳定时将其静音或跳过，并在其恢复后重新启用。在运行测试之前，`mix test` 会读取项目中的每个隔离测试并应用它们：

- **静音**: 测试会运行并报告其失败，但如果唯一失败的测试是静音测试，则运行会成功。重试仍会重新运行失败的静音测试，因此不稳定的测试可能会通过并被报告为不稳定。
- **跳过**: 测试不会运行。`mix test` 会在运行开始前列出被跳过的测试。

```text
Tuist: skipping 1 quarantined test:
  MyApp.CheckoutTest: create_order/2 times out
Tuist: 1 muted test run, and their failures do not fail the run.
```

当任何未静音的测试失败，或者 ExUnit 因 `--max-failures` 提前停止时，运行会像往常一样失败.

> [!WARNING]
> **限制**
>
> - 只有较新版本的 Hex 包支持隔离。早期版本会像对待其他测试一样运行静音和跳过的测试，因此静音测试的失败仍会导致运行失败。在依赖此功能之前，请更新 `tuist_ex`。
> - 使用 `--warnings-as-errors` 或在 umbrella 项目的根目录下时，不会应用静音测试。此时它们的失败会导致运行失败。请在 umbrella 的每个应用内部运行测试。
> - 跳过是通过 describe 块和名称来匹配测试的，而不是通过模块。另一个模块中具有相同 describe 块和名称的测试也会被跳过。请参阅 [跳过如何选择测试](#how-skipping-selects-tests).
> - 当你使用 `--only` 选择被跳过的测试时，它仍然会运行, `--include`、`path:line`，或者当它不是用 `test` 声明时（例如 StreamData 的 `property`）.
> - 如果 `mix test` 无法读取隔离的测试，它会运行所有测试并计算所有失败。
> - 读取隔离测试需要凭据，即使是公开项目也是如此。若未提供 `TUIST_TOKEN`、`mix tuist.login` 会话或持续集成身份令牌，运行将不会应用任何隔离。这包括来自 Fork 的拉取请求，这类请求通常在没有密钥的情况下运行。
> - 使用 `--cover` 时，被跳过的测试视为已移除：仅由其覆盖的代码行将被报告为未覆盖。
>
> `mix test` 会在摘要后列出因跳过而意外遗漏的测试，以及实际执行的被跳过测试。

### 跳过如何选择测试 {#how-skipping-selects-tests}

被跳过的测试通过对其全名使用 ExUnit 过滤器来排除，例如 `--exclude "test:test create_order/2 times out"`。ExUnit 过滤器无法同时匹配模块，因此：

- 另一个模块中具有相同 describe 块和名称的测试也会被排除。`mix test` 会在运行后列出这些测试。
- 你使用 `--only` 选择的测试, `--include` 或 `path:line` 即使被跳过也会运行，因为 ExUnit 在排除过滤器之后应用包含过滤器。未使用 `test` 声明的测试也是如此，例如 StreamData 的 `property`. `mix test` 会在运行后列出这些测试。

### 重新运行隔离测试 {#running-quarantined-tests-again}

传递 `--no-quarantine` 以运行每个测试并计算每次失败，例如用于检查修复：

```bash
mix test --no-quarantine
```

将测试返回到 **已启用** 在其页面上，以便将其包含在后续运行中。被跳过的测试在再次运行之前不会产生新结果。

如果 `mix test` 无法读取隔离测试，它会打印警告并运行所有测试而不包含它们。如果没有凭据或未配置项目，它会运行所有测试且不显示警告。

Hex 包目前尚未对新测试进行压力测试。

<!-- @snippet: ./_slack -->

## 查询不稳定状态 {#querying}

可通过 HTTP 获取数据。请参阅 API 参考中的 [测试用例端点](https://tuist.dev/api/docs#tag/test-cases) 以获取路由、过滤器和响应字段的完整列表。要将测试用例标记或取消标记为不稳定，请发送带有 `is_flaky` 的 `PATCH /api/projects/{account_handle}/{project_handle}/tests/test-cases/{test_case_id}` 请求，或使用 `update_test_case` Model Context Protocol 工具。
