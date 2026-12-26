---
{
  "title": "代码共享",
  "titleTemplate": ":title · 项目 · 功能 · 指南 · Tuist",
  "description": "了解如何在清单文件之间共享代码，以减少重复并确保一致性"
}
---
# 代码共享 {#code-sharing}

在大型项目中使用 Xcode 时，一个不便之处是它不允许复用项目元素，只能通过 `.xcconfig` 文件复用构建设置。能够复用项目定义有以下几个好处：

- 它简化了 **维护工作** ，因为只需在一处应用更改，所有项目都会自动同步这些更改。
- 它使得定义 **规范** 成为可能，新项目可以遵循这些规范。
- 项目更加 **一致** ，因此因不一致导致构建失败的可能性大大降低。
- 添加新项目变得轻而易举，因为我们可以复用现有的逻辑。

在 Tuist 中，借助 **项目描述助手**.

> [!TIP]
> **Tuist 的独特优势**
>
> 许多组织青睐 Tuist，因为他们将项目描述助手视为平台团队将其自身规范代码化并创建专属项目描述语言的平台。例如，基于 YAML 的项目生成器必须设计自己的基于 YAML 的专有模板解决方案，或者迫使组织在其基础上构建工具。


## 项目描述助手 {#project-description-helpers}

项目描述助手是 Swift 文件，它们会被编译成一个名为 `ProjectDescriptionHelpers` 的模块，清单文件可以导入该模块。该模块通过收集 `Tuist/ProjectDescriptionHelpers` 目录下的所有文件编译而成。

你可以在文件顶部添加导入语句，将它们导入到清单文件中：

```swift
// Project.swift
import ProjectDescription
import ProjectDescriptionHelpers
```

`ProjectDescriptionHelpers` 可在以下清单中使用：
- `Project.swift`
- `Package.swift`（仅在 `#TUIST` 编译器标志下可用）
- `Workspace.swift`

## 示例 {#example}

以下代码片段包含一个示例，展示如何扩展 `Project` 模型以添加静态构造函数，以及如何从 `Project.swift` 文件中使用它们：

::: code-group
```swift [Tuist/Project+Templates.swift]
import ProjectDescription

extension Project {
  public static func featureFramework(name: String, dependencies: [TargetDependency] = []) -> Project {
    return Project(
        name: name,
        targets: [
            .target(
                name: name,
                destinations: .iOS,
                product: .framework,
                bundleId: "dev.tuist.\(name)",
                infoPlist: "\(name).plist",
                sources: ["Sources/\(name)/**"],
                resources: ["Resources/\(name)/**",],
                dependencies: dependencies
            ),
            .target(
                name: "\(name)Tests",
                destinations: .iOS,
                product: .unitTests,
                bundleId: "dev.tuist.\(name)Tests",
                infoPlist: "\(name)Tests.plist",
                sources: ["Sources/\(name)Tests/**"],
                resources: ["Resources/\(name)Tests/**",],
                dependencies: [.target(name: name)]
            )
        ]
    )
  }
}
```

```swift {2} [Project.swift]
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project.featureFramework(name: "MyFeature")
```
<!-- -->
:::

> [!TIP]
> **建立规范的工具**
>
> 请注意，我们通过该函数定义了 target 名称、Bundle ID 和文件夹结构的规范。

