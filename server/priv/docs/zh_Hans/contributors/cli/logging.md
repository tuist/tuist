---
{
  "title": "日志",
  "titleTemplate": ":title · CLI · 贡献者 · Tuist",
  "description": "Tuist CLI 中日志的工作方式及贡献者指南。"
}
---
# 日志 {#logging}

CLI 采用了 [swift-log](https://github.com/apple/swift-log) 日志记录接口。该软件包抽象了日志记录的实现细节，使 CLI 能够与日志记录后端解耦。日志记录器通过 task locals 进行依赖注入，并可在任何地方通过以下方式访问：

```bash
Logger.current
```

> [!NOTE]
> Task locals 在使用 `Dispatch` 或 detached tasks 时不会传播该值，因此如果使用它们，你需要获取该值并将其传递给异步操作。


## 记录什么 {#what-to-log}

日志并非 CLI 的用户界面，而是用于在出现问题时进行诊断的工具。
因此，你提供的信息越多越好。
开发新功能时，请设身处地站在遇到意外行为的开发者角度，思考哪些信息会对他们有所帮助。
确保使用正确的 [日志级别](https://www.swift.org/documentation/server/guides/libraries/log-levels.html)。否则开发者将无法过滤掉干扰信息。
