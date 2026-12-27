---
{
  "title": "Struo 不稳定测试",
  "titleTemplate": ":title · 不稳定测试 · 测试洞察 · 功能 · 指南 · Tuist",
  "description": "使用报告的重试尝试和 CI 历史记录来检测并调查 Struo 不稳定测试。"
}
---
# Struo 不稳定测试 {#struo-flaky-tests}

<a id="once-flaky-tests"></a>

> [!IMPORTANT]
> **前提条件**
>
> - 使用结构化的单个测试结果配置 <.localized_link href="/guides/features/test-insights/struo">Struo 测试洞察</.localized_link>。

<!-- @snippet: ./_intro -->

## 不稳定测试检测原理 {#how-it-works}

### 测试重试 {#test-retries}

当运行器报告同一测试的多次尝试时，Tuist 会保留这些记录。先失败后通过的测试会被报告为不稳定测试；持续失败的测试仍视为失败。请在支持的底层运行器中启用重试。将 Struo 连接到 Tuist 不会自动为每个测试目标添加重试。

### 跨运行检测 {#cross-run-detection}

共享测试历史还允许 Tuist 比较 CI 中同一测试和提交的通过与失败结果。Struo 必须报告提交和 CI 上下文才能进行此比较；本地运行仍然可见，但不会成为自动的跨运行不稳定证据。

用例通过原生目标、套件和用例名称进行标识。请保持这些标识稳定以保留其历史记录，并使用完整的按用例报告，而不是从目标的整体结果推断可靠性。

## 调查不稳定测试 {#investigate-flaky-tests}

在 Tuist 中打开测试用例的历史记录，以比较其尝试、失败和受影响的 CI 提交。共享测试查询也可通过 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 工具</.localized_link> 获取，因此编码代理可以调查相同的报告结果。

## 管理不稳定测试 {#managing-flaky-tests}

在调查失败时，你可以从测试的详细信息页面将其标记或取消标记为不稳定测试。默认的不稳定测试检测自动化还会在恢复窗口（通常为 14 天且无其他触发条件）后清除此标记。

在组织侧边栏中打开<.localized_link href="/guides/features/automations#individual-tests">自动化</.localized_link>，按 Struo 项目进行筛选，以编辑检测规则或发送通知。

## 隔离 {#quarantining}

Tuist 可以将报告的用例归因于其存储的隔离状态，但原生 Struo 客户端目前不会获取并执行 Tuist 的 **已静音** 或 **已跳过** 策略。在 Tuist 中更改该状态不会阻止 Struo 执行测试，也不会使其失败停止阻塞 CI。

当需要在执行期间进行隔离时，请使用运行器自身的过滤或失败策略。不要仅依赖仪表板状态来更改命令的退出代码。

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
