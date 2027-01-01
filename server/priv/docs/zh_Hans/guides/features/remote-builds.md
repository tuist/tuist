---
{
  "title": "远程构建",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "在 Tuist 的运行器上从任何机器（包括 Linux 和云端代理）构建和测试你的应用，无需先推送代码。"
}
---
# 远程构建 {#remote-builds}

远程构建会在你账户的 <.localized_link href="/guides/features/runners">Tuist 运行器</.localized_link> 上运行构建或测试，而你无需离开自己的机器。CLI 会原样发送你的工作区，包括未提交的更改，因此无需先推送任何内容。然后，它会将日志流式传输到你的终端，并返回构建产物，例如可以在云端模拟器上试用的应用。

适用场景：

- **代理。** Linux 容器中的编码代理可以修改代码、构建应用并进行测试，而无需拥有 Mac 或相应的工具链。
- **本机无法运行的构建。** 从 Linux 构建 iOS 应用，或使用你未安装的 Xcode 版本进行构建。
- **保持本机空闲。** 构建在别处运行时，保持本机空闲可用。

<.home_cards>
  <.home_card
    title="Xcode"
    details="Build and test an Apple project on macOS runners with tuist xcodebuild --remote, and install the app on a cloud simulator."
    link="/guides/features/remote-builds/xcode"
/>
  <.home_card
    title="Gradle"
    details="Run Gradle tasks of an Android project on Linux runners with tuist gradle --remote, and get the APK back as a Preview."
    link="/guides/features/remote-builds/gradle"
/>
</.home_cards>

若要对你的代码检出执行任何其他命令，例如 `tuist exec -- npm test`，请改用<.localized_link href="/guides/features/sandboxes#cli-run-checkout">沙箱</.localized_link>。

## 远程构建的运行方式 {#how-it-runs}

每次远程构建都是你账户中一个全新运行器上的作业：

