---
{
  "title": "SCIM 预配",
  "titleTemplate": ":title | 身份验证 | 集成 | 指南 | Tuist",
  "description": "了解如何使用 Okta 或 Microsoft Entra ID 配置 SCIM 预配。"
}
---
# SCIM 预配 {#scim-provisioning}

Tuist 支持 SCIM 2.0 预配，允许身份提供商自动创建、更新和取消预配组织成员。

SCIM 可在组织设置的 **身份验证** 选项卡中进行配置。SCIM 令牌是组织拥有的账户令牌，作用域限于 SCIM 访问权限，且仅在生成时显示一次。

> [!NOTE]
> SCIM 控制成员资格和生命周期。它不能替代<.localized_link href="/guides/integrations/authentication/sso">单点登录</.localized_link>。如果预配的用户还需要通过身份提供商登录，请单独配置 SSO。

预配的用户已经是组织成员。当他们使用相同的电子邮件地址登录时，该成员资格可以建立信任以关联其提供商身份。<.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">已验证的登录电子邮件域名</.localized_link>和<.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">注册策略</.localized_link>用于控制尚未预配或添加到组织的用户。

## Okta {#okta}

Okta 为 Tuist 使用两个独立的应用：

- 一个 **OIDC Web 应用** 用于登录 Tuist。
- 一个 **SCIM 2.0 测试应用 (Header Auth)** 应用，用于将用户和组预配到 Tuist 中。

如果用户需要使用 Okta 登录，请先配置<.localized_link href="/guides/integrations/authentication/sso#okta">Okta SSO</.localized_link>，然后按照以下步骤配置 SCIM 预配。

### 步骤 1：生成 Tuist SCIM 令牌 {#okta-step-1}

1. 在 Tuist 中，导航至组织的 **身份验证** 设置选项卡。
2. 在 **SCIM 预配** 部分，复制 **SCIM 端点 URL**. 它应以 `/scim/v2` 结尾.
3. 点击 **生成令牌**.
4. 为令牌命名（例如，`Okta`).
5. 复制生成的令牌。Tuist 仅显示该令牌一次。

### 步骤 2：添加 Okta SCIM 应用 {#okta-step-2}

1. 在 Okta 管理控制台中，前往 **应用 > 应用 > 浏览应用目录**.
2. 搜索并添加 **SCIM 2.0 测试应用 (Header Auth)**.
3. 为其指定一个易于识别的名称，例如 `Tuist SCIM`.
4. 完成 SCIM 测试应用的登录设置。Tuist 不使用此应用进行登录；登录由 SSO 指南中的 OIDC 应用处理。

### 步骤 3：配置 API 集成 {#okta-step-3}

1. 打开 SCIM 应用的 **预配** 选项卡中消失。
2. 在 **设置 > 集成**, 下，单击 **配置 API 集成** 或 **编辑**.
3. 勾选 **启用 API 集成**.
4. 将 Tuist **SCIM 端点 URL** 粘贴到 Okta 的 **Base URL** 字段。
5. 将 Tuist SCIM 令牌粘贴到 **API Token** 前缀为 `Bearer `。例如，`Bearer tuist_scim_...`。Okta 会将此字段作为 `Authorization` 请求头发送，而 Tuist 期望的是 bearer 令牌。
6. 启用 **导入组** 如果你希望 Okta 读取 Tuist 的 SCIM 组。
7. 点击 **测试 API 凭据**. Okta 应报告集成已成功验证。
8. 点击 **保存**.

### 第 4 步：启用预配操作 {#okta-step-4}

1. 在 SCIM 应用的 **预配** 选项卡中，打开 **设置 > To App**.
2. 点击 **编辑**.
3. 启用：
   - **创建用户**
   - **更新用户属性**
   - **停用用户**
4. 点击 **保存**.

### 第 5 步：分配用户或组 {#okta-step-5}

1. 打开 SCIM 应用的 **分配** 选项卡中消失。
2. 分配应预配置到 Tuist 中的用户或组。
3. 如果这些用户或组还需要通过 SSO 登录，请将其分配给 Okta OIDC 应用程序。
4. 检查 Tuist 的 **成员** 选项卡，以验证分配的用户是否已出现在组织中。

要测试取消预配置，请在 Okta 中取消分配或停用某个用户，并验证其是否从 Tuist 组织的 **成员** 选项卡中消失。

