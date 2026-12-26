---
{
  "title": "单点登录",
  "titleTemplate": ":title | 身份验证 | 集成 | 指南 | Tuist",
  "description": "了解如何配置单点登录、验证登录邮箱域名，以及选择用户加入组织的方式。"
}
---
# 单点登录 {#single-sign-on}

Tuist 提供单点登录作为登录选项，为你的组织提供额外的账户安全保障。

单点登录可在组织设置的 **身份验证** 标签页中进行配置。支持 Google Workspace、Okta、Microsoft Entra ID 以及自定义 [OAuth 2.0](https://oauth.net/2/) 提供商。

Microsoft Entra ID 是一种 OpenID Connect 提供商，Tuist 会根据你的目录标识符为你进行配置。本指南中针对自定义提供商描述的所有内容，包括登录邮箱域名验证和注册，同样适用于它。

> [!NOTE]
> 单点登录控制成员的认证方式以及已认证用户是否可以自动加入。<.localized_link href="/guides/integrations/authentication/scim">跨域身份管理系统预配</.localized_link>控制身份提供商是否可以创建、更新和取消预配组织成员。对于 Okta，大多数组织会同时配置这两者。

## 访问机制 {#how-access-works}

提供商身份、登录发现和组织注册是相互独立的事项：

- **提供商颁发者：** 对用户进行身份验证的提供商组织或授权服务器。Tuist 在查找已链接身份时，会结合提供商、颁发者和稳定的提供商用户标识符。对于 Okta，颁发者由 Okta 域名表示。对于 Microsoft Entra ID，它派生自目录（租户）标识符。对于自定义提供商，它由提供商 URL 表示。
- **登录邮箱域名：** Tuist 用于从常规登录页面发现 Okta 或自定义提供商的邮箱域名。验证后，它还会确定哪些邮箱地址可被信任以用于新账户链接和自动注册。
- **注册策略：** 决定来自受信任域的用户是需要邀请还是可以自动加入。
- **预配：** 独立于登录流程创建和管理组织成员资格。

当组织保存的签发者不同于当前已保存的签发者时（包括重新启用之前使用过的签发者），Tuist 会移除在该签发者下关联的身份，除非其邮箱属于组织的受信任登录邮箱域名。当身份被移除的成员下次通过该提供商登录时，Tuist 会要求其登录账户并确认关联，除非该账户由组织的 SCIM 管理。仅通过单点登录方式登录过的成员需先重置密码。

提供商颁发者和登录邮箱域名通常不同。例如，公司可能使用 `example.com` 作为员工邮箱，而其提供商颁发者是 `https://login.vendor.example.net`。新的 Okta 和自定义提供商配置会分别存储这些值。

### 验证登录邮箱域名 {#verify-a-login-email-domain}

Okta 和自定义提供商配置在创建新 Tuist 账户或通过邮箱地址链接现有账户之前，需要验证登录邮箱域名。在域名未验证时，成员仍然可以<.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">链接其现有账户</.localized_link>。

1. 在相应字段中输入员工邮箱域名，例如 `example.com`， **登录电子邮件域名**.
2. 保存单点登录配置。
3. 将 Tuist 显示的文本记录添加到域名的 [域名系统](https://www.cloudflare.com/learning/dns/dns-records/dns-txt-record/) 配置中。
4. 返回身份验证设置并点击 **验证域名**.

已验证的登录邮箱域名只能属于一个 Tuist 组织。更改域名会清除其验证状态，并要求发布新的文本记录。在域名验证完成之前，自动注册将保持暂停状态。

Tuist 每天重新检查文本记录。停止解析的记录不会立即清除验证状态：域名会保留 14 天，身份验证设置会显示 **验证即将过期** 连同记录一起重新发布。发布记录并完成验证后，警告将会清除。如果 14 天后记录仍然缺失，该域名将恢复为未验证状态，并且提供商发现、身份关联、自动注册以及 SCIM 邮箱更改功能将暂停，直到重新验证为止。因任何其他原因导致的查询失败，都不会重置计时器，也不会自行清除验证状态。在引入每日重新检查机制之前已验证的域名，不会被重新检查。

Google Workspace 登录和注册不需要此单独的 Tuist 验证步骤，因为 Google 会将已验证的 Workspace 域名作为认证身份的一部分提供。如果你还使用<.localized_link href="/guides/integrations/authentication/scim">SCIM 配置</.localized_link>，请验证该域名：你的身份提供商只能在已验证的域名范围内更改成员的邮箱。

### 选择注册策略 {#choose-an-enrollment-policy}

Tuist 支持两种注册策略：

- **仅限邀请：** 用户需要组织邀请。对于 Okta 和自定义提供商，必须先验证登录邮箱域名，提供商才能创建全新的 Tuist 账号。拥有现有 Tuist 账号的被邀请用户需先接受邀请，然后按照<.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">关联现有 Tuist 账号</.localized_link>中的说明关联提供商身份。.
- **自动：** 认证邮箱与受信任域名匹配的用户无需邀请即可创建或关联账号并加入组织。Google 配置使用 Workspace 域名。Okta 和自定义提供商需要已验证的登录邮箱域名。

Google 配置默认为自动注册。新的 Okta 和自定义提供商配置默认为仅限邀请注册。

移除成员会解除其 Tuist 账户与组织身份提供商身份的关联，并保留该账户。若启用了自动加入，该成员再次通过身份提供商登录时会被重新加入组织，因此你还需要在身份提供商中将其移除，以彻底终止其访问权限。

“ **强制单点登录** ”设置独立于注册流程。访问组织的受保护浏览器页面需要通过其当前提供商和颁发者（或已验证的 Google Workspace）认证的会话。历史关联身份或通过其他组织的提供商进行的身份验证均无效。常规的 Tuist 登录及其他账号访问仍可使用；强制执行不会直接授予组织成员资格。匿名公共仪表板和限时运营支持授权保留其独立的访问规则。应用预览页面仅对组织成员强制执行，因此分享给组织外部的预览链接对原本就能打开的访客依然有效。

强制执行适用于成员会话触及组织的任何位置：

- **仪表板**: 组织的页面以及通过<.localized_link href="/guides/features/agentic-coding/mcp#webmcp">WebMCP</.localized_link>向浏览器代理提供的工具，需要使用组织的提供商登录的会话。
- **Tuist CLI、Tuist 应用、MCP 客户端和 API 参考**: 登录这些工具会创建一个凭据，该凭据代表成员在所有组织中行事，因此需要通过强制执行单点登录的组织登录的会话。Tuist 会首先将使用其他方式登录的成员重定向到提供商，并拒绝使用邮箱和密码或 Apple 登录。每次这些客户端续期凭据时，Tuist 都会再次检查。通过组织的单点登录获取的凭据会持续续期，以前通过组织的提供商登录的成员以其他方式获取的凭据也会持续续期。任何其他凭据，例如成员在组织强制执行单点登录之前使用密码获取的凭据，在强制执行后的首次续期起四周内保持续期；此后客户端会要求成员重新登录。在此期间通过提供商登录，无论是在仪表板还是使用 `tuist auth login`，都会使其保持续期。

属于多个强制执行单点登录的组织的成员无法登录 CLI、应用或 MCP 客户端，因为一个会话只能通过一个组织登录。

### 选择注册成员获得的角色 {#choose-the-enrollment-role}

自动加入的成员将获得在以下位置设置的<.localized_link href="/guides/server/accounts-and-projects#roles">角色</.localized_link> **注册成员角色**, 默认为 `user`，除非管理员更改。将其设置为 `viewer` 会向目录中的所有人开放登录权限，但不会赋予所有人修改内容的权限。

该设置不能设置为 `admin`，适用于通过 <.localized_link href="/guides/integrations/authentication/scim">SCIM</.localized_link> 预配且未分配角色的成员以及登录的成员，并且永远不会覆盖管理员手动设置的角色。

### 关联现有 Tuist 账号 {#link-an-existing-account}

关联的提供商身份会登录整个 Tuist 账号，包括该账号所属的所有其他组织。对于 Okta 和自定义提供商，仅当邮箱地址在已验证的登录邮箱域名中，或者组织的 SCIM 预配创建了该账号时，Tuist 才会自动关联现有账号。

账号不符合条件的成员需自行关联身份：

1. 使用账号的常规登录方式登录 Tuist。
2. 从身份提供商打开 Tuist，例如通过其应用磁贴，或者如果组织强制执行单点登录，则打开该组织的某个项目。
3. 确认 Tuist 显示的组织及身份提供商账号，然后点击 **关联账号**.

在未登录状态下开始单点登录的成员会被要求先登录，之后 Tuist 会返回确认页面。关联不依赖于域名验证，因此成员可以在域名验证之前使用单点登录。

### 现有组织 {#existing-organizations}

所有 Okta 和自定义提供商组织均使用已验证域名模型。临时兼容模式已被移除。

如果您的登录邮箱域名未验证：

- 现有已关联的成员可以继续登录，现有的 SSO 强制执行仍适用于组织成员。
- 登录页面仅通过现有的组织成员身份来发现您的提供商。
- 自动注册已暂停，提供商无法创建新的 Tuist 账号，即使有邀请也不行。
- 未关联的成员登录其现有的 Tuist 账号并按上述说明确认关联。由组织的 SCIM 预配创建的账号仍可在首次 SSO 登录时进行关联。
- 新注册的用户不会仅仅因为其邮箱地址使用了您的域名就被要求使用您的提供商。

现有已启用的注册和强制执行设置将保持保存状态并可被关闭。管理员可以在域名未验证时编辑配置；启用任一设置都需要验证。验证后，如果启用了该设置，匹配邮箱地址的自动注册将恢复。Google Workspace 的行为保持不变。

您的 **登录电子邮件域名** 可能已根据您组织的成员自动填入。确认该值，发布文本记录，然后点击 **验证域名**. 保持记录发布状态以供每日重新检查。

## Google Workspace {#google}

Google Workspace 单点登录通过 Workspace 域对用户进行身份验证。管理员可以允许匹配的用户自动加入，或要求必须通过邀请。

> [!NOTE]
> **前提条件**
>
> 你需要一个拥有已验证域的 Google Workspace 组织。你还必须使用与正在设置的域关联的电子邮件向 Google 进行身份验证。

### 设置 {#google-setup}

1. 导航至贵组织的 **身份验证** 设置标签页。
2. 启用单点登录。
3. 选择 **Google** 作为提供商。
4. 输入你的 Google Workspace 域，例如 `example.com`.
5. 可选择输入你的 **登录电子邮件域名** 并 <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">验证该域名</.localized_link>，SCIM 预配需要此域名才能更改成员邮箱。
6. 选择 **自动注册** 或仅限邀请注册。Google 默认启用自动注册。
7. 可选启用 **强制单点登录** 在测试登录流程之后。
8. 点击 **保存更改**.

## Okta {#okta}

Okta 使用 [OpenID Connect](https://openid.net/developers/how-connect-works/) 对成员进行身份验证。Okta 域用于标识提供商颁发者；单独验证的登录电子邮件域用于控制发现、新账户关联和注册。

如果你还希望 Okta 自动创建、更新或取消设置成员，请在单点登录正常运行后配置 <.localized_link href="/guides/integrations/authentication/scim#okta">Okta 跨域身份管理系统配置</.localized_link>。

### 第 1 步：创建 Okta 应用 {#okta-step-1}

1. 在 Okta 管理仪表板中，前往 **应用 > 应用 > 创建应用集成**.
2. 选择 **OpenID Connect** 和 **Web 应用**.
3. 设置应用名称，例如 `Tuist`。可选上传 [Tuist 徽标](https://tuist.dev/images/tuist_dashboard.png).
4. 设置 **登录重定向 URI** 为身份验证设置页面上显示的值，例如 `https://tuist.dev/users/auth/okta/callback`.
5. 在 **分配**, 选择所需的访问控制并保存。
6. 复制 **客户端 ID** 和 **客户端机密** 来自应用程序的常规设置。记下你的 **Okta 域名**, 例如 `your-company.okta.com`.
7. （可选）要允许从 Okta 控制台登录，请点击 **编辑** 在“常规设置”中，将 **登录发起方** 更改为 **Okta 或应用**, ，选择 **向用户显示应用程序图标**, 并将 **发起登录 URI** 至“身份验证”设置页面显示的值。

### 第 2 步：配置 Tuist {#okta-step-2}

1. 导航至贵组织的 **身份验证** 设置标签页。
2. 启用单点登录。
3. 选择 **Okta** 作为提供商。
4. 输入 **Okta 域名**, **客户端 ID**, 和 **客户端机密**.
5. 在“登录电子邮件域”下方输入员工电子邮件域 **登录电子邮件域名**. 字段下输入员工电子邮件域名。例如，Okta 域名 `your-company.okta.com` 的登录电子邮件域名可能是 `example.com`.
6. 点击 **保存更改**.
7. 将 Tuist 显示的文本记录添加到登录电子邮件域名，然后点击 **验证域名**.
8. 选择用户是否需要邀请或可以自动注册，然后再次保存配置。
9. 可选启用 **强制单点登录** 在测试登录流程之后。

### 第 3 步：将用户分配到 Okta 应用 {#okta-step-3}

分配应允许通过 Okta 应用进行身份验证的用户或组。

分配会授予登录流程的访问权限，但组织成员身份仍遵循注册策略。如果相同用户通过跨域身份管理系统进行配置，Tuist 会在用户首次登录时将 Okta 身份与 SCIM 创建的账户关联。如果在 SCIM 添加之前该成员的账户已存在，则当其电子邮件地址位于已验证的登录电子邮件域名中，或者他们在已登录的账户中确认关联后，才会进行关联。

## Microsoft Entra ID {#microsoft-entra-id}

Microsoft Entra ID 通过 [OpenID Connect](https://openid.net/developers/how-connect-works/)。Tuist 根据你的目录（租户）标识符派生授权、令牌和用户信息端点，因此只需输入该值及应用凭据。

如果你还希望 Entra ID 自动创建、更新或取消配置成员，请在单点登录正常运行后配置 <.localized_link href="/guides/integrations/authentication/scim#microsoft-entra-id">Microsoft Entra ID 跨域身份管理系统配置</.localized_link>。

### 第 1 步：注册 Entra 应用 {#entra-step-1}

1. 在 [Microsoft Entra 管理中心](https://entra.microsoft.com)，前往 **身份 > 应用程序 > 应用注册 > 新注册**.
2. 设置应用名称，例如 `Tuist`.
3. 在 **重定向 URI**, ，选择 **Web** 平台，并输入“身份验证”设置页面上显示的值，例如 `https://tuist.dev/users/auth/oauth2/callback`.
4. 注册应用，然后复制 **目录（租户）ID** 和 **应用程序（客户端）ID** 其概述页面。
5. 前往 **证书和密码 > 新客户端密码**, 创建密码，并复制其 **值**. Microsoft 仅显示该值一次，且每个客户端密码都有过期日期，因此请记录需要轮换的时间。
6. 前往 **API 权限** ，并确认已授予委托的 Microsoft Graph 权限 `openid`, `profile` 和 `email` 已获授予。
7. （可选）若要允许成员从“我的应用”门户启动登录流程，请设置 **主页 URL** 下的 **品牌与属性** 至“身份验证”设置页面显示的值。

### 第 2 步：配置 Tuist {#entra-step-2}

1. 导航至贵组织的 **身份验证** 设置标签页。
2. 启用单点登录。
3. 选择 **Microsoft Entra ID** 作为提供商。
4. 输入 **目录（租户）ID**, **客户端 ID**, 和 **客户端机密**.
5. 在“登录电子邮件域”下方输入员工电子邮件域 **登录电子邮件域名**. 例如，如果目录中的用户以 `first.last@example.com` 身份登录，则登录电子邮件域为 `example.com`.
6. 点击 **保存更改**.
7. 将 Tuist 显示的文本记录添加到登录电子邮件域名，然后点击 **验证域名**.
8. 选择用户是否需要邀请或可以自动注册，然后再次保存配置。
9. 可选启用 **强制单点登录** 在测试登录流程之后。

### 第 3 步：将用户分配到 Entra 应用程序 {#entra-step-3}

分配应允许进行身份验证的用户或组。如果应用程序配置为需要分配，则只有已分配的用户才能登录。

分配会授予登录流程的访问权限，但组织成员身份仍遵循注册策略。如果相同用户通过跨域身份管理系统 (SCIM) 进行预配，Tuist 会在用户首次登录时将 Entra 身份链接到 SCIM 创建的账户。如果在 SCIM 添加该成员之前其账户已存在，则当其电子邮件地址位于已验证的登录电子邮件域中，或在其从已登录账户确认链接后，将进行链接。

### 电子邮件声明的要求 {#entra-email-claim}

Tuist 从 Microsoft Graph 用户信息端点读取已身份验证用户的个人资料，该端点仅在用户有可用电子邮件地址时返回该地址。如果目录用户的 `mail` 属性为空，则无法登录，因为 Tuist 没有地址可与登录电子邮件域进行匹配。

在推出单点登录之前，请确认你分配的成员在目录中已填充电子邮件地址。从没有邮箱的本地 Active Directory 同步的用户是缺失此属性最常见的情况。

### 条件访问和多重身份验证 {#entra-conditional-access}

条件访问策略、多重身份验证和登录风险策略适用于 Tuist 应用程序，其方式与适用于任何其他 Entra 应用程序的方式相同，因为它们会在授权请求期间进行评估。无需额外的 Tuist 配置。

## 自定义 OAuth 2.0 提供商 {#custom-oauth-2-provider}

自定义 OAuth 2.0 提供商允许组织使用 Google Workspace 或 Okta 之外的身份服务。提供商的用户信息端点必须返回稳定的用户标识符和电子邮件地址。

1. 在提供商中创建 OAuth 2.0 Web 应用程序。
2. 设置 **登录重定向 URI** 和可选 **发起登录 URI** 到 Tuist 身份验证设置中显示的值。
3. 在 Tuist 中，启用单点登录并选择 **OAuth2**.
4. 输入提供商 URL、授权端点、令牌端点、用户信息端点、客户端标识符和客户端密钥。
5. 输入并保存 **登录电子邮件域名**. 这是员工电子邮件域名，而非提供商 URL。
6. 将 Tuist 显示的文本记录添加到登录电子邮件域名，然后点击 **验证域名**.
7. 选择仅限邀请或自动注册，然后保存配置。
8. 测试登录，然后可选择启用 **强制单点登录**.

提供商 URL 将身份限定在颁发提供商范围内。已验证的登录电子邮件域名决定了 Tuist 在关联或注册用户时可以信任哪些电子邮件地址。

## 命令行配置 {#command-line-configuration}

命令行界面可以配置 Google Workspace 或 Okta，并选择注册策略。例如：

```bash
tuist organization update sso example \
  --provider okta \
  --organization-id your-company.okta.com \
  --enrollment-policy invitation-only
```

Microsoft Entra ID 和自定义提供商通过组织的身份验证设置进行配置，而不是通过命令行。

`--organization-id` 值用于标识提供商组织。它不是登录电子邮件域名。在注册新的 Okta 用户之前，请先从组织的身份验证设置中添加并验证登录电子邮件域名。

## 故障排除 {#troubleshooting}

### 现有成员可以登录，但新用户无法登录 {#existing-members-can-sign-in-but-new-users-cannot}

对于 Okta 和自定义提供商配置，请确认登录电子邮件域名已验证。然后邀请该用户或启用自动注册。

### 单点登录要求你先登录 {#single-sign-on-asks-you-to-log-in-first}

你的 Tuist 账户电子邮件地址不在组织已验证的登录电子邮件域名中，或者该域名尚未验证，因此 Tuist 不会自动关联提供商身份。请使用你常用的登录方法登录并确认关联，如<.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">关联现有 Tuist 账户</.localized_link>中所述.
### Tuist 无法找到电子邮件地址对应的组织 {#tuist-cannot-find-an-organization-for-an-email-address}

请确认用户输入了预期的员工电子邮件地址，并且其域名与已验证的登录电子邮件域名完全匹配。现有成员也可以通过其当前的组织成员身份被发现。

### 域名验证仍处于待处理状态 {#domain-verification-remains-pending}

请确认文本记录名称和值与 Tuist 中显示的值完全匹配。域名系统更改可能需要一些时间来传播，因此请在记录公开可用后重试验证。

### 更改提供商后登录停止 {#sign-in-stopped-after-changing-the-provider}

确认新的提供商配置，验证登录电子邮件域名，并在启用强制执行之前测试登录流程。

保存未启用的 Okta 或自定义提供商（包括之前关闭的提供商）会解除其与邮箱不在已验证登录域名内的成员的关联。请在成员再次登录前验证该域名，以便 Tuist 自动关联这些成员。
