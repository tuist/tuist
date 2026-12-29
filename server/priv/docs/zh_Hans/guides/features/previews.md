---
{
  "title": "Previews",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "通过 Tuist Previews 共享移动应用、桌面应用和命令行工具，让团队成员无需在本地重新构建即可试用。"
}
---
# Previews {#previews}

Tuist Previews 让团队成员无需在本地重新构建即可试用移动应用、桌面应用和命令行工具。将构建产物发布到 Tuist 项目，然后分享其预览链接。

## 可预览的内容 {#what-you-can-preview}

- **移动应用：** Android APK 以及 Apple 应用包或 IPA。支持的设备、模拟器及签名要求取决于发布工作流。
- **桌面应用：** macOS 应用包。
- **命令行工具：** macOS 或 Linux 可执行文件，可独立存在或与依赖项打包在一起。

请参阅 <.localized_link href="/guides/features/previews/types">支持的类型</.localized_link> 了解打包和兼容性要求。产物类型决定了预览的运行环境，但不决定由哪个构建系统生成。

## 发布预览 {#publish-a-preview}

选择你的构建系统以获取设置和发布命令：

<.home_cards>
  <.home_card
    title="Xcode"
    details="Share applications from existing Xcode projects or Tuist-generated projects."
    link="/guides/features/previews/xcode"
  />
  <.home_card
    title="Gradle"
    details="Share Android apps and native command-line tools from Gradle projects."
    link="/guides/features/previews/gradle"
  />
  <.home_card
    title="Bazel"
    details="Share Android apps, Apple apps, and command-line tools with companion Bazel rules."
    link="/guides/features/previews/bazel"
  />
  <.home_card
    title="Struo"
    details="Publish eligible Android, Apple simulator, and macOS applications with Struo's native artifact provider."
    link="/guides/features/previews/struo"
  />
</.home_cards>

如果你已有受支持的构建产物，请使用 <.localized_link href="/cli/share">`tuist share`</.localized_link> 在不集成构建系统的情况下进行发布。打包和签名要求仍然适用。

## 运行预览 {#run-a-preview}

接收者无需拥有生成该预览的构建系统。选择访问兼容构建产物的方式：

<.home_cards>
  <.home_card
    title="CLI"
    details="Run mobile apps, macOS apps, and command-line previews with tuist run."
    link="/guides/features/previews/run/cli"
  />
  <.home_card
    title="macOS app"
    details="Run compatible Apple previews through the Tuist menu bar app."
    link="/guides/features/previews/run/macos"
  />
  <.home_card
    title="iPhone app"
    details="Find and access your Apple previews on iPhone."
    link="/guides/features/previews/run/ios"
  />
</.home_cards>

## 可见性 {#visibility}

Previews 使用项目的默认可见性。私有 Previews 需要身份验证和项目访问权限。由<.localized_link href="/guides/features/remote-builds">远程构建</.localized_link>生成的 Previews 始终为私有，即使在公开项目中也是如此。仅当构建产物可与任何人共享时，才在项目设置中将 Previews 设为公开。公开可见性不会绕过平台签名或设备安装要求。

## 轨道 {#tracks}

轨道将预览组织到命名组中，例如用于内部测试人员的 `beta` 或用于自动构建的 `nightly`。在工作流的发布命令中指定轨道；轨道在首次使用时惰性创建。使用它们按用途对预览进行分组，并在 Tuist 仪表盘中筛选预览。

## README 徽章 {#readme-badge}

在仓库的 `README` 中添加一个指向最新预览的徽章：

[![Tuist Preview](https://tuist.dev/Dimillian/IcySky/previews/latest/badge.svg)](https://tuist.dev/Dimillian/IcySky/previews/latest)

将账户和项目标识符替换为你自己的：

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest)
```

如果项目包含多个具有不同 Bundle ID 的应用，请添加 `bundle-id` 查询参数来选择应用：

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest?bundle-id=com.example.app)
```