### 分配角色 {#okta-assigning-roles}

Tuist 提供三种<.localized_link href="/guides/server/accounts-and-projects#roles">角色</.localized_link>: `admin`, `user` 和 `viewer`。Tuist 为每个角色暴露一个 SCIM 组：`Tuist Admins`, `Tuist Users` 和 `Tuist Viewers`。使用 **组推送**:

1. 为要分配的每个角色选择或创建一个 Okta 组，并在 SCIM 应用的 **分配** 选项卡中消失。
2. 确保在 API 集成中启用了 **导入组** ，然后打开 SCIM 应用的 **导入** 选项卡并点击 **立即导入** ，以便 Okta 了解 Tuist 的组。
3. 打开 SCIM 应用的 **推送组** 选项卡并点击 **推送组 > 按名称查找组**.
4. 选择一个 Okta 组，选择 **链接组** 作为推送操作，并选择匹配的 Tuist 组。Tuist 不支持通过 SCIM 创建组，因此请链接到现有组，而不是创建新组。
5. 点击 **保存** ，然后对其余角色重复此操作。

将用户添加到链接的组会赋予其该角色。将其从组中移除会使其恢复到组织为单点登录成员注册的默认角色，即 `user`，除非管理员在 **设置 > 身份验证**. 不在任何链接组中的用户也会获得该角色。将用户从组中移除并不会将其从组织中移除；若要从组织中移除，请在 Okta 中取消分配或停用该用户。

## Microsoft Entra ID {#microsoft-entra-id}

Entra ID 通过非库企业应用为 Tuist 进行预配。如果用户也需要使用 Entra ID 登录，请先配置 <.localized_link href="/guides/integrations/authentication/sso#microsoft-entra-id">Microsoft Entra ID SSO</.localized_link>。

你为单点登录注册的应用与用于预配的企业应用可以是同一个。预配在企业应用条目上进行配置。

### 步骤 1：生成 Tuist SCIM 令牌 {#entra-step-1}

1. 在 Tuist 中，导航至组织的 **身份验证** 设置选项卡。
2. 在 **SCIM 预配** 部分，复制 **SCIM 端点 URL**. 它应以 `/scim/v2` 结尾.
3. 点击 **生成令牌**.
4. 为令牌命名（例如，`Entra ID`).
5. 复制生成的令牌。Tuist 仅显示该令牌一次。

### 步骤 2：配置预配 {#entra-step-2}

1. 在 Microsoft Entra 管理中心，前往 **身份 > 应用程序 > 企业应用程序** 并打开 Tuist 应用。
2. 打开 **预配** 并将 **预配模式** 设置为 **自动**.
3. 将 **租户 URL** 设置为 Tuist SCIM 端点 URL。
4. 将 **机密令牌** 设置为 Tuist SCIM 令牌。单独输入令牌，不要添加 `Bearer ` 前缀；Entra ID 会自动添加该方案。
5. 点击 **测试连接**. Entra ID 应报告提供的凭据已获授权。
6. 保存配置。

### 步骤 3：设置匹配属性 {#entra-step-3}

1. 在 **映射**, 下，打开 **预配 Microsoft Entra ID 用户**.
2. 确认 `userPrincipalName` 或 `mail` 映射到 SCIM `userName` 属性，并且该属性用于 **匹配优先级 1**.
3. 如果存在 `externalId`，请将其从匹配属性中移除。

Tuist 通过 `userName` 匹配预配用户。它不存储 Entra ID 作为 `externalId` 发送的目录对象标识符，因此对该属性的过滤无法找到现有成员，并且预配周期可能会出现不可预测的行为。

### 步骤 4：禁用组预配 {#entra-step-4}

在 **映射**, 下，将 **预配 Microsoft Entra ID 组** 设置为禁用。

Tuist 的 SCIM 组是每个组织角色对应的固定组，而不是你可以创建的目录组，因此尝试预配目录组会失败。请改为按照下文所述分配角色。

### 步骤 5：分配用户并启动预配 {#entra-step-5}

1. 打开应用程序的 **用户和组** 选项卡，并分配应预配到 Tuist 中的用户或组。
2. 返回 **预配** 并启动它。
3. 检查 Tuist 的 **成员** 选项卡，以验证分配的用户是否已出现在组织中。

