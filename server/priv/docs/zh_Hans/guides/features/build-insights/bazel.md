---
{
  "title": "Bazel 构建洞察",
  "titleTemplate": ":title · 构建洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 仪表板中跟踪 Bazel 命令耗时、缓存总计和关键路径诊断。"
}
---
# Bazel 构建洞察 {#bazel-build-insights}

每个已完成的 `build`, `test`及其他 Bazel 命令都会显示在项目的 **调用** 仪表板中：包括命令类型、退出状态、开始和结束时间、耗时，以及 Bazel 归因于该次调用的缓存命中、未命中、下载和上传情况。

调用数据通过 Bazel 的 [构建事件协议](https://bazel.build/remote/bep)传递。运行 `tuist bazel setup`时，设置会自动为你完成接入；无需额外标志即可开始查看调用。

## 仪表板显示内容 {#what-the-dashboard-shows}

每次调用记录以下信息：

- Bazel 运行的命令、退出代码、开始和结束时间以及总耗时。
- 操作、目标和包的数量。
- 有界构建时间线和关键路径摘要。
- 归因于该次调用的缓存命中、未命中、下载和上传。
- 运行期间捕获的进度日志行，按执行顺序排列。
- Bazel 版本、Bazel 报告的 Git 分支和提交信息，以及运行是否发生在 CI 上。

Bazel 无法归因于已完成调用的缓存活动（例如命令在运行中途被中断），仍会显示在项目的 **概览** 页面中，作为原始远程缓存观测记录。它不被视为命令成功、耗时或测试结果的证据。

## 自定义元数据 {#custom-metadata}

将键值数据附加到调用中，以便比较来自不同团队、硬件或工作流的运行。这些值会显示在每次调用的详情页面中，并可通过应用程序编程接口和模型上下文协议工具访问。

使用 Bazel 内置的 `--build_metadata` 标志：

```bash
bazel build --build_metadata=TICKET=TUIST-123 --build_metadata=RUNNER=macos-14 //...
```

或在你的 `.bazelrc`:

```text
build:ci --build_metadata=RUNNER=macos-14
```

每次调用最多可携带 20 个自定义条目。键最多可包含 50 个字符，值最多可包含 500 个字符。超出这些限制的条目会在调用存储前被丢弃，因此无效条目不会阻止报告的其余部分被记录。

Tuist 从构建环境中派生的上下文键（例如 `CI`, `GIT_BRANCH`和 `GIT_COMMIT`）不会作为自定义值存储，因为它们已经填充了调用中的一级字段。

自定义元数据对仪表板中的项目成员以及通过应用程序编程接口和模型上下文协议工具可见。请勿将其用于凭据、访问令牌或其他敏感数据。

## 选择退出 {#opting-out}

构建事件协议流包含命令行参数、环境变量和命令输出。Tuist 仅保留上述已完成的命令字段并丢弃其余部分，但如果你根本不想发送事件流，请使用以下命令重新运行设置：

```bash
tuist bazel setup --no-build-insights
```

生成的 `.bazelrc.tuist` 随后将仅配置远程缓存。调用将不再显示在仪表板中，缓存观测记录将保留在 **概览** 页面中。

## 数据保留 {#data-retention}

Tuist 将 Bazel 调用及其日志保留 90 天。请参阅 <.localized_link href="/guides/server/data-retention">数据保留</.localized_link> 查看完整政策。
