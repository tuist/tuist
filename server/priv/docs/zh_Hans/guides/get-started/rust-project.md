---
{
  "title": "Rust 项目",
  "titleTemplate": ":title · 快速入门 · 指南 · Tuist",
  "description": "将你的 Rust 项目接入 Tuist，以跟踪构建和测试（包括文档测试），并发现不稳定测试。"
}
---
# Rust 项目 {#rust-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/rust-project
```

:::

## 前提条件

- 一个使用 Cargo 构建的 Rust 项目。
- Tuist CLI 和 Tuist 账号。

Tuist 适用于你现有的 Cargo 项目。你无需添加 Rust 依赖项或更改项目的构建方式。

## 连接项目

安装 <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link> 和 Rust。通过 <.localized_link href="/guides/get-started#account-and-project">MCP 账号和项目设置</.localized_link> 创建或复用项目，并设置 `build_system: "cargo"`；仪表板中的 **Cargo (Rust)** 选项作为替代方案。将返回的项目句柄添加到工作区根目录的 `Cargo.toml` 中:

```toml
[workspace.metadata.tuist]
project = "account/project"
# url = "https://your-tuist-server.example.com"
```

Cargo 会忽略 `metadata` 表，因此这不会改变项目的构建方式。对于没有 `[workspace]` 表的单个 crate，请改用 `[package.metadata.tuist]`。该表接受与 `tuist.toml` 文件相同的设置，你也可以改用该文件，例如当仓库中还有其他构建系统的项目时。当两者同时存在时，`tuist.toml` 优先。

提供已授权的 `TUIST_TOKEN` 或受支持的工作负载身份，以便无需浏览器登录即可运行。MCP 身份验证不会对 Cargo 的 Tuist 包装器进行身份验证。对于未提供凭据的交互式使用，可以使用 `tuist auth login` 作为替代。请使用作用域 CI 凭据而非个人登录；请参阅<.localized_link href="/guides/server/authentication#account-tokens">账号令牌</.localized_link>。你也可以设置 `TUIST_PROJECT` 来代替添加配置文件，如果使用自托管服务器，还可以设置 `TUIST_URL`。

```sh
tuist cargo build --workspace
tuist cargo check --all-targets
tuist cargo test --workspace
```

使用你通常传递给 Cargo 的相同参数，包括特性、工具链和测试过滤器。即使 Tuist 无法上传报告，Cargo 也会保留其常规输出和退出代码。

## 照常输入 Cargo

在 [mise 的命令包装器](https://mise.jdx.dev/dev-tools/shims.html#command-wrappers) 启用后，将其添加到 `mise.toml` 中:

```toml
[wrappers.cargo]
command = "tuist"
args = ["cargo"]
```

添加包装器后运行 `mise reshim`。然后你可以使用 `cargo build`, `cargo check` 和 `cargo test`。Mise 会为你通过 Tuist 运行它们。

> [!TIP] 编码智能体
> 这在与编码智能体配合使用时非常有用：它们可以继续运行 `cargo build` 和 `cargo test`，而无需被提醒添加 `tuist` 前缀。

## 编译缓存

`tuist cargo build` 会自动缓存符合条件的编译、依赖项和构建脚本运行，支持本地缓存以及通过 Kura 的远程缓存。无需额外的工具或缓存配置。该缓存处于实验阶段，已在 Apple 芯片 Mac 上通过验证，但尚未涵盖所有编译。请参阅<.localized_link href="/guides/features/cache/rust">Rust 缓存</.localized_link>了解支持的编译、身份验证以及如何验证复用。

## 构建洞察

打开 **构建** 仪表板中的页面，查看构建耗时并将本地构建与 CI 进行对比。选择一个构建以查找编译耗时最长的 crate，并检查其警告和错误。

编译器计时针对的是 crate，而不是单个源文件。有关如何阅读构建报告的更多信息，请参阅<.localized_link href="/guides/features/build-insights/rust">Rust 构建洞察</.localized_link>。

## 测试洞察

照常运行测试：

```sh
tuist cargo test --workspace
```

打开 **测试** 仪表板中的页面，查看通过、失败和忽略的测试，包括文档测试。Cargo 会报告测试套件的持续时间，但稳定的 libtest 不会公开每个测试的计时。

仅运行文档测试：

```sh
tuist cargo test --doc
```

阅读<.localized_link href="/guides/features/test-insights/rust">Rust 测试洞察</.localized_link>和<.localized_link href="/guides/features/test-insights/flaky-tests/rust">Rust 不稳定测试</.localized_link>了解更多信息.

## 商标 {#trademarks}

Rust 和 Cargo 是 Rust 基金会的商标。Tuist 与 Rust 项目或 Rust 基金会没有关联或获得其认可。本指南中的 Rust 徽标 © Rust 基金会，使用依据为 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) 并以与页面主题一致的单一颜色显示。
