---
{
  "title": "Rust 不稳定测试",
  "titleTemplate": ":title · 不稳定测试 · 测试洞察 · 功能 · 指南 · Tuist",
  "description": "利用 CI 历史记录检测并调查不稳定的 Cargo 测试。"
}
---
# Rust 不稳定测试 {#rust-flaky-tests}

Tuist 能够检测不一致的 Cargo 测试结果，并帮助你在 **测试 → 不稳定测试**.

> [!重要]
> **前提条件**
>
> - 配置 <.localized_link href="/guides/features/test-insights/rust">Rust 测试洞察</.localized_link>.

## 不稳定测试检测机制 {#how-it-works}

Tuist 会比较同一提交上的 CI 运行。如果在一次运行中通过而在另一次运行中失败的测试，可以被标记为不稳定。对于 Tuist 无法识别的 CI 系统，请设置 `CI=true`，使其运行被计为 CI 运行：请参阅<.localized_link href="/guides/features/test-insights/rust#continuous-integration">持续集成</.localized_link>.

通过常规命令报告每次运行：

```sh
tuist cargo test --workspace
```

Cargo 不会自动重试失败的测试。在同一提交上重新运行 CI 作业可提供另一个结果，用于跨运行检测。

<!-- @snippet: ./_managing -->

## 隔离不稳定测试 {#quarantining}

从其详情页静音或跳过测试，或在以下位置配置隔离： **自动化**. 下一次 `tuist cargo test` 会获取项目当前的隔离状态：

- **已静音** 测试仍会运行并报告其实际结果，但其失败不会导致命令失败。其他测试失败、编译错误、崩溃和不完整结果仍会正常导致失败。
- **已跳过** 测试被排除在执行之外，并报告为已隔离的跳过。匹配包括包、目标、Rust 模块路径和测试名称，因此名称相似的测试保持独立。

静音会保留所选的工作区包和特性，并在被静音的目标失败后继续运行所有选定的目标。跳过隔离需要一个选定的包：请使用 `tuist cargo test -p store` 而不是多包工作区命令。Tuist 会拒绝多包跳过，因为缩小命令范围可能会改变 Cargo 统一的依赖特性。

隔离也适用于<.localized_link href="/guides/features/test-sharding/rust">分片 Cargo 运行</.localized_link>。如果 Tuist 无法获取状态，它会发出警告并在没有隔离的情况下运行；失败不会被抑制。若要故意在没有隔离的情况下运行：

```sh
TUIST_TEST_SKIP_QUARANTINE=1 tuist cargo test --workspace
```

### 限制 {#limitations}

- 执行需要标准的 libtest 测试工具并捕获默认输出。使用安静、详细、备用格式或未捕获输出的命令在需要应用隔离时会失败。
- 如果目标归属不明确，请使用 `-p <package>` 选择一个精确的工作区包。不支持自定义测试工具、包/目标名称通配符以及未解析的包选择。
- 文档测试也可以被静音或跳过，但 Rustdoc 的测试过滤无法区分每一对可能的示例名称。如果跳过一个示例也会跳过已启用的示例，或者部分文档测试排除使用了 `--exact`，Tuist 会失败并给出诊断信息，而不是执行被跳过的示例或默默省略已启用的测试。在调查期间请使用上述覆盖选项。

## 压力测试新测试 {#stress-testing-new-tests}

Tuist 不会对新的 Cargo 测试进行压力测试。在调查失败的测试时，请使用 Cargo 测试过滤器重复运行该测试：

```sh
tuist cargo test -p store rejects_invalid_token
```

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
