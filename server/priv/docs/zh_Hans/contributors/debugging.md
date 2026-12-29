---
{
  "title": "调试",
  "titleTemplate": ":title · 贡献者 · Tuist",
  "description": "使用编程智能体和本地运行来调试 Tuist 中的问题。"
}
---
# 调试 {#debugging}

开源是一项实际优势：代码公开可用，你可以在本地运行，还能利用编程智能体更快地解答疑问并调试代码库中的潜在缺陷。

如果在调试时发现文档缺失或不完整，请更新位于 `server/priv/docs/en` 下的英文文档，并提交 PR。

## 在 CI 中捕获线程转储 {#thread-dump-ci}

当 CLI 间歇性挂起时，你可以在不终止进程的情况下捕获线程转储。启用信号处理程序并发送 `SIGUSR1` 给运行中的 `tuist` 进程。

```bash
export TUIST_THREAD_DUMP_SIGNAL=1
export TUIST_THREAD_DUMP_SAMPLE=1 # macOS only, captures all threads via /usr/bin/sample
tuist generate &
TUIST_PID=$!
sleep 600
kill -USR1 "$TUIST_PID"
wait "$TUIST_PID"
```

如果 `TUIST_THREAD_DUMP_SAMPLE` 未设置，处理程序会打印当前线程堆栈。输出将写入 stderr，因此会显示在 CI 日志中。

## 使用编程智能体 {#use-coding-agents}

编程智能体适用于以下场景：

- 扫描代码库以查找特定行为的实现位置。
- 在本地重现问题并快速迭代。
- 追踪输入在 Tuist 中的流转过程以定位根本原因。

尽可能提供最小化的复现步骤，并将智能体指向特定组件（CLI、服务器、缓存、文档或手册）。范围越聚焦，调试过程就越快、越准确。

### 常用提示词 (FNP) {#frequently-needed-prompts}

#### 项目生成结果不符合预期 {#unexpected-project-generation}

项目生成的结果不符合预期。请针对位于 `/path/to/project` 的项目运行 Tuist CLI，以查明原因。追踪生成器管道，并指出负责该输出的代码路径。

#### 生成项目中的可复现缺陷 {#reproducible-bug-in-generated-projects}

这看起来像是生成项目中的一个 bug。请在 `examples/`下创建一个可复现的项目，以现有示例为参考。添加一个会失败的验收测试，通过 `xcodebuild` 运行，仅选中该测试，修复问题，重新运行测试以确认其通过，并提交 PR。
