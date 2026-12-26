---
{
  "title": "安装 Tuist",
  "titleTemplate": ":title · 指南 · Tuist",
  "description": "在 macOS 或 Linux 上通过 mise 或 Homebrew 安装 Tuist 命令行界面，并为团队和持续集成固定版本。"
}
---
# 安装 Tuist {#install-tuist}

Tuist 命令行界面运行于 **macOS** 和 **Linux** ，并将你的 Xcode、生成项目、Gradle、Bazel 和 Rust 项目连接到 Tuist 的缓存、洞察与 Runner 基础设施。虽然你可以从 [源码](https://github.com/tuist/tuist)编译 Tuist，但我们建议使用以下安装方法之一，以确保安装有效且可验证。Elixir 项目则使用 `tuist_ex` Hex 包，无需使用 CLI。

## Mise {#recommended-mise}

> [!NOTE]
> 如果你尚未安装 Mise，请先参阅 [入门指南](https://mise.jdx.dev/getting-started.html) 。对于需要确保不同环境中工具版本确定性的团队或组织，Mise 是比 [Homebrew](https://brew.sh) 更推荐的替代方案。


与 Homebrew 等全局安装并激活单一工具版本的工具不同， **Mise 可以固定版本** ，无论是全局固定还是限定在特定项目范围内。运行 `mise use` 来安装并激活 Tuist：

```bash
mise use tuist@x.y.z          # Install and pin tuist-x.y.z in the current project
mise use tuist@latest          # Install and pin the latest tuist in the current project
mise use -g tuist@x.y.z       # Install and pin tuist-x.y.z as the global default
mise use -g tuist@system       # Use the system's tuist as the global default
```

如果你克隆的项目已在 `mise.toml` 中固定了 Tuist 版本，请运行 `mise install` 进行安装。

> [!TIP]
> `tuist@latest` 会解析为最新的 **稳定** 版本。Tuist 还会发布预发布的 canary 和 RC（候选发布）版本；这些版本需要手动选择加入，且永远不会被 `latest` 解析。请参阅<.localized_link href="/cli/release/channels">发布通道</.localized_link>，了解如何固定可信赖的稳定版本线以及如何加入预发布版本。

<details>
<summary>Linux support</summary>

在 Linux 上，Tuist 仅可通过 Mise 获取。依赖 Xcode 的命令（如 `tuist generate`）在 Linux 上不可用，但跨平台命令（如 `tuist inspect bundle`）可正常运行。

</details>


## Homebrew（仅限 macOS） {#recommended-homebrew}

你可以使用 [Homebrew](https://brew.sh) 和 [我们的 formulas](https://github.com/tuist/homebrew-tuist):

```bash
brew tap tuist/tuist
brew install --formula tuist
brew install --formula tuist@x.y.z
```

> [!TIP]
> **验证二进制文件的真实性**
>
> 你可以运行以下命令来验证安装的二进制文件是否由我们构建，该命令会检查证书的团队 ID 是否为 `U6LC622NKF`:
>
> ```bash
> curl -fsSL "https://tuist.dev/verify.sh" | bash
> ```

## HTTP 代理 {#http-proxy}

如果你的网络通过 HTTP 代理路由出站流量，请参阅<.localized_link href="/guides/integrations/http-proxy">HTTP 代理指南</.localized_link>.

## 后续步骤 {#next-steps}

- 按照<.localized_link href="/guides/get-started">入门指南</.localized_link>将你的项目连接到 Tuist。
- 探索 [面向工程团队和 AI 编码代理的 Tuist 构建基础设施](https://tuist.dev) ，了解更广泛的产品背景。
