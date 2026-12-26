---
{
  "title": "Gradle 构建洞察",
  "titleTemplate": ":title · 构建洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 仪表盘中跟踪 Gradle 任务耗时和缓存行为。"
}
---
# Gradle 构建洞察 {#gradle-build-insights}

Tuist 的 Gradle 插件可以将构建分析数据发送至 Tuist，让你能够深入了解任务执行情况和构建性能。

## 配置上传行为 {#configure-upload-behavior}

默认情况下：
- 本地构建的构建分析数据会在后台上传。
- CI 运行的构建分析数据会在前台上传，以避免在短期运行的代理上丢失遥测数据。

你可以使用 `uploadInBackground` 在 `tuist` 扩展中：

```kotlin
tuist {
    uploadInBackground = false // always upload in the foreground
}
```

## 配置参考 {#configuration-reference}

该 `uploadInBackground` 选项可在 `tuist` 扩展块中，位于 `settings.gradle.kts`:

| 选项 | 类型 | 默认值 | 描述 |
| --- | --- | --- | --- |
| `uploadInBackground` | `Boolean?` | `null` （本地后台，CI 前台） | 是否在本地构建时于后台上传构建洞察。使用 `--no-daemon` 运行的构建始终在前台上传，因为 Gradle 会在构建完成后立即退出。 |

此设置不会影响 `buildCache` 块中的远程缓存设置。

## 报告操作者声明 {#report-actor-claim}

构建和测试报告请求包含可选的 `x-tuist-actor-id` 标头，仅当你显式将 `TUIST_ACTOR_ID` 设置为组织范围的标签或配置 `buildInsights.actorId` 在你的设置中。默认情况下不发送任何标签，且插件不会检测操作系统用户名。环境变量覆盖具有最高优先级。将任一覆盖设置为空字符串即可省略报告的标识符；这不会移除由个人凭据建立的身份。无效的覆盖会直接省略该声明，而不会回退。如果自定义代理拒绝不熟悉的标头，请使用 `TUIST_ACTOR_ID=""`.

```kotlin
tuist {
    buildInsights {
        actorId = providers.environmentVariable("CORPORATE_ACTOR_ID").getOrElse("")
    }
}
```

操作者标识符为 1 到 128 字节的非空格可打印 ASCII 字符。任何可以查看项目报告的人都可以看到这些标识符，包括项目公开时的公开查看者，并且它们会随报告一起导出。请勿包含你不想发布的密钥或个人信息。在仪表盘中，已验证的个人凭据具有最高优先级；否则，客户端发送的标识符会被明确标记为 **未验证**. 它们永远不会授予权限或自动链接到 Tuist 用户。旧服务器会忽略归属标头，新服务器则继续接受不带该标头的旧客户端。没有标识符的新共享令牌报告会显示为 **未知**, ，而不是发布组织；历史报告保留其先前的归属。构建和测试列表将已验证用户过滤器与未验证报告标识符过滤器分开。

## 网络信任发布 {#network-trusted-publishing}

自托管部署可以显式允许来自其信任网络的 Gradle 构建和测试报告，而无需开发者凭据。管理员必须配置 `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` 并首先重启实例。这适用于所有受支持的项目；仪表盘中没有相关设置。请参阅 <.localized_link href="/guides/server/self-host/server#network-trusted-access">自托管指南</.localized_link>.

在仓库中一次性配置目标：

```kotlin
tuist {
    project = "organization/project"
    url = "https://tuist.internal.example"
    buildCache { enabled = false }
}
```

构建和测试报告不需要经过身份验证的缓存端点发现。除非实例单独启用了网络信任的缓存访问或开发者提供了令牌，否则请禁用缓存。未签名的测试报告会省略分片和现有构建引用，并且不会驱动隔离或不稳定测试自动化。当确实缺少凭据时，会跳过隔离查询；使用有效凭据时，会保留现有的身份验证行为。如果存在凭据，则仍会使用它们，且无效凭据会导致失败，而不会回退到无凭据发布。当缺少凭据时，插件会自动发现自托管服务器是否允许无凭据报告。无需任何客户端标志或 `buildInsights` 设置。在升级无凭据客户端之前，请将每个服务器副本升级到支持发现的版本。不支持发现的旧服务器、已禁用的实例以及发现错误仍然需要身份验证；身份验证发布保持兼容。显式设置为空的 `TUIST_TOKEN` 默认拒绝无凭证发布，而非放行。对于未配置 secrets 的 fork 或 Dependabot 作业，请直接移除该变量，而非将其定义为空字符串。

服务器会为无凭证报告分配 ID。重复提交可能会生成第二份报告；此模式不保证重试的幂等性，也无法与已认证的测试报告建立关联。此类报告无法触发 VCS 评论或自动故障代理事件。网络访问即为发布的信任边界，并非报告者身份的证明。

## 自定义元数据 {#custom-metadata}

为 Gradle 构建附加标签和键值数据，以便比较来自不同团队、硬件或工作流的运行结果。标签可用作控制台筛选器，值则显示在每个构建的详情页以及 API 和 Model Context Protocol 工具中。

使用环境变量设置元数据：

```sh
export TUIST_BUILD_TAGS="nightly,android"
export TUIST_BUILD_VALUE_TICKET="TUIST-123"
export TUIST_BUILD_VALUE_RUNNER="macos-14"
```

你也可以在以下位置配置元数据： `settings.gradle.kts`:

```kotlin
tuist {
    buildInsights {
        tag("nightly")
        tag("android")
        value("ticket", "TUIST-123")
        value("runner", "macos-14")
    }
}
```

当在两个位置配置了相同的值时， `settings.gradle.kts` 中的值将优先生效。

标签只能包含字母、数字、连字符和下划线。每个构建最多可包含 50 个标签，每个标签最多 50 个字符。每个构建最多可包含 20 个键值对，每个键最多 50 个字符，每个值最多 500 个字符。这些限制与 Xcode 构建元数据的服务器端限制相同。插件在发送报告前会跳过无效的标签以及超大或为空的元数据条目，因此无效配置不会阻止构建洞察报告的其余部分被存储。对于不满足标签约束的值，请使用键值元数据。

自定义元数据对控制台中的项目成员以及通过 API 和 Model Context Protocol 工具可见。请勿将其用于凭证、访问令牌或其他敏感数据。Tuist 会将 Gradle 构建数据（包括此元数据）保留 90 天。请参阅 <.localized_link href="/guides/server/data-retention">数据保留策略</.localized_link> 了解详情。

## 失败详情 {#failure-details}

当构建失败时，插件会报告每个失败的任务或配置步骤的失败原因：异常消息及其原因链，如同 Gradle 控制台打印的那样，例如失败的 `compileJava` 任务的编译器错误或构建脚本中的错误。不会收集堆栈跟踪和任务输出。插件在发送报告前会将项目内的路径转换为相对路径，Tuist 会隐去其识别出的凭证和其他本地路径。每条消息限制为 16 KiB，每个构建最多保留 32 个失败步骤的消息。

项目成员可以通过 API、Model Context Protocol 工具（`get_gradle_build`, `list_gradle_build_tasks` 和 `get_gradle_build_step`）以及 CLI 查看这些失败消息：

```bash
tuist build gradle failure list <build-id>
```

消息可能包含源代码片段和项目详情。通过 [网络信任发布](#network-trusted-publishing) 发布的无凭证报告不包含这些内容。Tuist 会将它们与其余 Gradle 构建数据一起保留 90 天。
