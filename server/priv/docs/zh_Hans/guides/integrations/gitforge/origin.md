---
{
  "title": "Origin",
  "titleTemplate": ":title | Git 代码托管平台 | 集成 | 指南 | Tuist",
  "description": "将原生 Cursor Origin 仓库连接到 Tuist 拉取请求报告。"
}
---
# Origin 集成 {#origin}

Tuist 可以在原生 [Cursor Origin](https://cursor.com/docs/api/origin) 仓库的拉取请求中发布构建、测试、预览和 Bundle 报告。它会更新应用现有的 Tuist Run Report，而不是在每次上传时发布新评论。

安装该应用不会运行构建或测试。你现有的工作流会继续将结果上传到 Tuist，而该集成会将这些结果引入到你的拉取请求中。

## 设置 {#setup}

Tuist 账户的管理员应打开 **设置 → 集成**, 选择 **安装 Origin 应用** 在 Origin 卡片中，并在 Cursor 中批准访问。选择 Tuist 应访问的 Origin 账户或命名空间以及仓库，然后返回 Tuist。该连接属于 Tuist 账户，而不是单个项目。

你也可以直接从 Origin 安装该应用。批准访问后，如有需要请登录 Tuist 并选择要连接的组织。仅显示你管理的组织和个人账户。即使个人账户是唯一选项，Tuist 也会始终询问。如果未列出你团队的 Tuist 组织，请选择 **创建组织**, 或请求其管理员将你设为管理员。列表会在页面打开时更新，因此只要在返回 Tuist 后十分钟内选择该组织，它就会显示而无需重新开始。如果你从 Tuist 开始，组织已被选中，此步骤将被跳过。

选择 **添加新项目连接** 以打开仓库选择模态框。选择一个未连接的 Tuist 项目以及从已连接的 Origin 账户中发现的仓库之一，然后选择 **创建连接**. 如果连接了多个 Origin 账户，请先选择账户。只有原生 Origin 仓库可用于连接。Tuist 会在连接项目前再次验证拉取请求访问权限，并采用仓库的默认分支。

使用 **管理集成** 以在新标签页中打开 Cursor 的同意流程，并调整仓库访问权限或连接另一个 Origin 账户。仓库加载失败会显示 **重试**, ，与成功的空仓库列表分开显示。

使用 <.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link> 对结果上传进行身份验证。

## 报告和权限 {#reports-and-permissions}

批准该应用时，你将授予连接仓库和发布报告所需的权限：

| 权限 | 用途 |
| --- | --- |
| 拉取请求：读取 | 查找已报告提交对应的打开状态的拉取请求。 |
| 拉取请求审查：读取和写入 | 读取、发布和更新 Tuist Run Report 评论。 |
| 仓库元数据：读取 | 发现仓库及其默认分支。由 Origin 自动包含。 |

Tuist 不需要访问你的源代码或合并拉取请求的权限。

要将结果与拉取请求关联，上传内容必须包含仓库的 Origin 克隆 URL、Git 引用和完整的提交 SHA。只有当这些信息标识出当前头部提交对应的唯一打开状态的拉取请求时，Tuist 才会发布报告。被取代的提交的结果不会覆盖当前报告。

Origin 卡片列出了项目到仓库的连接。选择 **管理 → 移除连接** 在某个项目连接上禁用报告，即可停止其上报而无需卸载应用。在 Cursor 中卸载该应用可撤销其访问权限；Tuist 在处理安装通知时，会移除该安装及其项目连接。

## 自托管服务器 {#server-configuration}

如果你自行托管 Tuist 服务器，请先为你的部署注册并配置 Origin 应用。请按照<.localized_link href="/guides/server/self-host/server#platform-origin">Origin 自托管说明</.localized_link>操作，然后返回上述设置步骤连接账户和项目。
