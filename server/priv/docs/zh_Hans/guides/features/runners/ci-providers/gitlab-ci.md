---
{
  "title": "GitLab CI",
  "titleTemplate": ":title · CI 提供商 · 运行器 · 功能 · 指南 · Tuist",
  "description": "通过流水线标签选择机器，在 Tuist Runners 上运行 GitLab CI 作业。"
}
---
# GitLab CI {#gitlab-ci}

你的流水线保留在 GitLab 中。Tuist 为每个作业提供一台隔离的 Linux 或 macOS 机器，并将其日志和结果报告给 GitLab 和 Tuist 控制台。需要 GitLab 19.3 或更高版本。支持 GitLab.com 和可通过公共 HTTPS 访问的自管理实例。

1. **创建 GitLab 运行器。** 在项目的 **设置 → CI/CD → 运行器**, 中，创建一个项目运行器。你也可以使用群组运行器。添加所有你想用作运行器标签的 Tuist 配置文件标签，例如 `tuist-linux` 和 `tuist-macos`，并禁用 **运行未打标签的作业**. 保留 GitLab 显示的身份验证令牌，它以 `glrt-` 开头。你无需在自己的机器上安装运行器。
2. **在 Tuist 中连接一次。** 在 **设置 → 集成**, 中，选择 **连接** GitLab CI 卡片上的。输入你的 GitLab URL 和运行器身份验证令牌。该连接可以为使用不同配置文件的作业提供服务。令牌加密存储，且不会再次显示。可选地，添加 API 访问令牌，以便合并请求流水线可以保存缓存卷；请参阅 [合并请求流水线](#merge-request-pipelines).
3. **在每个作业中选择机器。** 在作业的 `tags` 中设置恰好一个 <.localized_link href="/guides/features/runners/profiles">Tuist 配置文件标签</.localized_link>。允许使用其他标签，前提是注册的 GitLab 运行器也拥有这些标签：

   ```yaml
   # .gitlab-ci.yml
   linux-check:
     tags: [tuist-linux]
     script:
       - uname -a

   test:
     tags: [tuist-macos]
     script:
       - tuist test
     retry:
       max: 2
       when: runner_system_failure
   ```

4. **推送并观察。** Tuist 会在一分钟内开始轮询。作业显示在 **运行器**, 中，并带有返回 GitLab 作业的链接、日志和机器指标。GitLab 在作业运行时接收日志；Tuist 在作业完成时接收脱敏日志。

Tuist 从每个分配中读取 `CI_JOB_TAGS` 并在连接的 Tuist 账户中解析配置文件。它不会从 `CI_RUNNER_TAGS` 推断机器或使用默认配置文件。缺失、未知或多个 Tuist 配置文件标签会导致获取的作业失败，并在其 GitLab 日志中说明原因。请勿在流水线变量中覆盖 `CI_JOB_TAGS`。

## 执行环境 {#execution-environment}

作业使用 GitLab 的 **shell 执行器** 在隔离的机器内。Checkout、CI 变量、`before_script`, `script`, `after_script`、产物和取消由 GitLab Runner 处理。流水线的 `image:` 和 `services:` 设置不配置此 shell 环境；请使用安装在 <.localized_link href="/guides/features/runners/profiles">运行器镜像</.localized_link> 上的工具或在脚本中安装它们。

可重用的运行器身份验证令牌保留在 Tuist 服务器上。机器仅接收其分配作业的凭据。缓存签名授权目前不适用于 GitLab 作业。自定义 Linux 缓存卷通过 GitLab 的 API 验证作业身份并保存权限；可覆盖的 CI 变量不建立信任。

一旦 Tuist 获取作业，GitLab 就会将其标记为运行中并开始计时。当 Tuist 已获取的作业用完你账户的并发限制时，后续作业将在 GitLab 中保持挂起状态。已获取的作业最多等待机器直到其作业超时时间，最长 12 小时。如果届时没有机器可用，Tuist 将以 `runner_system_failure` 失败该分配，上述重试策略允许 GitLab 重试它。相同的策略也涵盖丢失的运行器机器。

## 轮换令牌和断开连接 {#rotating-tokens-and-disconnecting}

更新连接的令牌并选择 **保存更改** 以轮换它们。将令牌留空将保留现有凭据。

**断开连接** 会停止获取并使等待中的分配失败。正在运行的作业继续使用其自身的凭据。如果无法访问 GitLab，Tuist 会保留禁用的连接，同时重试取消等待中的分配。一旦这些分配处理完毕，连接将被移除。

## 缓存卷 {#cache-volumes}

使用<.localized_link href="/guides/features/runners/cache-volumes">缓存卷</.localized_link>在作业之间保留 Xcode、模块和 Gradle 缓存以及其他目录。请在代码检出后、执行使用这些缓存的命令之前添加它们。Xcode 缓存卷会将编译产物保留在运行器上；若要在运行器之间以及与开发者机器之间共享这些产物，还需<.localized_link href="/guides/features/runners/cache-volumes#xcode-remote-cache">开启远程 Xcode 缓存</.localized_link>。.

### 合并请求流水线 {#merge-request-pipelines}

项目的推送、调度和 Web 流水线会将其更改保存到缓存卷。合并请求流水线使用缓存，并且仅在连接具有 API 访问令牌时才保存其更改：

1. 在 GitLab 中，创建具有 **报告者** 角色及 `read_api` 权限范围的访问令牌。群组令牌可覆盖该群组中所有在 Tuist 运行器上运行的项目。
2. 在 **设置 → 集成**, 中，将其粘贴到 **API 访问令牌** GitLab CI 卡片中，然后选择 **保存更改**.

Tuist 随后会读取每个合并请求流水线对应的合并请求。从项目自身分支发起的合并请求流水线，会将其更改保存在该合并请求的源分支下，因此 Runner 配置文件的<.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">分支设置</.localized_link>将应用于该分支。来自 Fork 的合并请求永远不会保存更改。

合并列车流水线还会构建排在它前面的合并请求，因此只有当所有请求都来自项目本身时才会保存。当它构建超过 10 个合并请求时，或者在快进列车中，当排在它前面或它自身的合并请求添加了多个提交且未进行压缩时，它不会保存任何更改。

如果 Tuist 无法读取某个合并请求，该作业仍会运行并使用缓存，但其更改将被丢弃。

## 沙盒预构建 {#sandbox-prebuilds}

使用同一个 API 访问令牌，Tuist 就能为你的 GitLab 项目准备<.localized_link href="/guides/features/sandboxes#ready-macs">就绪的 Mac</.localized_link>：它会读取项目默认分支的 `tuist.toml`，并将其克隆到执行预构建的 Mac 上。为此，请为令牌添加 `read_repository` 权限范围。请参阅<.localized_link href="/guides/features/sandboxes#gitlab-repositories">GitLab 仓库</.localized_link>。.
