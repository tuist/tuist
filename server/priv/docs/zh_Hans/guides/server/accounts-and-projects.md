---
{
  "title": "账户与项目",
  "titleTemplate": ":title | Server | 指南 | Tuist",
  "description": "了解如何在 Tuist 中创建和管理账户与项目。"
}
---
# 账户与项目 {#accounts-and-projects}

部分 Tuist 功能需要服务器提供数据持久化能力并与其他服务交互。要与服务器交互，你需要一个账户，并将本地项目关联到服务器上的项目。

## 账户 {#accounts}

要使用服务器，你需要一个账号。注册时会同时创建你的第一个组织，让你可以立即为项目找到归属。其标识来自身份提供商（例如 GitHub）或邮箱地址前缀，同时也是你的用户名。

组织拥有项目，并允许你邀请其他成员协作。组织通过一个 *句柄* 用于构建 URL 的标识来识别。你可以创建更多组织，例如为公司创建一个，并在其 **设置** 中删除不再需要的第一个组织。删除该组织会同时删除其项目，但会保留你的登录状态和用户名，因此你无法将该标识用于其他组织。

你可以通过 <.localized_link href="/cli/organization">`tuist organization`</.localized_link> 下的子命令来管理组织。要创建新组织，请运行：
```bash
tuist organization create {account-handle}
```

### 组织成员资格 {#organization-membership}

用户可以通过邀请、自动单点登录注册或 <.localized_link href="/guides/integrations/authentication/scim">跨域身份管理系统配置</.localized_link> 成为组织成员.

仅通过组织的身份提供商进行身份验证并不能直接获得成员资格。组织的 <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">单点登录注册策略</.localized_link> 决定了来自其受信任域的用户是需要邀请还是可以自动加入。

管理员可以通过控制台或使用 <.localized_link href="/cli/organization/invite">`tuist organization invite`</.localized_link> 邀请成员。传递 `--role admin` 或 `--role viewer` 参数，可在受邀者接受邀请时为其分配 `user` 以外的角色。只有当发送者仍具备邀请该角色的权限时，邀请才有效。如果其角色发生变更，其他管理员可以从 **成员**. 移除成员会删除其发送的邀请。

### 角色 {#roles}

每个组织成员都拥有以下三种角色之一：

| 角色 | 权限说明 |
| --- | --- |
| **管理员** | 拥有用户的所有权限，外加管理组织的权限：成员与邀请、项目、计费、令牌、Webhook 和设置。 |
| **用户** | 查看并操作组织的工作：运行构建和测试、写入缓存、创建和删除预览，以及更改测试用例的状态。 |
| **查看者** | 可查看组织的工作内容，且不作任何修改。仪表盘、构建、测试运行、不稳定测试与隔离测试、预览、产物包以及运行器活动均可查看。无法将交互式 Shell 或 VNC 会话连接到运行器，因为这会在机器上执行命令。同样无法下载测试运行的会话归档，因为其日志中可能包含凭据。 |

邀请他人时选择角色，之后可从 **成员** 页面在控制台中进行更改。以此方式设置的角色不会被后续的登录覆盖。

### 审计日志 {#audit-log}

**设置 > 审计日志** 记录谁更改了账户的保管库、Webhook、工作负载信任策略、镜像和 Amp 工作区连接，按时间倒序排列。可按事件或资源筛选。保管库和密钥的变更记录中绝不包含密钥的值。接收过密钥的作业记录在保管库自身的<.localized_link href="/guides/features/remote-builds#secrets">活动日志</.localized_link>中。.

管理员可以查看审计日志。若要允许用户也查看，请开启 **查看审计日志** 在 **成员 > 用户权限**.

你也可以从终端读取：

```bash
tuist account audit-log {account-handle}
tuist account audit-log {account-handle} --resource-type vault_secret --action deleted
tuist account audit-log {account-handle} --json
```

若要从脚本中收集，例如将其复制到你自己的日志系统中，请使用具有 `account:audit_log:read` 权限范围且可访问所有项目的<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>调用 `GET /api/accounts/{account_handle}/audit-log`。将响应中的 `next_cursor` 作为 `after` 传递以读取下一页。

## 项目 {#projects}

你的项目需要通过远程项目与账户集成。继续以 GitHub 为例，这就像拥有一个本地仓库和一个远程仓库，你可以将更改推送到远程仓库。你可以使用 <.localized_link href="/cli/project">`tuist project`</.localized_link> 来创建和管理项目。

项目通过完整句柄进行标识，完整句柄是组织句柄和项目句柄拼接的结果。例如，如果你有一个句柄为 `tuist` 的组织，以及一个句柄为 `tuist` 的项目，那么完整句柄就是 `tuist/tuist`.

本地项目与远程项目之间的绑定通过配置文件完成。如果你还没有配置文件，请在 `Tuist.swift` 中创建它并添加以下内容：

```swift
let tuist = Tuist(fullHandle: "{account-handle}/{project-handle}") // e.g. tuist/tuist
```

> [!WARNING]
> **仅限 Tuist 管理项目的功能**
>
> 请注意，部分功能（如 <.localized_link href="/guides/features/cache/module-cache">模块缓存</.localized_link>）需要由 Tuist 管理的项目。如果你未使用 Tuist 管理项目，则将无法使用这些功能。


项目的 URL 通过使用完整句柄构建。例如，公开的 Tuist 控制台可通过以下地址访问： [tuist.dev/tuist/tuist](https://tuist.dev/tuist/tuist)，其中 `tuist/tuist` 是项目的完整标识。
