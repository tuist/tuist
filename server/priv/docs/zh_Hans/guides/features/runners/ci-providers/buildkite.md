---
{
  "title": "Buildkite",
  "titleTemplate": ":title · CI 提供商 · 运行器 · 功能 · 指南 · Tuist",
  "description": "在 Tuist Runners 上运行首个 Buildkite 任务：连接集群，以 Tuist 配置文件命名队列，并在步骤中指定该队列。"
}
---
# Buildkite {#buildkite}

Tuist 会监控 Buildkite 集群中的自托管队列，并在运行器集群上执行找到的任务。你的流水线继续在 Buildkite 上运行，只有计算资源发生变化。在集群上运行任务需要进行三项更改：连接集群，以 Tuist <.localized_link href="/guides/features/runners/profiles">配置文件</.localized_link>命名队列，并在步骤中指定该队列。

1. **连接集群** 在 Buildkite 中，打开集群，前往 **Agent Tokens**, 并创建令牌，它以 `bkct_` 开头。在 Tuist 控制台中，前往 **设置 → 集成**, 选择 **连接** Buildkite 卡片上的按钮，然后输入你的组织 slug 和令牌。令牌会加密存储且不再显示。如需稍后更改组织或轮换令牌，请编辑卡片上的字段并选择 **保存更改**. Tuist 将于一分钟内开始监控该集群。
2. **以 Tuist 配置文件命名队列** 每个启用的账户都有两个开箱即用的 <.localized_link href="/guides/features/runners/profiles">配置文件</.localized_link>, `linux` 和 `macos`，当任务的队列键与配置文件的标签匹配时，该任务就会被接收。在集群中创建键为 `tuist-linux` 和 `tuist-macos` 的自托管队列，然后在步骤中指定其中一个：

   ```yaml
   # .buildkite/pipeline.yml
   steps:
     - label: "Test"
       command: tuist test
       agents:
         queue: tuist-macos # or tuist-linux
   ```

3. **推送并监控** 任务进入队列后，会被运行器认领，并将日志流式传输回 Tuist 控制台的 **运行器** 部分，你可以在那里查看日志、步骤和机器指标。运行器在任务内部使用仅限于该任务的凭据传输日志，因此无需 Buildkite API 令牌。

## 暂停与断开连接 {#pausing-and-disconnecting}

暂停 Buildkite 队列的调度会阻止 Tuist 从中获取新任务。已在运行的任务不受影响。

在 **设置 → 集成** 下的 Buildkite 卡片上断开集群，即可完全停止 Tuist 的监控。

## 缓存卷 {#cache-volumes}

使用<.localized_link href="/guides/features/runners/cache-volumes">缓存卷</.localized_link>在任务之间保留 Xcode、模块和 Gradle 缓存及其他目录。在 checkout 之后和使用这些缓存的命令之前添加它们。
