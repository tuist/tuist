---
{
  "title": "Elixir 测试洞察",
  "titleTemplate": ":title · 测试洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 仪表板中跟踪 Elixir 项目的测试，以监控测试性能。"
}
---
# Elixir 测试洞察 {#elixir-test-insights}

Tuist 的 Hex 包会在每次测试运行后上传 Elixir 项目的测试结果，让你直接在 Tuist 仪表板中了解测试性能和不稳定测试的情况。

> [!IMPORTANT]
> **前提条件**
>
> - 完成 <.localized_link href="/guides/get-started/elixir-project">Elixir 入门</.localized_link>

## 报告测试运行 {#report-your-test-runs}

共享设置会安装测试集成。继续使用 `mix test`，保持相同的参数、输出和退出代码：

```bash
mix test test/my_app_test.exs:12 --trace
```

Tuist 会在运行结束时进行报告；无需额外的测试别名。

你可以在 Tuist 仪表板中访问测试洞察，并查看其随时间的变化：

![Phoenix 应用的测试仪表板](/images/guides/features/elixir/tests-dashboard.png)

## 跟踪内容 {#what-is-tracked}

该包收集 ExUnit 的结果，包括：
- 每个测试的通过/失败状态和持续时间
- 每个测试所属的模块和 `describe` 块
- 每次失败的消息和位置
- 跨运行的不稳定测试检测
- 分支和提交，以及在持续集成中，提供商和运行
- 在持续集成中， [Git 历史](#git-history) 的检出

Doctest 会像其他测试一样被报告。使用 `--cover` 时，运行的行覆盖率也会被上传：请参阅 <.localized_link href="/guides/features/test-code-coverage/elixir">Elixir 代码覆盖率</.localized_link>.

> [!NOTE]
> 该包通过一个 ExUnit formatter 进行报告，它会将其添加到你已使用的 formatter 旁边。如果在命令行中传递 `--formatter`，Mix 会替换整个列表，导致运行不会被报告，并且任务会发出警告。

### Git 历史 {#git-history}

在持续集成中，该包还会上传检出代码的提交历史：提交 SHA、其父提交、提交日期，以及运行及其拉取请求基础分支所在的分支。不会上传文件内容、提交消息或作者。它能让 Tuist 知道哪些提交进入了你的默认分支，例如合并队列测试的那些提交。该包读取检出代码已有的历史，当检出代码没有基础分支时，会向远程请求其最新提交（`git ls-remote`）。在代码覆盖率（`--cover`）之外，它不会获取历史。使用代码覆盖率时，浅检出会加深，但不包含文件内容，以找出拉取请求的分支点，并在持续集成中获取 Tuist 已有的提交，从而确保提交永远不会在没有其父提交的情况下被上传。

| 变量 | 效果 |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | 不读取或上传任何 Git 历史。 |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | 仅读取检出代码，不联系远程。 |
| `TUIST_GIT_BRANCH=<branch>` | 命名运行的分支，优先于 CI 提供商和检出代码的分支。在 Tuist 无法识别的 CI 系统上设置它，这些系统检出的是提交而不是分支，否则其运行将没有分支。 |

## 故障排除 {#troubleshooting}

报告永远不会改变测试结果：如果无法发送报告，运行会像往常一样退出，且不会打印任何内容。要查看未发送报告的原因，请设置 `TUIST_DEBUG=1`:

```bash
TUIST_DEBUG=1 mix test
```
