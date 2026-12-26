---
{
  "title": "清单文件",
  "titleTemplate": ":title · 项目 · 功能 · 指南 · Tuist",
  "description": "用于定义 Tuist 项目、工作区和生成配置的清单文件。"
}
---
# 清单文件 {#manifests}

Tuist 默认使用 Swift 文件作为定义项目和工作区以及配置生成过程的主要方式。这些文件在文档中被称为 **清单文件** 。

使用 Swift 的决定是受到 [Swift Package Manager](https://www.swift.org/documentation/package-manager/)的启发，它也使用 Swift 文件来定义包。借助 Swift，我们可以利用编译器来验证内容的正确性并在不同的清单文件之间复用代码，同时利用 Xcode 提供一流的编辑体验，包括语法高亮、自动补全和验证。

> [!NOTE]
> **缓存**
>
> 由于清单文件是需要编译的 Swift 文件，Tuist 会缓存编译结果以加快解析过程。因此，你会注意到第一次运行 Tuist 时，生成项目可能需要稍长一点的时间。后续运行会更快。


## Project.swift {#projectswift}

该 [`Project.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/project) 清单用于声明一个 Xcode 项目。项目会生成在清单文件所在的同一目录中，名称由 `name` 属性指定。

```swift
// Project.swift
let project = Project(
    name: "App",
    targets: [
        // ....
    ]
)
```


> [!WARNING]
> **根变量**
>
> 清单根目录下唯一允许的变量是 `let project = Project(...)`。如果需要在清单的各个部分复用代码，可以使用 Swift 函数。


## Workspace.swift {#workspaceswift}

默认情况下，Tuist 会生成一个 [Xcode 工作区](https://developer.apple.com/documentation/xcode/projects-and-workspaces) ，其中包含正在生成的项目及其依赖项的项目。如果出于任何原因你想自定义工作区以添加其他项目或包含文件和组，可以通过定义一个 [`Workspace.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/workspace) 清单来实现。

```swift
// Workspace.swift
import ProjectDescription

let workspace = Workspace(
    name: "App-Workspace",
    projects: [
        "./App", // Path to directory containing the Project.swift file
    ]
)
```

> [!NOTE]
> Tuist 会解析依赖图，并将依赖项的项目包含在工作区中。你无需手动包含它们。这是构建系统正确解析依赖项所必需的。


### 多项目或单项目 {#multi-or-monoproject}

一个经常出现的问题是，在工作区中使用单个项目还是多个项目。在没有 Tuist 的世界里，单项目设置会导致频繁的 Git 冲突，因此鼓励使用工作区。但是，由于我们不建议将 Tuist 生成的 Xcode 项目包含在 Git 仓库中，因此 Git 冲突不是问题。所以，在工作区中使用单个项目还是多个项目的决定权在于你。

在 Tuist 项目中，我们倾向于使用单项目，因为冷生成时间更短（需要编译的清单文件更少），并且我们利用 <.localized_link href="/guides/features/projects/code-sharing">项目描述辅助工具</.localized_link> 作为封装单元。但是，你可能希望使用 Xcode 项目作为封装单元来表示应用程序的不同领域，这与 Xcode 推荐的项目结构更吻合。

## Tuist.swift {#tuistswift}

Tuist 提供 <.localized_link href="/contributors/principles#default-to-conventions">合理的默认配置</.localized_link> 以简化项目配置。但是，你可以通过定义一个 [`Tuist.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) 清单在项目根目录进行自定义，Tuist 使用它来确定项目的根目录。

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(generationOptions: .options(registryEnabled: true))
)
```
