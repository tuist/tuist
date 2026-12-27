---
{
  "title": "快速开始",
  "titleTemplate": ":title · 指南 · Tuist",
  "description": "选择与你当前应用构建方式相匹配的 Tuist 路径：Xcode、生成的 Xcode 项目、Gradle、Elixir、Rust、Bazel 或 Struo。"
}
---
# 快速开始 {#get-started}

选择与你当前应用构建方式相匹配的路径。每条路径都会详细介绍需要安装的内容、如何启用缓存、洞察和测试功能，以及如何端到端地验证设置。你可以单独采用它们，或者在多个平台上交付软件时将它们结合使用。

大多数路径使用 <.localized_link href="/guides/install-tuist">Tuist 命令行界面</.localized_link>。Elixir 使用 Hex 包，Struo 通过其原生 Tuist 提供程序进行连接；两者的集成均不需要 Tuist CLI。

## 使用 MCP 创建账户和项目 {#account-and-project}

代理可以通过 `https://tuist.dev/mcp` 处的 <.localized_link href="/guides/features/agentic-coding/mcp#configuration">MCP 端点</.localized_link>配置 Tuist，无需安装 Tuist CLI 或浏览仪表板：

1. 以用户身份对 MCP 连接进行身份验证。已连接工作区的只读身份、匿名注册或构建/CI 令牌无法创建账户或项目。MCP 身份验证指南涵盖了浏览器授权和受支持的无头 `auth.md` 声明；用户同意和组织 SSO 仍然适用。
2. 调用 `list_accounts` 并选择具有 `can_create_projects: true` 权限的预期个人或组织账户。当需要新的团队账户时，使用约定的 `handle` 调用 `create_organization` 即可为当前登录用户创建该账户；这不能替代用户注册。请重用现有账户，而不是创建重复账户。
3. 调用 `list_projects` 检查预期项目。如果不存在，请使用 `account_handle` 调用 `create_project`, `project_handle` 和明确的 `build_system`，然后使用 `get_project` 读取它。可选值包括 `xcode`, `gradle`, `bazel`, `mix`, `cargo` 和 `once` (Struo)。明确选择构建系统可避免默认创建 Xcode 项目。
4. 通过编辑代码仓库并运行其构建工具来配置下方匹配的原生集成。MCP 管理托管资源；它不会编辑本地检出或运行本地构建。Gradle 和 Bazel 还通过 MCP 公开了 `get_gradle_integration_guide` 和 `get_bazel_integration_guide`。
5. 提供独立的 <.localized_link href="/guides/server/authentication#continuous-integration">构建身份验证</.localized_link>，并通过 MCP 确认实际的构建/测试报告。MCP 凭证不会登录本地构建工具。受支持的工作负载身份或作用域 `TUIST_TOKEN` 可避免浏览器登录；原生集成会决定是否需要 CLI。

账户管理员可以使用 `connect_amp_workspace` 授权一个 Amp 工作区，可选择将其限制为一个 Amp 项目，用于构建身份验证。这将授予 CI 访问权限（包括缓存上传），涵盖 **该账户中所有当前和未来的 Tuist 项目**, ，因此管理员必须批准该信任连接。它不会授予 orb 账户/项目管理权限。请参阅 <.localized_link href="/guides/server/authentication#oidc-tokens">OpenID Connect 身份验证</.localized_link> 了解受支持的环境和续期方式。

## Xcode 项目 {#existing-xcode-project}

保留现有的 Xcode 项目或工作区，并逐步添加 Tuist 功能。无需生成项目。

<.localized_link href="/guides/get-started/existing-xcode-project">从 Xcode 项目开始 →</.localized_link>

## 生成的 Xcode 项目 {#generated-xcode-project}

让 Tuist 通过 Swift 清单定义并生成你的 Xcode 项目。生成的项目将模块化 Xcode 项目的复杂性压缩为简洁、声明式的图描述，并且是 <.localized_link href="/guides/features/cache/module-cache">模块缓存</.localized_link> 和 <.localized_link href="/guides/features/selective-testing/generated-xcode-project">选择性测试</.localized_link> 的严格要求.

<.localized_link href="/guides/get-started/generated-xcode-project">从生成的项目开始 →</.localized_link>

## Gradle 项目 {#gradle-project}

通过 `dev.tuist` Gradle 插件将 Gradle 项目连接到 Tuist 的远程缓存、构建洞察和测试洞察。

<.localized_link href="/guides/get-started/gradle-project">从 Gradle 项目开始 →</.localized_link>

## Elixir 项目 {#elixir-project}

通过 `tuist_ex` Hex 包将 Elixir 项目连接到 Tuist 的构建洞察、测试洞察、不稳定测试检测和测试分片。

<.localized_link href="/guides/get-started/elixir-project">从 Elixir 项目开始 →</.localized_link>

## Rust 项目 {#rust-project}

通过 Tuist CLI 运行 Cargo 以报告构建和单个测试结果（包括文档测试），并调查不稳定测试。

<.localized_link href="/guides/get-started/rust-project">从 Rust 项目开始 →</.localized_link>

## Bazel 项目 {#bazel-project}

将 Bazel 工作区指向 Tuist 的远程执行 API 缓存和构建事件服务，以在团队和 CI 之间共享缓存命中和洞察。

<.localized_link href="/guides/get-started/bazel-project">从 Bazel 项目开始 →</.localized_link>

## Struo 项目 {#struo-project}

<a id="once-project"></a>

将 Struo 的可缓存脚本和构建图连接到 Tuist，以实现共享缓存、实时构建和测试洞察、托管测试分片以及应用预览。

<.localized_link href="/guides/get-started/struo-project">从 Struo 项目开始 →</.localized_link>
