---
{
  "title": "Gradle Previews",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "使用 Tuist Previews 构建并分享 Gradle 项目中的 Android 应用和原生命令行工具。"
}
---
# Gradle Previews

直接从 Gradle 构建并分享 Android 应用和原生命令行工具。请从 <.localized_link href="/guides/get-started/gradle-project">Gradle 项目指南</.localized_link> 开始，以连接项目并完成身份验证。

## Android 应用

```bash
./gradlew :app:tuistShareDebug
```

`dev.tuist` 设置插件会为 Android Gradle Plugin（8.8.2 或更高版本）的每个应用变体注册一个 `tuistShare<Variant>` 任务。将 `app` 和 `Debug` 替换为你的应用模块和变体，例如对于 product flavor 使用 `:app:tuistShareDemoDebug`。该任务会在发布前通过 Gradle 声明的产物依赖构建 APK。当构建输出已是最新或从构建缓存中恢复时，它同样有效。

仅支持单个已签名的通用应用 APK。Android 的 debug 变体通常使用 debug 签名密钥；release 变体需要你自己的签名配置。该任务会在身份验证或上传前验证 APK 签名。未签名、无效、插桩和拆分的 APK 会被拒绝。库模块、测试 APK 和 Android App Bundle (`.aab`) 不是发布目标。

## 原生命令行工具

使用 Gradle 的 `cpp-application` 或 `swift-application` 插件的项目会为每个原生二进制文件获得一个分享任务：

```bash
./gradlew :app:tuistShareMainDebug
```

该任务会构建并打包已安装的分发包，包括其启动器和运行时库。对 release 二进制文件使用 `tuistShareMainRelease`。面向多台机器的项目会为每个二进制文件提供一个任务；运行 `./gradlew :app:tasks --all` 以查找它们的名称。

支持适用于 arm64 或 x86_64 的原生 macOS 和 Linux 可执行文件。在目标平台上使用 Gradle 插件所需的工具链进行构建。此集成不支持 JVM 应用及其生成的启动器脚本。

## 发布行为

分享任务使用插件现有的 Tuist 凭证进行发布，而无需调用 Tuist CLI。普通的 `assemble`, `build` 和测试任务永远不会发布预览。

分享后，打开 **Previews** 在你的项目中以复制链接。重复分享同一构建和 track 会复用其发布，包括在构建缓存命中后。上传失败或未确认会导致分享任务失败；它们不会被报告为成功的预览。

## CI 和 tracks

配置 <.localized_link href="/guides/integrations/continuous-integration">CI 身份验证</.localized_link> 使用与插件其他身份验证功能相同的凭证，然后显式请求发布：

```bash
./gradlew :app:tuistShareDebug --track nightly
```

以相同的方式将 `--track nightly` 添加到原生分享任务中。任务使用配置的 Tuist 项目、服务器 URL 和代理设置。预览发布始终需要身份验证。这些任务不会附加 Git 修订元数据、发布说明和自动拉取请求评论。

在托管的 Tuist 上，产物发布会在 30 天后过期。自托管实例使用 `TUIST_APP_PREVIEW_RETENTION_DAYS`；不设置该变量将禁用此系列的过期机制。过期的发布无法通过重复相同的意图来恢复。

## 分享现有 APK

对于在此工作流之外构建的 APK，或者要在旧版上传流程中包含发布说明，CLI 仍然可用：

```bash
tuist share app/build/outputs/apk/debug/app-debug.apk \
  --track nightly --release-notes "Improve checkout"
```

请参阅 <.localized_link href="/guides/features/previews#run-a-preview">运行预览</.localized_link> 以了解如何运行已发布的构建、访问权限、tracks 和 README 徽章。

<!-- @snippet: ./_tuist-share -->
