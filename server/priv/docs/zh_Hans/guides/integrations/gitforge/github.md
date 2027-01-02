---
{
  "title": "GitHub",
  "titleTemplate": ":title | Git 代码托管平台 | 集成 | 指南 | Tuist",
  "description": "了解如何将 Tuist 与 GitHub 集成以优化工作流。"
}
---
# GitHub 集成 {#github}

Git 仓库是绝大多数软件项目的核心。我们与 GitHub 集成，直接在拉取请求中提供 Tuist 洞察，并为你省去一些配置工作，例如同步默认分支。

## 设置 {#setup}

你需要在组织的 `Integrations` 标签页中安装 Tuist GitHub 应用：
![显示集成标签页的图片](/images/guides/integrations/gitforge/github/integrations.png)

你也可以直接从 GitHub 安装该应用。如有需要，请登录 Tuist，授权 GitHub App 以便 Tuist 验证你的安装访问权限，并选择要连接的 Tuist 组织。你必须拥有安装该应用的 GitHub 组织（或个人 GitHub 账户）的所有权。仅显示你管理的 Tuist 组织和你的个人 Tuist 账户。仅当应用安装在你的个人 GitHub 账户且你的个人 Tuist 账户是唯一选项时，Tuist 才会跳过选择器。对于 GitHub 组织，即使你的个人账户是唯一选项，Tuist 也会始终要求确认。如果团队的 Tuist 组织未在列表中，请选择 **创建组织**, 或要求其管理员将你设为管理员。列表会在页面打开时自动更新，因此只要在返回 Tuist 后十分钟内选择该组织，它就会直接显示而无需重新开始。如果从 Tuist 开始操作，组织已被选中，此步骤将被跳过。

之后，你可以在 GitHub 仓库和 Tuist 项目之间添加项目连接：

![显示添加项目连接的图片](/images/guides/integrations/gitforge/github/add-project-connection.png)

安装应用后，你也可以在不使用控制台的情况下链接项目：

- **CLI：** `tuist project repository connect owner/name`，以及使用 `tuist project repository disconnect` 移除链接。
- **REST API：** 对 `/api/projects/{account_handle}/{project_handle}/vcs-connection` 执行 `PUT` 和 `DELETE` 操作.
- **Model Context Protocol：** `connect_project_repository` 和 `disconnect_project_repository` 工具。

仓库必须是 GitHub App 安装可访问的仓库，并且项目将采用该仓库的默认分支。账户令牌需要 `project:admin:write` 权限范围。

> [!TIP]
> **IP 允许列表**
>
> 如果你的 GitHub 组织使用 [IP 允许列表](https://docs.github.com/en/organizations/keeping-your-organization-secure/managing-security-settings-for-your-organization/managing-allowed-ip-addresses-for-your-organization) 或你的 GitHub 实例位于防火墙后，请确保将 Tuist 的 <.localized_link href="/guides/server/network#outbound-ip-addresses">出站 IP 地址</.localized_link> 加入允许列表，以便集成能够与你的仓库通信。

### GitHub Enterprise Server {#github-enterprise-server}

Tuist 还支持与自托管的 GitHub Enterprise Server (GHES) 实例集成。在 GitHub 集成卡片中，切换到 **Enterprise server** 标签页，输入你的 GHES 基础 URL（例如 `https://github.example.com`），然后点击安装。

由于 GitHub App 的作用域仅限于单个 GitHub 实例，Tuist 无法在 GHES 上重用其 github.com App。相反，安装按钮将引导你完成 GitHub 的 [App manifest 流程](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest)：GHES 会引导管理员在实例上注册一个全新的 Tuist App，然后将新 App 的凭证交还给 Tuist。Tuist 会按安装实例加密存储这些凭证，并在之后的每次 API 调用、Webhook 签名以及仓库链接中使用它们。

无需额外的 Tuist 服务器配置；manifest 流程会自动生成并配置所有内容。

#### App 权限和 Webhook 事件 {#github-app-permissions}

Tuist 需要以下 **仓库权限** 用于 PR 评论、包体积检查和覆盖率检查：

| 权限 | 访问权限 | 用途 |
|---|---|---|
| 元数据（`metadata`) | 只读 | 基本仓库元数据；GitHub 要求每个 App 都必须具备 |
| 拉取请求（`pull_requests`) | 读写 | 读取拉取请求（包括其 head commit SHA），以及列出、发布和更新 PR 评论 |
| 检查（`checks`) | 读写 | 创建和更新检查运行，包括包体积和覆盖率检查 |
| 内容（`contents`) | 只读 | 读取和比较提交，用于私有仓库的覆盖率检查和补丁覆盖率 |

