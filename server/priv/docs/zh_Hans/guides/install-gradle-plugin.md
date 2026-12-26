---
{
  "title": "安装 Gradle 插件",
  "titleTemplate": ":title · 指南 · Tuist",
  "description": "了解如何在项目中安装和配置 Tuist 的 Gradle 插件。"
}
---
# 安装 Gradle 插件 {#install-the-gradle-plugin}

Tuist 提供了一个 Gradle 插件，可与你的 Gradle 项目集成，以启用<.localized_link href="/guides/features/cache/gradle-cache">远程构建缓存</.localized_link>和<.localized_link href="/guides/features/build-insights/gradle">构建洞察</.localized_link>等功能。本指南将指导你完成插件的安装和配置。

该插件需要 Gradle 8.12.1 或更高版本。

## 1. 初始化 Tuist {#initialize-tuist}

在 Gradle 项目根目录下运行以下命令：

::: code-group

```bash [Mise]
mise x tuist@latest -- tuist init
```

```bash [Global Tuist (Homebrew)]
tuist init
```
<!-- -->
:::

该命令将引导你完成身份验证、创建或选择 Tuist 项目，以及为 Gradle 项目生成配置。

## 2. 应用插件 {#apply-the-plugin}

运行 `tuist init` 后，你需要按照命令输出的指示，将 Tuist 插件添加到 `settings.gradle.kts` 中：

<!-- @snippet: ./_gradle-plugin-block -->

## 3. 为团队和持续集成配置身份验证 {#authenticate}

虽然 `tuist init` 会在本地为你进行身份验证，但你的团队成员和<.localized_link href="/guides/integrations/continuous-integration">持续集成</.localized_link>环境需要单独进行身份验证。

每位团队成员都应运行以下命令，以便在其机器上获取 Tuist 功能的访问权限：

```bash
tuist auth login
```

使用自托管或本地 Tuist 服务器时，请传入在 `tuist.toml` 中配置的相同基础 URL:

```bash
tuist auth login --url http://localhost:8080
tuist auth whoami --url http://localhost:8080
```

保持主机名拼写一致。例如，为 `localhost` 存储的登录信息与为 `127.0.0.1` 存储的登录信息是相互独立的.

对于自动化运行器，请遵循<.localized_link href="/guides/server/authentication#continuous-integration">持续集成身份验证指南</.localized_link>为你的环境配置身份验证。

在 GitHub Actions 和 CircleCI 上，以及在配置了<.localized_link href="/guides/server/authentication#bitrise">信任策略</.localized_link>和 `TUIST_OIDC_ACCOUNT` 的 Bitrise 上，插件会自动使用 CI 提供商的<.localized_link href="/guides/server/authentication#oidc-tokens">OpenID Connect 令牌</.localized_link>进行身份验证，因此 CI 环境既不需要 `TUIST_TOKEN` 密钥，也不需要 Tuist CLI。在 GitHub Actions 和 CircleCI 中，将仓库连接到你的 Tuist 项目，并为任务分配身份令牌。在 GitHub Actions 中，这对应于 `permissions: id-token: write`:

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v5
        with:
          distribution: temurin
          java-version: "21"
      - run: ./gradlew build
