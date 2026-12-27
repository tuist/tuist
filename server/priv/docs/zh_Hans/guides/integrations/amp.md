---
{
  "title": "Amp",
  "titleTemplate": ":title | 集成 | 指南 | Tuist",
  "description": "将 Tuist 自动化事件（如测试变为不稳定测试）发送到长期运行的 Amp 线程，由其进行调查并采取相应措施。"
}
---
# Amp {#amp}

[Amp](https://ampcode.com) 线程可以接收 Webhook。将 Tuist 自动化指向某个线程，每当自动化触发时（例如测试变为不稳定测试），长期运行的线程就会唤醒，并掌握测试、项目和仪表板链接。你可以告诉线程如何处理每个事件：调查测试历史记录、在新线程中打开修复任务，或发布到团队的 [Space](https://ampcode.com/docs/spaces) 或 Slack，或者仅维护一个持续更新的列表。

它使用与其他任何接收器相同的签名 <.localized_link href="/guides/integrations/webhooks">Webhook</.localized_link>，外加一个小型 Amp 插件来验证签名并将每个事件转换为线程中的消息。

## 设置 {#setup}

你需要一个具备 [orbs](https://ampcode.com/docs/orbs) 以及在 Tuist 账户中管理 Webhook 和<.localized_link href="/guides/features/automations">自动化</.localized_link>的权限。

1. **安装插件。** 它只有一个文件， [`tuist-webhooks.ts`](https://github.com/tuist/tuist/blob/main/.amp/plugins/tuist-webhooks.ts)。在线程中向 Amp 提问：

   > 将 <https://raw.githubusercontent.com/tuist/tuist/main/.amp/plugins/tuist-webhooks.ts> 添加到我们的工作区插件中。

   改为询问“my personal plugins”即可仅为你自己安装，或者将文件保存为仓库中的 `.amp/plugins/tuist-webhooks.ts` 以仅在该仓库中使用。在某个线程要求它监听之前，该插件不会执行任何操作。

2. **将 Tuist MCP 服务器连接到线程。** 将 [Tuist MCP 服务器](/guides/features/agentic-coding/mcp) 添加到 Amp，并以 Tuist 账户和项目的管理员身份登录。线程将借此为你配置 Tuist，并在后续排查每个测试。

3. **让线程开始监听。** 启动一个 orb 线程（如果使用 Space，请在 Space 中启动），并告诉它要监听哪个账户和项目，以及针对每个事件执行什么操作，例如：

   > 监听 acme/app 中的不稳定测试。对于每个变为不稳定的测试，使用 Tuist MCP 服务器查看其最近的运行记录，如果原因出在我们的代码中，则启动一个线程来修复它。无论结果如何，都在 Space 中发布一行摘要。

   线程会使用你的账户调用插件的 `tuist_webhooks_listen` 工具。插件会为该线程注册一个 webhook URL，生成一个签名密钥，并通过 Tuist MCP 服务器使用这两者创建一个 Tuist webhook 端点，订阅 **automation.triggered** 和 **automation.recovered**. URL 和密钥都不会出现在线程中。然后，线程会创建一个包含 **发送 webhook** 针对该端点的操作（`create_automation_alert`），或者在与你确认后将其添加到现有的自动化中。在添加会静音或跳过测试的操作前，它会先征求你的意见。

如果想改为手动配置 Tuist，请让线程在不指定账户的情况下开始监听。它会在消息框上方显示一个 **复制 Tuist Webhook URL** 按钮；请将 URL 视为密码。在你的账户中，打开 **Webhooks**, 点击 **添加端点**, ，粘贴 URL，并订阅 **automation.triggered** 和 **automation.recovered**. 将 Tuist 仅显示一次的签名密钥存储为名为 `TUIST_WEBHOOK_SECRET` 的 Amp 密钥，存放在项目的或你个人的 [设置](https://ampcode.com/docs/orbs/handling-secrets) 永远不要在线程中。然后，在 Tuist 账户中，打开 **自动化**, 勾选以下项目 **位置**, 点击 **添加操作 → 发送 Webhook** 在自动化上，并选择端点；将其添加到 **恢复** 下，以便在测试恢复时也能收到通知。插件会丢弃所有签名验证失败的请求。

此后，每当自动化为某个测试触发或恢复时，该线程都会收到如下消息：

```text
Tuist automation "Flaky test detection" triggered for AppTests/LoginTests/testRetry in acme/app.
```

随后是 JSON 格式的事件详情：类型和 `id`、自动化、测试用例 ID 以及测试用例的看板 `url`.

若要改为响应账户中所有被标记为不稳定测试的用例（无论由谁标记），请将端点订阅至 **test_case.updated**. 该插件仅转发将测试标记为不稳定测试的更新。请二选一进行订阅：如果同时订阅两者，被带有“发送 Webhook”操作的自动化标记的测试会收到两次通知。

## 须知 {#good-to-know}

- **保留线程** 归档监听线程会暂停消息投递，并使其 URL 停止接收事件，直到你将其恢复。Space 中的线程无法被延后，因此线程会一直保留在可见状态。
- **每个线程都有自己的 URL。** 让另一个线程进行监听会为其分配新的 URL；请更新 Tuist 端点以将事件转移至该处。在 Amp 的触发器设置中删除旧线程的 Webhook。
- **流量** Amp Webhook 支持突发接收 10 个事件，之后每分钟接收 10 个。繁忙时它会返回带有 `Retry-After` 的 `429` 状态码，Tuist 会等待相应时间后再重试，且不会消耗投递的重试次数。启用 **应用于现有匹配项** 在繁忙的项目中可能会一次性排队大量事件；这些事件会在接下来的几分钟内陆续到达。
- **至少投递一次** Tuist 在重试时会复用事件 `id`，插件会跳过已处理过的 ID。
- **事件详情** 线程会收到标识符和链接，而不是测试日志。请将 <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP server</.localized_link> 连接到线程，以便其读取运行记录、失败详情和历史记录。
