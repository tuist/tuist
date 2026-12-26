---
{
  "title": "Bazel 项目",
  "titleTemplate": ":title · 入门 · 指南 · Tuist",
  "description": "将 Bazel 工作区连接到 Tuist，实现跨 CI 的共享远程缓存以及构建和测试洞察，且无需更改任何 BUILD 文件。"
}
---
# Bazel 项目 {#bazel-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/bazel-project
```

:::

按照以下步骤将现有的 Bazel 工作区接入 Tuist。Tuist 提供了一个 [Remote Execution API](https://github.com/bazelbuild/remote-apis) 缓存，Bazel 可将其作为远程缓存连接；以及一个 Build Event Service 流，将每次构建和测试转化为仪表板上的可视化数据。如需了解 Tuist 为 Bazel 带来的功能概览，请参阅 [在 Tuist 中使用 Bazel](https://tuist.dev/build-systems/bazel)。如果你要从其他 Bazel 提供商迁移， [BuildBuddy](https://tuist.dev/compare/buildbuddy) 和 [EngFlow](https://tuist.dev/compare/engflow) 对比文章涵盖了相关变更。

以下每个小节都会先介绍当前缺失的功能，然后逐步介绍填补该空白的功能。

## 前提条件

- 一个 Bazel 工作区（根目录下包含 `WORKSPACE` 或 `MODULE.bazel`）且 `PATH` 中包含 Bazel.
- <.localized_link href="/guides/install-tuist">Tuist 命令行界面</.localized_link>.

## 连接工作区

对于由代理驱动的设置，请按照 <.localized_link href="/guides/get-started#account-and-project">MCP 账户和项目创建</.localized_link> 进行操作，设置 `build_system: "bazel"`，然后调用 `get_bazel_integration_guide`。它会绑定 `tuist.toml` 中的现有项目，通过 `tuist bazel setup` 配置 Bazel，并通过 MCP 验证缓存和构建证据。使用已授权的 `TUIST_TOKEN` 或受支持的工作负载身份可避免浏览器登录；但设置及其凭据助手仍需要 Tuist CLI。

如果需要交互式设置：

在 Bazel 工作区的根目录下，运行 `tuist init`。Tuist 会检测到 `WORKSPACE` / `MODULE.bazel` 并提供 **集成 Bazel 工作区**. 在浏览器中进行身份验证，并选择应拥有该项目的账户。

```bash
tuist init
```

如果选择 CLI 设置而非 MCP，请先对 CLI 进行身份验证，然后使用非交互式形式：

```bash
tuist init --build-system bazel --name <project-handle> --account <account>
```

初始化完成后，Tuist 会：

1. 在工作区根目录写入包含项目句柄的 `tuist.toml`。
2. 在 `.bazelrc` 旁边写入 `.bazelrc.tuist`，连接到最近的 Tuist 缓存区域，并通过每个工作区独立的凭据助手进行身份验证。
3. 向 `.bazelrc` 添加一行 `try-import %workspace%/.bazelrc.tuist`.

提交 `try-import` 这一行。它在每台机器上都是相同的。将 `.bazelrc.tuist` 添加到 `.gitignore`。凭据助手路径是每用户独立的，缓存区域是每位置独立的，因此不应共享。

一旦工作区连接成功，以下所有功能都会自动启用。

## 远程缓存

Bazel 自身的本地磁盘缓存位于 `~/.cache/bazel` 下（或 `--disk_cache` 指向的任何位置）。在一台开发者机器上的缓存命中不会惠及其他人，且 CI 任务容器每次运行都从空缓存开始。

Bazel 的 [Remote Execution API](https://github.com/bazelbuild/remote-apis) 是将同一缓存扩展到共享端点的协议。Tuist 支持该协议。一旦 `.bazelrc.tuist` 就位，Bazel 就会跳过输出已存在于共享缓存中的操作，并直接下载它们。一台机器的工作将惠及构建同一修订版的每台其他机器。

通过对同一修订版进行两次清理构建来验证（本地，或一次本地 + 一次 CI）：

```bash
bazel clean
bazel build //...
```

第二次运行的摘要应报告缓存命中。打开 **缓存** 仪表板以查看随时间变化的命中率。

## 构建和测试洞察

Bazel 的构建事件流和单次测试 XML 报告会在每次调用时生成。若要对比一周内各目标级别的耗时，或发现某测试在多次 CI 运行中变为不稳定测试，就需要在某处收集并聚合这些事件。

Bazel 原生支持的构建事件服务（BES）协议正是为此设计的。`tuist init` 生成的 `.bazelrc.tuist` 已将 BES 流配置为指向 Tuist，因此在下一次执行 `bazel build` 和 `bazel test` 时，构建与测试洞察数据便会开始流入。无需任何额外配置。打开 **构建** 和 **测试** 仪表盘即可查看数据。

## 邀请团队加入

缓存命中与洞察数据会随着项目参与人数的增加而产生复利效应。请在仪表盘的账户设置中邀请团队成员加入组织，并配置<.localized_link href="/guides/integrations/authentication/sso">单点登录</.localized_link>（Google、Okta、Microsoft），让新成员只需点击一下即可完成入职，无需每人单独执行 `tuist auth login`.
