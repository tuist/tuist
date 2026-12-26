---
{
  "title": "CLI",
  "titleTemplate": ":title · Tuist",
  "description": "Tuist CLI、其命令以及如何为你的工作流进行配置。"
}
---
# CLI {#cli}

Tuist CLI 是与 Tuist 交互的接口之一，如果你使用的是 <.localized_link href="/guides/features/projects">生成的项目</.localized_link>。它提供了生成项目、缓存二进制文件、运行测试、共享预览等命令。

## 入门 {#getting-started}

如果你还没有安装 Tuist，请按照 <.localized_link href="/guides/install-tuist">安装指南</.localized_link> 开始使用。

安装完成后，你可以运行 `tuist` 在终端中查看可用命令列表：

```bash
tuist --help
```

## 配置 {#configuration}

CLI 的行为可以通过 `tuist.toml` 文件进行配置。请参阅 <.localized_link href="/references/tuist-toml">tuist.toml 参考</.localized_link> 了解所有可用选项。

## 故障排除 {#troubleshooting}

如果遇到问题，请查看 <.localized_link href="/cli/debugging">调试指南</.localized_link> 中的问题诊断工具，包括会话日志和网络记录。
