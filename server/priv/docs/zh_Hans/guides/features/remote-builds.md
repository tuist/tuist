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

AI 代理启动远程构建的方式与你相同，使用 `tuist xcodebuild --remote` 或 `tuist gradle --remote`。启动构建需要账户管理员权限或 `account:remote_builds:write` 作用域。该作用域可以启动、跟踪和取消账户的远程构建，但不能管理 Runner 配置文件、密钥或卷，而仅限于某些项目的令牌只能跟踪和取消这些项目的构建。它启动的构建不会接收账户的 [构建密钥](#secrets). <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link> 和连接到账户的 <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code sessions</.localized_link> 在登录时会自动获取，因此无需你的令牌。

其他工具可以使用 CLI 相同的端点：`createRemoteBuild` 将构建加入队列，`getRemoteBuild` 返回其作业和 Preview。请参阅 [API 参考](https://tuist.dev/api/docs).

<.localized_link href="/guides/features/agentic-coding/mcp">MCP 服务器</.localized_link>的 `start_remote_build` 工具可构建或测试已推送到项目连接仓库的提交；它无法发送未提交的更改。已连接的 Amp orbs 和 Claude Code 会话中的代理可以使用自己的身份令牌调用它。使用 `get_runner_job` 和 `list_runner_job_logs` 跟踪构建。以这种方式启动的 Gradle 构建会将其 APK 与最新的 Tuist 版本共享。

## 构建密钥 {#secrets}

私有依赖需要凭据，例如私有包仓库的令牌。请将它们作为账户的构建密钥进行存储，远程构建会将其作为环境变量接收：

```bash
tuist runner secret set GITHUB_TOKEN          # prompts for the value without echoing it
printf %s "$TOKEN" | tuist runner secret set GITHUB_TOKEN
tuist runner secret list                      # names only; values never leave Tuist
tuist runner secret delete GITHUB_TOKEN
```

只有当启动构建的主体具备密钥管理权限时，构建才会接收这些密钥：该主体可以是账户管理员，也可以是拥有 `account:runners:write` 作用域并能访问所有项目的令牌。由于密钥归属于整个账户，因此权限仅限于部分项目的令牌永远不会接收这些密钥。构建会执行启动者发送的脚本，因此任何能够携带密钥启动构建的人都可以读取这些密钥。由代理使用 `account:remote_builds:write` 作用域启动的构建（包括 Amp orbs 和 Claude Code 会话）将在不接收密钥的情况下运行。即使账户设为公开，也只有账户成员才能列出密钥名称。

密钥值在作业日志中会被掩码。名称以字母或下划线开头，仅包含字母、数字和下划线，且不能以 `TUIST_` 开头，因为这是 Tuist 自身设置的。值最大可达 32 KB，一个账户最多可保存 100 个密钥。
