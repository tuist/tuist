---
{
  "title": "身份验证",
  "titleTemplate": ":title | Server | Guides | Tuist",
  "description": "了解如何从 CLI 对 Tuist 服务器进行身份验证。"
}
---
# 身份验证 {#authentication}

要与服务器交互，CLI 需要使用 [Bearer 身份验证](https://swagger.io/docs/specification/authentication/bearer-authentication/)。CLI 支持以用户、账户身份进行身份验证，或使用 OIDC 令牌进行身份验证。

## 以用户身份 {#as-a-user}

在本地计算机上使用 CLI 时，建议以用户身份进行身份验证。要以用户身份进行身份验证，需要运行以下命令：

```bash
tuist auth login
```

该命令将引导你完成基于 Web 的身份验证流程。身份验证成功后，CLI 会将长期有效的刷新令牌和短期有效的访问令牌存储在 `~/.config/tuist/credentials` 目录下。该目录中的每个文件代表你进行身份验证的域名，默认情况下应为 `tuist.dev.json`。该目录中存储的信息属于敏感信息，因此 **请务必妥善保管**.

CLI 在向服务器发送请求时会自动查找凭据。如果访问令牌已过期，CLI 将使用刷新令牌获取新的访问令牌。

> [!NOTE]
> 如果你的组织使用单点登录，请在浏览器中选择企业登录选项并输入你的工作邮箱地址。Tuist 可以通过你现有的组织成员资格或<.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">已验证的登录邮箱域名</.localized_link>找到提供商。.

## OIDC 令牌 {#oidc-tokens}

对于支持 OpenID Connect (OIDC) 的 CI 环境，Tuist 可以自动进行身份验证，无需你管理长期有效的密钥。在受支持的 CI 环境中运行时，CLI 会自动检测 OIDC 令牌提供商，并将 CI 提供的令牌交换为 Tuist 访问令牌。

### 支持的提供商 {#supported-ci-providers}

Tuist 识别以下 CI 提供商，并通过你的代码仓库连接将其令牌映射到项目：

- GitHub Actions
- CircleCI

[Amp](#amp-orbs) Orb 通过你连接到 Tuist 账户的 Amp 工作区进行身份验证， [Claude Code 会话](#claude-code-sessions) 通过你连接以在 Tuist 沙盒上运行的 Claude Code 环境，以及 [Devin 会话](#devin-sessions) 通过在 Tuist 沙盒上运行它们的 Devin 集成。

任何颁发 OpenID Connect 令牌的其他身份提供商都可以通过 [工作负载身份信任策略](#workload-identity-trust-policies) 进行身份验证，该策略只需为你的账户中当前和未来的所有项目配置一次，例如 [Bitrise](#bitrise) 或 [Fly.io Machines](#flyio-machines).

### 设置 OIDC 身份验证 {#setting-up-oidc-authentication}

对于 GitHub Actions 和 CircleCI：

1. **将你的代码仓库连接到 Tuist**: 按照 <.localized_link href="/guides/integrations/gitforge/github">GitHub 集成指南</.localized_link> 将你的 GitHub 代码仓库连接到 Tuist 项目。

2. **授予身份令牌权限**: 在 GitHub Actions 中，为 job 赋予 `permissions: id-token: write`；在 CircleCI 中，为项目启用 OIDC。从 Tuist 4.218.0 开始，当 CLI 未登录且未设置 `TUIST_TOKEN` 时，它会检测 CI 环境并在首次请求时交换身份令牌，因此无需登录步骤。早期版本需要先运行 `tuist auth login`，你仍然可以运行它来显式登录，并在交换被拒绝时提前失败。

请参阅<.localized_link href="/guides/integrations/continuous-integration">持续集成指南</.localized_link>获取特定于提供商的配置示例。

### Amp orbs {#amp-orbs}

[Amp](https://ampcode.com) orb 可以生成标识其 Amp 工作区的 OIDC 令牌。只需将工作区连接到你的 Tuist 账户一次，该工作区中任何 orb 的 Tuist CLI 和 `tuist_ex` Mix 任务都会自行登录，无需存储令牌或登录步骤：

1. 查找 ID：在 orb 中运行的工作区线程中，运行 `echo $AMP_WORKSPACE_ID $AMP_PROJECT_ID`.
2. 在你的 Tuist 账户中，打开 **设置 → 集成**, 选择 **连接工作区** 在 Amp 卡片上，并粘贴工作区 ID。若仅允许单个 Amp 项目的 orb，还需粘贴其项目 ID。你需要是账户管理员或所有者。
3. 在工作区的 orb 中使用 Tuist。未登录时，CLI 或 Mix 任务会检测到 orb，使用 `amp orb id-token --audience https://tuist.dev` 生成令牌，并将其交换为 Tuist 会话。`tuist auth login` 和 `mix tuist.login` 会显式执行相同的交换操作。

类似于 [Amp 的 OIDC 指南](https://ampcode.com/manual/orbs/oidc)，Tuist 会验证每个令牌上 Amp 的签名，并仅在以下条件下接受：受众为 `https://tuist.dev`，`token_use` 为 `exchanged`，`workspace_id` 匹配已连接的工作区；对于仅限项目的连接，`project_id` 需匹配该项目。其 `sub` 必须命名相同的工作区，对于项目连接则必须命名相同的项目，如这些声明所示：`workspace:<workspace-id>:project:<project-id>:…`，这是 `amp orb id-token` 默认生成的格式。

连接所允许的每个 Orb 都将获得该账户拥有的所有当前和未来项目的 CI 访问权限，包括缓存上传。它还将获得 `account:sandboxes:write` 作用域，因此可以创建<.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>并在其中运行命令，就像账户成员一样，例如从 Linux Orb 在 macOS 沙盒上进行构建。它还会获得 `account:remote_builds:write` 作用域，因此可以使用 `tuist xcodebuild --remote` 或 `tuist gradle --remote` 启动账户项目的<.localized_link href="/guides/features/remote-builds">远程构建</.localized_link>，跟踪并取消它们，但不能更改运行器配置、密钥或卷。请仅连接其成员你信任的工作区。仔细检查 ID：Tuist 无法确认你属于所连接的工作区。如果一个工作区连接到多个 Tuist 账户，Orb 必须将 `TUIST_OIDC_ACCOUNT` 设置为要登录的账户；在 Amp 项目的环境中设置它也可以将登录固定到你的账户。工作区外部的线程没有工作区身份，无法使用连接。从 Amp 卡片断开工作区以停止新的登录；已颁发的会话将保持有效，直到一小时后过期。会话不需要刷新令牌：当一个会话即将过期时，Orb 中的 CLI 会生成一个新的 Amp 令牌并再次交换，因此长时间运行的 Orb 在工作区连接期间会保持登录状态。

在连接工作区之前为 Amp 颁发者创建的信任策略，在设置 `TUIST_OIDC_ACCOUNT` 后仍可继续工作.

### Claude Code 会话 {#claude-code-sessions}

自托管环境中的每个 Claude Code 云会话都携带一个由 Anthropic 签名的身份令牌（`CLAUDE_CODE_SESSION_ACCESS_TOKEN`）。在你<.localized_link href="/guides/features/sandboxes/claude#claude-code">连接以在 Tuist 沙盒上运行</.localized_link>的环境中，Tuist 会将其作为 `TUIST_OIDC_TOKEN` 传递给会话，因此 Tuist CLI 和 `tuist_ex` Mix 任务会自动登录。

Tuist 会验证 Anthropic 的签名，并且仅当令牌是会话令牌（`ccr:role` 为 `session_worker`）且其受众中命名的环境已连接到 Tuist 账户并启用时，才接受该令牌。已连接环境的每个会话都将获得该账户拥有的所有当前和未来项目的 CI 访问权限，包括缓存上传，并且可以创建和使用账户的沙盒以及启动其远程构建，就像账户成员一样。因此，你的 Claude 组织允许使用该环境的任何人都可以发布到你的缓存、启动沙盒（例如用于构建的 Mac）以及启动远程构建。会话的 Tuist 访问权限会在一小时后或其身份令牌过期时失效，以先到者为准；该令牌是会话启动时使用的令牌，默认有效期为四个小时，因此较长的会话将失去 Tuist 访问权限，直到其下一条消息在新的运行器上恢复访问。断开连接或禁用环境以停止新的登录。

### Devin 会话 {#devin-sessions}

每个 Devin 会话都有一个由 Devin 签名的身份令牌。在 Tuist 于你的 <.localized_link href="/guides/features/sandboxes/devin">Devin 集成</.localized_link> 的 `tuist-linux` 和 `tuist-macos` 前哨上运行的会话中，Tuist CLI 和 Gradle 插件会找到会话的令牌，将其与 Devin 交换为寻址到 Tuist 的令牌，并自行登录，无需存储的令牌或登录步骤。

Tuist 会验证 Devin 的签名，并且仅当其受众为 `tuist`、其 Devin 组织是连接到 Tuist 账户的组织，并且 Tuist 为其会话运行沙盒时，才接受该令牌。该会话将获得该账户拥有的所有当前和未来项目的 CI 访问权限，包括缓存上传，但无权访问沙盒或远程构建，因为你的 Devin 组织允许启动会话的任何人都能访问它。断开 Devin 连接以停止新的登录；已颁发的会话将保持有效，直到一小时后过期。

### 工作负载身份信任策略 {#workload-identity-trust-policies}

信任策略允许来自其他身份提供程序（如部署平台、Kubernetes 集群或自托管 CI 系统）的工作负载在没有长期有效的 Tuist 密钥的情况下访问项目。提供程序必须：

- 可通过公共地址的 HTTPS 访问。Tuist 不遵循重定向，也不连接到私有或内部网络地址，包括来自自托管 Tuist 服务器的连接。
- 使用非对称密钥签发 JWT，例如 `RS256` 或 `ES256`。未签名的令牌和使用共享密钥（`HS256` 及类似）签名的令牌将被拒绝。
- 在固定的 HTTPS URL 上将其签名密钥发布为 JSON Web Key Set (JWKS)。响应最多不得超过 64 KiB，且最多包含 20 个密钥。
- 在每个令牌中包含过期时间（`exp`）。

GitHub Actions 和 CircleCI 的颁发者保留用于上述基于仓库的流程，不能用于信任策略。

> [!NOTE]
> 对于自托管部署，在配置工作负载身份或将任务迁移到它们之前，请应用数据库迁移并升级每个提供服务的 Tuist 服务器副本。然后将 CLI 或 Elixir 集成升级到支持 `TUIST_OIDC_TOKEN` 和 `TUIST_OIDC_ACCOUNT` 的版本。现有的 GitHub Actions 和 CircleCI 任务继续使用基于仓库的授权，不需要账户句柄。在切换生产任务之前，请验证短期令牌交换和预期工作负载的缓存操作。要停止新的交换，请移除策略；允许已颁发的 Tuist 访问令牌最多需要一小时才能过期。删除策略不会立即撤销这些令牌。

#### 创建策略 {#create-a-trust-policy}

在 Tuist 仪表板中，打开你的账户 **设置** > **身份验证** 并找到 **工作负载身份** 部分。你必须是账户管理员（或个人账户的所有者）。每个账户最多可拥有 20 个策略。配置一次身份即可获得全账户的 CI 访问权限；无需选择项目。

使用 **工作负载身份** 旁的开关打开策略表单。当账户有已保存的身份时，开关默认开启，并在保存后保持开启。对于没有身份的账户，开关默认关闭。该部分显示在 **SCIM 预配** 下方（针对组织）。隐藏表单会保留你的草稿，且不会禁用工作负载身份验证：已保存身份的卡片和设置文档链接仍保持可见。每张卡片显示身份的名称、颁发者和 JWKS URL、受众、确切的 JSON 声明、全账户作用域和创建时间。使用卡片上的操作可移除身份。

选择 **自定义提供商** 以手动输入以下字段，或选择 **Fly.io Machines** 以根据你的组织 slug 以及数字形式的组织和应用 ID 自动生成这些字段。Fly 模板允许在 **并显示警告，以便你审查即将保存的策略。切换回**. 更改模板或辅助值会保留你手动编辑过的字段。如果你的 issuer、JWKS URL 或 claims 覆盖了模板，Tuist 会展开 **并显示警告，以便你审查即将保存的策略。切换回** 自定义提供商 **自定义提供商** 字段

| 字段 | 描述 |
| --- | --- |
| 用于识别策略的标签，在账户内必须唯一。 | Issuer URL |
| 颁发者 URL | 令牌的 `iss` 声明。它必须完全匹配，包括任何尾部斜杠。 |
| JWKS URL | 提供商签名密钥的 HTTPS URL。Tuist 直接使用此 URL，不会读取提供商的 OpenID Connect 发现文档，因此请从提供商的文档或 `<issuer>/.well-known/openid-configuration` 中复制 `jwks_uri`. |
| 受众 | 令牌必须为其颁发的受众，默认为 `tuist`。令牌的 `aud` 必须等于它，或者当 `aud` 为列表时包含它。使用仅 Tuist 接受的值，以便为其他服务颁发的令牌无法在此处重放。 |
| 声明 | 一个包含 1 到 10 个声明的 JSON 对象，令牌必须包含这些声明，例如 `{"sub": "system:serviceaccount:ci:builder"}`。JSON 输入限制为 8 KiB。值必须是字符串、有符号 64 位整数或布尔值，并且必须完全匹配，包括其类型：`"123"` 不匹配 `123`。嵌套对象、列表以及时间或令牌声明（如 `iss`）, `aud`, `exp`, `nbf`, 不允许使用 `iat` 和 `jti`。 |

该账户拥有的所有当前和未来项目 **的权限，无需选择单个项目。你可以在创建第一个项目之前配置身份。这不会授予账户管理权限或访问其他账户的权限。**, 任何能够获取具有匹配 claim 的令牌的工作负载都可以访问所有这些项目，因此请选择提供商保证且无人可以重用的 claim。优先使用稳定的数字 ID，而不是可以重命名或在删除后重新注册的名称。

!WARNING

> [在共享身份提供商上，将策略绑定到你的组织或租户]
> 以及 **和** 预期的应用、项目或服务账户。诸如 `main` 之类的分支名称、诸如 `production` 之类的环境或单独的通用角色不是身份边界：其他租户可能会获得具有相同值的令牌。例如，GitLab.com 策略必须包含预期项目的稳定 `project_id`，而不仅仅是 `ref`。匹配的令牌将授予整个账户的 CI 访问权限，包括缓存写入，因此信任无关工作负载的策略可能会导致缓存污染。

工作负载身份验证

#### 从你的提供商处请求具有策略 audience 的身份令牌。 {#authenticate-a-workload}

1. 使用策略的受众从你的提供商处请求身份令牌。
2. 将 `TUIST_OIDC_TOKEN` 设置为该令牌，将 `TUIST_OIDC_ACCOUNT` 设置为拥有该项目的 Tuist 账户的句柄。每次信任策略交换都需要该账户。它仅选择查找位置，本身不授予任何权限。
3. 运行 Tuist。当没有可用的 `TUIST_TOKEN` 或有效的存储凭据时，CLI 和 Elixir 集成会自动交换令牌。`tuist auth login` 和 `mix tuist.login` 会显式执行相同的交换。

生成的 Tuist 访问令牌仅具有 `ci` 作用域组，并涵盖所选账户拥有的所有当前和未来项目。如果账户中有超过 20 个策略匹配同一令牌，或者它们使用两个以上不同的 JWKS URL，则交换将失败。

Tuist 不会刷新这些会话。访问令牌在一小时后过期，且没有刷新令牌。提供商身份令牌通常仅在几分钟内有效，因此保留旧的 `TUIST_OIDC_TOKEN` 不是续期策略：对于运行时间超过一小时的任务，请在 Tuist 会话过期之前请求新的身份令牌并重新登录。移除策略会停止新的交换，但已颁发的访问令牌在过期前仍然有效。

Tuist 在专用的大小受限缓存中，将提供商的签名密钥缓存最多 15 分钟（在成功获取后）。条目可能会提前被驱逐并重新获取。失败的获取不会被缓存。如果你的提供商轮换密钥，它应在用新密钥签名令牌之前至少 15 分钟在其 JWKS 中发布新密钥，因为在缓存过期之前，使用不在缓存集中的密钥签名的令牌会被拒绝。只有当 JWKS 包含单个符合条件的签名密钥时，才会接受没有密钥 ID（`kid`）的令牌。当 JWKS 中存在密钥 ID 时，它必须是长度不超过 256 字节的字符串。

> [!NOTE]
> `TUIST_OIDC_TOKEN` 是一个通用令牌输入，并非绕过服务器信任的方法。它优先于 CI 提供商检测，且服务器仍仅接受具有匹配信任策略的内置提供商和身份。请勿将身份令牌放入 `TUIST_TOKEN` 中，后者需要 Tuist 凭据。

如果交换失败，请检查颁发者、受众以及策略中的每个声明是否与令牌完全匹配，JWKS URL 是否提供签署该令牌的密钥，策略是否未被移除，以及 `TUIST_OIDC_ACCOUNT` 是否指定了拥有该项目的账户。为避免暴露受信任的身份，Tuist 对所有这些情况返回相同的错误。

### AI 代理平台 {#ai-agent-platforms}

此 **AI 代理平台（Workload Authorization Grant）** 该模板创建了一种不同类型的策略。它信任智能体平台（如 Claude Managed Agents），其智能体通过 MCP 服务器使用工作负载授权授予换取账户的只读访问权限，而非 CI 访问权限。它需要一个颁发者 URL 以及平台签名的至少一个声明，例如 `tenant`：Tuist 会发现颁发者的密钥，并要求寻址到该实例的授权授予中的 `aud_tenant` 指定该账户。请参阅 [AI 代理平台上的代理](/en/docs/guides/features/agentic-coding/mcp#workload-authorization-grants).

### Bitrise {#bitrise}

Bitrise 构建通过信任策略进行身份验证。Bitrise 身份令牌命名的仓库来自 Bitrise 应用的设置，任何应用管理员都可以将其设置为任何仓库，因此 Tuist 不会为 Bitrise 按仓库授予访问权限。相反，请信任你自己的 Bitrise 工作区或应用：

1. 在 Bitrise 的 **工作区设置**, 或项目 URL 中的应用 slug。
2. 创建一个信任策略，颁发者为 `https://token.builds.bitrise.io`，JWKS URL 为 `https://token.builds.bitrise.io/.well-known/jwks`，受众为 `tuist`，并包含命名你的工作区或应用的声明，例如 `{"workspace_slug": "<workspace-slug>"}`, `{"app_slug": "<app-slug>"}` 或 `{"sub": "app:<app-slug>:workflow:<workflow>"}`。Tuist 会拒绝未包含这些声明的 Bitrise 策略。
3. 在 Bitrise 工作流中，添加 **获取 OIDC 身份令牌** 步骤，受众为 `tuist`，并将 `TUIST_OIDC_ACCOUNT` 设置为你的 Tuist 账户句柄。

> [!IMPORTANT]
> 截至 2027 年 1 月 10 日，我们已联系的少数账户在未设置 `TUIST_OIDC_ACCOUNT` 的情况下，其 Bitrise 构建仍可访问由其 Bitrise 应用名称对应的 GitHub 仓库所连接的项目。其余所有 Bitrise 构建均需配置信任策略，而自 2027 年 1 月 11 日起，这些账户的构建也将适用此要求。

与其他信任策略一样，匹配的 Bitrise 构建将获得对账户中所有当前和未来项目的 CI 访问权限，包括缓存写入。不要依赖 `repository_*`, `branch` 或 `workflow` 声明，因为 Bitrise 用户可以选择它们的值。如果应用构建来自 fork 的拉取请求，还需添加 `from_fork` 声明，并使用你自己的某个构建的令牌所携带的确切值，这样其他人代码的构建就不会匹配。设置 `TUIST_OIDC_ACCOUNT` 需要 Tuist 4.215.0 或更高版本、`tuist_ex` 或 Gradle 插件；为整个工作流设置它，例如在 `bitrise.yml` 中的 `app: envs:` 下。.

### Fly.io Machines {#flyio-machines}

[Fly.io 支持 OIDC 工作负载身份](https://docs.fly.io/reference/openid-connect/). Machine 可以从其本地 `/.fly/api` Unix 套接字请求短期签名的身份令牌，无需 Fly API 令牌或长期有效的 Tuist 密钥。Fly 令牌标识组织和应用，而非源代码仓库，因此请使用信任策略，而不是连接 GitHub 仓库：

1. 从 Fly Machine 内部签发的身份令牌中获取颁发者 (`iss`)、组织 ID (`org_id`) 和应用 ID (`app_id`)。颁发者为 `https://oidc.fly.io/<organization-slug>`。请使用数字 ID，而非组织或应用名称。
2. [创建信任策略](#create-a-trust-policy) 使用 **Fly.io Machines** 模板并输入组织 slug 和两个数字 ID。它会填充下方的值并将 ID 保留为字符串。你也可以使用 **自定义提供商**; 保留声明中 ID 周围的引号。

   | 字段 | 值 |
   | --- | --- |
   | 颁发者 URL | `https://oidc.fly.io/<organization-slug>` |
   | JWKS URL | `https://oidc.fly.io/<organization-slug>/.well-known/jwks` |
   | 受众 | `tuist` |
   | 声明 | `{"org_id": "<organization-id>", "app_id": "<application-id>"}` |

3. 在 Machine 内部，将 `TUIST_OIDC_ACCOUNT` 设置为拥有该项目的 Tuist 账户句柄（而非 Fly 组织 slug），请求受众为 `tuist` 的令牌，并使用 `TUIST_OIDC_TOKEN` 将其传递给 `tuist auth login`:

```bash
set -euo pipefail
export TUIST_OIDC_ACCOUNT="my-tuist-account"

TUIST_OIDC_TOKEN="$(curl --fail --silent --show-error \
  --unix-socket /.fly/api \
  -X POST http://localhost/v1/tokens/oidc \
  -H 'Content-Type: application/json' \
  --data '{"aud":"tuist"}')"
export TUIST_OIDC_TOKEN

tuist auth login
unset TUIST_OIDC_TOKEN
```

对于初始设置，你可以在导出令牌后、取消设置前，仅在本地检查身份字段。这会解码声明以供配置；Tuist 会在身份验证期间单独验证签名：

```bash
python3 - <<'PY'
import base64, json, os
payload = os.environ["TUIST_OIDC_TOKEN"].split(".")[1]
claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
print(json.dumps({key: claims[key] for key in ("iss", "org_id", "app_id")}, indent=2))
PY
```

请勿打印或提交令牌本身。已授权 Fly 应用中的每台 Machine 都可以对 Tuist 账户中当前和未来的所有项目进行身份验证。为每个额外的应用创建单独的策略。Fly 身份令牌在大约十分钟后过期，因此在长时间运行的 Machine 上，请在一个小时的 Tuist 会话过期前请求新令牌并再次运行 `tuist auth login`。

### OIDC 令牌作用域 {#oidc-token-scopes}

OIDC 令牌被授予 `ci` 作用域组。对于 GitHub Actions 和 CircleCI，这提供了对连接到该仓库的所有项目的访问权限。对于已连接的 Amp 工作区、已连接的 Claude Code 环境、Devin 会话和工作负载身份信任策略（包括 Bitrise 的策略），这提供了对所选账户拥有的所有当前和未来项目的访问权限，而无需授予项目创建、项目管理、运行器管理或账户成员管理权限。请参阅 [作用域组](#scope-groups) 了解 `ci` 作用域包含内容的详细信息。

> [!TIP]
> **安全优势**
>
> OIDC 身份验证比长期有效的令牌更安全，原因如下：
> - 无需轮换或管理密钥
> - 令牌是短期有效的
> - 身份验证绑定到你的仓库身份或明确授权的工作负载身份


## Gradle 插件身份验证 {#gradle-plugin-authentication}

Gradle 插件使用 Tuist CLI 的身份验证状态，不定义单独的登录流程。使用 CLI 进行一次身份验证后，插件将重用这些凭据。在 CI 上，它也可以如以下所述，无需 CLI 即可使用 OIDC 进行身份验证。

对于项目和服务器配置（包括 `project` 和 `url`），请使用规范的 <.localized_link href="/references/tuist-toml">tuist.toml 参考</.localized_link>.

对于本地使用，请运行：

```bash
tuist auth login
```

对于 CI，请使用以下任一方式：

- <.localized_link href="/guides/server/authentication#setting-up-oidc-authentication">OIDC 身份验证</.localized_link>（可用时推荐）
- 通过 `TUIST_TOKEN` 进行<.localized_link href="/guides/server/authentication#continuous-integration">账户令牌身份验证</.localized_link>

使用 OIDC 时，插件无需登录步骤，也无需在 Runner 上安装 Tuist CLI。在 GitHub Actions（具有 `permissions: id-token: write`）和 CircleCI 中，使用 [Bitrise 信任策略](#bitrise)，在 [Devin 会话](#devin-sessions)，或者使用来自<.localized_link href="/guides/server/authentication#workload-identity-trust-policies">工作负载身份信任策略</.localized_link>的 `TUIST_OIDC_TOKEN` 和 `TUIST_OIDC_ACCOUNT`，当既没有 `TUIST_TOKEN` 也没有存储的凭据时，插件会自行交换身份令牌。它在构建期间将会话保留在内存中，并且从不将其写入凭据文件。`TUIST_TOKEN` 优先于存储的凭据，两者都优先于 OIDC。

对于自托管的 Tuist 服务器，请在 `tuist.toml` 中定义服务器 URL（例如 `url = "https://tuist.your-company.com"`），然后运行标准登录流程。该 URL 从插件使用的同一配置文件中解析。

配置身份验证后，正常运行 Gradle 缓存命令和任务。

## 账户令牌 {#account-tokens}

对于不支持 OIDC 的 CI 环境，或者当你需要对权限进行细粒度控制时，可以使用账户令牌。账户令牌允许你精确指定令牌可以访问的作用域和项目。

### 创建账户令牌 {#creating-an-account-token}

创建账户令牌最简单的方法是通过控制台：

1. 在 Tuist 控制台中打开组织。
2. 前往 **设置** > **令牌**.
3. 选择 **生成令牌**.
4. 选择名称、可选的过期时间、项目访问权限以及令牌所需的作用域。
5. 在关闭对话框之前复制生成的令牌值。令牌值仅显示一次。

你也可以通过 CLI 创建账户令牌，这对于编写脚本或自动化非常有用：

```bash
tuist account tokens create account-handle \
  --scopes account:cache:write project:cache:read project:cache:write \
  --name ci-cache-token \
  --expires 1y
```

> [!IMPORTANT]
> 将 `account-handle` 替换为你希望令牌访问的项目所属账户的 handle。这可以是组织账户，不一定是你的个人账户。

该命令接受以下选项：

| 选项 | 描述 |
| --- | --- |
| `--scopes` | 必填。以空格分隔的作用域列表，用于授予令牌权限。 |
| `--name` | 必填。令牌的唯一标识符（1-32 个字符，仅限字母数字、连字符和下划线）。 |
| `--expires` | 可选。令牌的过期时间。使用类似 `30d`（天）、`6m`（月）或 `1y`（年）的格式。如果未指定，则令牌永不过期。 |
| `--projects` | 将令牌限制为特定的项目 handle。如果未指定，则令牌可以访问所有项目。 |

### 可用作用域 {#available-scopes}

| 作用域 | 描述 |
| --- | --- |
| `account:audit_log:read` | 查看账户的<.localized_link href="/guides/server/accounts-and-projects#audit-log">审计日志</.localized_link>。该令牌需要拥有所有项目的访问权限。 |
| `account:cache:read` | 下载账户作用域的缓存二进制文件 |
| `account:cache:write` | 上传账户作用域的缓存二进制文件 |
| `account:members:read` | 读取账户成员 |
| `account:members:write` | 管理账户成员 |
| `account:pulse:write` | 使用令牌作为 DSN 密钥，通过 Sentry SDK 将错误发送到账户的 Pulse |
| `account:registry:read` | 从 Swift 包注册表读取 |
| `account:registry:write` | 发布到 Swift 包注册表 |
| `account:remote_builds:write` | 启动、跟踪和取消账户项目的<.localized_link href="/guides/features/remote-builds">远程构建</.localized_link>，而无需管理运行器配置、密钥或卷 |
| `account:runners:read` | 读取 runner 任务、工作流、配置和卷 |
| `account:runners:write` | 管理 runner 配置并删除 runner 卷 |
| `account:sandboxes:write` | 创建沙盒并在其中运行命令，如同账户成员一样 |
| `account:secrets:read` | 列出账户的<.localized_link href="/guides/features/remote-builds#secrets">密钥库</.localized_link>、其中的密钥、接收方及其日志，但无法查看具体值 |
| `account:secrets:write` | 创建和删除账户的密钥库，更改密钥的值，删除密钥，以及断开密钥库连接。只有已登录用户才能添加密钥或连接密钥库 |
| `project:previews:read` | 下载预览 |
| `project:previews:write` | 上传预览 |
| `project:admin:read` | 读取项目及其设置 |
| `project:admin:write` | 创建、更新和删除项目。创建项目需要具有所有项目访问权限的令牌 |
| `project:cache:read` | 下载缓存的二进制文件 |
| `project:cache:write` | 上传已缓存的二进制文件并清理远程缓存 |
| `project:bundles:read` | 查看 Bundle |
| `project:bundles:write` | 上传 Bundle |
| `project:tests:read` | 读取测试结果 |
| `project:tests:write` | 上传测试结果 |
| `project:builds:read` | 读取构建分析数据 |
| `project:builds:write` | 上传构建分析数据 |
| `project:runs:read` | 读取命令运行记录，不包含其会话归档 |
| `project:runs:write` | 创建和更新命令运行记录，并下载其会话归档 |

### 作用域组 {#scope-groups}

作用域组提供了一种便捷的方式，可通过单个标识符授予多个相关作用域的权限。使用作用域组时，它会自动展开以包含其所含的所有独立作用域。

`ci` 组和 CI OIDC 身份验证可以读写远程缓存。自 2027 年 1 月 4 日起，它们将无法清理远程缓存，因此请从 CI 流水线中移除 `tuist clean --remote`：`tuist cache` 仅上传缺失的内容。如需主动清理，请使用项目令牌，或使用具有 `project:cache:write` 作用域的账户令牌。

| 作用域组 | 包含的作用域 |
| --- | --- |
| `ci` | `account:cache:write`, `project:cache:write`, `project:previews:write`, `project:bundles:write`, `project:tests:write`, `project:builds:write`, `project:runs:write` |
| `mcp` | `project:cache:read`, `project:previews:read`, `project:bundles:read`, `project:tests:read`, `project:builds:read`, `project:runs:read` |

### 持续集成 {#continuous-integration}

对于不支持 OIDC 的 CI 环境，请创建一个包含 `ci` 作用域组的账户令牌，以对 CI 工作流进行身份验证。在仪表板中，选择 **CI** 生成令牌时的预设。

你也可以通过 CLI 创建相同的令牌：

```bash
tuist account tokens create account-handle --scopes ci --name ci
```

这将创建一个包含典型 CI 操作（缓存、预览、Bundle、测试、构建和运行）所需所有作用域的令牌。将生成的令牌作为机密存储在 CI 环境中，并将其设置为 `TUIST_TOKEN` 环境变量。

### 管理账户令牌 {#managing-account-tokens}

打开 **设置** > **令牌** 在账户仪表板中查看账户令牌、检查令牌的作用域和项目访问权限，并在轮换期间撤销令牌。

列出账户的所有令牌：

```bash
tuist account tokens list account-handle
```

按名称撤销令牌：

```bash
tuist account tokens revoke account-handle ci-cache-token
```

### 使用账户令牌 {#using-account-tokens}

账户令牌应定义为环境变量 `TUIST_TOKEN`:

```bash
export TUIST_TOKEN=your-account-token
```

> [!TIP]
> **何时使用账户令牌**
>
> 在以下情况下使用账户令牌：
> - 在不支持 OIDC 的 CI 环境中进行身份验证
> - 对令牌可执行的操作进行细粒度控制
> - 能够访问账户内多个项目的令牌
> - 自动过期的限时令牌
