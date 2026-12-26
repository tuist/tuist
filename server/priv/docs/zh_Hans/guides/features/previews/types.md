---
{
  "title": "支持的预览类型",
  "titleTemplate": ":title · 预览 · Tuist",
  "description": "移动应用、macOS 应用和命令行预览的打包与兼容性要求。"
}
---
# 支持的预览类型

预览类型决定了你需要打包的内容以及它的运行环境，这与生成它的构建系统无关。每种发布工作流都有其各自的签名和资格要求。

## 移动应用 {#mobile-apps}

- **Android：** 已签名的应用 APK。接收者需要兼容的 Android 设备或模拟器。Android App Bundle（`.aab`）不是预览安装包。
- **Apple：** 用于模拟器的应用包，或用于真机的导出 IPA。真机构建需要配置描述文件，以允许在接收者的设备上安装。

这些 <.localized_link href="/guides/features/previews/xcode">Xcode</.localized_link>, <.localized_link href="/guides/features/previews/gradle">Gradle</.localized_link>和 <.localized_link href="/guides/features/previews/bazel">Bazel</.localized_link> 指南介绍了各工作流可以发布哪些产物。例如，Bazel 和 Struo 发布支持符合条件的 Apple 模拟器及 macOS 应用，不支持真机构建。

## 桌面应用 {#desktop-apps}

分享已构建的 macOS 应用包：

```bash
tuist share path/to/MyApp.app
```

签名和公证要求仍然适用。桌面应用包不同于 Tuist macOS 应用，后者是接收者用来运行预览的应用。

## 命令行工具 {#command-line-tools}

分享 macOS 或 Linux 上的独立可执行文件：

```bash
tuist share path/to/my-tool
```

如果 CLI 需要资源包、动态库或辅助可执行文件，请组装一个分发目录，并指定相对于该目录的入口点：

```bash
tuist share path/to/distribution --executable bin/my-tool
```

整个分发目录都会被上传。请包含你的工具所需的库、资源和辅助程序，并确保它可以在构建目录之外运行。脚本需要 shebang 以及接收者系统上已安装的解释器。

可执行文件本身不携带图标。可以通过 `--icon` 传入 PNG 文件以在预览中显示图标，例如用于 Linux 桌面应用：

```bash
tuist share path/to/distribution --executable bin/my-app --icon path/to/icon.png
```

## 多个 CLI 目标 {#multiple-cli-targets}

一个预览会将同一次提交中相同 CLI 的构建分组；每次构建包含一个操作系统及一种或多种 CPU 架构的分发内容。例如，一个预览可以包含 macOS arm64、macOS x86_64 和 Linux x86_64 分发。通用 macOS 可执行文件可在一次构建中涵盖两种 Mac 架构。

分别构建每个目标，然后从同一个 Git 检出中依次发布分发内容，并使用相同的入口点基础名称和轨道：

```bash
tuist share dist/macos-arm64 --executable bin/tuist --track pr
tuist share dist/macos-x86_64 --executable bin/tuist --track pr
tuist share dist/linux-x86_64 --executable bin/tuist --track pr
```

这些上传会将构建添加到同一个预览链接。请在所有上传中保持项目、提交、发布账户、CLI 名称和轨道一致。Tuist 会选择与接收者的操作系统和 CPU 架构相匹配的构建。

## 客户端与服务端兼容性 {#client-and-server-compatibility}

使用最新的 Tuist CLI 运行桌面和命令行预览。如果你自托管 Tuist，请在发布这些类型之前更新服务器。移动预览仍可兼容旧版客户端。

请针对接收者的操作系统和 CPU 架构进行构建。Tuist 不会交叉编译你的应用或安装其依赖项；Linux 工具还需要兼容的系统库。

预览以你的用户账户权限运行，而不是在沙盒中运行。请仅运行来自你信任的作者和拉取请求的构建。

请参阅 <.localized_link href="/guides/features/previews/run/cli">使用 CLI 运行预览</.localized_link> 了解执行行为和参数转发，以及 <.localized_link href="/guides/features/previews#visibility">预览概述</.localized_link> 了解访问权限、轨道和 README 徽章。