Entra ID 按其自己的计划进行预配，通常每 40 分钟一次，因此成员不会立即出现。使用 **按需预配** 立即测试单个用户。

若要测试取消预配，请在 Entra ID 中取消分配或禁用某个用户，并验证该用户是否从 Tuist 组织的 **成员** 选项卡中消失。

如果你稍后更改预配范围，例如从 **同步所有用户和组** 设置为 **仅同步已分配的用户和组**, 下，单击 **重新启动预配** 。Entra ID 仅在重启后才会应用新范围，包括取消预配不再属于该范围的用户。

### 分配角色 {#entra-assigning-administrators}

Tuist 提供三种<.localized_link href="/guides/server/accounts-and-projects#roles">角色</.localized_link>: `admin`, `user` 和 `viewer`。若要从 Entra ID 设置它们：

1. 在 **应用注册**, 中，打开 Tuist 应用程序并为要分配的每个 Tuist 角色添加一个应用角色。将 **允许的成员类型** 设置为 **用户/组** 和 **值** 至 `admin`, `user` 或 `viewer`.
2. 在企业应用的 **用户和组** 选项卡中，为每个用户或组分配其中一个应用角色。一个用户可以拥有多个应用角色。Tuist 会应用权限最高的角色，其中 `admin` 高于 `user`，`user` 高于 `viewer`，因此属于映射到不同角色的多个组的用户将获得其中权限最高的角色。
3. 在 **预配 > 映射**, 下，打开 **高级选项** 下拉菜单，然后选择 **编辑目标用户属性**. 添加一个名为 `roles` 的属性，并将 **类型** 设置为 `String`，并勾选 **多值** 。
4. 在 **预配 > 映射 > 预配 Microsoft Entra ID 用户**, 下，单击 **添加新映射**. 将 **映射类型** 设置为 **表达式**, **表达式** 设置为 `AssertiveAppRoleAssignmentsComplex([appRoleAssignments])`，并将 **目标属性** 设置为你添加的 `roles` 属性。
5. 将预配范围保持为 **仅同步已分配的用户和组**. `AssertiveAppRoleAssignmentsComplex` 与 **同步所有用户和组**.

`AssertiveAppRoleAssignmentsComplex` 会发送用户拥有的每个应用角色，同时也会发送角色移除操作，因此在 Entra ID 中移除角色会将该用户降级为其仍拥有的最高权限角色。将 `SingleAppRoleAssignment([appRoleAssignments])` 映射到 `roles[primary eq "True"].value` 也可以，但它只会发送一个角色，并且当用户拥有多个角色时，Entra ID 无法保证会选择哪一个。

在 Entra ID 中更改用户的应用角色会在下一个预配周期更新其 Tuist 角色。未分配应用角色或分配了 `admin` 以外值进行预配的用户, `user` 或 `viewer`，将获得组织为单点登录成员注册的默认角色，该角色为 `user`，除非管理员在 **设置 > 身份验证**.

## 生命周期行为 {#lifecycle-behavior}

当你的身份提供商将用户分配给预配应用时，如果 Tuist 尚不知道该邮箱，Tuist 会创建该用户并将其添加到组织中。如果该邮箱已属于组织外的现有 Tuist 用户，只有当组织能证明该用户属于它时，Tuist 才会添加该用户并通过邮件通知：即该邮箱在组织的<.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">已验证的登录邮箱域名</.localized_link>内（在自托管实例上，为 Okta 或自定义提供商保存的登录邮箱域名），或者该用户已通过组织的单点登录登录。你的 SCIM 集成创建且你的组织仍自行管理的用户（如下所述）也会被重新添加。否则，Tuist 会以 `409` 拒绝该请求，防止身份提供商仅凭知晓邮箱就将用户拉入组织并强制其使用单点登录。请改为从组织的成员页面邀请这些用户；他们接受邀请后，你的身份提供商就会像管理其他成员一样管理他们，且在移除后需要新邀请才能重新添加。要为已有 Tuist 账户的人员启用预配，请在分配前验证登录邮箱域名，避免首次预配周期对他们全部失败。Tuist 还会以 `409` 拒绝由其他组织的 SCIM 集成创建的账户，防止身份提供商认领由其他组织管理的账户。

