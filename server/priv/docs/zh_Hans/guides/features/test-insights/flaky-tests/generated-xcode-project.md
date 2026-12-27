---
{
  "title": "生成的 Xcode 项目",
  "titleTemplate": ":title · 不稳定测试 · 测试洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 生成的 Xcode 项目中检测、管理和隔离不稳定测试。"
}
---
# 生成的 Xcode 项目 {#generated-xcode-project-flaky-tests}

> [!IMPORTANT]
> **前提条件**
>
> - <.localized_link href="/guides/features/test-insights/xcode">Xcode 测试洞察</.localized_link> 已配置（自动生成的 scheme 包含 `tuist inspect test` 后置操作；自定义 scheme 需要手动添加）。

<!-- @snippet: ./_intro -->

![不稳定测试页面](/images/guides/features/test-insights/flaky-tests-page.png)

## 不稳定检测的工作原理 {#how-it-works}

Tuist 通过两种方式检测不稳定测试：

### 测试重试 {#test-retries}

运行带有重试功能的测试时，Tuist 会分析每次尝试的结果。如果某个测试在部分尝试中失败，但在其他尝试中通过，则会被标记为不稳定测试。

通过 `tuist test` 传递 `-retry-tests-on-failure` 或 `-test-iterations`:

```sh
tuist test MyScheme -- -retry-tests-on-failure -test-iterations 3
```

![不稳定测试用例详情](/images/guides/features/test-insights/flaky-test-case-detail.png)

<!-- @snippet: ./_xcode-cross-run -->

<!-- @snippet: ./_managing -->

## 隔离不稳定测试 {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

被隔离的测试处于以下两种模式之一：

- **静默**: 测试仍会运行，但 `tuist test` 会掩盖失败结果。失败信息仍会输入不稳定测试检测器，因此你可以在不中断构建的情况下继续观察该测试。适用于正在积极调查的测试。
- **跳过**: xcodebuild 会收到 `-skip-testing <identifier>` 参数，因此测试根本不会启动。它不会产生新结果，并从不稳定测试仪表盘中移除，直到你重新启用它。当测试损坏、运行缓慢，或者极其不稳定以至于运行它只是在浪费 CI 时间时，请选择此模式。

<!-- @snippet: ./_quarantined-passing -->

### 运行测试 {#running-tests}

`tuist test` 会自动遵循这两种模式：

```sh
tuist test
```

被跳过的测试会作为 `-skip-testing` 传递给 xcodebuild 且不会启动。静默测试正常运行；如果失败，失败结果会在最终的构建状态中被掩盖。

要完全绕过隔离并运行所有测试（包括静默和跳过的测试）：

```sh
tuist test --skip-quarantine
```

## 压力测试新增测试 {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

当测试用例在过去 90 天内未在项目的默认分支或已合入该分支的提交中于 CI 运行时，即被视为新增测试。在使用合并队列时，队列运行过的测试用例在队列提交合入后即被识别，如果队列丢弃该提交，则仍视为新增测试。提交通过 Tuist 在 CI 上收集的 <.localized_link href="/guides/features/test-insights/xcode#git-history">Git 历史记录</.localized_link> 进行匹配。

<!-- @snippet: ./_stress-modes -->

在这两种模式下，<.localized_link href="/guides/features/selective-testing/generated-xcode-project">选择性测试</.localized_link> 在下次运行时不会跳过包含不稳定新增测试用例的测试 target。该 target 会再次运行，门禁会再次对该测试用例进行压力测试，直到它通过所有重跑。

将其放在透传参数之前，或设置 `TUIST_TEST_STRESS_NEW_TESTS` 以按 CI 通道更改模式：

```sh
tuist test --stress-new-tests report
```

<!-- @snippet: ./_stress-reruns -->

重跑会复用首次构建的内容。

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
