## Slack 通知 {#slack-notifications}

在 Slack 集成中设置<.localized_link href="/guides/integrations/slack#flaky-test-alerts">不稳定测试提醒</.localized_link>，即可在测试变为不稳定状态时收到通知。

若要让 Agent 调查每个新出现的不稳定测试，请添加一个 **发送 Webhook** 操作到不稳定测试自动化中，并将其指向 <.localized_link href="/guides/integrations/amp">Amp</.localized_link> 线程。
