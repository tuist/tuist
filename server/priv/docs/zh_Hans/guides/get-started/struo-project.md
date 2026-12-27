---
{
  "title": "Struo 项目",
  "titleTemplate": ":title · 入门 · 指南 · Tuist",
  "description": "将 Struo 连接到 Tuist，实现共享缓存、实时构建与测试洞察、测试分片以及应用预览。"
}
---
# Struo 项目 {#struo-project}

<a id="once-project"></a>

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/struo-project
```

:::

[Struo](https://struo.run/?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) 运行可缓存的脚本和构建图。将其连接到 Tuist，即可跨机器共享缓存工作、实时跟踪运行状态，并发布应用供团队试用。保留现有的项目源码和构建定义；集成配置位于仓库根目录的 `struo.star` 中。

## 前提条件

- [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) 或更高版本，并已配置工作区或可缓存脚本。请按照 [安装指南](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started)进行安装，或使用 mise 固定版本：

  ```bash
  mise use -g github:tuist/struo@4.4.0
  ```

- 一个 Tuist 账号。Struo 集成不需要 Tuist CLI。

## 从 struo.toml 升级 {#upgrading-from-struo-toml}

Struo 4.4.0 将 `struo.toml` 替换为仓库根目录下的单个 `struo.star`。它会直接忽略 `struo.toml` 文件且不作警告，因此仍包含这些文件的项目在升级后会失去与 Tuist 的连接。升级前，请将每个 `struo.toml` 中的设置和目标移至根目录的 `struo.star` 中。请参阅 [整个仓库共用一个 struo.star](https://struo.run/changelog/2026-12-24-one-struo-star?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) 了解如何在子文件夹中声明目标。

## 从 Once 升级 {#upgrading-from-once}

Struo 是 Once 的新名称。请将 `once.toml` 文件中的设置和目标移至仓库根目录下的 `struo.star` 中，将 mise 的 pin 从 `github:tuist/once` 更新为 `github:tuist/struo`，并将 `once` 命令替换为 `struo`。将脚本头从 `# once` 更新为 `# struo`，并将 shebang 更新为 `#!/usr/bin/env -S struo exec -- bash`。将 `ONCE_*` 环境变量重命名为 `STRUO_*`，例如 `STRUO_CACHE_PROVIDER`；Tuist 凭据仍使用 `TUIST_TOKEN`.

将忽略文件中的 `.once/` 条目更改为 `.struo/`。输出现在位于 `.struo/out/` 下，共享的本地内容缓存使用 `$XDG_CACHE_HOME/struo/cas`（默认为 `~/.cache/struo/cas`）。缓存键和本地存储使用新名称，因此升级后本地缓存会为空，而不会迁移旧的缓存条目。请使用 `struo auth login --provider tuist` 重新登录。.