无论你使用哪个单点登录提供商，身份提供商只有在当前邮箱和新邮箱都属于你的<.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">已验证登录邮箱域名</.localized_link>时，才能更改用户的邮箱（`userName`），因此请在身份提供商更改邮箱前完成验证。在自托管实例上，Okta 或自定义提供商保存的登录邮箱域名即视为已验证。验证域名需要配置单点登录，因此仅使用 SCIM 的组织无法更改邮箱。每个组织只能验证一个域名，因此身份提供商无法将用户转移到其他域名，也无法更改 Workspace 内其他域名的邮箱。

你的组织还必须继续自行管理该账户。这意味着 Tuist 是通过你的 SCIM 集成创建该账户的，并且此后用户没有设置过密码、没有使用过你组织的单点登录以外的提供商登录、没有认领过代理注册，也没有加入过其他组织。如果用户曾登录过且其单点登录链接随后被移除（例如从成员页面将其移除），只有当其邮箱属于你的已验证登录邮箱域名时，且对于 Google，在其重新登录后，才会再次被视为受管理状态。一旦用户通过其他方式登录认领了该账户，即使之后取消了该登录方式的关联，账户仍归其所有。如果更改不满足这些条件，Tuist 会返回 `400` 和 `mutability` SCIM 错误类型来拒绝该更改。如果用户已注册身份验证器应用，Tuist 也会以相同方式拒绝更改，以防止使用新邮箱绕过验证器应用：即用户关闭应用，你的身份提供商发送更改，然后用户重新设置应用。Tuist 仍会应用同一请求中发送的停用操作，但不会应用任何角色更改。Tuist 还会拒绝在另一个组织已验证的登录域名中创建用户或将用户重命名到该域名，以及在 tuist.dev（Tuist 自己的域名）中进行此类操作。重命名会清除用户曾证明对旧地址拥有控制权的记录。

当不在你已验证登录电子邮件域内的地址所有者通过重置密码、使用除你组织单点登录之外的提供商登录，或验证该地址以连接 Agent 来认领你的 SCIM 集成创建的账户时，他们在你组织中的成员身份将终止，因为他们从未同意过。如果他们是该组织的唯一成员，则成员身份会保留。随后，你的身份提供商针对该用户会收到 `404`，如果尝试再次创建该用户则会收到 `409`。你可以从成员页面邀请他们以重新添加，或者在配置前验证登录电子邮件域，这样认领账户就不会影响成员身份。在自托管实例上，Okta 或自定义提供商保存的登录电子邮件域被视为已验证。

当身份提供商取消分配或停用用户时，Tuist 会移除其组织角色，同时保留用户记录及其拥有的所有工作。自动加入不会将已取消配置的用户重新添加回来，即使组织稍后开启该功能也是如此；只有当身份提供商重新为其配置、发送邀请或管理员添加时才会恢复。当组织自动加入单点登录用户时，Tuist 还会将单点登录从其账户中取消关联，这与从成员页面移除成员的效果相同，从而防止自动加入将其保留在组织中。在其再次通过单点登录登录之前，身份提供商只有在以下情况下才能将其重新添加回来：其电子邮件位于已验证的登录电子邮件域中，且组织仍如上文所述独立管理该账户；或者，对于由 SCIM 集成创建的用户，其电子邮件位于 Google Workspace 域中，且尚未通过其他方式认领该账户。取消配置不会全局禁用该用户，因为同一个 Tuist 用户可以属于其他组织。

Tuist 公开了三个合成 SCIM 组：`Tuist Admins`, `Tuist Users` 和 `Tuist Viewers`。将成员添加到组中会设置其组织角色。将成员从其当前角色对应的组中移除会使其恢复到注册角色，而成员身份本身只有在用户被取消分配或停用时才会结束。身份提供商还可以通过用户 SCIM `roles` 属性设置角色，值为 `admin`, `user` 或 `viewer`。如果身份提供商发送多个值，则会获取其中权限最高的值，其中 `admin` 的权限高于 `user`，`user` 的权限高于 `viewer`.

## 支持的 SCIM 功能 {#supported-scim-features}

Tuist 支持身份提供商进行生命周期管理所需的 SCIM 2.0 端点：

- `POST`, `GET`, `PUT`, 用于 `/Users` 的 `PATCH` 和 `DELETE`.
- 用于 `/Groups` 的 `GET` 和 `PATCH`.
- 用于 `/ServiceProviderConfig` 的 SCIM 发现端点, `/ResourceTypes` 和 `/Schemas`.
