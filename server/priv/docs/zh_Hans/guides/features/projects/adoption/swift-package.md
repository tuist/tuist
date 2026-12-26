---
{
  "title": "在 Swift Package 中使用 Tuist",
  "titleTemplate": ":title · 采用 · 项目 · 功能 · 指南 · Tuist",
  "description": "了解如何在 Swift Package 中使用 Tuist。"
}
---
# 在 Swift Package 中使用 Tuist <Badge type="warning" text="beta" /> {#using-tuist-with-a-swift-package-badge-typewarning-textbeta-}

Tuist 支持将 `Package.swift` 作为项目的 DSL，并将其中的包 targets 转换为原生的 Xcode 项目与 targets。

> [!WARNING]
> 此功能旨在为开发者提供一种简便的方式，以评估在 Swift Package 中采用 Tuist 的影响。因此，我们不打算支持 Swift Package Manager 的所有功能，也不会将 Tuist 的每一项独有功能（如 <.localized_link href="/guides/features/projects/code-sharing">项目描述辅助工具</.localized_link> ）引入到 Package 领域。


> [!NOTE]
> **根目录**
>
> Tuist 命令要求特定的<.localized_link href="/guides/features/projects/directory-structure#standard-tuist-projects">目录结构</.localized_link>，其根目录由 `Tuist` 或 `.git` 目录标识。


## 在 Swift Package 中使用 Tuist {#using-tuist-with-a-swift-package}

我们将使用 Tuist 配合 [TootSDK Package](https://github.com/TootSDK/TootSDK) 仓库，该仓库包含一个 Swift Package。我们首先要做的是克隆该仓库：

```bash
git clone https://github.com/TootSDK/TootSDK
cd TootSDK
```

进入仓库目录后，我们需要安装 Swift Package Manager 依赖项：

```bash
tuist install
```

在底层，`tuist install` 使用 Swift Package Manager 来解析并拉取该包的依赖项。
解析完成后，你就可以生成项目了：

```bash
tuist generate
```

大功告成！你现在拥有了一个原生 Xcode 项目，可以打开并开始工作。
