---
{
  "title": "GitHub Actions",
  "titleTemplate": ":title · CI 提供商 · Runners · 功能 · 指南 · Tuist",
  "description": "在 Tuist Runners 上运行你的首个 GitHub Actions 作业：连接 GitHub，将 runs-on 指向 Tuist 配置文件，并在仪表板中监控。"
}
---
# GitHub Actions {#github-actions}

> [!IMPORTANT]
> **仅限 GitHub 组织**
>
> Tuist Runners 仅运行属于 GitHub 组织的仓库中的作业，不支持个人账户。

在集群上运行作业需要三步更改：连接 GitHub，将 `runs-on` 指向 Tuist <.localized_link href="/guides/features/runners/profiles">配置文件</.localized_link>，然后推送。

1. **连接 GitHub。** 确保你的项目已<.localized_link href="/guides/integrations/gitforge/github">连接到你的 GitHub 组织</.localized_link>。Tuist 会接收该组织的 `workflow_job` 事件，并将匹配的作业分发给集群。如果没有此连接，作业将无法到达你的 runner。
2. **将 `runs-on` 指向 Tuist 配置文件。** 每个启用的账户都预置了两个开箱即用的<.localized_link href="/guides/features/runners/profiles">配置文件</.localized_link>：: `linux` 和 `macos`。使用 `tuist-` 前缀引用它们：

   ```yaml
   jobs:
     build:
       runs-on: tuist-macos # or tuist-linux
       steps:
         - uses: actions/checkout@v4
         - run: tuist test
   ```

   > [!IMPORTANT]
   > **使用 runner 配置文件选择 Xcode**
   >
   > macOS runner 镜像包含单个 Xcode 版本，Tuist 会在作业启动前根据配置文件选择该版本。如果你从 GitHub 托管的 runner 迁移，请移除使用 `xcode-select --switch`（或 `xcode-select -s`）或其他工具和 action 来切换 Xcode 版本的步骤。这些步骤通常引用 GitHub 托管镜像特有的 Xcode 安装，在 Tuist Runners 上可能会失败。
   >
   > 若要使用其他 Xcode 版本，请<.localized_link href="/guides/features/runners/profiles#creating-a-profile">创建或选择一个</.localized_link>包含该版本的配置文件，并更新 `runs-on`，例如 `runs-on: tuist-xcode-26-4`。. `xcodebuild`, 随后，`xcrun` 和 `swift` 将使用配置文件所选的 Xcode，无需在工作流中进行任何额外设置。

3. **推送并监控。** 作业进入队列，被 runner 认领，并流式传输回 Tuist 仪表板的 **Runners** 部分，你可以在那里查看其日志、步骤和机器指标。

## 缓存卷 {#cache-volumes}

使用<.localized_link href="/guides/features/runners/cache-volumes">缓存卷</.localized_link>在作业之间保留 Xcode、模块和 Gradle 缓存及其他目录。在 checkout 之后、使用它们的命令之前添加它们。

为作业授予 `id-token: write` 权限，以便其缓存卷和缓存的 checkout 在启动时立即挂载。如果没有此权限，runner 会等待 GitHub 报告其正在运行的作业，而 GitHub 延迟报告的作业将以空缓存启动。使用 OpenID Connect 登录 Tuist 的工作流已授予此权限。

```yaml
permissions:
  contents: read
  id-token: write
```