Tuist 使用 `check_run` webhook 事件来处理包体积和覆盖率检查的操作。清单流程会自动配置此订阅。

如果你的 App 注册时未包含 **内容**, 私有仓库将无法进行覆盖率检查或补丁覆盖率检查，并且 **项目设置 → 代码覆盖率** 在开启覆盖率门禁时会如此提示。请在你的 GitHub Enterprise Server 实例上的 App 设置中添加该权限，然后在安装该 App 的位置接受它。

2026 年 11 月之前注册的应用还请求了 **议题** （读写），以及 `Pull request` 和 `Issue comment` 事件。Tuist 不会将其用于报告和检查。你可以在 App 设置中移除它们；移除权限无需重新安装 App 即可生效。

#### 工作流的 App 权限 {#github-app-workflows}

<.localized_link href="/guides/features/workflows">工作流</.localized_link>所需的权限超出了清单流程的请求范围。请在你的实例上的 App 设置中添加这些权限，然后在安装该 App 的位置接受新权限：

- **内容** (`contents`），只读，如果你的 App 尚未配置此权限，用于接收推送和克隆私有仓库。
- `Push` 和 `Pull request` 事件，用于启动运行。

#### 轮换凭据 {#rotating-credentials}

Tuist 会存储你的实例的应用私钥和 Webhook 密钥。组织管理员可以在组织集成页面的 GitHub 卡片中替换这两者，而无需重新安装应用：

- **私钥：** 在你的 GitHub 实例的应用设置中，生成一个新的私钥。点击 **替换私钥…**, 将下载的 PEM 文件粘贴到对话框中并确认。Tuist 会在存储前检查 GitHub 是否接受该应用的此密钥。然后在应用设置中删除旧密钥。GitHub 应用可以有多个活动密钥，因此在这两个步骤之间不会有任何功能中断。
- **Webhook 密钥：** 点击 **轮换 Webhook 密钥…** 并在对话框中确认。Tuist 会生成一个新密钥，并通过你的 GitHub API 将其设置到应用上。默认情况下，Tuist 会在接下来的一小时内继续接受使用旧密钥签名的交付。如果 GitHub 无法确认更新，页面将显示 **无法确认密钥更新**. 点击 **重试更新** 以检查 API 连接。Tuist 会重新发送保存的替换项，包括在页面重新加载后；它不会在响应不确定时恢复旧配置。
- **疑似 Webhook 密钥泄露：** 选择 **立即撤销旧密钥** 在轮换对话框中，然后再确认。即使 GitHub 无法确认替换，Tuist 也会立即停止接受旧密钥，不再重叠。这可能会中断交付，直到你重试。要在不生成新密钥的情况下结束现有的重叠，请点击 **撤销…** 在 **旧密钥** 行中并确认。GitHub 不会自动重新传递失败的 Webhook；恢复后，请从应用的高级设置中重新传递受影响的交付。

Tuist 不存储应用的 OAuth 客户端密钥。你可以在应用设置中删除客户端密钥。

要在 github.com 上使用自托管 Tuist 服务器进行手动 App 设置，请参阅<.localized_link href="/guides/server/self-host/server#platform-github-registering-the-app">自托管指南</.localized_link>.

#### 区分浏览器和 API URL {#separate-browser-and-api-urls}

如果工程师通过内部主机名访问 GitHub Enterprise，而第三方服务使用外部代理，请在点击安装前配置这两个地址：

| 字段 | 示例 | 使用方 |
|---|---|---|
| **服务器 URL** | `https://github.internal.company.com` | 你的浏览器，用于 App 注册和安装，以及 Tuist 中指向 GitHub 的链接 |
| **API URL** | `https://github-proxy.company.com/api/v3` | Tuist 服务器，用于清单代码交换、访问令牌、仓库访问、PR 评论和检查 |

API URL 是完整的 REST API 基础 URL，包括 `/api/v3` 或你的代理暴露的等效路径。Tuist 不会向显式 API URL 追加 `/api/v3`。如果同一个主机名同时适用于你的浏览器和 Tuist，请将其留空；现有连接将继续使用 `<Server URL>/api/v3`.

这两个地址必须路由到 **同一个 GitHub Enterprise 实例**. 你的浏览器只需访问 Server URL，无需访问 API 代理。Tuist 服务器只需访问 API URL，无需访问内部浏览器主机名。

对于外部代理：

- 使用 HTTPS，并配备 Tuist 服务器信任的证书，且公共 DNS 解析为公共 IP 地址。API URL 覆盖不会绕过 Tuist 的私有 IP/SSRF 保护。覆盖目标必须是你的 Enterprise 实例，而不是 `github.com` 或 `*.github.com` 端点。
- 将每个 Tuist <.localized_link href="/guides/server/network#outbound-ip-addresses">出站 IP 地址</.localized_link> 加入白名单.
- 转发 Tuist 使用的 REST API 端点，包括 `POST /api/v3/app-manifests/{code}/conversions`, `POST /api/v3/app/installations/{installation_id}/access_tokens`，以及用于评论和检查的仓库 API 端点。这些是 GitHub 的上游路径；如果你的代理暴露了不同的前缀，请相应地转换这些路径。
- 将请求转发到 GitHub，不使用 HTTP 重定向或交互式登录页面。Tuist 不会自动跟随 Enterprise API 重定向，因此它们无法绕过公共 IP 检查。在 Tuist 获取 App 凭据之前的设置期间，清单转换端点必须可访问。GitHub Actions 日志下载是个例外：Tuist 仅通过 HTTPS 跟随签名归档重定向，检查并将每个目标固定到公共 IP，并且不转发安装令牌。

GitHub 可能会使用其内部主机名返回分页链接。Tuist 将来自已配置 GitHub 实例的链接重新基准到 API URL 上，同时保留你的代理的路径前缀；指向不相关来源的链接将被拒绝。

此外，GitHub 必须能够将 webhook 传递到 `https://tuist.dev/webhooks/github`（或自托管 Tuist 服务器上的 `/webhooks/github`）。工程师必须能够返回 Tuist 以完成浏览器回调。API URL 不会更改这两个目标。

组织管理员还可以使用集成卡片中的 **保存 API URL** 按钮来更改或清除现有 Enterprise 集成的 API URL。无需重新安装 App 或重新连接项目。清除它将恢复为 `<Server URL>/api/v3`。保存时会验证 URL 格式，而不是代理连接。由于安装查找被缓存，Webhook 处理可能需要长达一分钟的时间才能使用更改后的地址；已在途中的请求可能仍会使用之前的地址。

> [!NOTE]
> **仅在托管 Tuist 服务器上提供 Enterprise 计划**
>
> 在托管 Tuist 服务器（`https://tuist.dev`）上，GitHub Enterprise Server 集成仅对订阅了 **Enterprise** 计划的组织开放。自托管 Tuist 部署可在任何计划下使用它。

## 拉取/合并请求评论 {#pull-merge-request-comments}

GitHub 应用会发布 Tuist 运行报告，其中包含 PR 的摘要，以及指向最新 <.localized_link href="/guides/features/previews/xcode#pullmerge-request-comments">预览</.localized_link> 或 <.localized_link href="/guides/features/selective-testing/generated-xcode-project#pullmerge-request-comments">测试</.localized_link> 的链接:

Tuist 会在结果生成时更新同一条评论。Gradle 构建会针对每个根项目和请求的任务集分别显示；重新运行相同的任务会替换该次调用的先前结果。完整的构建历史仍可在 Tuist 上查看。

评论默认处于启用状态，以保留现有集成的报告功能。要关闭或重新开启某个项目的评论功能，请打开 **项目设置 → 集成** 并切换 **GitHub → 运行报告评论**. 每个项目都有独立的设置；仓库连接仍由组织设置统一管理。

禁用评论不会禁用构建或测试上传、GitHub Actions 作业摘要、仓库连接或其他 GitHub 集成功能。现有的评论不会被删除。

![展示拉取请求评论的图片](/images/guides/integrations/gitforge/github/pull-request-comment.png)

> [!NOTE]
> **前提条件**
>
> 仅当你的 CI 运行经过 <.localized_link href="/guides/server/authentication#continuous-integration">身份验证</.localized_link> 时，才会发布评论.

> [!NOTE]
> **`GITHUB_REF`**
>
> 如果你有一个自定义工作流，它不是由 PR 提交触发的，而是例如由 GitHub 评论触发，你可能需要确保 `GITHUB_REF` 变量设置为 `refs/pull/<PR_NUMBER>/merge` 或 `refs/pull/<PR_NUMBER>/head`.
>
> 你可以使用带前缀的 `GITHUB_REF` 环境变量运行相关命令，例如 `tuist share`： <code v-pre>GITHUB_REF="refs/pull/${{ github.event.issue.number }}/head" tuist share</code>

## 拉取请求产物 {#pull-request-artifacts}

在 GitHub.com 上，Tuist 还会将运行报告作为 [拉取请求产物](https://docs.github.com/en/pull-requests/reference/pull-request-artifacts)。它会在拉取请求的 **Artifacts** 选项卡中打开，并首先显示需要你关注的内容：

- **测试失败**, ，包含错误信息以及过去 30 天内其他 CI 运行中每个测试通过的频率。
- **不稳定测试** ，即在同一提交中既失败又通过的测试，以及它们上次出现不稳定的时间。
- **缺少测试的更改行**, ，并在代码中显示。

随后是按模块和文件分类的预览、测试运行、构建和覆盖率信息。

![Tuist 运行报告作为拉取请求产物展示，包含测试、覆盖率和构建摘要，以及一个不稳定测试](/images/guides/integrations/gitforge/github/pull-request-artifact.png)

拉取请求产物目前处于公开预览阶段，因此每个想要查看报告的人都需在自己的 GitHub 账户中开启此功能：

1. 在 GitHub 上，点击你的头像，然后 **功能预览**.
2. 选择 **Pull Request Artifacts**, ，然后点击 **启用**.

拉取请求评论对其他人以及 GitHub Enterprise Server 仍然可用。关闭 **运行报告评论** 在 **项目设置 → 集成** 会同时关闭这两者。

## GitHub Actions 作业摘要 {#github-actions-job-summary}

Tuist CLI 和 Gradle 插件会将测试和构建结果写入 [作业摘要](https://github.blog/news-insights/product-news/supercharging-github-actions-with-job-summaries/) 中。该摘要会链接到 Tuist 上的完整报告，在那里可以获取更丰富的洞察信息，如不稳定测试和包体积差异。

对于 Gradle，每个成功上传的构建或测试报告都会追加自己的摘要，同时保留 `gradle/actions/setup-gradle` 等工具写入的其他内容。这需要包含作业摘要支持的插件版本；较旧的 Gradle 插件版本仅通过 GitHub 应用的 PR 评论进行报告。作业摘要不需要连接 GitHub 应用，并且禁用 **运行报告评论** 不会影响它们。

当 GitHub Actions 摘要目标可用时，Gradle 会在退出前等待上传和摘要完成，即使启用了 `uploadInBackground`。GitHub 会在工作流步骤结束时捕获摘要。

![展示 GitHub Actions 作业摘要中 Tuist 运行报告的图片](/images/guides/integrations/gitforge/github/github-actions-job-summary.png)

这在结合使用 [合并队列](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue)时特别有用。合并队列运行不附加到拉取请求，因此不会发布评论，但作业摘要仍会展示结果。

> [!NOTE]
> **前提条件**
>
> 作业摘要需要成功上传报告。在托管的 Tuist 服务器上，你的 CI 运行必须经过 <.localized_link href="/guides/server/authentication#continuous-integration">身份验证</.localized_link>。启用网络信任报告发布后，自托管实例也可以接受无需凭据的报告。
