---
{
  "title": "Gradle 项目",
  "titleTemplate": ":title · 快速入门 · 指南 · Tuist",
  "description": "将 Gradle 项目连接到 Tuist，以获取共享远程构建缓存、跨 CI 的构建和测试洞察、包大小跟踪以及预览链接。"
}
---
# Gradle 项目 {#gradle-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/gradle-project
```

:::

按照以下步骤将现有的 Gradle 项目接入 Tuist。`dev.tuist` Gradle 插件会将 Gradle 的本地构建缓存连接到 Tuist 的远程缓存，并将构建和测试数据上传到控制台，且无需更改任何 `./gradlew` 命令。

以下每个章节都会先介绍目前缺失的功能，然后逐步引导你了解填补这些空白的具体功能。

## 前提条件

- 一个包含 `settings.gradle.kts`（或 `settings.gradle`）的 Gradle 项目).
- Gradle 8.12.1 或更高版本。当向插件提供已授权的 `TUIST_TOKEN` 时，Tuist CLI 为可选项。

## 连接项目

对于由代理驱动的设置，请按照 <.localized_link href="/guides/get-started#account-and-project">MCP 账户和项目创建</.localized_link> 流程，使用 `build_system: "gradle"`，然后调用 `get_gradle_integration_guide`。该指南涵盖仓库配置、独立的构建凭据以及 MCP 报告验证。使用作用域 `TUIST_TOKEN` 时，此路径既不需要浏览器登录，也不需要 Tuist CLI。

等效的手动设置是在根目录的 `tuist.toml` 中使用返回的句柄写入 `project = "account/project"`，然后应用下方的 settings 插件。如果使用不同的 Tuist 服务器，请在该文件中设置 `url`。请勿将凭据写入该文件。

若要改用 <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link> 进行交互式设置：

在 Gradle 项目根目录下，运行 `tuist init`。选择 **集成 Gradle 项目**, ，然后在浏览器中进行身份验证，并选择应拥有该项目的账户。

```bash
tuist init
```

当选择 CLI 设置而非 MCP 时，请先对 CLI 进行身份验证，然后使用非交互形式：

```bash
tuist init --build-system gradle --name <project-handle> --account <account>
```

Tuist 会在仓库根目录写入包含项目句柄的 `tuist.toml`，并输出一个 `plugins { ... }` 代码块。将其粘贴到 `settings.gradle.kts` 的顶部:

<!-- @snippet: ../_gradle-plugin-block -->

使用 `./gradlew help` 进行健全性检查。Gradle 应能无错误加载。如果找不到插件，请确保该代码块位于 `settings.gradle.kts` 中，而不是 `build.gradle.kts` 中.

以下所有内容均为可选项，且相互独立。

## 远程构建缓存

Gradle 的本地构建缓存会将任务输出存储在生成它们的机器上。同一分支上的两位开发者只能命中各自 `~/.gradle` 目录中的缓存，而无法命中对方的缓存；CI 每次运行任务时都会命中一个全新的空缓存。

Tuist 远程缓存扩展了 Gradle 已经在跨机器场景中使用的相同键值协议。任务的输出会在首次执行该任务的机器上上传，并由遇到相同输入的其他任何人下载。在 `gradle.properties` 中启用它:

```properties
org.gradle.caching=true
```

然后在两个环境中进行构建：

```bash
./gradlew clean build --build-cache --info
```

可缓存任务在第二次运行时会报告 `FROM-CACHE`。打开 **缓存** 控制台上的页面，查看随时间变化的命中率。

## 构建洞察

Gradle 会在构建结束时输出任务耗时，并使用 `--profile` 生成每次构建的 HTML 报告。两者都不会跨运行进行聚合。一个在一系列提交中逐渐变慢的任务，在任何单次构建的报告中看起来都和以前一样。

应用 `dev.tuist` 插件后，它会自动将每次构建的任务耗时上传到控制台。无需额外配置。打开 **构建** 控制台上的页面，在下一次执行 `./gradlew build` 后查看趋势。

## 测试洞察

Gradle 的测试报告按构建存放在 `build/reports/tests/` 目录下。一个在十次 CI 运行中间歇性失败的测试，在任何一份单独的报告中看起来都像是一个恰好失败了一次的稳定测试。

测试洞察会记录每次 `./gradlew test` 运行中每个任务的结果和耗时，并跨运行关联结果。不稳定测试、慢速测试和失败项会显示在控制台的 **测试** 标签页中。当不稳定测试累积时，请从控制台将它们隔离，以免它们继续阻塞合并。

该插件还支持 **压力测试模式** ，该模式会重新运行构建引入的测试用例，并在它们合入之前标记任何被证明是不稳定的用例。将其添加到 `settings.gradle.kts` 中的 `tuist` 扩展中:

```kotlin
tuist {
    stressNewTests {
        mode = "report" // or "enforce"
    }
}
```

## 代码覆盖率

JaCoCo 会为每个测试任务和每台机器生成一份覆盖率报告。没有工具会合并某个 commit 的 CI 任务报告，也不会显示分支的覆盖率是上升还是下降。

该插件可以使用 JaCoCo 测量 JVM 和 Android 单元测试，并在每次测试运行时上传覆盖率。Tuist 会将某个 commit 的所有运行（包括分片）汇总为一个数据。在 `settings.gradle.kts` 的 `tuist` 扩展中开启此功能。:

```kotlin
tuist {
    coverage {
        enabled = true
    }
}
```

打开 **代码覆盖率** 仪表板上的选项，即可查看每个 commit 和每个文件的覆盖率。有关在 CI 上完成 commit 以及 Robolectric 设置的详细信息，请参阅<.localized_link href="/guides/features/test-code-coverage/gradle">Gradle 代码覆盖率</.localized_link>。

## Bundle 洞察

Android Gradle Plugin 会在构建输出中报告生成的 `.aab` 大小。该数值会随着分支的删除而消失，跨版本比较大小是一项繁琐的手工统计工作。Play Console 也会报告相同的数值，但前提是必须先上传产物。

Bundle 洞察会记录每个 `.aab`（推荐）或 `.apk` 的安装和下载大小，并在超过分支阈值时使 PR 检查失败。请在构建步骤之后立即将此添加到 CI 中：

```bash
tuist inspect bundle App.aab
```

打开 **Bundle 洞察 → Android** 仪表板上的选项，以查看趋势并配置阈值。

## Previews

Play Console 的内部测试轨道在每次分享时都会增加审核和传播延迟。通过 Slack 或电子邮件发送原始 `.apk` 速度更快，但无法追踪特定消息引用的是哪个构建版本。

该插件可以直接构建并发布应用变体，无需通过单独的 CLI 上传：

```bash
./gradlew :app:tuistShareDebug --track nightly
```

请求 `tuistShare<Variant>` 任务会将该调用加入发布流程；普通构建永远不会上传 Previews。有关受支持的 APK、签名和安装，请参阅<.localized_link href="/guides/features/previews/gradle">Gradle Previews</.localized_link>。

## 邀请团队加入

缓存命中、洞察和压力测试的效果会随着连接到项目的人数增加而成倍放大。从仪表板的账户设置中邀请团队成员加入组织，并设置<.localized_link href="/guides/integrations/authentication/sso">单点登录</.localized_link>（Google、Okta、Microsoft），让新成员只需点击一下即可入职，而无需每个人手动执行 `tuist auth login`.

对于 CI，请勿使用个人登录。请使用 CI 提供商的 OIDC 身份进行身份验证，或者使用 **CI** 预设在仪表板中创建账户令牌，并将其设置为 `TUIST_TOKEN`。请参阅<.localized_link href="/guides/server/authentication#gradle-plugin-authentication">Gradle 插件身份验证</.localized_link>。.

## 完整插件参考

此处介绍的内容是在 Gradle 项目中发挥 Tuist 价值的最基本配置。`tuist` 扩展块、`stressNewTests` 模式和 CI 身份验证的配置选项位于 [安装 Gradle 插件](https://tuist.dev/en/docs/guides/install-gradle-plugin) 参考文档中。
