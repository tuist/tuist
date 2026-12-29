---
{
  "title": "Entire",
  "titleTemplate": ":title | Git 代码托管平台 | 集成 | 指南 | Tuist",
  "description": "在 Entire Trails 上发布 Tuist 构建、测试、打包和预览洞察。"
}
---
# Entire 集成 {#entire}

Tuist 可以在 open 和 draft 状态的 [Trails](https://docs.entire.com/guides/trails/overview) 所在的 [Entire](https://entire.com) 代码仓库中发布构建、测试、预览和打包洞察。每个 Trail 都会获得一个 Tuist 门禁，包含运行报告、针对失败和不稳定测试的整体变更检查结果，以及一条摘要评论。Tuist 会在收到新洞察时更新该评论，而不是每次上传都发布新评论。

安装插件不会运行构建或测试。你现有的工作流会继续将结果上传到 Tuist，而该集成会将这些结果引入到你的 Trails 中。

## 设置 {#setup}

Tuist 账户的管理员安装该插件，然后将代码仓库连接到 Tuist 项目，操作方式与 <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link> 和 <.localized_link href="/guides/integrations/gitforge/origin">Origin</.localized_link> 集成相同。

1. 打开你的账户的 **设置 → 集成**.
2. 在 Entire 卡片中，选择 **安装 Entire 插件**. 选择要与 Tuist 共享的 Entire 项目和代码仓库。

   ![从账户集成中安装 Entire 插件](/images/guides/integrations/gitforge/entire/integrations.png)

3. 返回 Tuist，选择 **添加新项目连接**. 在 **选择要连接的代码仓库**, 中选择你的 Tuist 项目和 Entire 代码仓库，然后选择 **创建连接**. 如果只有一个 Tuist 项目可用，则会自动选中该项目。

   ![将 Tuist 项目连接到 Entire 代码仓库](/images/guides/integrations/gitforge/entire/add-project-connection.png)

4. 继续使用现有的已授权 Tuist 命令从 CI 上传结果，例如使用 <.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>。Tuist 会将结果与每个 Trail 的当前 head 提交进行匹配，因此无需使用 Entire 特定的标志。

Tuist 项目可以在保留 GitHub 连接的同时发布到 Entire，这在 Entire 代码仓库镜像 GitHub 代码仓库时非常有用。该集成不需要 Tuist 的 CI 执行器，也不会更改你的 CI 提供商。

## 报告与权限 {#reports-and-permissions}

安装插件时，你需要授予它查找 Trails 和发布报告所需的权限：

| 权限 | 用途 |
| --- | --- |
| 仓库内容：读取 | 接收 Trail 事件并查找 open 和 draft 状态的 Trails 及其 head 提交。 |
| 检查：写入 | 在 Trail 的 head 提交上发布 Tuist 门禁。 |
| 检查结果：写入 | 将失败和不稳定测试作为检查结果发布，并解决被更新报告替换的检查结果。 |
| 讨论：写入 | 发布和更新摘要评论。如果没有此权限，Tuist 仍会发布门禁和检查结果。 |

Tuist 不需要你的源代码写入权限，也不需要合并 Trails 的权限。

Tuist 会在每个 Trail 上发布三项内容：

- **门禁:** Tuist 检查显示在 **门禁** ，附带运行报告以及指向 Tuist 上项目的链接。它列在 Tuist 插件下，与 GitHub 镜像的 **检查** 门禁。它以 `neutral` 结论完成，Entire 将其显示为通过，因为上传的结果不会告知 Tuist 是否所有预期的 CI 作业都已完成。即使发现问题，它也不会阻止合并，因此请保留 CI 提供商的必需检查以强制执行通过/失败判定。
- **问题:** 失败的测试和不稳定测试会作为整体变更级别的问题显示，并链接到 Tuist 上的测试用例。问题不会影响 Entire 的 Agent 审查门禁。
- **摘要评论:** 与 GitHub 和 Origin 上的拉取请求评论类似，每个项目为每个 Trail 保留一条 Tuist 运行报告评论。如果将其删除，下一份报告会重新发布。

随着新结果的到达，Tuist 会为 Trail 的当前 head 提交发布更新后的报告，并解决它所替换的问题。重试不会创建重复的审查、问题或评论，即使 Entire 对发布的响应丢失也是如此。打开或重新打开 Trail 会获取已为其 head 提交上传的结果。如果当前 head 提交没有结果，Tuist 不会发布任何新内容，因此较旧提交的门禁无法满足新 head 的要求。已关闭和已合并的 Trail 不会更新。

Entire 卡片列出了项目到仓库的连接。选择 **管理 → 移除连接** 以在项目连接上停止其报告，而无需卸载插件。已发布的报告仍保留在 Entire 上，重新连接将开始新的报告。要更改插件的仓库访问权限或卸载它，请使用项目的 **插件** 在 Entire 中的设置。

## 自托管服务器 {#server-configuration}

如果你托管自己的 Tuist 服务器，请首先为你的部署注册并配置 Entire 插件。请按照<.localized_link href="/guides/server/self-host/server#platform-entire">Entire 自托管说明</.localized_link>操作，然后返回上述设置步骤以连接账户和项目。
