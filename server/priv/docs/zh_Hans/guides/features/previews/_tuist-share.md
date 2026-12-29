## 使用 tuist share 管理 Track {#share-tracks}

对于使用 `tuist share` 发布的工作流，请使用 `--track` 选择 Track：

```bash
tuist share App --track beta
tuist share App --track nightly
```

## 版本说明 {#release-notes}

使用 Track 对环境进行分组，并使用版本说明描述单次构建的用途：

```bash
tuist share App --track QA --release-notes "Fix sign-in and improve the checkout flow"
```

将 `App` 替换为你的应用名称、应用文件路径或可执行分发及其 `--executable` 选项。发布说明为可选的纯文本，最多 10,000 个字符。首个非空行会在预览列表中显示为单行摘要，以便一目了然地查看构建编号和其他识别信息。较长的行会被截断；完整说明会显示在详情页面中。搜索会匹配显示名称和完整的发布说明，包括未在摘要中显示的行。支持多行说明，例如 `--release-notes "$(< release-notes.txt)"`。它们不会更改应用的显示名称或其轨道。

### 兼容性 {#preview-metadata-compatibility}

版本说明不会改变构建所属的预览。预览接收到的第一份说明会被保留：后续上传可以为没有说明的预览添加说明，但无法覆盖或清除现有说明。在版本说明功能推出之前上传的预览依然有效，只是没有说明。

自托管部署需要支持版本说明和 Track 过滤的服务器版本，并配合更新后的客户端。旧版服务器会忽略说明。有关列表端点的 Track 和搜索过滤，请参阅 [API 参考](https://tuist.dev/api/docs).

## 拉取/合并请求评论 {#pullmerge-request-comments}

> [!WARNING]
> **需要集成 Git 代码托管平台**
>
> 要获取自动拉取/合并请求评论，请将你的 <.localized_link href="/guides/server/accounts-and-projects">远程项目</.localized_link> 与 Git 代码托管平台集成： <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>，或 <.localized_link href="/guides/integrations/gitforge/entire">整个</.localized_link>.

将 Tuist 项目与 Git 平台连接后，添加 <.localized_link href="/cli/share">`tuist share`</.localized_link> 在 CI 中成功构建应用后。Tuist 会直接在拉取/合并请求中发布预览链接，以便审查者无需在本地构建即可进行测试：

![包含 Tuist 预览链接的 GitHub 应用评论](/images/guides/features/github-app-with-preview.png)

## 自动化 {#automations}

若要在不增加 CI 步骤的情况下通知测试人员，请选择 **预览已发布** 在<.localized_link href="/guides/features/automations#project-events">自动化</.localized_link>中添加 Slack 或 Webhook 操作。

对于自定义 CI 工作流，请使用 `--json` 从 `tuist share` 获取 JSON 输出:

```bash
tuist share --json
```

利用该结果实现自定义自动化，例如从 CI 发送 Slack 消息。`url` 键包含完整的预览链接；`qrCodeURL` 指向一个二维码图片，用于在设备上打开预览：

```json
{
  "id": 1234567890,
  "url": "https://tuist.dev/preview/1234567890",
  "qrCodeURL": "https://tuist.dev/preview/1234567890/qr-code.svg"
}
```
