---
{
  "title": "Devin",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Tuist macOS 和 Linux 沙盒上运行 Devin 会话，以便 Devin 使用 Xcode 构建和测试 Apple 应用。"
}
---
# Devin {#devin}

运行 [Devin](https://devin.ai) 在 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>上运行会话。Devin 持续运行智能体循环：规划、上下文和推理均保留在 Devin 的云端。每个会话的 shell 命令、文件编辑、仓库访问、构建和测试运行都在其专属的 Tuist 沙盒（macOS 或 Linux）中进行。在 macOS 上，Devin 使用 Xcode 和 iOS 模拟器构建并测试你的 Apple 应用。

该集成使用 [Devin Outposts](https://docs.devin.ai/cloud/outposts/overview)。你只需将 Devin 连接到 Tuist 账户一次，其余工作由 Tuist 完成：当有人在你的 outpost 上启动会话时，Tuist 会为其创建一个沙盒并在其中运行 Devin 的 worker，这样 Devin 的工具（包括编辑器）就能在沙盒的文件上运行。当会话进入休眠状态时，沙盒及其文件会暂停；当会话结束时，沙盒会被删除，因此每个会话都从干净的环境开始，结束后不会有任何进程继续运行。你无需托管任何内容。

## 前提条件 {#requirements}

- 一个支持 Outposts 的 Devin 账户：Pro、Max 和 Teams 账户支持此功能。在 Dedicated Tenant 部署中，由你的 Devin 客户团队开启。
- 一个支持沙盒的 Tuist 账户，以及该账户的一名管理员来连接 Devin。

## 1. 创建服务用户 {#service-user}

在 Devin 中，打开 **Settings → Devin API → Service users** 并创建一个角色具有 **Outposts write** 权限。复制其 token，它以 `cog_` 开头。个人 API 密钥无效。

## 2. 将 Devin 连接到 Tuist {#connect}

在 Tuist 中，打开你的账户的 **设置 → 集成**, 点击 **连接** 在 Devin 卡片上，并粘贴 token。

Tuist 在保存任何内容之前会向 Devin 验证 token，因此错误的 token 会在此处失败。它以加密方式存储 token，且不再显示。然后，它会在你的 Devin 账户中创建两个 outpost，如果已存在则复用它们：

| Outpost | 运行会话于 |
| --- | --- |
| `tuist-macos` | 配备 Xcode 的 macOS，8 vCPU，8 GiB 内存，30 GB 工作区 |
| `tuist-linux` | Linux，4 GiB 内存，10 GB 工作区 |

一旦 Tuist 提供服务，卡片上会列出这两个 outpost。一个 Tuist 账户服务一个 Devin 账户，一个 Devin 账户对应一个 Tuist 账户。任何能够在该 Devin 账户中启动会话的人，都会在连接的 Tuist 账户上运行会话并由其计费。要停止，请点击 **断开连接** 在卡片上：Tuist 会删除正在运行和休眠会话的沙盒。要切换到另一个 Devin 账户，请先断开连接。

你也可以通过 API 进行连接。使用 `tuist auth login` 以 Tuist 账户管理员身份进行身份验证，然后发送 token：

```bash
export TUIST_TOKEN=$(tuist auth token)
curl -X PUT "https://tuist.dev/api/accounts/my-org/sandboxes/devin-integration" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "api_token": "<service user token>" }'
```

## 3. 运行会话 {#run}

在 Devin 中，打开一个新会话，点击 **设置**, 展开 **虚拟环境** 并选择 **tuist-macos** 或 **tuist-linux**. 发送任务前请先选择：会话之后无法移至其他环境。给 Devin 分配一个任务，例如：

```text
Build the app for the iOS Simulator and run its unit tests.
```

在 Slack 中，使用 `!outpost` 命名 outpost:

```text
@Devin !outpost tuist-macos run the snapshot tests and fix the ones that fail
```

若要在 Tuist 上默认运行新会话，Devin 管理员需在以下位置选择 outpost： **设置 → Devin → 默认平台**.

## 智能体可以连接它 {#agents}

连接到 <.localized_link href="/guides/features/agentic-coding/mcp#devin">Tuist MCP 服务器</.localized_link> 的智能体可以使用 `connect_devin` 为你连接 Devin，使用 `get_devin_integration` 检查连接状态，并使用 `disconnect_devin` 断开连接。它仍然会要求你提供服务用户令牌，因为只有 Devin 管理员才能创建该令牌。

## Tuist 登录 {#tuist-login}

会话会自动登录到已连接的 Tuist 账户，因此它们会使用你账户的 <.localized_link href="/guides/features/cache">缓存</.localized_link>，并像 CI 一样报告构建和测试运行。当 Tuist CLI 或 Gradle 插件未登录时，它会将会话的 Devin 身份交换为 Tuist 会话。该会话将获得对账户项目的 CI 访问权限，但无法创建沙盒或启动远程构建。请参阅 <.localized_link href="/guides/server/authentication#devin-sessions">Devin 会话</.localized_link>.

## 网络策略 {#network-policy}

当 Devin [安全配置](https://docs.devin.ai/product-guides/security-profiles) 限制会话网络时，Tuist 会在会话的 Linux 沙盒中强制执行其允许列表。此允许列表将替换你的 Tuist 账户为 Devin 选择的<.localized_link href="/guides/features/sandboxes#egress-agents">出站策略</.localized_link>；若未指定，会话将采用该策略或账户的默认策略。此外，沙盒始终可以访问 Devin 工作节点所需的 `*.devin.ai` 和 Tuist。

- **该策略在会话启动时以及每次唤醒时应用。** 会话运行期间批准的目标将在下次唤醒时开放。在无限制状态下唤醒的会话会保留其之前的允许列表。
- **名称必须完全匹配或以 `*.` 开头。.** `*.example.com` 同时也会放行 `example.com`。在其他位置包含 `*` 的条目（例如 `api-*.example.com`）仍会被拦截，会话中会显示具体被拦截的条目。
- **macOS 会话目前暂不受限。** 它们启动时默认开放互联网访问，会话中会对此进行说明。

## 选项 {#options}

通过 API 连接时，请将这些内容与令牌一起发送：

| 字段 | 描述 |
| --- | --- |
| `xcode_version` | `tuist-macos` 会话的 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>。 |
| `max_sessions` | 同时运行的会话数，1 到 100；默认为 10。 |

`GET /api/accounts/my-org/sandboxes/devin-integration` 会显示连接状态。当 Tuist 无法访问 Devin 或 Devin 拒绝令牌时（例如服务用户被删除后），它会显示 `last_error`。`DELETE /api/accounts/my-org/sandboxes/devin-integration` 会断开 Devin 连接并删除其会话的沙盒。

## 工作原理 {#how-it-works}

Devin 负责编排：智能体循环、规划、上下文管理和推理。Tuist 负责执行：shell 命令、文件编辑、仓库访问、构建和测试运行都在沙盒中进行。Tuist 遵循 Devin 的 [编排契约](https://docs.devin.ai/cloud/outposts/orchestration):

1. Tuist 会监控你的 outpost，并在几秒钟内认领每个新会话。
2. 对于每个认领的会话，Tuist 会在 outpost 平台上创建一个沙盒，或者将恢复的会话及其文件放回其专属沙盒中。
3. Tuist 会在沙盒中下载 Devin 的工作进程 `devin-remote`，检查其校验和，并从 `~/devin` 启动它，Devin 会在此处克隆会话的仓库。工作进程会向 Devin 打开出站连接，因此沙盒无需公网地址。沙盒只会获取一个仅服务于其自身会话的令牌，永远不会获取服务用户的令牌。
4. 在会话运行期间，Tuist 会保持沙盒处于活跃状态。当 Devin 使会话休眠时，Tuist 会暂停沙盒；当会话结束时，Tuist 会将其删除。
5. 如果 Tuist 无法创建沙盒（例如没有可用的 Mac），它会将会话交还给 Devin 的队列，在会话中以横幅形式显示原因，并在一分钟后重试。

只有 Tuist 账户的管理员才能进入这些沙盒，因为沙盒中保存着会话的令牌。

## 限制 {#limits}

- 最多同时运行 `max_sessions` 个会话。后续的会话会在 Devin 队列中等待，直到有会话结束。
- 沙盒中未设置 Devin 的浏览器和计算机使用工具。Devin 通过其 shell 和编辑器工作，并可以使用 `xcrun simctl` 驱动 iOS 模拟器。.
- 每个会话的沙盒都会像其他沙盒一样计入你的 Tuist 账户。请参阅 <.localized_link href="/guides/features/sandboxes#pricing">定价</.localized_link>.
