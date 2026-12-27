---
{
  "title": "目录结构",
  "titleTemplate": ":title · 项目 · 功能 · 指南 · Tuist",
  "description": "了解 Tuist 项目的结构以及如何组织它们。"
}
---
# 目录结构 {#directory-structure}

虽然 Tuist 项目通常用于替代 Xcode 项目，但它们并不局限于这种用例。Tuist 项目还用于生成其他类型的项目，例如 SPM 包、模板、插件和任务。本文档介绍了 Tuist 项目的结构以及如何组织它们。在后续章节中，我们将介绍如何定义模板、插件和任务。

## 标准 Tuist 项目 {#standard-tuist-projects}

Tuist 项目是 **Tuist 生成的最常见的项目类型。** 它们主要用于构建应用、框架和库等。与 Xcode 项目不同，Tuist 项目使用 Swift 定义，这使它们更灵活且更易于维护。Tuist 项目也更加声明式，这使它们更易于理解和推理。以下结构展示了一个生成 Xcode 项目的典型 Tuist 项目：

```bash
Tuist.swift
Tuist/
  Package.swift
  ProjectDescriptionHelpers/
Projects/
  App/
    Project.swift
  Feature/
    Project.swift
Workspace.swift
```

- **Tuist 目录：** 此目录有两个用途。首先，它标识 **项目的根目录位置**. 。这允许构建相对于项目根目录的路径，并允许在项目内的任何目录中运行 Tuist 命令。其次，它是以下文件的容器：
  - **ProjectDescriptionHelpers：** 此目录包含在所有清单文件之间共享的 Swift 代码。清单文件可以 `import ProjectDescriptionHelpers` 以使用此目录中定义的代码。共享代码有助于避免重复并确保项目之间的一致性。
  - **Package.swift：** 此文件包含 Swift Package 依赖项，Tuist 使用 Xcode 项目和 target 来集成它们（如 [CocoaPods](https://cocoapods.org)），这些项目和 target 是可配置和可优化的。了解更多 <.localized_link href="/guides/features/projects/dependencies">此处</.localized_link>.

- **根目录**: 项目的根目录，其中也包含 `Tuist` 目录。
  - <.localized_link href="/guides/features/projects/manifests#tuistswift"><strong>Tuist.swift：</strong></.localized_link> 此文件包含在所有项目、workspace 和环境中共享的 Tuist 配置。例如，它可用于禁用 scheme 的自动生成，或定义项目的部署目标。
  - <.localized_link href="/guides/features/projects/manifests#workspaceswift"><strong>Workspace.swift：</strong></.localized_link> 此清单表示一个 Xcode workspace。它用于对其他项目进行分组，还可以添加额外的文件和 scheme。
  - <.localized_link href="/guides/features/projects/manifests#projectswift"><strong>Project.swift：</strong></.localized_link> 此清单表示一个 Xcode 项目。它用于定义属于该项目的 target 及其依赖项。

在与上述项目交互时，命令期望在工作目录或通过 `--path` 标志指定的目录中找到 `Workspace.swift` 或 `Project.swift` 文件。清单应位于包含 `Tuist` 目录的目录或其子目录中，该目录代表项目的根目录。

> [提示]
> Xcode workspace 允许将项目拆分为多个 Xcode 项目，以减少合并冲突的可能性。如果你使用 workspace 就是为了这个目的，那么在 Tuist 中就不需要它们了。Tuist 会自动生成一个包含项目及其依赖项项目的 workspace。


## Swift Package <Badge type="warning" text="beta" /> {#swift-package-badge-typewarning-textbeta-}

Tuist 还支持 SPM 包项目。如果你正在开发一个 SPM 包，则无需更新任何内容。Tuist 会自动识别根目录下的 `Package.swift`，并且 Tuist 的所有功能都会像它是 `Project.swift` 清单一样工作。

首先，在你的 SPM 包中运行 `tuist install` 和 `tuist generate`。你的项目现在应该拥有与原生 Xcode SPM 集成中完全相同的 scheme 和文件。不过，现在你还可以运行 <.localized_link href="/guides/features/cache">`tuist cache`</.localized_link> 来预编译大部分 SPM 依赖和模块，让后续构建变得极其迅速。
