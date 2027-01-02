---
{
  "title": "沙盒",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "为代码智能体提供的 Linux 和 macOS 虚拟机。Tuist 沙盒在空闲时暂停，恢复时文件、构建产物和工具均完好无损。"
}
---
# 沙盒 {#sandboxes}

沙盒是一个虚拟机，编程智能体在其中运行命令并编辑文件。每个智能体会话都有自己的沙盒，在会话期间保留其代码检出、构建产物和已安装的工具。当智能体空闲时，沙盒会暂停；下一条消息会使其从暂停处恢复。

沙盒与 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> 运行在同一集群上，紧邻你团队的 <.localized_link href="/guides/features/cache">缓存</.localized_link>，因此智能体的构建可以使用与你的 CI 和本地机器相同的缓存产物。

每个 Tuist 账户均可使用 Linux 和 macOS 沙盒。你可以从以下位置使用它们：

- **<.localized_link href="/guides/features/sandboxes/amp">Amp</.localized_link>**: 在 Tuist 上运行 Amp 工作区的 orbs，或使用 <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac 插件</.localized_link> 为任何 Amp 线程提供 Mac 以进行 Xcode 构建.
- **<.localized_link href="/guides/features/sandboxes/claude">Claude</.localized_link>**: 在 Tuist 上运行 Claude Managed Agents 会话和 Claude Code 云会话（claude.ai、桌面和移动应用以及 `claude --cloud`）。
- **<.localized_link href="/guides/features/sandboxes/devin">Devin</.localized_link>**: 只需连接一次 Devin，其会话即可通过 Devin Outposts 在 Tuist 上运行，让 Devin 在 Mac 上为你构建和测试应用。
- **<.localized_link href="/guides/features/sandboxes/gemini">Gemini</.localized_link>**: 在 Tuist 上运行 Google Gemini 托管代理的自托管环境，支持 Linux 或 macOS。
- **<.localized_link href="/guides/features/sandboxes/pi-roam">Pi Roam</.localized_link>**: 将 Mac 或 Linux 沙盒添加为机器，即可在任意会话中使用。
- **[Tuist CLI](#cli)**: 从终端创建沙盒并在其中运行命令，或通过 API 从你自己的工具中执行。
- **[SSH](#ssh)**: `ssh tuist.run` 可使用 Tuist 个人配置中的 SSH 密钥访问沙盒，无需 CLI。

## 开始使用 CLI {#cli}

使用 `tuist sandbox` 从终端创建沙盒并在其中运行命令.

### 1. 登录 {#cli-log-in}

账户的任何成员都可以创建和管理其沙盒：

```bash
tuist auth login
```

### 2. 创建沙盒 {#cli-create}

```bash
tuist sandbox create --account <account-handle>
```

将 `<account-handle>` 替换为拥有该沙盒的账户句柄。如果在配置了完整句柄的 Tuist 项目中运行，可以省略 `--account`；此时 CLI 将使用该句柄对应的账户。

这将创建一个 Linux 沙盒。传入 `--platform macos` 可创建 Mac 沙盒。传入 `--xcode` 并指定版本，例如 `--xcode 26.1.1`，可创建包含该版本 Xcode 的 Mac 沙盒。 [Xcode](#xcode) 的 Mac；这会隐含 `--platform macos`。传递 `--vcpus` 和 `--memory-gb` 以获得更大的 [规格](#platforms), ，使用 `--guaranteed-vcpus` 为 Linux 沙盒保证更多的 [CPU](#guaranteed-cpu)，并使用 `--workspace-gb` 分配更大的磁盘。沙盒自创建起运行两小时，每次恢复后重新计算两小时；可传入 `--lifetime-minutes` 设置 5 分钟到一天之间的时长。生命周期结束后，运行中的命令会被取消，沙盒将暂停并归档，文件予以保留，因此被遗忘的沙盒不会继续占用账户容量。沙盒启动后命令即返回并打印其详细信息（包括 ID）。当所有主机都在忙时（例如 CI 任务占用了共享 Mac），服务器会等待 25 秒，若仍无可用主机则创建失败并返回 `fleet_busy`；可传入 `--wait-timeout 5m` 持续尝试最多 5 分钟（最长一小时），期间错误原因会每分钟在 stderr 中重复输出一次。

### 3. 运行命令 {#cli-exec}

```bash
tuist sandbox exec --account <account-handle> <sandbox-id> -- uname -s
```

该命令在沙盒中使用 `bash -l` 运行，如果沙盒已暂停，会首先恢复。`tuist` 会流式输出其运行期间的所有输出，并以命令的状态退出；Ctrl-C 会在沙盒中取消该命令。传递 `--cwd`, 根据需要添加 `--env NAME=VALUE` 和 `--timeout`（最长 6 小时）。如果不指定 `--timeout`，命令会在 1 小时后停止；使用 `tuist sandbox extend` 延长沙盒会将该截止时间推迟至沙盒的新过期时间，从而让你启动的服务器随沙盒持续运行。因超时或沙盒生命周期结束而停止的命令，会在输出末尾显示相应提示。

该命令独立于 `tuist` 运行，因此可以在连接断开后继续执行。为了将长时间构建适应有时间限制的工具调用（如智能体的调用），传递 `--wait <seconds>`：当时间先到时，`tuist` 会让命令继续运行，以状态码 75 退出，并打印 `tuist sandbox exec <sandbox-id> --attach <command-id> --stdout-offset … --stderr-offset …` 命令，该命令可从停止处继续输出并以命令的状态退出。

### 针对你的代码检出运行命令 {#cli-run-checkout}

`tuist exec` 会在其为本次运行创建的沙盒中，针对你的本地代码检出运行一条命令，这样测试套件或构建就能在其他地方运行，而无需你管理沙盒：

```bash
tuist exec -- npm test
```

参数会按你输入的原样传递，包括引号。要运行多个命令或管道，请将它们作为一个带引号的参数传递，例如 `tuist exec -- 'npm ci && npm test'`.

它会创建一个 Linux 沙盒（在 Mac 上使用 `--platform macos`，或使用 `--snapshot` 从 [快照](#snapshots)）启动），并像 `tuist sandbox sync` 一样将你的 Git 工作树镜像到其中，包括未提交和未跟踪的文件，然后在你运行命令的对应目录中执行该命令。输出会流式传回，`tuist` 会以该命令的状态码退出。随后沙盒会被删除，即使命令失败或你按下了 Ctrl-C。`--copy-back <path>` 会将命令写入的文件或目录（例如测试报告）带回你代码检出中的相同路径，即使在失败后也会执行。

在同一个沙盒中重复运行速度更快：传递 `--keep` 以保留首次运行创建的沙盒，然后在后续运行中使用 `--sandbox <id or name>`。每次运行只会发送发生更改的文件，并且之前运行的构建产物会保留下来，因此增量构建和测试运行器可以从停止的地方继续。`tuist exec` 永远不会删除你通过 `--sandbox` 传入的沙盒.

### 常见任务 {#cli-tasks}

这些示例假设你处于已配置的 Tuist 项目中。否则，请在每个命令中添加 `--account <account-handle>`。

| 任务 | 命令 |
| --- | --- |
| 列出沙盒 | `tuist sandbox list` |
| 显示一个 | `tuist sandbox show <id>` |
| 暂停或恢复 | `tuist sandbox pause <id>`, `tuist sandbox resume <id>` |
| 在过期后继续保持运行 | `tuist sandbox extend <id> --lifetime-minutes 240` |
| 将本地 Git 工作树的文件镜像到其中 | `tuist sandbox sync <id>` |
| 在为本次运行创建的沙盒中针对你的代码检出运行命令 | `tuist exec -- <command>` |
| 对已启动的 iOS 模拟器或 macOS 沙盒的整个屏幕进行截图 | `tuist sandbox screenshot <id> --out shot.png`, `tuist sandbox screenshot <id> --screen --out screen.png` |
| 向外或向内复制文件 | `tuist sandbox cp <id>:<path> <local-path>`, `tuist sandbox cp <local-path> <id>:<path>` |
| 删除 | `tuist sandbox delete <id> --yes` |
| 查看使用情况 | `tuist sandbox analytics` |
| 查看本计费周期的费用、抵扣额与已出账金额 | `tuist sandbox usage`，或 `GET /api/accounts/{handle}/sandboxes/usage` |

添加 `--json` 以获取机器可读的输出。有关所有选项，请参阅 <.localized_link href="/cli/sandbox">CLI 参考</.localized_link>。如果要从代码中驱动沙盒，请通过 [Tuist API](https://tuist.dev/api/docs) 下的 `/api/accounts/{account_handle}/sandboxes` 使用相同的操作，或者让代理通过 <.localized_link href="/guides/features/agentic-coding/mcp">MCP</.localized_link> 使用它们.

无法进行交互式登录的工具（例如在 macOS 沙盒中构建的代理插件）可以使用具有 `account:sandboxes:write` 权限的<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>进行身份验证。它可以执行账户成员能做的所有操作：创建沙盒、在其中运行命令，以及暂停、恢复、归档和删除它们。集成设置以及在为集成提供服务的沙盒中运行命令仍由账户管理员负责。

### 在浏览器中打开 HTTP 应用 {#https-ports}

在配置了 HTTPS 沙盒 URL 的服务器上，暴露 macOS 或 Linux 沙盒中的 HTTP 端口：

```bash
tuist sandbox expose <sandbox-id> 3200
```

该命令会输出一个稳定的 HTTPS URL 并退出。在浏览器中打开它并登录 Tuist。每个查看者都需要获得在该沙盒中运行命令的权限；仅复制 URL 无法授予访问权限。HTTP 流和 WebSocket 通过同一个 URL 工作。

单独启动应用程序并使其保持运行。暴露端口不会启动它、恢复暂停的沙盒（除了 [持久化沙盒](#persistent) 使用 `wake=true` 暴露的端口），或延长其生命周期：当生命周期结束时，沙盒会暂停，应用程序停止，URL 会显示发生时间以及如何恢复。`tuist sandbox expose` 会打印沙盒过期时间；运行 `tuist sandbox extend` 可使其继续运行，或运行 `tuist sandbox port-forward --keep-alive` 在端口转发期间持续延长其生命周期。例如，使用 `tuist sandbox exec` 在前台启动已安装的 `serve-sim`，如果希望 CLI 在命令继续运行的同时返回，请使用 `--wait`。保持启用 serve-sim 自身的远程访问身份验证：使用 `--auth-token` 的版本需要在 HTTPS URL 上匹配 `#token=…` 片段。Tuist 会在登录过程中保留该片段，并透传应用程序的身份验证标头和 Cookie；它不会替代 serve-sim 的身份验证。请勿将应用程序机密放在 URL 查询字符串中。

```bash
tuist sandbox ports <sandbox-id>
tuist sandbox unexpose <sandbox-id> 3200
```

撤销 URL 会使应用保持运行，拒绝新请求，并在 45 秒内关闭现有流。再次公开该端口会生成不同的 URL。URL 在暂停/恢复后仍然存在，但只有正在运行且未过期的沙盒才可访问。浏览器授权最多持续一小时；重新加载以再次登录。注销用于打开 URL 的 Tuist 会话、失去沙盒访问权限或更改组织的 SSO/MFA 要求也会使其授权失效。网关重启后流必须重新连接；这与可恢复的 CLI TCP 转发不同。

程序通过端口暴露生成的访问令牌来访问 URL，无需登录。`tuist sandbox ports --json` 和 API 会将其作为 `access_token` 返回，同时返回 `access_url`，即包含 `tuist_port_token` 查询参数的 URL。你可以将令牌作为 `X-Tuist-Port-Token` 请求头发送，或者直接打开 `access_url`；在浏览器中打开该 URL 会将令牌保存在 Cookie 中，有效期为一小时。Tuist 会在请求到达你的应用之前移除该令牌。每个令牌归属于列出或暴露该端口的用户，且仅在其仍具有沙盒访问权限时有效：一旦用户离开组织、权限被更改为仅限创建者或更受限的访客权限，令牌将立即失效。通过 OAuth 应用、代理注册、Amp 工作区连接、Claude Code 环境或工作负载信任策略获取的令牌，在相关授权被撤销或断开连接时也会失效，其中 OAuth 应用会在 30 秒内失效。任何拥有该令牌或 `access_url` 的人都可以访问该端口，因此请务必将其作为机密妥善保管。使用 `rotate_token=true` 重新暴露端口即可撤销所有现有令牌；取消暴露端口同样会撤销这些令牌。

要与任何拥有 URL 的人共享应用程序，且无需登录或令牌，请使用 `visibility=public` 进行暴露。再次使用 `visibility=members` 暴露以将其恢复为私有。公共 URL 可被互联网上的任何人访问，因此只有在应用程序具有自己的身份验证或不包含任何私有信息时，才将其设为公共。

Tuist 会拒绝来自其他源对沙盒 URL 的请求，例如其他网站上的脚本或桌面应用的窗口。对于客户端位于其他源的公共 URL，请使用 `cross_origin=true` 将其公开 (`PUT .../ports/{port}?visibility=public&cross_origin=true`，或在 `expose_sandbox_port` 中使用 `cross_origin: true`）。这些请求会在没有任何 Tuist 登录或令牌的情况下到达你的应用，并由应用自身的 CORS 标头决定其他源可以读取的内容。成员 URL 永远不会接受此类请求。

使用 `--json` 获取结构化结果。API 提供 `PUT`（带有可选的 `visibility` 和 `rotate_token` 查询参数）、`DELETE /api/accounts/{account_handle}/sandboxes/{sandbox_id}/ports/{port}` 和 `GET .../ports`。MCP 提供 `expose_sandbox_port`, `list_sandbox_ports` 和 `unexpose_sandbox_port`。这些 URL 不会替代 Amp 的门户，且无法嵌入 iframe。不支持 Service Worker。

### 沙盒内的 Tuist {#tuist-in-sandbox}

macOS 沙盒附带 Tuist CLI。当你的项目通过 mise 固定 Tuist 版本时（`mise.toml` 或 `.tool-versions`), `tuist` 将运行该版本，并在命令首次需要时安装它。你使用 `tuist sandbox exec` 启动的每个命令都将 mise 的 shims（`$HOME/.local/share/mise/shims`）放在 `PATH` 的最前面，而镜像中的 Tuist 放在最后，因此 `tuist` 和你的其他 mise 工具会在你的命令和 Xcode 构建阶段（例如 scheme 的 post-actions）中运行。每台 Mac 还在 `/opt/tuist/agent-guide.md` 处附带了一份面向编码代理的指南，该指南由其镜像生成：包含其 Xcode 和模拟器、仓库位置以及就绪快照中包含的内容。在 Mac 上运行的 Claude Code、Codex 和 Amp 会从它们的指令文件中找到该指南。

你使用 `tuist sandbox exec` 启动的每个命令也会获得 Tuist runner 所拥有的内容，因此沙盒中的构建会使用你账户的<.localized_link href="/guides/features/cache">缓存</.localized_link>，而无需你传递凭据：

- `TUIST_URL`，以及在沙盒主机可以访问它的地方（例如在 macOS 上），同一机架中缓存的 `TUIST_CACHE_ENDPOINT`。
- `TUIST_OIDC_TOKEN`，该命令的短期身份令牌。Tuist CLI 4.218.0 及更高版本会自动使用它登录；对于 4.215.0 到 4.217.x 版本，请先在同一命令中运行 `tuist auth login`。

该令牌为每个命令生成，且只能在该命令运行时交换为 Tuist 令牌，因此沙盒永远不会持有长期凭据。它授予的权限绝不会超过启动该命令的人员或令牌对缓存所能执行的操作：对于只有令牌可以写入其缓存的账户，成员只能获得读取权限；而账户令牌需要缓存作用域（例如 `ci`）以及 `account:sandboxes:write`，沙盒才能使用缓存。你通过 `--env` 传递的变量具有优先权。

## 通过 SSH 连接 {#ssh}

使用普通的 `ssh` 和 Tuist 个人配置中的 SSH 密钥访问沙盒，无需 Tuist CLI。

```bash
ssh tuist@tuist.run
```

首次连接时，在接受前请检查 ssh 显示的主机密钥指纹是否为 `SHA256:6VIg9iEeqjM+pdowZfik8EWTGog+OE4N5V8KL7m6DBQ`。如果你的密钥尚未添加到个人配置中，终端会打印一个链接和一段代码。打开该链接，登录 Tuist，确认页面显示相同的代码并点击批准。随后页面会显示一个确认代码：将其输入终端，同一个 SSH 会话将继续。请务必只打开你自己终端打印的链接，切勿分享确认代码。你也可以在以下位置添加密钥： **个人设置 > SSH 密钥**, 并在那里或使用 `ssh-key rm` 移除密钥。不支持安全密钥（`sk-` 密钥）。

使用 `ssh tuist@tuist.run` 打开沙盒管理提示符。`ssh tuist.run` 会发送你的本地用户名，如果你仍有关联的个人账户，该用户名可用于选择沙盒。在提示符处，运行 `ls` 以查找你的组织标识和沙盒名称：

| 命令 | 功能说明 |
| --- | --- |
| `ls` | 列出你所属所有账户中的沙盒 |
| `new --account my-org` | 在 `my-org` 中创建 Linux 沙盒 |
| `ssh my-org+my-app` | 在 `my-org` 的 `my-app` 中打开 shell |
| `whoami` | 显示你的密钥将你登录为哪个用户 |
| `ssh-key ls`, `ssh-key rm <fingerprint or name>` | 列出或移除个人配置中的 SSH 密钥 |
| `help` | 列出所有命令 |

你也可以从终端列出或创建沙盒，例如 `ssh tuist@tuist.run ls --json` 或 `ssh tuist@tuist.run new --account my-org --macos`.

使用 `--name my-app` 自定义名称，而不是使用系统生成的名称（如 `brisk-otter`）。添加 `--repository <owner/name>` 以关联该组织中某个项目的代码仓库。Linux 沙盒会从仓库的 `[sandbox.linux]` 预构建启动，代码检出目录位于 `/workspace/amp/repo`。使用 `--macos` 时，你将获得一个 [就绪的 Mac](#ready-macs) 代码检出目录位于 `~/work/<name>`.

要直接连接，请将组织标识放在 `+` 之前，将沙盒名称、ID 或唯一 ID 前缀（至少四个字符）放在其后。如果没有关联的个人账户，单独使用名称会打开管理提示，而不是选择沙盒。在脚本中，带有 `ls` 的单独目标会列出沙盒而不是文件。

```bash
# Open a shell, resuming the sandbox if paused
ssh my-org+my-app@tuist.run

# Run one command and return its exit status
ssh my-org+my-app@tuist.run make test
```

在 Linux 上，你以 `/workspace` 中的 `user` 身份登录；在 macOS 上，则以沙盒命令运行时的用户身份登录。只要保持连接，沙盒就会保持唤醒状态。访问权限遵循与 CLI 相同的规则：你需要有在沙盒中运行命令的权限，如果移除密钥、离开组织，或者组织的 SSO 或双因素认证要求发生变更，已打开的会话将在两分钟内关闭。目前尚不支持 `scp` 和 `sftp`。

要在你的计算机上打开沙盒的端口（例如开发服务器的端口），请使用 `-L` 进行转发:

```bash
ssh -L 3000:localhost:3000 my-org+my-app@tuist.run
```

然后打开 `http://localhost:3000`。只能转发沙盒自身的端口。在 Linux 上，转发的连接会在一小时后断开，客户端会自动重新建立连接。

若要在 Mac 上使用自己的 SSH 密钥克隆私有仓库，请使用 `ssh -A` 进行连接。连接期间，沙盒会使用你笔记本电脑的 SSH 代理，且密钥不会离开你的电脑，因此可以正常执行 `git clone git@github.com:owner/repo.git`。任何能在该沙盒中运行命令的人，在你连接期间都可以使用你的代理，因此请仅将其转发到受信任的沙盒。Linux 沙盒目前尚不支持代理转发。若要复制文件，可通过命令管道传输，例如 `ssh my-org+my-app@tuist.run 'cat > notes.txt' < notes.txt`.

使用 OpenSSH 10 或更高版本时，你也可以使用 `ssh <name>.tuist.run` 连接。由于 SSH 不会告诉服务器你输入的主机名，因此请在任何设置 `User` 的 `Host *` 块上方添加一条规则，将其作为用户名发送一次:

```bash
tuist sandbox ssh-config >> ~/.ssh/config
ssh my-app.tuist.run
```

该规则适用于所有沙盒，包括你后续创建的沙盒。使用 `ssh -V` 检查你的版本.

如果你有多个 SSH 密钥，ssh 会依次提供它们，Tuist 会使用你个人配置中的第一个密钥让你登录。要选择特定密钥，请添加到 `~/.ssh/config`:

```text
Host tuist.run *.tuist.run
  IdentitiesOnly yes
  IdentityFile ~/.ssh/id_ed25519
```

## 面向编程代理的 Mac 边车 {#coding-agents}

在 Linux 上运行的编程代理（如云端代理会话）能够在 macOS 沙盒中构建、测试和运行 Apple 平台代码，同时继续在本地编辑文件。我们将此称为 *Mac 边车*: 代理仅在验证自身工作时才会调用 Mac。在 Amp 中，请安装 <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac 插件</.localized_link>。对于 Claude Code 或 Cursor 等其他代理：

1. 将代理连接到 Tuist <.localized_link href="/guides/features/agentic-coding/mcp">MCP 服务器</.localized_link>。它的 `create_sandbox` 工具会告诉代理如何驱动 Mac。
2. 在代理运行的位置安装 Tuist CLI，例如在环境的设置脚本中：`mise use -g tuist@latest`，或 `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist` (`tuist-linux-aarch64`（在 ARM 上）。
3. 对 CLI 进行身份验证。MCP 服务器的登录不会传递给它，因此要么以账户成员身份运行 `tuist auth login`，要么将 `TUIST_TOKEN` 设置为具有 `account:sandboxes:write` 作用域的<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>。
4. 如果环境限制了网络访问，请放行 `tuist.dev`。CLI 通过该域名将文件上传到 Mac，因此无需放行其他域名。
5. 你也可以允许 agent 在无需每次询问的情况下创建和删除 Mac。Agent 在调用 `create_sandbox` 前会询问，因为 Mac 会占用你账户的配额；在调用 `delete_sandbox` 前也会询问，因为该操作不可撤销。在 Claude Code 中，可以在 `.claude/settings.json` 里允许这两项操作，使用你注册 MCP server 时的名称（此处为 `tuist`）：

   ```json
   {
     "permissions": {
       "allow": ["mcp__tuist__create_sandbox", "mcp__tuist__delete_sandbox"]
     }
   }
   ```

若要让 agent 执行设置，请向其提供以下提示词：

```text
Set up this environment so you can build and test this project on a Tuist macOS sandbox.

Read https://tuist.dev/en/docs/guides/features/sandboxes#coding-agents and follow its "Mac sidecar for coding agents" section. It's the current Tuist guide for this, so prefer it over anything you remember about Tuist.

You're done when you have created a Mac with create_sandbox, synced this repository to it with tuist sandbox sync, run the project's build there with tuist sandbox exec, and deleted the Mac.

Ask me before anything that needs my login or approval, such as tuist auth login. If a step fails or is blocked, stop and tell me which step you reached and the exact error, without secrets.
```

Agent 会为每个任务创建一台 Mac，并配置 [Xcode](#xcode) 项目锁定的版本：`create_sandbox` 会列出可供选择的 Xcode 版本，并指示 agent 读取项目的锁定版本（如 `.xcode-version`）。在执行每条命令前，它会运行 `tuist sandbox sync`。它会复制 Git 未忽略的文件（无论是否已提交），后续则只复制发生更改的文件。Mac 上已经预装了 [Tuist](#tuist-in-sandbox)，以及项目锁定的版本（如果有锁定），并已登录你账户的缓存。Agent 会读取一次 Mac 的使用指南。随后，agent 使用 `tuist sandbox exec` 运行 `xcodebuild` 等命令，在模拟器中启动应用，并通过 MCP server 的 `get_sandbox_screenshot` 或 `tuist sandbox screenshot` 向你展示界面，使用 `tuist sandbox cp` 将构建好的应用等结果复制回来，并在任务完成后删除 Mac。Mac 在最后一次命令执行后会保持运行 10 分钟，以便下一条命令能立即开始；使用 `tuist sandbox pause` 可以更早地释放它。闲置的 Mac 随后会暂停，在其两小时的生命周期结束时被归档，并在 14 天后被删除；在执行长时间构建前，agent 会延长其生命周期。

仅使用 MCP server 而没有 Tuist CLI 的 agent，依然可以通过 `start_sandbox_command` 在 Mac 上运行命令，并使用 `read_sandbox_command` 查看结果。由于 MCP 工具无法访问 agent 的本地文件，它只能构建 Mac 上已有的内容：如果你的账户为该仓库准备了 Mac，且创建时指定了 `repository`，则包含该仓库的默认分支；否则没有任何内容，因此 agent 需要自行克隆所需文件。

## 为仓库准备就绪的 Mac {#ready-macs}

为仓库创建的 Mac 启动后即可直接构建：默认分支已克隆至 `~/work/<name>`，你的预构建脚本已在该目录运行，且构建产物已就位。任何请求带该仓库的 Mac 的 agent 都会获得一台，无论是通过 MCP server 的 `create_sandbox` 并指定 `repository`、使用 Amp 的 <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac 插件</.localized_link>，还是使用 `tuist sandbox create --repository owner/name`。.

1. 授予 Tuist 仓库访问权限：
   - **GitHub**: 将仓库连接到你的某个 Tuist 项目（Project settings → Integrations）。Tuist 会使用你的 GitHub App 安装来读取和克隆它。
   - **GitLab** （GitLab.com 或自管理）：将 API 访问令牌添加到你的账户的 <.localized_link href="/guides/features/runners/ci-providers/gitlab-ci">GitLab CI 连接</.localized_link>（Settings → Integrations）。在 GitLab 中将其创建为具有 **Reporter** 角色以及 `read_api` 和 `read_repository` 权限范围的项目或组访问令牌。Tuist 会读取 `tuist.toml`，其构建 Mac 将使用该令牌克隆默认分支。请参阅 [GitLab 仓库](#gitlab-repositories).
2. 提交这些脚本，并在仓库默认分支根目录的 <.localized_link href="/references/tuist-toml#sandbox">`tuist.toml`</.localized_link> 中命名它们：

   ```toml
   [sandbox.macos]
   prebuild = "scripts/sandbox-prebuild"
   boot = "scripts/sandbox-boot"
   ```

   这两个路径均相对于仓库根目录，且必须具有可执行权限。两者均可省略。
3. 你还可以选择锁定 [Xcode 和 macOS](#repository-toolchain) 版本，以便仓库的 Mac 启动时使用。

**`prebuild`** 用于准备 Mac。Tuist 会在空闲的构建 Mac 上运行它，环境为默认分支的克隆目录，设置了 `TUIST_SANDBOX_SNAPSHOT=1`，并已登录你账户的<.localized_link href="/guides/features/cache">缓存</.localized_link>。该过程最多运行一小时，随后保存 Mac 的磁盘状态。请在此处安装工具和依赖项，生成项目并进行构建：

```bash
#!/usr/bin/env bash
set -euo pipefail
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App \
  -destination "platform=iOS Simulator,name=iPhone 18 Pro"
```

为镜像中最新的 Pro iPhone 构建（如 Xcode 27.2 上的 iPhone 18 Pro）：每台准备好的 Mac 在运行时会立即启动该模拟器。请勿在预构建中放入机密信息：它会保留脚本在磁盘上留下的所有内容。

**`boot`** 会在为仓库创建的每台 Mac 上运行，以使用 Mac 的人员或 agent 身份，在第一条命令执行前从克隆目录运行，且仅在冷启动后再次运行（暂停的 Mac 会保留内存）。请在此处启动服务并登录需要用户自身凭据的服务。它最多运行两分钟，其输出会显示在第一条命令的输出之前。

`prebuild` 留下的快照即为该仓库的 **预构建**. 为仓库创建的第一台 Mac，或为尚未有预构建的 Xcode 创建的第一台 Mac，会以裸机状态启动：它会克隆默认分支并自行运行 `prebuild`，同时构建 Mac 会为后续的 Mac 运行预构建。它的命令（包括 `tuist sandbox sync`）会等待该过程完成并显示脚本的输出。

首次对准备好的 Mac 执行 `tuist sandbox sync` 时，只会发送与预构建提交不同的文件，因此 Xcode 只会重新构建受更改影响的部分。当缺少预构建（新的 `prebuild` 路径、新的 Xcode 或新镜像）时，Tuist 会自动运行预构建；在为仓库创建 Mac 期间，如果默认分支的提交更改了 `prebuild` 脚本，也会自动运行。它不会因为默认分支有更新就自动运行：请<.localized_link href="/guides/features/sandboxes#prebuilds-from-ci">从 CI 运行预构建</.localized_link>或<.localized_link href="/guides/features/sandboxes#prebuild-schedule">设置计划任务</.localized_link>，以保持 Mac 与默认分支同步。 **沙盒 → 预构建** 页面列出了每个仓库的预构建脚本、最新预构建的提交，以及每次预构建的输出、耗时和 Mac 准备就绪所需的时间。

每次预构建都在构建 Mac 上运行，通常需要 5 到 10 分钟，并按普通 macOS sandbox 分钟数计费，与为仓库创建的 Mac 计费方式相同。

### GitLab 仓库 {#gitlab-repositories}

通过主机和路径命名 GitLab 项目，例如 `gitlab.com/group/subgroup/app` 或 `gitlab.example.com/ios/app`，或者通过其克隆 URL。主机必须是你的账户的 GitLab CI 连接之一。Tuist 需要该连接的 API 访问令牌来读取项目；GitLab runner 本身不参与。

与 GitHub 相比，有一些不同之处：

- **该令牌仅传递给构建 Mac。** 它是其能读取的每个项目的长期凭据，因此 Tuist 会将其传递给运行预构建的构建 Mac，只有账户管理员才能访问这些 Mac，而绝不会传递给为人员或代理创建的 Mac。将项目或组访问令牌限制为你准备的项目，可以保持这种暴露范围很小。
- **没有预构建的 Mac 启动时没有克隆。** 一旦 `tuist sandbox sync` 发送了签出，它仍然会运行 `boot`，但它本身不会运行 `prebuild`。请先运行预构建，例如从 CI 运行。
- **没有预构建计划。** GitLab 项目不连接到 Tuist 项目，因此请运行预构建 [从 CI](#prebuilds-from-ci)，例如从计划的管道运行。当 `prebuild` 脚本更改时，Tuist 仍然会运行一个。

### 从 CI 运行预构建 {#prebuilds-from-ci}

你可以在合适的时候从 CI 运行预构建：例如在合并到默认分支后、每晚定时运行，或在更改预构建脚本后。使用 `--wait` 参数时，任务会打印预构建脚本的输出，并在预构建失败时使任务失败，这样脚本出错就会显示为 CI 任务失败。例如，在 GitHub Actions 中，使用具有 `account:sandboxes:write` 权限的账户 token：

```yaml
name: Sandbox prebuild
on:
  push:
    branches: [main]
  schedule:
    - cron: "0 3 * * *"
jobs:
  prebuild:
    runs-on: ubuntu-latest
    steps:
      - uses: jdx/mise-action@v2
        with:
          mise_toml: |
            [tools]
            tuist = "latest"
      - run: tuist sandbox prebuilds create ${{ github.repository }} --account my-account --xcode 27.2 --wait
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```

在 GitLab CI 上，使用 `$CI_SERVER_HOST/$CI_PROJECT_PATH` 命名项目，并在默认分支上运行作业，例如从计划的管道运行：

```yaml
# .gitlab-ci.yml
sandbox-prebuild:
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    - tuist sandbox prebuilds create "$CI_SERVER_HOST/$CI_PROJECT_PATH" --account my-account --xcode 27.2 --wait
```

将 `TUIST_TOKEN` 设置为掩码 CI/CD 变量。在 Buildkite 上，传递管道的仓库 URL，这适用于 GitHub 和 GitLab 上的仓库：

```yaml
# .buildkite/pipeline.yml
steps:
  - label: "Sandbox prebuild"
    if: build.branch == pipeline.default_branch
    command: tuist sandbox prebuilds create "$BUILDKITE_REPO" --account my-account --xcode 27.2 --wait
```

`tuist sandbox prebuilds` 和 `tuist sandbox create --repository` 需要 Tuist 4.220 或更高版本。命名 GitLab 项目或克隆 URL（如这些 GitLab CI 和 Buildkite 示例中所示）需要 Tuist 4.221 或更高版本。账户成员和具有 `account:sandboxes:write` 权限范围的账户令牌可以在任何地方启动预构建：

| 位置 | 方式 |
| --- | --- |
| CLI | `tuist sandbox prebuilds create owner/name` 或 `gitlab.com/group/app` (`--xcode 27.2`, `--os macos-26`, `--wait`) |
| API | 使用 `{"repository": "owner/name", "platform": "darwin"}`（或 GitLab `<host>/<path>`）向 `POST /api/accounts/<account>/sandboxes/prebuilds` 发送请求，并可选择指定 `"xcode_version"` 和 `"os_version"` |
| MCP | `create_prebuild` |

如果没有指定 Xcode 或 macOS，预构建将使用仓库 [锁定的](#repository-toolchain)组合，若未固定则使用默认 Xcode。即使最新预构建刚完成或上一小时内曾有失败，显式预构建仍会运行。当相同脚本和镜像的预构建正在运行时，接口会返回 `409` 及 `prebuild_in_progress` 代码。可在以下位置查看预构建及其脚本输出： **沙盒 → 预构建**, `tuist sandbox prebuilds list` 和 `show <id>`，或 `GET /api/accounts/<account>/sandboxes/prebuilds/<id>`.

### 按计划预构建 {#prebuild-schedule}

若要由 Tuist 自动保持预构建最新，请打开与该仓库关联的项目设置，并选择 **沙盒预构建** 计划：每 6 小时、每天或每周。当该仓库正在使用 Mac 时，一旦最新预构建达到该时长且默认分支有更新，Tuist 就会运行新的预构建。仓库 [锁定的](#repository-toolchain) Xcode 和 macOS 的预构建会在账户使用任何 Mac 时保持最新；其他 Xcode 的预构建仅在 Mac 使用该仓库和镜像时刷新。计划默认关闭，因为每次预构建都会计费；当账户的多个项目关联到该仓库时，将应用最频繁的计划。 **沙盒 → 预构建** 页面显示每个仓库的计划，并提供设置该计划的项目链接。

拥有项目更新权限的用户和代理也可通过以下方式更改计划：

| 界面 | 每日计划 |
| --- | --- |
| CLI | `tuist project update account/project --sandbox-prebuild-interval-hours 24` |
| API | `PUT /api/projects/account/project` 并附带 `{"sandbox_prebuild_interval_hours": 24}` |
| MCP | `update_project` 并附带 `account_handle`, `project_handle` 以及 `sandbox_prebuild_interval_hours: 24` |

使用 `6` 表示每 6 小时，`24` 表示每天，`168` 表示每周，或 `0` 表示禁用计划重建。省略该字段则保持计划不变。该计划适用于关联仓库的 Linux 和 macOS 预构建。可通过 API 的项目响应或 MCP 的 `get_project` 读取；禁用的计划会返回 `null`。计划预构建会产生常规沙盒使用费用。

如果账户在 24 小时内未创建或激活 Mac，自动 macOS 预构建将暂停，并在恢复使用 Mac 后重新生效。Linux 沙盒使用不会保持 macOS 计划处于活动状态。预构建工作节点和远程执行不计入沙盒使用，因此预构建无法维持自身的计划运行。Linux 预构建由沙盒使用需求触发，而非通过后台计划运行。显式预构建请求（包括 CI 任务）无论是否处于非活动状态都会继续运行；需单独禁用这些 CI 任务以停止计费。

### 固定 Xcode 和 macOS {#repository-toolchain}

仓库 Mac 启动的每个 Xcode 和 macOS 都有其独立的预构建。要将某个组合设为仓库的固定组合，请将其添加到同一张表中：

```toml
[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
xcode = "27.2"
os = "macos-26"
```

`xcode` 是精确的 [Xcode](#xcode) 版本，`os` 是 [macOS 版本](#macos-version)，即 `xcode_version` 和 `os_version` 所取的值。两者均可省略：不指定 `xcode` 时 Mac 将启动默认 Xcode，不指定 `os` 时将使用 Xcode 镜像运行的 macOS。

- **为仓库创建且未指定 Xcode 或 macOS 的 Mac 将启动固定的组合**, 未指定组合的预构建也是如此，例如 `tuist sandbox prebuilds create owner/name`.
- **指定了自身 Xcode 或 macOS 的 Mac 将使用指定的版本。** 如果存在该组合的预构建，则从该预构建启动；否则在首个命令前自行运行预构建脚本。
- **Tuist 不支持的组合将被拒绝**, ，而不会启动其他工具链：此时为仓库创建 Mac 或预构建会失败，并提示你可选择的组合，直到固定组合更改为止。

仓库的 `[sandbox.macos]` 设置会替换该仓库的 Claude Code 环境 <.localized_link href="/guides/features/sandboxes/claude#remote-mac-snapshots">macOS 设置脚本</.localized_link>。预构建使用常规 macOS 沙盒分钟数。

## Linux 和 macOS {#platforms}

**Linux** 沙箱运行 Ubuntu 24.04。每个 Linux 沙箱拥有 16 个 vCPU，并可突发使用其所在机器的空闲核心，因此其规格决定了内存大小：

- 2 GiB 内存（`--vcpus 1 --memory-gb 2`)
- 4 GiB 内存（`--vcpus 2 --memory-gb 4`，默认）
- 8 GiB 内存（`--vcpus 4 --memory-gb 8`)
- 16 GiB 内存（`--vcpus 8 --memory-gb 16`)
- 32 GiB 内存（`--vcpus 16 --memory-gb 32`)
- 44 GiB 内存（`--vcpus 16 --memory-gb 44`)

**macOS** 沙箱运行于搭载 Xcode 的 Apple 芯片上：

- 8 vCPU，8 GiB 内存（默认）
- 8 vCPU，16 GiB 内存
- 8 vCPU，24 GiB 内存

### 保证 CPU {#guaranteed-cpu}

每个 Linux 沙箱每 GiB 内存保证获得四分之一个 vCPU，例如 8 GiB 内存对应 2 个 vCPU，并可额外使用机器上的空闲核心，最多可达 16 个 vCPU。这非常适合代理，因为它们大部分时间在等待，然后突发进行构建。当构建需要在繁忙的机器上获得更稳定的 CPU 时，可以在创建沙箱时为其保证 1、2、4 或 8 个 vCPU；它将获得该保证值与内存保证值中的较大者：

| 位置 | 方式 |
| --- | --- |
| CLI | `tuist sandbox create --guaranteed-vcpus 4` |
| API 和 MCP `create_sandbox` | `"guaranteed_vcpus": 4` |

- **保证值是下限，而非上限。** 拥有 4 个保证 vCPU 的沙箱在核心空闲时仍可突发至 16 个。在资源竞争时，每个沙箱按其保证比例获得 CPU。
- **计费以此为最低标准。** 运行中的沙箱按其实际使用的 CPU 计费，但绝不会低于其保证值。
- **沙箱在其生命周期内保持该保证值。** 如需更改，请创建新沙箱。
- **macOS 沙箱始终拥有其完整的规格**, 因此不需要单独设置保证值。

### 内存突发 {#memory-bursting}

Linux 沙盒的规格即其保证的内存额度。当进程需要更多内存时，只要宿主机有可用空间，沙盒最多可扩展至 16 GiB，并在突发结束后约 25 秒内将内存释放回宿主机。你无法自行设置此上限。

- **计费将按其规格内存与实际使用内存中的较大值计算**, 实际使用内存以虚拟机实际占用的内存为准。系统会优先释放空闲文件缓存，因此这部分不计费。
- **正在运行的命令绝不会为了腾出空间而被暂停或终止。** 当宿主机内存不足时，会优先暂停那些实际占用内存超过其规格额度的闲置沙盒。
<!-- TODO: confirm how shapes of 16 GiB and more burst. -->

### 选择 Xcode {#xcode}

每个 macOS 沙盒在一个 macOS 版本上运行一个 Xcode，这在创建时由你选择。沙盒提供与 <.localized_link href="/guides/features/runners/images#macos">Tuist Runners</.localized_link> 相同的镜像，具有相同的默认值，并且沙盒会启动运行该 Xcode 和版本的 runner 配置文件所使用的镜像，因此代理将使用与你的 CI 相同的工具链和模拟器进行构建：

{{runner_macos_releases_table}}

使用 `xcode_version` 进行选择 (CLI 中的 `--xcode`），使用精确版本，与 runner 配置文件一样：

| 位置 | 方式 |
| --- | --- |
| CLI | `tuist sandbox create --xcode 26.1.1` |
| API 和 MCP `create_sandbox` | `"xcode_version": "26.1.1"` |
| Amp 的 Tuist Mac 插件 | 带 `xcode` 参数的 `tuist_mac_start` |
| Amp orbs | orb 类型 `macos-xcode-26-1-1`（请参阅 <.localized_link href="/guides/features/sandboxes/amp#xcode">Amp</.localized_link>) |
| Claude Code 与 Claude 托管代理 | `xcode_version` on the environment, or per Managed Agents session (see <.localized_link href="/guides/features/sandboxes/claude#xcode">Claude</.localized_link>) |
| Gemini 托管代理 | `xcode_version` on the environment (see <.localized_link href="/guides/features/sandboxes/gemini#connect">Gemini</.localized_link>) |

- **未指定版本时**, Mac 会获取默认版本上的默认 Xcode，就像 runner 配置文件一样，或者获取其仓库的 Xcode [锁定的](#repository-toolchain) 在为其创建时。
- **Tuist 不支持的版本将被拒绝**, 错误信息会列出你可以选择的版本，以便你了解当前可用的版本。
- **Tuist 不会读取你仓库的 `.xcode-version`.** 你或请求 Mac 的代理可以选择版本，或者由仓库在其 [`tuist.toml`](#repository-toolchain)。MCP 工具和 Tuist Mac 插件会指示代理匹配项目锁定的版本。
- **沙盒会一直保留其 Xcode 版本。** 要使用其他 Xcode 进行构建，请创建一个新的沙盒。`xcodebuild -version` 可以显示 Mac 运行的 Xcode 版本。

### 选择 macOS 版本 {#macos-version}

一个 Xcode 版本可以支持多个 macOS 发行版，因此仅凭 Xcode 无法决定 Mac 运行的 macOS 版本。请通过 `os_version` 选择发行版 (（CLI 中为 `--os`），命名方式与运行器配置文件相同，例如 `macos-26` 代表 macOS 26 Tahoe，`macos-27` 代表 macOS 27 Golden Gate：

| 位置 | 方式 |
| --- | --- |
| CLI | `tuist sandbox create --xcode 27.2 --os macos-26` |
| API 和 MCP `create_sandbox` | `"xcode_version": "27.2", "os_version": "macos-26"` |
| 仓库的 Mac 和预构建 | 其 `os` 中的 [`tuist.toml`](#repository-toolchain) |

- **未指定发行版时**, 当 Mac 提供该 Xcode 时，它会运行默认版本，否则运行提供该 Xcode 的唯一版本。
- **Tuist 不支持的组合将被拒绝**, 错误会列出每个版本及其运行的 Xcode，就像 [上表](#xcode) 那样。
- **沙盒会一直保留其 macOS 版本。** `sw_vers` 可以显示 Mac 运行的具体版本。

## 限制网络访问 {#egress}

Linux 沙箱默认可以访问互联网。要限制其访问范围，请为其配置出站白名单：IPv4 地址或 CIDR，以及域名。空白名单仅允许访问 Tuist。其他所有访问均会被拒绝，但有 [一些限制](#egress-limits) 需要了解。

| 任务 | CLI | API | MCP |
| --- | --- | --- | --- |
| 使用白名单创建沙盒 | `tuist sandbox create --egress-allow api.github.com --egress-allow '*.githubusercontent.com' --egress-allow 203.0.113.0/24`，或 `--no-internet` | `POST .../sandboxes`，参数为 `"egress": {"domains": ["api.github.com", "*.githubusercontent.com"], "cidrs": ["203.0.113.0/24"]}` 或 `"egress": {}` | `create_sandbox` 配合 `egress` 参数 |
| 更改沙盒的白名单 | `tuist sandbox egress set <sandbox-id> --allow github.com`（或 `--no-internet`) | `PUT .../sandboxes/{sandbox_id}/egress`，参数为 `{"egress": {...}}` | `update_sandbox_egress` |
| 开放沙盒的互联网访问 | `tuist sandbox egress open <sandbox-id>` | `DELETE .../sandboxes/{sandbox_id}/egress` | `update_sandbox_egress` 配合 `egress: null` |
| 查看其访问记录 | `tuist sandbox egress log <sandbox-id>` (`--since-hours`, `--new`) | `GET .../sandboxes/{sandbox_id}/egress/log` (`since`) | `get_sandbox_egress_log` |

在仪表盘中， **沙盒 → 网络** 涵盖账户中所有配置了白名单的沙盒，时间范围最长 30 天。其 **概览** 选项卡以图表形式按结果（已拦截、将拦截或已允许）展示随时间变化的访问尝试，位于账户的 [策略](#egress-policies)上方。其 **目标** 选项卡列出所有目标地址，每页 25 个，每个目标地址都包含其各种结果（已拦截、将拦截或已允许）的尝试记录以及背后的沙盒，你可以搜索、按结果筛选和排序。目标地址页面会按结果以图表形式展示其尝试记录，并列出访问过它的沙盒；如果是域名，还会列出它们连接的具体地址和端口。 **网络** 选项卡显示其允许列表和流量日志（按最新时间排序），你可以搜索、按结果和类型筛选以及排序。每一行代表一次查询或一次连接。如果沙盒在 15 秒内产生数百次请求，重复项会合并为一行，并标记合并的数量，例如 **×40**. 要更改允许列表，请使用 CLI、API 或 MCP。

- **域名可以是精确名称，也可以是 `*.` 加上一个域名。** `api.github.com` 仅允许该域名。`*.githubusercontent.com` 允许 `githubusercontent.com` 及其子域名，例如 `raw.githubusercontent.com`。沙箱宿主机会检查每个连接请求的站点，并由自身连接到该站点，因此允许的域名不会开放共享其地址的其他站点。域名会开放 443 端口的 HTTPS 和 80 端口的 HTTP。HTTP/3 会被拒绝，因此客户端会改用基于 TCP 的 HTTPS。
- **地址或 CIDR 会开放该处的所有服务。** Tuist 不会检查指向它的连接请求的是哪个站点，因此当同一地址托管多个站点时，建议优先使用域名。
- **其他域名和地址均会被拒绝。** 指向其他地址或站点的连接会立即失败，而对其他域名的查询会返回该域名不存在的结果，因此该域名永远不会离开宿主机。
- **Tuist 继续正常工作。** 沙箱始终可以访问 Tuist 服务器和你账户的缓存，因此无论白名单如何设置，`tuist` 命令和 Tuist 缓存都能正常运行。 [端口 URL](#https-ports) 并 [SSH](#ssh) 通过其宿主机而非网络访问沙箱，因此它们也能继续正常工作。
- **更改立即生效。** 运行中的沙箱会在几秒内获取新白名单，并断开指向不再允许的目的地且处于打开状态的连接。如果之前没有白名单或仅处于观察模式，其所有 Web 连接都会关闭并重新连接。暂停或归档的沙箱会在恢复时获取新白名单。白名单在暂停、恢复和归档期间会持续保留。
- **[快照](#snapshots) 沿用该白名单。** 从快照创建的沙盒会继承快照创建时该沙盒的白名单，且从快照创建时无法传递自定义白名单。
- **仅支持 IPv4。** 沙箱没有 IPv6 地址。白名单最多支持 500 个条目。
- **更改沙盒的允许列表或读取其流量日志，需要与在其中运行命令相同的访问权限。** 请参阅 [访问权限](#security-access)。Network 页面仍会向所有成员显示该账户的目标以及到达这些目标的沙盒。
- **一个账户每分钟最多可进行 60 次更改** 对其沙盒的允许列表及其 [策略](#egress-policies) 的更改，每天总计最多 50 MB，只有极长的允许列表才会达到此限制。超出限制后，更改操作将收到 `rate_limited` 错误及相应的等待时间。
- **macOS 沙箱目前尚不支持白名单。**

### 白名单无法阻止的情况 {#egress-limits}

Tuist 会读取连接请求的站点名称，但不会解密后续内容。这留下了一些代码向外发送数据的途径：

- **通过允许的站点。** 能够访问 `github.com` 的代码可以推送到其拥有凭证的任何仓库。
- **隐藏在允许的站点之后。** 某些内容分发网络会通过请求另一个站点的连接来传输针对其某个站点的加密请求。许多网络会拒绝这种做法，但这取决于它们自身的策略。
- **通过允许的地址或 CIDR 访问任何服务。**

无论白名单如何配置，都不要将代码不应接触的秘密放入沙箱中。

### 在观察模式下构建白名单 {#egress-observe}

包管理器和构建工具访问的主机比想象中更多，例如注册表及其 CDN。观察模式可以发现它们：沙盒保留互联网访问权限，其日志会标记白名单本应拦截的内容。

1. 使用 `--egress-observe` 创建沙盒（API 和 MCP：在 `egress` 中设置 `"mode": "observe"`），配合白名单或 `--no-internet`。或者使用 `tuist sandbox egress set <sandbox-id> --observe` 切换运行中的沙盒.
2. 运行一次任务。
3. 运行 `tuist sandbox egress log <sandbox-id>`。它会列出沙盒查询的每个域名和连接的每个地址，标记为 `allowed`、, `would block` 或 `denied`，并打印 `tuist sandbox egress set` 命令以强制执行其访问过的所有目标。API 和 MCP 会将其作为 `suggested_egress` 返回.

- **日志记录连接信息，而非内容。** 它保留域名或地址、端口、协议、判定结果和计数，绝不记录发送的内容。
- **日志涵盖配置了白名单的沙盒，**, 无论是强制执行还是观察模式，并保留 30 天。查询和连接在发生后约 15 秒内显示。

### 将白名单复用为策略 {#egress-policies}

策略是命名的白名单，账户内的任何 Linux 沙盒均可使用，例如为 CI 任务所需主机配置的 `ci-github`。你可以将某个策略设为账户默认策略，除非创建 Linux 沙盒时指定了其他策略或自定义白名单，否则它将应用此默认策略。Claude、Gemini 和 Devin 会话以及 Amp orb 的 Linux 沙盒也会应用该默认策略，除非你 [为该智能体指定其他策略](#egress-agents).

| 任务 | CLI | API | MCP |
| --- | --- | --- | --- |
| 列出策略 | `tuist sandbox egress policies list` | `GET .../sandboxes/egress-policies` | `list_sandbox_egress_policies` |
| 创建策略 | `tuist sandbox egress policies create ci-github --allow api.github.com --allow '*.githubusercontent.com'` (`--no-internet`, `--observe`, `--default`) | `POST .../sandboxes/egress-policies`，参数为 `name`, `egress` 并 `default` | `create_sandbox_egress_policy` |
| 更改策略 | `tuist sandbox egress policies update ci-github --allow github.com` (`--default`, `--no-default`, `--name`) | `PATCH .../sandboxes/egress-policies/{policy}` | `update_sandbox_egress_policy` |
| 删除策略 | `tuist sandbox egress policies delete ci-github` | `DELETE .../sandboxes/egress-policies/{policy}` | `delete_sandbox_egress_policy` |
| 使用策略创建沙盒 | `tuist sandbox create --egress-policy ci-github` | 包含 `"egress_policy": "ci-github"` 的 `POST .../sandboxes` | 带 `egress_policy` 的 `create_sandbox` |
| 将沙盒切换到策略 | `tuist sandbox egress set <sandbox-id> --policy ci-github` | 包含 `{"egress_policy": "ci-github"}` 的 `PUT .../sandboxes/{sandbox_id}/egress` | 带 `egress_policy` 的 `update_sandbox_egress` |

在仪表盘中， **沙盒 → 网络** 列出策略，管理员可以在此处创建、编辑和删除策略。 **网络** 选项卡显示沙盒所遵循的策略。

- **沙盒在获取策略时会复制其规则。** 编辑策略只会影响之后创建或切换到该策略的沙盒，因此正在运行的工作不会受到影响。删除策略后，曾使用该策略的沙盒将保留其原有规则。
- **快照遵循策略** 从遵循策略的沙盒快照创建的新沙盒，在创建时会获取该策略当时的规则；如果该策略被删除，则使用快照中保存的规则副本。
- **沙盒自身的规则会断开此关联。** 直接更改沙盒的允许列表意味着它不再遵循任何策略。
- **只有管理员可以创建、更改和删除策略。** 成员可以查看策略列表并将其分配给自己的沙盒。策略名称只能包含小写字母、数字和连字符，每个账户最多可持有 100 个策略。
- **`"egress": null` 保留互联网** 在 API 创建时，即使账户有默认策略也是如此。macOS 沙盒不遵循默认策略。

### 智能体会话策略 {#egress-agents}

你连接的每个智能体都可以为其新会话的 Linux 沙盒配置专属策略。管理员可在以下位置进行配置： **设置 → 集成**, 中每个 Claude 或 Gemini 环境旁、Devin 下方，或 Amp 的 orb 提供商下方进行设置。对于 Claude Code 环境，请使用 `PATCH .../sandboxes/agent-environments/{agent_environment_id}` 设置 `egress_policy_id`。没有专属策略的智能体将使用账户默认策略，如果你删除了其策略，也会回退到默认策略。

无论策略如何设置，会话始终能够访问 Tuist 及其所属智能体所需的主机：

| 智能体 | 始终允许 |
| --- | --- |
| Claude Code | `api.anthropic.com`，该域名也承载其 Git 流量 |
| Claude Managed Agents | `api.anthropic.com`，以及会话指定 GitHub 仓库时的 `github.com` |
| Gemini 托管代理 | `generativelanguage.googleapis.com` |
| Devin | `*.devin.ai` 以及 Devin 为该会话分配的网关 |
| Amp orbs | `ampcode.com`, `tunnel.ampcode.com`, `static.ampcode.com` 并 `github.com` |

- **`github.com` 代表整个 GitHub**, ，而不仅仅是会话所在的仓库，因此能够访问该域名的智能体也可以向其拥有凭据的其他仓库推送代码。
- **其他所有访问都必须包含在策略中**, ，例如包注册表或其他 Git 主机。请使用 [观察模式](#egress-observe) 来查看会话的访问范围，然后再强制执行策略。
- **Devin 可以设置自己的策略。** 会话的 <.localized_link href="/guides/features/sandboxes/devin#network-policy">Devin 网络策略</.localized_link> 会覆盖你的设置。
- **现有会话保留其原有规则。** 新选择仅对之后启动的会话生效。用于准备仓库快照的设置脚本和预构建将在无策略的情况下运行。

## 持久化沙盒 {#persistent}

持久化沙盒是一台由你长期保留的 Linux 机器：它没有使用期限，闲置时会自动休眠，再次使用时会唤醒。你可以将其用作长期运行的开发机，或需要连续数天返回同一台机器的智能体，例如 <.localized_link href="/guides/features/sandboxes/t3-code">T3 Code</.localized_link>。.

| 任务 | CLI | API | MCP |
| --- | --- | --- | --- |
| 创建一个 | `tuist sandbox create --persistent` | `POST /api/accounts/{account_handle}/sandboxes` 并设置 `{"persistent": true}` | `create_sandbox` 并设置 `persistent: true` |
| 休眠一个月后删除 | `tuist sandbox create --persistent --retention-days 30` | `{"persistent": true, "retention_days": 30}` | `create_sandbox` 并设置 `persistent: true, retention_days: 30` |
| 运行允许其休眠的服务器 | `tuist sandbox exec <sandbox-id> --background -- <command>` | 使用 `{"background": true}` 执行 `POST .../sandboxes/{sandbox_id}/commands` | `start_sandbox_command` 配合 `background: true` |
| 打开其 URL 时将其唤醒 | `tuist sandbox expose <sandbox-id> <port> --wake` | `PUT .../sandboxes/{sandbox_id}/ports/{port}?wake=true` | `expose_sandbox_port` 配合 `wake: true` |

- **闲置时休眠。** 如果没有正在运行的命令、exec 或 SSH 会话，它会像其他沙盒一样暂停。暂停几个小时后，它的文件以及内存（如果可以的话）会转移到对象存储，因此在休眠期间不会占用任何宿主机磁盘。
- **任何命令都会将其唤醒。** 暂停的沙盒在不到一秒内恢复。在存储中休眠的沙盒会在任何有空间的宿主机上恢复，中位数时间约为 15 秒，第 90 百分位数为 45 秒；如果其内存已存储，它会保留正在运行的进程，否则将使用其文件启动。
- **后台命令不会使其保持唤醒状态。** 使用 `background: true` 启动长期运行的服务器（如开发服务器或智能体服务器）：它没有超时限制，不会在 24 小时限制时被取消，也不会阻止沙盒休眠。其进程会随沙盒一起休眠，并在唤醒时继续运行，前提是其内存已保存。它不会获取 Tuist 凭据，因此无法使用你账户的缓存。后台命令仅适用于持久化沙盒，且不接受 `timeout_ms` 参数.
- **暴露的端口可以将其唤醒。** 使用 `wake=true` 暴露端口，对该 URL 的请求会唤醒沙盒，而不是返回其处于休眠状态的响应；在沙盒恢复或重建期间，请求会等待。将其与后台命令结合使用，以便在沙盒唤醒时应用程序已在运行。任何能够访问该 URL 的人都可以唤醒沙盒，当端口公开时，互联网上的任何人都可以唤醒它，你需要为它的运行时间付费。
- **不会因闲置而被删除**, 仅当你删除该沙盒或你的账户时才会将其删除，除非你在创建时设置了 `retention_days`：此时，若其休眠达到指定天数且未被唤醒，则会被删除。发生错误的沙盒仍会在 30 天后被删除。
- **每次最多运行 24 小时。** 如果持久化沙盒连续运行 24 小时未暂停，其命令将被取消，并连同其文件一起暂停，就像 Amp Orb 一样；下一个命令会将其唤醒。
- **一周未使用的沙盒会休眠到更远的存储位置。** 休眠七天后，其归档文件会转移到具有冗余副本的对象存储，唤醒它可能需要稍长一点的时间。
- **它没有生命周期**, 因此不需要 `lifetime_seconds` 参数，也没有需要延长的内容。命令保留各自的超时时间。
- **仅限 Linux。** Mac 的内存只能在保存它的宿主机上恢复，因此 macOS 沙盒保留其生命周期。
- **休眠期间需支付存储费用。** 请参阅 [计费](#pricing).

## 快照 {#snapshots}

快照保存沙盒的文件，因此你可以创建以它们为起点的新沙盒：只需设置一次项目，然后为每个代理任务提供它的全新副本。它保存的是沙盒的磁盘，而不是内存，因此新沙盒中的进程会从头开始。

| 任务 | CLI | API | MCP |
| --- | --- | --- | --- |
| 为沙盒创建快照 | `tuist sandbox snapshots create <sandbox-id>` (`--name`, `--expires-in-hours`) | `POST /api/accounts/{account_handle}/sandboxes/{sandbox_id}/snapshots`，可选参数 `name` 和 `expires_in_seconds` | `create_sandbox_snapshot` |
| 从快照创建沙盒 | `tuist sandbox create --snapshot <snapshot-id>` | `POST /api/accounts/{account_handle}/sandboxes`，请求体包含 `{"snapshot_id": "<id>"}` | 使用 `snapshot_id` 执行 `create_sandbox` |
| 列出或显示快照 | `tuist sandbox snapshots list`, `show <snapshot-id>` | `GET .../sandboxes/snapshots`, `GET .../sandboxes/snapshots/{snapshot_id}` | `list_sandbox_snapshots`, `get_sandbox_snapshot` |
| 删除快照 | `tuist sandbox snapshots delete <snapshot-id> --yes` | `DELETE .../sandboxes/snapshots/{snapshot_id}` | `delete_sandbox_snapshot` |

- **沙盒会继续运行。** 正在运行的 Linux 沙盒在保存磁盘时会短暂暂停，其进程会继续运行。正在运行的 Mac 会重启，因此其进程会停止。
- **快照保存在沙盒运行的宿主机上。** 当该宿主机磁盘空间不足时，服务器会最多花费 25 秒来释放空间。如果宿主机仍无可用空间，请求将因 `host_disk_full` 失败，且沙盒保持不变。请几分钟后重试。
- **新沙箱将运行快照的平台、镜像、磁盘大小和 [出站白名单](#egress).** 你仍然可以选择它的规格和生命周期。
- **从快照创建的沙盒始终包含其文件。** 快照在上传至存储（通常需要几分钟）期间，状态为 `saving`；当任意主机均可恢复该快照时，状态变为 `ready`。处于 `saving` 状态时，仅保存该快照的主机可以恢复它：如果该主机空间不足，创建操作将等待最多 25 秒，随后因 `snapshot_host_busy` 而失败。从新快照创建多个沙盒前，请等待其状态变为 `ready`。任何其他失败均会返回 `snapshot_restore_failed`。上述两种失败情况均不会在原地创建空沙盒。
- **快照默认保留一周。** 设置 `expires_in_seconds` 可将其保留时间设为一小时到 30 天。一个账户最多可保存 20 个快照。
- **只有你通过 CLI、API 或 MCP 创建的沙盒才能被创建快照**, 由能够在其中运行命令的人执行。从快照创建沙盒遵循与进入其源沙盒内部相同的规则，包括 [仅限创建者访问](#creator-only).

## 计费 {#pricing}

沙盒在运行期间计费。暂停和归档的沙盒是免费的，其磁盘也是免费的，除了 [持久化沙盒](#persistent) 在存储中休眠的情况。目前快照是免费的。

- **macOS**: $每分钟 0.05，与 macOS 运行器分钟费率相同，无论沙盒规格如何。一台 Mac 最多托管两个沙盒，因此较小规格的费用相同。
- **Linux**: 按 Linux 运行器费率卡计费，每 vCPU 小时 $0.048，每 GiB 内存小时 $0.006。Linux 沙盒按实际使用的 CPU 计费，但绝不会低于其 [保底](#guaranteed-cpu)，以及其规格的内存，如果其虚拟机拥有更多内存则按更多计费。2 vCPU / 8 GiB 一小时的费用与 2 vCPU / 8 GB Linux 运行器一小时的费用相同，为 $0.144。
- **<.localized_link href="/guides/features/simulators">云端模拟器</.localized_link>**: $每个 iOS 模拟器或 Android 仿真器每分钟计费 0.02，从启动至删除期间持续计费。运行它的 Mac 或 Linux 机器不计费。每运行一分钟 iOS 模拟器消耗 0.4 分钟免费 macOS 额度，因此 100 分钟免费 macOS 额度可抵扣 250 分钟模拟器时间；而仿真器每分钟按实际价值消耗免费 Linux 额度。用量页面在专属卡片中展示模拟器。
- **持久化沙盒存储**: 你的 [持久化沙盒](#persistent) 在存储中休眠的归档文件总计 10 GiB 以内免费，超出部分按存储大小收取每 GiB 每月 $0.03 的费用。两个 20 GiB 的休眠沙盒保留整整一个月的费用为 (40 − 10) × $0.03 = $0.90。

沙盒与 Runner 共享你账户每月免费的 <.localized_link href="/guides/features/runners">Runner</.localized_link> 时长，包括 100 分钟 macOS 和 2,500 分钟 Linux。1 个 Mac 分钟消耗 1 分钟免费 macOS 时长。Linux 使用量按实际耗时扣减免费 Linux 时长，单价为每分钟 $0.0024。沙盒使用量在账单中显示为 Runner 计算资源，账户的“用量”页面会按月展示明细。

当免费账户用完免费额度时，Tuist 会在下一次用量检查时取消正在运行的命令并暂停其沙盒。暂停的沙盒会按常规保留其文件 [保留期](#security-retention)。下个月或升级账户后，你可以重新创建并恢复沙盒。

在 tuist.dev 上，免费额度为每人一个：每个经过验证的 Amp 创作者在每个 UTC 自然月内，只能在一个 Tuist 账户上免费运行 Orb，即他们当月首次运行 Orb 的那个账户。他们在当月任何其他免费账户上运行的 Orb 将被暂停，且无法创建或恢复。付费账户和有效的 runner 试用不受此限制。如果你需要使用其他账户，请将其升级，或联系支持团队进行计费审核。

每个账户每分钟最多可创建 10 个沙盒。 [联系我们](mailto:contact@tuist.dev) 当你需要更高限额时。

## 限制每个成员的沙盒数量 {#member-limit}

你组织的沙盒限制对所有成员统一生效。为了防止单个成员占用所有额度，组织管理员还可以限制每个成员同时运行的沙盒数量：

- **控制台**: 设置 → 沙盒。开启 **限制每位成员可运行的沙盒数量**, 输入数量并保存。
- **CLI**: `tuist sandbox settings update --member-limit on --running-per-member 2`. `tuist sandbox settings` 显示当前设置。
- **API 和 MCP**: `PATCH /api/accounts/{account_handle}/sandboxes/settings` 配合 `member_limit_enabled` 和 `running_sandboxes_per_member` 参数，或使用 `update_sandbox_settings` 工具。

该限制将 Linux 沙盒和 Mac 合并计算。已暂停和归档的沙盒不计入限制，因此达到上限的成员可以暂停或删除一个沙盒以启动另一个。沙盒计入创建它的成员的名下，无论是通过控制台、CLI、API 或 MCP、Tuist 为其启动的代理会话，还是已验证邮箱与该账户匹配的 Amp Orb。Amp 仅在 Orb 启动约一分钟后才会告知 Tuist 是谁启动了它，因此在此之前创建者未知的 Orb 会共享一个成员的限制；无法启动的 Orb 会等待空间，就像在组织限制下那样。使用账户令牌创建的沙盒和 Claude Code 会话无法绑定到具体成员，因此仅适用组织级别的限制。达到上限的成员会收到 `member_limit` 错误。关闭限制会保留该数值供下次使用。

该限制规定了每位成员可同时运行的沙盒数量上限。它不限制每月的花费，每月费用由组织作为一个统一账户支付。

## 限制仅创建者可访问沙盒 {#creator-only}

默认情况下，组织的任何成员都可以在其任意沙盒中运行命令。组织管理员可以将其限制为仅限各沙盒的创建者：

- **控制台**: 设置 → 沙盒。开启 **限制仅创建者可访问沙盒**.
- **CLI**: `tuist sandbox settings update --creator-only on`.
- **API 和 MCP**: `PATCH /api/accounts/{account_handle}/sandboxes/settings` 配合 `creator_only_access`，或使用 `update_sandbox_settings` 工具。

开启该设置后，仅沙盒创建者可在其中运行命令、读写文件、转发或暴露端口、打开终端、使用模拟器，以及修改其 [允许列表](#egress) 或通过 CLI、API 和 MCP 读取其流量日志。管理员也不例外：成员和管理员仍可列出、查看、暂停、恢复、归档和删除所有沙盒，但无法进入他人创建的沙盒内部。使用账户令牌创建的沙盒只能通过同一令牌访问。在记录令牌之前创建的沙盒，以及 Amp orb 或 Claude Code 会话使用自身凭据创建的沙盒未指定创建者，因此在开启此设置时，任何人都无法进入其内部。用于集成的沙盒遵循专属规则：仅管理员可进入其内部。被拒绝的请求将返回 `forbidden` 错误。

## 衡量配置时间与总成本 {#measure-value}

从一个代码库及其常规构建或测试命令开始。在诸如启用兼容的共享缓存或准备一个 [就绪的 Mac](#ready-macs)之类的单项变更前后，对比相同的提交、工具链、机器规格和命令。分别记录以下情况：

- **没有代码库快照的新沙盒：** 从请求到首次成功构建的时间，包括等待容量、启动、代码检出、配置和编译。
- **具有匹配代码库快照的新 Mac：** 相同的端到端时间，加上快照提交和准备成本。如果缺少快照，则走首次使用路径。
- **恢复的会话：** 从恢复到成功构建的时间，保留文件和构建产物。这不是冷启动结果。
- **现有会话中的源码更改：** 代表性编辑后的同步和构建时间，包括观察到的缓存命中、未命中和传输（如有）。

重复每种情况并报告样本数、中位数和观察到的最慢时间，记录中需包含失败和容量拒绝。明确快照状态和缓存状态：保留的构建产物、恢复的快照输出和远程缓存下载是不同形式的重用。快速的重复构建不能证明首次使用也很快。

对比相同工作负载的总费用，包括运行沙盒使用量、预构建、缓存流量以及任何剩余的 CI 费用。使用 [计费条款](#pricing) 和账户的“用量”页面；Linux CPU 保证也是计费下限。暂停的沙盒不会产生运行计算费用，但仅此一点并不能确保总账单更低。保留<.localized_link href="/guides/features/cache">缓存指南</.localized_link>中特定于构建系统的前提条件；Linux 或 macOS 虚拟机并不意味着跨工具链的功能对等。

## 安全性 {#security}

### 隔离 {#security-isolation}

- 每个沙盒都是拥有独立内核的独立虚拟机。沙盒之间以及沙盒与 CI 作业之间不共享文件系统、内存或进程。
- 沙盒运行在 Tuist 管理的专用机器上，与 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> 使用相同的机器集群.
- 沙盒可以访问互联网，除非你或你账户的 [默认策略](#egress-policies) 为其指定 [出站白名单](#egress)，用于将 Linux 沙箱限制为你指定的地址和域名，或仅限 Tuist。白名单具有 [限制](#egress-limits)，因此请像对待 CI 作业一样对待代理可以通过它访问的内容。
- 沙箱之间无法互相访问，也无法访问其运行的宿主机或 Tuist 的内部服务。

### 加密 {#security-encryption}

- **传输中：** 你通过 CLI、API 或 MCP 向沙盒发送或从沙盒接收的所有内容均通过 TLS 传输。
- **磁盘和内存：** 在 Linux 和 macOS 上，沙盒的磁盘和已暂停沙盒的内存位于每台机器的加密卷上。每台机器都有自己的密钥，Tuist 服务器会在机器启动时释放该密钥。
- **Linux 归档和快照** 在上传前会使用你的账户密钥在机器上进行加密，因此无论存储在哪里都会保持加密状态。
- **macOS 归档和快照** 遵循存储自身的加密设置。与 Linux 类似，即将推出你的账户专属密钥。
- **集成凭据**, 例如 Amp 提供商令牌或 Claude 或 Gemini 环境密钥，均加密存储且不再显示。

如果你的账户将构件存储在自己的 S3 存储桶中，沙盒归档也会存储在那里，并按上述方式加密，同时还会应用该存储桶自身的设置。

### 数据保留 {#security-retention}

- **命令的记录** （包括命令、工作目录、状态和退出代码）会在执行完成后保留 7 天。Tuist 不会存储你传递给命令的环境变量。
- **命令的 stdin、stdout 和 stderr** 保留在沙盒自身的磁盘上，并随沙盒一起删除。
- **暂停或发生错误达 30 天的沙盒会被删除**, 连同其磁盘和归档文件。 [持久化沙盒](#persistent) 休眠期间会一直保留，无论时长多久，直到你将其删除；发生错误的沙盒会在 30 天后被删除。Amp orb 遵循 Amp 的规则：Linux orb 会保留至 Amp 将其删除，而 macOS orb 会在 7 天后被删除。
- **快照默认保留一周。** 请参阅 [快照](#snapshots).
- **删除沙盒会同时删除其磁盘、内存和归档。** 使用完毕后请删除沙盒，以便尽早清除其中的数据。

### 访问权限 {#security-access}

- 沙盒归属于账户，其任何成员都可以使用和管理它们，除非管理员 [将访问权限限制为仅限其创建者](#creator-only)。账户令牌需要 `account:sandboxes:write` 权限范围才能运行命令或读取其输出。
- 用于集成的沙盒（如 Amp orb 或 Claude Code 会话）会保存该会话的工作内容和凭据：成员可查看、暂停、恢复、归档和删除这些沙盒，但仅管理员可在其中运行命令、上传文件、修改其 [允许列表](#egress) 或读取其流量日志。仅管理员可连接集成。来自集成的会话只能访问该集成所绑定账户的沙盒。
- 少数拥有基础设施访问权限的 Tuist 工程师在运维服务或排查问题时，可以访问沙盒数据。

如需报告漏洞，请发送电子邮件至 [incidents@tuist.dev](mailto:incidents@tuist.dev)。如有其他安全问题，请发送电子邮件至 [contact@tuist.dev](mailto:contact@tuist.dev).