```

当既不存在 `TUIST_TOKEN` 也不存在来自 `tuist auth login` 的登录信息时，插件会在首次向 Tuist 发出请求时交换身份令牌，并将生成的会话保留在内存中供构建使用。它绝不会将该会话写入磁盘。来自其他提供商的工作负载身份可以通过 `TUIST_OIDC_TOKEN` 以及 `TUIST_OIDC_ACCOUNT` 传递，如<.localized_link href="/guides/server/authentication#workload-identity-trust-policies">工作负载身份信任策略</.localized_link>中所述.

## 配置缓存与隔离项目 {#configuration-cache-and-isolated-projects}

该插件支持 Gradle 的配置缓存和 [隔离项目](https://docs.gradle.org/current/userguide/isolated_projects.html)。请将插件保留在 `settings.gradle.kts` 中；无需将其单独应用到每个子项目。

Tuist 不会自动启用这两个功能。如需启用，请将以下内容添加到 `gradle.properties` 中:

```properties
org.gradle.configuration-cache=true
org.gradle.unsafe.isolated-projects=true
```

你的构建脚本和其他插件也必须支持这些功能。Gradle 会在存储配置缓存时报告兼容性问题。

## 发布预览 {#publish-previews}

对于 Android 应用模块，该插件会注册 `tuistShare<Variant>` 任务：

```bash
./gradlew :app:tuistShareDebug --track nightly
```

该任务会构建并验证单个已签名的 APK，然后使用你现有的 Tuist 身份验证将其发布。调用该任务即为启用：普通的 `assemble`, `build` 和测试任务不会发布预览。无需 CLI 上传步骤。有关资格、缓存重放和失败行为，请参阅<.localized_link href="/guides/features/previews/gradle">Gradle 预览</.localized_link>。

## 配置参考 {#configuration-reference}

以下选项在 `settings.gradle.kts` 的 `tuist` 扩展块中可用:

| 选项 | 类型 | 默认值 | 描述 |
| --- | --- | --- | --- |
| `project` | `String?` | `null`（可选） | `account/project` 格式的项目标识符。如果未设置，插件将从 `tuist.toml` 中读取. |
| `url` | `String?` | `null` | Tuist 服务器的基础 URL。如果未设置，则默认为 `"https://tuist.dev"` 或 `tuist.toml` 中定义的值. |
| `uploadInBackground` | `Boolean?` | `null` | 是否在后台上传构建和测试洞察。当为 `null`（默认值）时，本地构建的上传在后台运行，而持续集成运行器的上传在前台运行。 |
| `stressNewTests.mode` | `String?` | `null` | `"report"` 或 `"enforce"`。重新运行构建添加的测试用例，并标记任何被证明为不稳定的测试；请参阅<.localized_link href="/guides/features/test-insights/flaky-tests/gradle#stress-testing-new-tests">压力测试新测试</.localized_link>。未设置时关闭。 |
| `coverage.enabled` | `Boolean?` | `null` | 使用 JaCoCo 测量测试覆盖率，并在每次测试运行时上传。未设置时关闭。`TUIST_TEST_COVERAGE` 环境变量会覆盖此设置；请参阅<.localized_link href="/guides/features/test-code-coverage/gradle">Gradle 代码覆盖率</.localized_link>. |

对于使用 `http://` URL 的本地服务器，仅在该本地配置中允许不安全协议：

```kotlin
tuist {
    buildCache {
        allowInsecureProtocol = true
    }
}
```

请勿为托管服务器或其他 `https://` 服务器启用 `allowInsecureProtocol`。

> [!NOTE]
> **Tuist.toml**
>
> 配置 `project`（以及可选的 `url`）的推荐方法是在项目根目录下使用 `tuist.toml` 文件。这样，该配置将在 Tuist 命令行界面和 Gradle 插件之间共享。如果需要，你仍可在 `settings.gradle.kts` 中覆盖这些值。

```toml
project = "account/project"
url = "https://tuist.dev"
```

## HTTP 代理 {#http-proxy}

如果你的网络通过 HTTP 代理路由出站流量，请参阅 <.localized_link href="/guides/integrations/http-proxy">HTTP 代理指南</.localized_link>.

## 后续步骤 {#next-steps}

安装并配置插件后，你可以启用以下功能：

- <.localized_link href="/guides/features/cache/gradle-cache">远程构建缓存</.localized_link>，用于在团队和持续集成运行器之间共享构建产物。
- <.localized_link href="/guides/features/build-insights/gradle">构建洞察</.localized_link>，用于在 Tuist 仪表板中跟踪任务耗时和缓存行为。
- <.localized_link href="/guides/features/test-insights/gradle">测试洞察</.localized_link>，用于跟踪测试性能并检测不稳定测试。
- <.localized_link href="/guides/features/test-insights/flaky-tests">不稳定测试</.localized_link>，用于自动检测、跟踪和隔离不稳定测试。
- <.localized_link href="/guides/features/test-code-coverage/gradle">代码覆盖率</.localized_link>，用于按提交、项目和文件跟踪测试覆盖率。