- **你的源码，而非克隆。** CLI 会上传你当前所在的提交以及未提交更改的补丁，包括未跟踪的文件。运行器永远不会克隆仓库，因此构建适用于私有仓库以及仅存在于你机器上的提交。上传的源码会在构建完成后约一天被删除。
- **CI 缓存，只读。** 作业会附加你的 CI 在 Tuist 运行器上保留的缓存，因此启动时是热的。它会读取这些缓存但从不保存，因为你的更改尚未经过审查。
- **Previews 仅限成员使用。** 构建生成的 Preview 包含未提交的工作，因此即使项目是公开的，也只有拥有项目访问权限的成员才能打开。
- **你的配置。** 仓库中的脚本会准备运行器，而账户的 [构建密钥](#secrets) 会赋予其访问私有依赖的权限。

作业最多可运行 60 分钟，并与你的 CI 作业一起显示在账户的运行器仪表板中。

## 跟踪、分离和取消 {#jobs}

构建命令会跟踪其作业直到结束，按 Ctrl-C 可取消它。传递 `--detach` 可将作业加入队列，并立即返回其仪表板链接和作业 ID。然后可以从任何机器跟踪或停止它：

| 命令 | 作用 |
| --- | --- |
| `tuist runner job show <job>` | 显示作业的状态和结论 |
| `tuist runner job logs <job> --follow` | 打印作业日志，并持续打印直到结束 |
| `tuist runner job cancel <job>` | 取消作业 |

## 代理、API 与 MCP {#agents}

AI 代理启动远程构建的方式与你相同，使用 `tuist xcodebuild --remote` 或 `tuist gradle --remote`。启动构建需要账户管理员权限或 `account:remote_builds:write` 作用域。该作用域可以启动、跟踪和取消账户的远程构建，但不能管理 Runner 配置文件、密钥或卷，而仅限于某些项目的令牌只能跟踪和取消这些项目的构建。它启动的构建不会接收账户的 [密钥](#secrets). <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link> 和连接到账户的 <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code sessions</.localized_link> 在登录时会自动获取，因此无需你的令牌。

其他工具可以使用 CLI 相同的端点：`createRemoteBuild` 将构建加入队列，`getRemoteBuild` 返回其作业和 Preview。请参阅 [API 参考](https://tuist.dev/api/docs).

<.localized_link href="/guides/features/agentic-coding/mcp">MCP 服务器</.localized_link>的 `start_remote_build` 工具可构建或测试已推送到项目连接仓库的提交；它无法发送未提交的更改。已连接的 Amp orbs 和 Claude Code 会话中的代理可以使用自己的身份令牌调用它。使用 `get_runner_job` 和 `list_runner_job_logs` 跟踪构建。以这种方式启动的 Gradle 构建会将其 APK 与最新的 Tuist 版本共享。

## 构建密钥 {#secrets}

私有依赖需要凭据，例如私有包仓库的令牌。请将它们作为密钥存储在 Vault 中，并将该 Vault 连接到需要通过环境变量接收这些密钥的远程构建项目。你可以在以下位置完成这两项操作： **设置 > 密钥库** 或通过 CLI：

```bash
tuist secret vault create ios
tuist secret set GITHUB_TOKEN --vault ios            # prompts for the value without echoing it
printf %s "$TOKEN" | tuist secret set GITHUB_TOKEN --vault ios
tuist secret vault connect ios --project app
tuist secret list                                    # the vaults, their secrets and what receives them
tuist secret delete GITHUB_TOKEN --vault ios --yes
```

存储的每个密钥都有泄露风险，因此应尽可能少地存储。优先使用仅能读取构建所需内容且会过期的凭据，并在不再使用时将其删除。 **上次使用** 页面会显示具体是哪些密钥。

Vault 在连接之前不会生效。你可以再次运行命令将其连接到更多项目，或使用 `--all-projects` 将其连接到所有项目（包括后续创建的项目）。连接到同一项目的两个 Vault 不能包含同名的密钥。

构建会运行调用者上传的源代码，因此启动构建的人可以读取其接收到的密钥。这就是为什么只有已登录且有权管理账户密钥的用户启动的构建才会接收密钥。其他成员、代理和账户令牌启动的构建不会接收密钥，其日志中也会注明这一点。

密钥值在作业日志中会被掩码处理。名称必须以字母或下划线开头，仅包含字母、数字和下划线，且不能以 Tuist 自身设置的 `TUIST_` 开头。可能会改变构建运行方式的名称（如 `PATH`）, 、`BASH_ENV` 以及以 `LD_` 开头的名称也会被拒绝。每个值的最大容量为 32 KB，每个账户最多可存储 100 个密钥。

GitHub Actions 作业不会接收账户密钥，而是使用 GitHub 自身的密钥。而<.localized_link href="/guides/features/workflows#secrets">工作流</.localized_link>可以从关联到其仓库的密钥库中获取。

### 防止密钥被越权访问 {#secrets-reach}

Vault 之外的三个因素也会决定谁可以访问其密钥：

- 远程构建会加载仓库 CI 作业保存的<.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">缓存卷</.localized_link>。如果任何分支都可以保存它们，某个分支的代码就可能进入包含密钥的构建中。请仅允许默认分支进行保存。
- 使用你的登录身份在本地机器上运行 CLI 的代理看起来就像是你本人，其构建也会接收你的构建所接收的密钥。请为代理分配独立的身份，例如连接的 Amp 或 Claude Code 环境，或者使用账户令牌。
- 如果 Linux 构建的 `[remote.linux] profile` 使用了账户镜像，它将运行该镜像中的内容。任何能够更改该镜像或配置的人（包括以管理员身份连接到 MCP 服务器的代理）都可以访问在其中运行的构建的密钥。

### 访问与活动 {#secrets-access}

只有账户管理员、具有 **查看密钥** 或 **管理密钥** 权限的角色，以及具有 `account:secrets:read` 或 `account:secrets:write` 作用域的所有项目账户令牌，才能查看或更改账户的 Vault。密钥值不会再次显示，且 Tuist 会使用你账户专属的密钥对其进行加密。

只有已登录的用户才能在控制台或通过 CLI 添加密钥或连接 Vault。环境变量可以改变构建的运行方式，因此能够添加环境变量的代理或泄露的令牌也能读取构建的其他密钥。账户令牌和 MCP 客户端仍然可以更改现有密钥的值（例如轮换密钥），以及断开连接或删除它们。

如果 Vault 已连接到所有项目，则拒绝将其从单个项目断开连接，否则会导致该项目的构建继续接收其密钥。请使用 `--all-projects` 断开连接，然后重新连接需要它的项目。

**设置 > 密钥库** 还会记录谁更改了每个 Vault、哪些作业接收了其密钥以及哪些作业被拒绝。Tuist 会在作业接收密钥之前记录传递操作。删除 Vault 或密钥后，日志仍会保留，你也可以通过 `tuist secret events`（脚本可添加 `--json`）、`GET /api/accounts/{account_handle}/vault-events` 以及 MCP 服务器查看日志。

打开接收了密钥的作业的终端或屏幕需要具有更改密钥的权限，因为进入该作业的任何人都可以读取这些密钥。
