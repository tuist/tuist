---
{
  "title": "Struo 远程执行",
  "titleTemplate": ":title · 运行器 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 的 Linux 远程执行 worker 上运行符合条件的 Struo 图命令操作。"
}
---
# Struo 远程执行 {#struo-remote-execution}

<a id="once-remote-execution"></a>

共享缓存避免了重复其他机器已完成的工作。远程执行还能将符合条件的缓存未命中任务从你的计算机上转移出去：Struo 会在 Tuist 的一次性 Linux worker 上调度图命令操作，并通过同一个项目缓存获取其输出。

> [!NOTE]
> 远程执行目前仅对受邀用户开放。 [联系我们](mailto:contact@tuist.dev) 以申请为你的账户开通权限。

> [!IMPORTANT]
> **前提条件**
>
> - 已启用远程执行并具备可用执行容量的 Tuist 账户。
> - Struo 4.4.0 或更高版本。
> - 兼容的服务器，需公开 worker 镜像、缓存端点、并发度以及绝对执行目录。省略该目录的服务器与当前 Struo 客户端不兼容；Struo 会在上传工作前停止。
> - 能够在公开的 worker 镜像内的 `linux/amd64` 环境中运行的命令和工具链。

这里运行的是图操作，而非整个 CI 作业。配置 Struo 不会安装 GitHub 或 GitLab 的工作流编排。

## 设置 {#setup}

完成<.localized_link href="/guides/get-started/struo-project">Struo 入门</.localized_link>。为缓存和执行选择相同的 Tuist 提供商，并在 `struo.star` 中锁定该服务提供的 worker 镜像。:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
    execution_image = "sha-REPLACE_WITH_THE_IMAGE_TAG",
)

use_infrastructure(
    cache = {"provider": "tuist"},
    execution = {"provider": "tuist"},
)
```

使用能够读写项目缓存的凭据进行身份验证，然后请求远程执行：

```bash
struo build --remote MyTarget
```

将目标和镜像标签替换为你自己的。Struo 会在上传工作前检查公开的镜像、执行目录、缓存目标和账户容量。缓存和执行必须指向同一个项目。

## 为 worker 准备操作 {#prepare-actions-for-workers}

- 声明输入和输出。输出必须保留在操作的工作目录下。
- 在 worker 镜像内部解析工具，而不是在发起计算机的绝对路径上解析。
- 使用可安全重复执行的操作：worker 故障或服务重启可能会导致重新执行。
- 将超时时间控制在服务规定的十分钟操作限制内。不支持的要求（包括网络拒绝）会直接失败，而不会在本地静默运行。

Struo 会遵循账户公开的操作并发度，并在服务队列已满时退避。更改镜像会将构建配置与缓存结果分离开来，防止在不兼容的 worker 镜像之间复用。

## 检查远程执行 {#inspect-remote-execution}

项目侧边栏包含一个 **远程执行** 页面。其 **分析** 卡片显示所选时间段内的执行次数和总执行时间，详见 <.localized_link href="/guides/features/cache/bazel-cache#running-actions-and-usage">运行操作和用量</.localized_link>。在 2.19.0 之后的 Struo 版本中，每个远程操作都会指明其所属的 Struo 运行，因此该页面还会绘制队列和执行时间的图表，并列出运行及其远程操作、结果和耗时，正在运行的排在最前。点击运行可打开其页面，位于 **构建运行**. 来自旧版客户端的运行以及从远程缓存响应的操作不计入其中。当前正在运行和排队的远程操作可通过 `get_remote_execution_activity` MCP 工具及其 REST 端点获取。两者均来自执行服务，而非 worker 通道。

请参阅 [Struo 的远程执行指南](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-runners#run-actions-on-tuist-workers) ，了解队列、身份验证刷新和缓存端点覆盖。按照 <.localized_link href="/guides/features/build-insights/struo">Struo 构建洞察</.localized_link> 检查生成的运行。
