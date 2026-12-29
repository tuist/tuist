---
{
  "title": "Gradle",
  "titleTemplate": ":title · 远程构建 · 功能 · 指南 · Tuist",
  "description": "使用 tuist gradle --remote 在 Tuist 的 Linux 运行器上运行 Android 项目的 Gradle 任务，并将 APK 作为预览返回。"
}
---
# Gradle 远程构建 {#gradle-remote-builds}

`tuist gradle <tasks> --remote` 会在你账户的 Tuist Linux 运行器（已预装 Android SDK）上，使用你传入的任务运行项目的 Gradle wrapper。它会原样发送你的工作副本（包括未提交的更改），因此无需先推送任何内容。该命令会将 Gradle 的输出流式传输到你的终端。当构建生成 APK 时，它会将该 APK 作为私有预览分享，你可以将其安装到 Android 手机上。

## 前提条件 {#requirements}

- <.localized_link href="/guides/features/runners">Tuist 运行器</.localized_link>，账户中至少包含一个 Linux 运行器配置文件。
- 一个已连接到其 GitHub 仓库的 Tuist 项目。其完整标识从 `tuist.toml` 中的 `project` 读取。.
- 在 Linux 或 macOS 上，包含 Gradle wrapper（`gradlew`）的仓库 Git 工作副本。
- 账户管理员，或具有 `account:remote_builds:write` 或 `account:runners:write` 权限且能访问该项目的账户令牌。已连接的 Amp 工作区和 Claude Code 环境中的 <.localized_link href="/guides/features/remote-builds#agents">代理</.localized_link> 自带此令牌。

## 快速开始 {#quick-start}

在包含 Gradle wrapper 的目录或其下的任意目录中，传入要运行的任务：

```bash
tuist gradle :app:assembleDebug --remote
```

```text
✔ Sent 06daaaa0c5 (4.1 MB) and 2 changed files (612 bytes)
✔ Queued job 4000000000000091
Running gradle :app:assembleDebug on Tuist Runners
Applied the local changes (2 files)
Tuist cache volume attached (warm=true)
openjdk version "17.0.13" 2024-10-15
...
BUILD SUCCESSFUL in 41s
Sharing app-debug.apk as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000091/jobs/4000000000000091
```

每个参数都会按你输入的原样传递给 wrapper，因此测试和其他任务的运行方式相同：

```bash
tuist gradle :app:testDebugUnitTest --remote
tuist gradle :app:lintDebug -Pci=true --info --remote
```

必须使用 `--remote`：在本地构建请运行 `./gradlew`。当作业失败时，命令会以非零状态退出，且 Gradle 输出中的路径会指向你的本地工作副本。

## 运行器上执行的操作 {#what-runs}

1. **检出。** 作业会检出你工作副本所在的提交，并应用你的未提交更改（包括未跟踪的文件）。运行器永远不会克隆仓库。
2. **缓存。** 作业会附加你的 CI 保留在 `tuist-gradle` <.localized_link href="/guides/features/runners/cache-volumes">缓存卷</.localized_link> 中的 Gradle 缓存和 wrapper 分发版，以及 [你列出的内容](#configuration)。它会读取这些内容但从不保存。当项目应用 <.localized_link href="/guides/features/cache/gradle-cache">Tuist Gradle 插件</.localized_link> 时，Gradle 还会读取其远程构建缓存。
3. **JDK。** 它会安装 Temurin JDK 17 或你锁定的版本，除非运行器镜像已自带 JDK 且你未锁定任何版本。Tuist 会固定每个版本的具体发行版，并在解压前校验其校验和。
4. **设置。** 它会运行你的准备脚本（如果有）。
5. **构建。** 它会在最靠近你运行命令的 wrapper 目录中，使用你的参数运行 `./gradlew`。使用 Tuist Gradle 插件时，构建及其测试会显示在 <.localized_link href="/guides/features/build-insights/gradle">构建洞察</.localized_link> 和 <.localized_link href="/guides/features/test-insights">测试洞察</.localized_link> 中.
6. **预览。** 当构建恰好生成一个已签名的 APK（如 `app-debug.apk`）时，它会将该 APK 作为不发送通知的私有预览进行分享。测试和未签名的 APK 不计入在内。如果生成了多个（例如每种 flavor 一个），请构建单个变体以获取预览。

作业最多可运行 60 分钟。Android App Bundle（`.aab`）不会被分享，且目前尚无云端 Android 设备运行该预览。

## 配置 {#configuration}

远程 Gradle 构建无需配置即可工作。仓库根目录的 `tuist.toml` 可以选择运行器配置文件和 JDK、准备运行器并附加更多 CI 缓存：

```toml
project = "acme/app"

[remote.linux]
profile = "linux-large"
java = "21"
prepare = "scripts/prepare-remote-build"

[[remote.linux.caches]]
key = "npm"
paths = ["~/.npm"]
```

| 键 | 描述 |
| --- | --- |
| `[remote.linux] profile` | 用于构建的 Linux 运行器配置文件 |
| `[remote.linux] java` | Temurin JDK 的主版本：`"8"`, `"11"` 或 `"16"` 至 `"27"`。若运行器镜像未包含 JDK，则默认为 `"17"` |
| `[remote.linux] prepare` | 相对于仓库根目录的脚本，在 Gradle 之前运行 |
| `[[remote.linux.caches]]` | 要附加的 CI 缓存，如 <.localized_link href="/guides/features/remote-builds/xcode#ci-caches">Xcode 远程构建</.localized_link> 中所述 |

未指定 `profile` 时，构建将在账户中按名称排序的第一个使用 Tuist 镜像（内置 Android SDK）的 Linux 配置上运行。`prepare` 默认为 `[sandbox.linux] boot`。项目的远程构建可能使用的<.localized_link href="/guides/features/remote-builds#secrets">账户密钥</.localized_link>会作为环境变量传入，例如用于读取私有 Maven 仓库。

## 命令参考 {#reference}

```bash
tuist gradle <tasks and options> --remote [--detach] [--no-preview] [--path <directory>]
```

| 选项 | 描述 |
| --- | --- |
| `--remote` | 在 Tuist Runner 上构建。必填。 |
| `--detach` | 将任务加入队列并返回，不跟踪其执行。 |
| `--no-preview` | 不将 APK 作为 Preview 共享。 |
| `--path` | 包含 `tuist.toml` 和 wrapper 的目录。默认为当前目录。 |
