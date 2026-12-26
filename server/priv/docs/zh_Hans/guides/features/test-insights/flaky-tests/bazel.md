---
{
  "title": "Bazel 不稳定测试",
  "titleTemplate": ":title · 不稳定测试 · 测试洞察 · 功能 · 指南 · Tuist",
  "description": "检测不稳定的 Bazel 测试，静音其失败，并跳过隔离的目标。"
}
---
# Bazel 不稳定测试 {#bazel-flaky-tests}

> [!IMPORTANT]
> **前提条件**
>
> - 通过 `tuist bazel setup` 配置的<.localized_link href="/guides/features/test-insights/bazel">Bazel 测试洞察</.localized_link>.

<!-- @snippet: ./_intro -->

## 不稳定测试检测机制 {#how-it-works}

Tuist 使用 Bazel `test.xml` 报告中的单个测试用例，来检测在持续集成中重试以及相同提交和目标选择的多次运行之间的不一致结果。本地运行仍然可见，但不会自动将测试用例标记为不稳定。

### 测试重试 {#test-retries}

重试是可选的，并且独立于隔离。`--flaky_test_attempts=3` 最多允许每个测试进行 **三次 Bazel 总尝试** ，而不是额外重试三次。请保留 `.bazelrc` 中现有的重试配置，或显式传递：

```sh
tuist bazel test -- --flaky_test_attempts=3 //app:tests
```

重试必须实际运行，Tuist 才能观察其结果。仅凭 Bazel 目标的不稳定摘要无法确定具体是哪个测试用例不稳定。

### 跨运行检测 {#cross-run-detection}

比较运行需要提交和分支元数据。当你的构建环境尚未发布这些信息时，请提供：

```sh
tuist bazel test -- \
  --build_metadata=CI=true \
  --build_metadata=GIT_COMMIT="$GIT_COMMIT" \
  --build_metadata=GIT_BRANCH="$GIT_BRANCH" //app:tests
```

测试用例通过目标标签、类名（回退到套件名称）和测试名称来识别，如<.localized_link href="/guides/features/test-insights/bazel">Bazel 测试洞察</.localized_link>中所述.

<!-- @snippet: ./_managing -->

## 隔离不稳定测试 {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

`tuist bazel test` 在每次调用前获取隔离策略，并将其应用于底层的 `bazel test` 运行。普通的 `bazel test` 仍然会报告测试结果，但不会应用隔离：

```sh
tuist bazel test -- //app:tests
```

`--` 之后的参数会转发给 `bazel test`。使用 `--path` 选择项目和工作目录，使用 `--bazel` 选择不同的可执行文件（如 `bazelisk`）。命名的 Bazel 配置（如 `--config=ci`）是可选的，工作方式相同。

### 静音 {#mute}

使用 **静音** 作为主要的隔离工作流。被静音的用例会继续运行，其失败仍然可见，健康的同级用例仍会影响结果。只有当报告将每个失败目标中的每一次失败都归因于被静音的用例时，Tuist 才会将 Bazel 的测试失败退出状态转为成功。构建错误、超时、中断的运行、缺失或不完整的报告，以及静音集之外的失败，都会保持 Bazel 的失败状态。

### 跳过 {#skip}

跳过按 Bazel 目标工作：跳过一个用例会排除其整个目标（包括健康的用例），因为 Bazel 无法为每个测试框架过滤单个用例。请优先使用 **静音** ，除非你打算排除整个目标。该命令会打印每个被排除的目标标签，以便构建日志显示隔离策略排除了哪些内容。

如果被跳过的目标不再存在，Tuist 会在警告中指明并继续运行而不排除该目标。将过时的用例返回到 **启用** 以永久移除其策略。如果没有剩余的测试目标，Bazel 会保持其正常的“未找到测试”退出状态。

<!-- @snippet: ./_quarantined-passing -->

### 重新运行隔离的测试 {#running-quarantined-tests-again}

要调查或验证修复，请绕过隔离策略：

```sh
tuist bazel test --no-quarantine -- --nocache_test_results //app:tests
```

将用例返回到 **启用** 以将其目标包含在后续的正常运行中。被跳过的用例在显式包含之前不会产生新的执行，因此基于成功新运行的自动化需要先进行验证运行才能恢复它们。

### 限制 {#limitations}

- 显式的 `--build_event_json_file` 或 `--target_pattern_file` 不能与活动的隔离结合使用。请直接传递目标模式。
- 如果 Tuist 无法获取隔离策略，该命令会在运行测试前停止。它永远不会应用部分策略。当你有意要在没有隔离的情况下运行时，请使用 `--no-quarantine`。
- 与在较旧的基于套件的身份下记录的静音相匹配的失败仍然会阻塞，并且该命令会指明需要重新应用的策略。

请参阅 Bazel 的 [测试过滤器](https://bazel.build/docs/user-manual#test-filter), [命令选项](https://bazel.build/reference/command-line-reference)，以及 [构建事件描述](https://bazel.build/remote/bep-glossary) 以了解底层行为。

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
