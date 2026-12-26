---
{
  "title": "Claude",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Tuist Sandboxes 上运行 Claude Managed Agents 会话和 Claude Code 云会话（claude.ai、桌面端和移动端应用以及 claude --cloud），支持 Linux 或 macOS。"
}
---
# Claude {#claude}

Anthropic 运行 Claude 的代理循环，而 *自托管环境* 决定 Claude 的工具在哪里运行。将其连接到 Tuist 后，其中的每个会话都会获得自己的 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>，支持 Linux 或 macOS。Tuist 会运行这些环境所需的 worker 和 runner，因此你无需托管任何内容。

有两种类型的环境，每种 Claude 产品各一种：

- **[Claude Managed Agents](#managed-agents)**: 你通过 Claude API 或 Tuist 的 agent-sessions API 启动的会话。你创建环境 (`env_…`) 于 [Claude Console](https://platform.claude.com/environments)，每个会话可以选择 Linux 或 macOS。
- **[Claude Code](#claude-code)**: 云会话，开发者可以从 claude.ai、Claude 桌面端和移动端应用以及 `claude --cloud` 启动。Claude Team 或 Enterprise 所有者在 claude.ai 管理设置中创建环境（`ccpool_…`），每个平台一个，开发者通过选择环境来选择 Linux 或 macOS。

这两种环境均由账户管理员通过 Tuist API 进行连接。使用 `tuist auth login` 进行身份验证，然后：

```bash
export TUIST_TOKEN=$(tuist auth token)
```

## Claude Managed Agents {#managed-agents}

### 连接环境 {#managed-agents-connect}

从你的账户的 **设置 → 集成 → Claude**. 表单会要求提供自托管环境以及 Tuist 启动会话时使用的凭据：

1. **创建环境。** 在 Claude Console 的 [环境](https://platform.claude.com/environments) 页面中创建自托管环境，打开它并点击 **生成环境密钥**. Anthropic 仅在 Console 中生成环境密钥。
2. **选择凭据** ，使用表单顶部的选择器（见下文）。
3. **粘贴环境 ID 和密钥** ，并选择环境沙盒的平台和规格。

Tuist 在保存任何内容之前会使用凭据获取环境，因此错误的凭据、ID 或工作区会导致表单验证失败。它会加密存储密钥且不再显示。在一分钟内，Tuist 就会开始为该环境的会话提供服务。有关规格，请参阅 <.localized_link href="/guides/features/sandboxes#platforms">Linux 和 macOS</.localized_link>。

#### 使用 API 密钥 {#managed-agents-connect-api-key}

这是默认选项，也是试用沙盒最快捷的方式。在环境的工作区中粘贴一个具有开发者角色的 API 密钥。集成会标记使用 API 密钥的环境；在依赖它之前，请改用联合身份进行连接，这样 Tuist 就不会持有长期有效的密钥。

#### 使用联合身份 {#managed-agents-connect-federated}

Tuist 使用 Anthropic 的 [工作负载身份联合](https://platform.claude.com/docs/en/manage-claude/workload-identity-federation)，这样你就无需向其提供 Anthropic API 密钥。你需要在 Anthropic 组织中拥有管理员角色。

1. **信任 Tuist。** 表单会显示你账户的颁发者 URL 和主题前缀。在 Claude Console 中，打开 [工作负载身份](https://platform.claude.com/settings/workload-identity-federation)，点击 **连接工作负载**, 选择 **自定义 OIDC**, ，并使用作用域 `workspace:developer` 输入它们。将向导创建的服务账号添加到环境的工作区中。
2. **输入 ID。** 组织 ID 位于 **设置 → 组织** ，工作区 ID 位于 **设置 → 工作区**. “连接工作负载”完成后会显示服务账号和联合规则 ID，工作负载身份中的规则页面也会再次显示它们。这些都不是机密信息。如果 Anthropic 拒绝了 Tuist 的令牌，Console 的 [身份验证历史记录](https://platform.claude.com/settings/workload-identity-federation?tab=history) 会显示原因。

#### 使用 API {#managed-agents-connect-api}

要从自动化进行连接，请在 [Claude Console](https://platform.claude.com/environments)中创建自托管环境，生成其密钥，并将两者发送给 Tuist：

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "anthropic_environment_id": "env_...",
    "environment_key": "<environment key>"
  }'
```

要通过 Tuist 的 API 启动会话，还需发送四个联合 ID 之一（请参阅 [无需 API 密钥即可连接](#managed-agents-federation)）或 `anthropic_api_key`。除非你传递 `"platform": "darwin"`，否则环境将在 Linux 上运行。; `vcpus`,  `memory_mb` 和 `workspace_gb` 会更改其沙盒的规格，而 `xcode_version` 会更改其 [Xcode](#xcode) macOS 沙盒的版本。

### 启动会话 {#managed-agents-sessions}

每个会话都在环境的平台上运行，除非会话请求使用其他平台。

**使用 Claude API**, 照常使用环境 ID 创建会话，并将会话元数据中的 `tuist_platform` 设置为 `macos` 或 `linux`:

```bash
curl https://api.anthropic.com/v1/sessions \
  -H "x-api-key: $ANTHROPIC_API_KEY" \
  -H "anthropic-version: 2023-06-01" \
  -H "anthropic-beta: managed-agents-2026-04-01" \
  -H "content-type: application/json" \
  -d '{
    "agent": "agent_...",
    "environment_id": "env_...",
    "metadata": {
      "tuist_platform": "macos",
      "repository_url": "https://github.com/my-org/my-app"
    }
  }'
```

`repository_url` 以及可选的 `repository_ref`（分支或提交）会让 Tuist 在代理的第一轮操作之前将公共仓库克隆到沙盒中。

**使用 Tuist 的 agent-sessions API**, Tuist 会为你创建代理和会话，并克隆连接到你的 Tuist 账户的私有 GitHub 仓库：

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-sessions" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "prompt": "Fix the failing snapshot tests",
    "platform": "darwin",
    "repository_url": "https://github.com/my-org/my-app",
    "repository_ref": "main"
  }'
```

当账户有多个环境时，传递 `agent_environment_id`。你可以使用 `GET /agent-sessions/{id}/events` 跟踪会话，使用 `POST /agent-sessions/{id}/messages` 回复，并使用 `POST /agent-sessions/{id}/archive` 结束会话。.

仓库在 Linux 上检出到 `/workspace`，在 macOS 上检出到 `/Users/runner/work`。代理完成一轮操作后，会话的沙盒会暂停，并在收到下一条消息时恢复。

### 选择会话的 Xcode {#managed-agents-xcode}

会话的 Mac 会在 Claude 运行任何工具之前启动，因此 Claude 无法自行选择 Xcode。创建会话的人会为其选择 Xcode，方式与选择 macOS 相同。Tuist 会使用以下第一个被设置的选项：

1.  Tuist 的 agent-sessions API 中 `platform` 旁边的 `xcode_version`。如果在创建会话时指定了 Tuist 不支持的版本，请求将被拒绝，并返回可供选择的版本列表。
2. 在使用 Claude API 创建会话时，会话元数据中的 `tuist_xcode_version`：

   ```json
   "metadata": { "tuist_platform": "macos", "tuist_xcode_version": "26.1.1" }
   ```

3. 当会话在环境所在平台上运行时，环境的 `xcode_version`。
4. 默认的 Xcode。

未指定平台的 Xcode 会请求 macOS。需要了解以下几点：

- **会话会保持其 Xcode 版本。** 其沙盒仅启动一次，后续的消息或元数据更改不会改变它。若要使用其他 Xcode 版本，请创建新会话。
- **Tuist 会在第一轮对话到达时检查元数据。** 如果 `tuist_xcode_version` 指定了 Tuist 未提供的 Xcode 版本，Tuist 会停止该轮对话而不启动沙盒，并记录可供选择的版本。在创建会话时，请使用 Tuist 的 agent-sessions API 获取错误信息。
- **在 macOS 环境中，Tuist 会等待而不是猜测。** 如果 Tuist 无法读取新会话的元数据，它会暂停该轮对话并重试，而不是直接启动环境的 Xcode。

> [!WARNING]
> 任何能够在拥有该环境的 Claude 工作区中创建会话的人，都可以在你的 Tuist 账户上运行会话，并可以通过会话元数据请求 macOS 及其 Xcode。请相应地限制对该工作区的访问权限。

### 无需 API 密钥即可连接 {#managed-agents-federation}

控制台会为你完成这些设置。通过 API，Tuist 的工作方式相同：每个账户在 Tuist 上都有自己的 OpenID Connect 颁发者，即 `https://tuist.dev/oidc/accounts/<account id>`，并为每次调用 Anthropic 签发一个短期令牌，该令牌会交换为有效期几分钟的 Anthropic 访问令牌。信任你的颁发者的联合规则永远不会接受 Tuist 为其他账户签发的令牌。

- 每个代理环境响应都包含 `federation_issuer_url` 和 `federation_subject` (`account:123:agent-environment:456`）。在控制台的自定义 OIDC 向导中，使用颁发者 URL 以及该确切的主体（仅允许此环境），或者使用 `account:123:*`（允许该账户的所有环境）。控制台的设置检查使用主体 `account:123:setup`，这仅通过前缀匹配允许。请使用作用域 `workspace:developer`.
- 将组织、工作区、服务账户和规则 ID 作为 `anthropic_organization_id` 发送, `anthropic_workspace_id`, `anthropic_service_account_id` 和 `anthropic_federation_rule_id`，在创建时或通过 `PATCH /agent-environments/{id}` 发送。当环境同时具有这些 ID 和 API 密钥时，Tuist 会使用联合身份验证。

> [!NOTE]
> Anthropic 会通过公共主机名的 443 端口使用 HTTPS 获取颁发者的密钥。如果你的自托管 Tuist 服务器无法从互联网访问，请选择 **内联** 控制台中的 JWKS 源，并粘贴你的服务器在 `<issuer>/jwks.json` 提供的密钥集。每当 Tuist 的签名密钥更改时（即服务器的 `TUIST_SECRET_KEY_TOKENS`（如果未设置，则为 `TUIST_SECRET_KEY_BASE`）发生更改时），请重新粘贴。

## Claude Code {#claude-code}

Claude Code 云会话是开发者从以下位置启动的会话： [claude.ai/code](https://claude.ai/code)、Claude 桌面和移动应用以及 `claude --cloud`。它们通过环境来选择会话的运行位置，因此你需要为每个要提供的平台连接一个环境。

### 连接环境 {#claude-code-connect}

1. Claude 组织的所有者会开启 **允许自托管环境** 在 [云环境](https://claude.ai/admin-settings/cloud-environments) 管理页面上。这需要 Team 或 Enterprise 计划；请参阅 Anthropic 的 [自托管环境](https://code.claude.com/docs/en/self-hosted-environments) 指南。
2. 在同一页面上，为每个平台创建一个自托管环境，并使用开发者将看到的名称，例如 **Tuist Linux** 和 **Tuist macOS**. 复制每个环境的 `ccpool_…` ID 及其环境密钥，该密钥仅显示一次。
3. 将每个环境连接到你的 Tuist 账户，将 `kind` 设置为 `claude_code` 并指定其平台：

   ```bash
   curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
     -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
     -d '{
       "kind": "claude_code",
       "platform": "darwin",
       "name": "Tuist macOS",
       "anthropic_environment_id": "ccpool_...",
       "environment_key": "<environment key>"
     }'
   ```

   使用 `"platform": "linux"` 以及另一个环境的 ID 和密钥重复上述操作。

环境将在一分钟内准备就绪以接收会话。空闲会话会保持沙盒运行 30 分钟，随后将其暂停；会话的下一条消息将恢复同一个沙盒。可通过 `max_idle_seconds`（最长 3600）更改等待时间。

### 选择 Linux 或 macOS {#claude-code-choose}

开发者在启动云会话时选择环境，从而选择平台：

- **claude.ai、桌面端和移动端应用：** 选择 **Tuist Linux** 或 **Tuist macOS** 在新会话的环境选择器中。
- **Claude Code CLI：** 在 `claude` 中运行 `/remote-env` 并按名称选择环境。然后 `claude --cloud "<task>"` 将在该环境上运行。要为单个会话选择一个环境，请传递其 ID：`claude --cloud "<task>" --environment ccpool_...`.
- **整个团队或代码仓库：** 在 Claude Code 中设置默认环境的 ID [设置](https://code.claude.com/docs/en/settings)，例如在代码仓库的 `.claude/settings.json` 中:

  ```json
  { "remote": { "defaultEnvironmentId": "ccpool_..." } }
  ```

这些环境中的会话照常使用你组织的 Claude Code 用量，其沙盒计入你的 Tuist 账户。

### 选择 Xcode {#xcode}

每个 macOS 环境都会启动一个 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>，这是默认设置，除非你使用 `xcode_version` 进行连接，例如 `"xcode_version": "26.1.1"`。要提供多个版本，请为每个版本连接一个环境并按其命名，例如 **Tuist macOS · Xcode 26.1.1**. 然后开发者通过选择环境来选择 Xcode。

要将环境迁移到另一个 Xcode，请更新它：

```bash
curl -X PATCH "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments/<id>" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "xcode_version": "27.0" }'
```

新会话将使用新的 Xcode，而已拥有沙盒的会话将保留其原有沙盒。设置为 `null` 会恢复为默认值。这同样适用于托管代理环境，其会话也可以 [选择自己的](#managed-agents-xcode).

### 更快的会话启动和构建 {#claude-code-caching}

- **Tuist 缓存：** 会话会获取 `TUIST_URL`，如果你的账户在同一机架中有缓存，还会获取 `TUIST_CACHE_ENDPOINT`。会话中的 Tuist CLI 和 `tuist_ex` Mix 任务会使用会话的身份令牌自动登录。请参阅身份验证指南中的 <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code 会话</.localized_link>。
- **缓存的检出：** 当你账户的 Tuist GitHub 应用可以读取会话的代码仓库时，新会话将从 Tuist runner 使用的同一个缓存检出开始，因此它只会拉取缺少的提交，而不是进行克隆。会话结束时，它会返回默认分支最新提交的对象，这使得即使是不在 Tuist 上运行 CI 的代码仓库也能保持缓存检出为最新状态。只有 GitHub 报告的默认分支提交才会更新它；会话自身的分支永远不会更新。禁用沙盒或卸载该应用即可停止此功能。
- **macOS：** Mac 会与每个虚拟机共享 Claude Code 构建会话的运行环境，因此新会话无需重新下载。

## 从任意 Claude Code 会话使用 Mac sidecar {#remote-mac}

在 Linux 上运行的 Claude Code 会话（例如 Anthropic 托管环境中的云端会话），仍可将用作 Mac sidecar 的 Tuist macOS 沙盒用于构建和测试 Apple 平台代码，如<.localized_link href="/guides/features/sandboxes#coding-agents">编码代理的 Mac sidecar</.localized_link>中所述。与 **Tuist macOS** 环境不同，会话会保留其自身的环境。

在 **Tuist Linux** 环境中无需进行任何设置：Tuist CLI 和 Tuist MCP 服务器已安装完毕，并使用会话的身份进行登录。

对于 Anthropic 托管环境中的云会话：

1. 让 Tuist <.localized_link href="/guides/features/agentic-coding/mcp">MCP 服务器</.localized_link>对会话可用：在 claude.ai 中添加 `https://tuist.dev/mcp` 作为连接器并为会话启用它，或者在代码仓库已提交的 `.mcp.json` 中声明它。.
2. 在环境的 [设置脚本](https://code.claude.com/docs/en/cloud-environments#setup-scripts)，例如使用 `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist`.
3. 创建一个具有 `account:sandboxes:write` 作用域的<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>，并将其添加到环境的 [环境变量](https://code.claude.com/docs/en/cloud-environments#set-environment-variables) 为 `TUIST_TOKEN`。所有使用该环境的人都可以读取它，因此不要赋予它其他作用域，除非他们也需要使用你的缓存：Mac 上的命令获得的<.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">缓存访问权限</.localized_link>仅限于令牌所拥有的作用域，因此请添加 `ci`，以便 Mac 上的构建可以读写你的缓存。
4. 允许环境访问 Tuist。Anthropic 默认的 **受信任** 网络访问不包含 `tuist.dev`，因此请选择 **自定义**, ，保留默认域名，并将 `tuist.dev` 添加到 **允许的域名**. CLI 通过 `tuist.dev` 将会话文件上传到 Mac，因此不需要其他域名。

Mac 已安装 Tuist CLI，当通过 mise 固定了项目自身的版本时，它会运行该版本；Tuist 4.218.0 及更高版本会在每个命令中自动登录你的账户缓存。

### 就绪 Mac {#remote-mac-snapshots}

将 `[sandbox.macos]` 设置提交到仓库，用于<.localized_link href="/guides/features/sandboxes#ready-macs">就绪 Mac</.localized_link>，它适用于所有 agent 并具有最高优先级。或者，一个 **Tuist Linux** 环境可以提前准备这些 Mac。通过 API（在 `PATCH /api/accounts/{account}/sandboxes/agent-environments/{id}` 上设置 `macos_setup_script`）配置其 macOS 设置脚本，例如：

```bash
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App -destination 'platform=iOS Simulator,name=iPhone 17'
```

当 Claude 为连接到你的某个 Tuist 项目的仓库创建 Mac 时，`create_sandbox` 会获取该仓库，Mac 会从该仓库的 Xcode 快照启动：默认分支被克隆到 `~/work/<name>`，脚本已在那里运行，并且构建产物已就位。第一次 `tuist sandbox sync` 仅发送与该提交不同的文件，因此 Xcode 只重新构建它们更改的内容。仓库的首台 Mac 和 Xcode 以基础状态启动，并在空闲 Mac 上构建快照，耗时最长一小时，供后续 Mac 使用。更改脚本、Xcode 或镜像会触发重新构建。快照保留镜像自带的模拟器，并移除脚本创建的模拟器，每台 Mac 在运行时会立即启动镜像中最新的 Pro iPhone 模拟器（Xcode 27.2 上的 iPhone 18 Pro），因此在第一次构建结束时它就绪；在脚本中也为该模拟器进行构建，以便会话中针对该模拟器的构建能复用快照中的产物。

任务完成后，Claude 会删除该 Mac。遗留的 Mac 在空闲时会暂停，暂停 30 天后将被删除。以这种方式创建的 Mac 会与其他沙盒一样，计入你的 Tuist 账户用量。