重命名不会改变 Tuist 的兼容端点：实时报告仍使用 `once.events.v1`，现有的 `/api/.../once` 路由也继续受支持。请参阅 [上游重命名指南](https://struo.run/changelog/2026-11-18-once-is-now-struo?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started).

## 连接项目 {#connect-the-project}

对于代理驱动的设置，请按照 <.localized_link href="/guides/get-started#account-and-project">MCP 账号和项目创建</.localized_link> 操作，并设置 `build_system: "once"`（Struo 的兼容值），然后使用下方的手动提供商绑定。提供已授权的 `TUIST_TOKEN` 或 Struo 支持的无头 OIDC 认证。MCP 认证不会登录 Struo；当构建凭证已可用时，无需浏览器或 Tuist CLI。

如果改用交互式设置，请在代码库根目录运行：

```bash
struo connect --provider tuist --create
```

Struo 会在需要时为你登录，在你的个人账户下创建一个 Tuist 项目，并将 provider 绑定写入 `struo.star`。请参阅 [连接项目](https://struo.run/docs/guide/infrastructure/connect?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) 以选择其他账号或现有项目。

对于现有的 Tuist 项目，请自行配置提供商和缓存绑定：

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
    # url = "https://your-tuist-server.example.com",
)

use_infrastructure(cache = {"provider": "tuist"})
```

将 `acme` 和 `app` 替换为你的账号和项目标识。提供已授权的构建凭证后，可直接运行命令；否则请进行交互式认证：

```bash
struo auth login --provider tuist
```

提交 `struo.star`，以便团队成员和 CI 共享目标配置，而不是共享你的凭据。每位开发者在自己的机器上独立登录。

## 共享缓存

本地缓存只对填充它的机器有帮助。配置 Tuist 后，Struo 可以恢复其他开发者或 CI 生成的匹配结果，而无需重新运行相同的工作。

照常运行你的可缓存脚本或图目标：

```bash
struo build MyApplication
```

打开 **Struo Cache** 仪表板中的页面以检查远程缓存活动。请参阅 <.localized_link href="/guides/features/cache/struo">Struo 缓存</.localized_link> 了解设置和跨机器复用检查。

## 构建洞察

Struo 在运行开始时会打印一个仪表板链接。打开它即可在运行过程中跟踪图、操作状态和缓存决策。使用 **构建** 来比较本地和 CI 的性能并调查失败的操作。保留 CI 日志以获取完整的进程输出；目前不支持原始操作日志摄取。

请参阅 <.localized_link href="/guides/features/build-insights/struo">Struo 构建洞察</.localized_link> 了解记录的内容以及如何从编码代理或 Grafana 访问它。

## 测试洞察与分片

运行你的 Struo 测试目标：

```bash
struo test
```

打开 **测试** 用于检查报告的测试套件、测试用例、耗时和失败情况。结果取决于测试目标的报告能力；运行测试进程的操作并不会自动生成按用例划分的测试报告。

当测试套件规模超出单机处理能力时，请创建托管分片计划，并将其批次分配到 CI 工作节点。请参阅 <.localized_link href="/guides/features/test-insights/struo">Struo 测试洞察</.localized_link> 和 <.localized_link href="/guides/features/test-sharding/struo">Struo 测试分片</.localized_link>.

## 预览与包体积

向同一个 provider 添加 artifact 绑定，以发布受支持的 Android、Apple 模拟器及 macOS 应用。Struo 仅接受一次 `use_infrastructure` 调用，因此请将 `artifacts` 添加到现有的调用中：

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo artifact publish MyApplication --track review
```

返回的链接将打开你项目的预览；处理可能需要一些时间。有关签名要求以及构建后的可选发布功能，请参阅 <.localized_link href="/guides/features/previews/struo">Struo 预览</.localized_link>。

要跟踪包体积，请单独使用 Tuist CLI 分析已构建的 `.app`, `.ipa`, `.xcarchive`, `.apk` 或 `.aab`。请遵循 <.localized_link href="/guides/features/bundle-insights">Apple 或 Android 包体积洞察指南</.localized_link>；发布 Struo 产物不会自动上传包体积报告。

## 持续集成

在 `TUIST_TOKEN` 中使用已授权执行项目操作的账户令牌，或通过受支持的 CI 提供商的 OpenID Connect 身份进行身份验证：

```bash
struo auth login --provider tuist --no-browser
struo build MyApplication
struo test
```

在 GitHub Actions 中，为作业授予 `id-token: write` 和 `contents: read` 权限。请参阅 <.localized_link href="/guides/integrations/continuous-integration#struo">持续集成中的 Struo</.localized_link> 获取示例。个人开发者登录凭证不能作为 CI 凭证。

## 远程执行

启用远程执行的账户还可以在 Tuist 的 Linux 工作节点上运行符合条件的图命令操作。这与共享缓存结果以及运行整个 CI 工作流是分开的。有关工作节点要求和设置，请参阅 <.localized_link href="/guides/features/runners/struo">Struo 远程执行</.localized_link>。
