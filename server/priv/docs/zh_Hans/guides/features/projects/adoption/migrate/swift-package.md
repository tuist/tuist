---
{
  "title": "迁移 Swift Package",
  "titleTemplate": ":title · 迁移 · 采用 · 项目 · 功能 · 指南 · Tuist",
  "description": "从 Swift Package Manager 项目管理迁移到 Tuist。"
}
---
# 迁移 Swift Package {#migrate-a-swift-package}

Swift Package Manager 最初是作为 Swift 代码的依赖管理器出现的，后来却无意中承担起了解决项目管理问题以及支持 Objective-C 等其他编程语言的任务。由于该工具的设计初衷并非如此，在大规模管理项目时使用它会面临诸多挑战，因为它缺乏 Tuist 所提供的灵活性、性能和强大功能。这一点在 [Bumble 的 iOS 规模化实践](https://medium.com/bumble-tech/scaling-ios-at-bumble-239e0fa009f2) 一文中得到了充分体现，该文包含以下对比 Swift Package Manager 和原生 Xcode 项目性能的表格：

<img style="max-width: 400px;" alt="A table that compares the regression in performance when using SPM over native Xcode projects" src="/images/guides/start/migrate/performance-table.webp">

我们经常遇到一些开发者和团队，他们认为既然 Swift Package Manager 可以承担类似的项目管理角色，就没有必要使用 Tuist。有些人尝试进行迁移，但随后发现开发体验显著下降。例如，重命名一个文件可能需要长达 15 秒的时间来重新建立索引。15 秒！

**Apple 是否会将 Swift Package Manager 打造为专为规模化设计的项目管理器，目前尚不确定。** 然而，我们并没有看到任何这方面的迹象。事实上，情况恰恰相反。他们正在做出受 Xcode 启发的决策，例如通过隐式配置来实现便捷性，而这 <.localized_link href="/guides/features/projects/cost-of-convenience">正如你所知，</.localized_link> 正是大规模开发中复杂性的根源。我们认为，Apple 需要回归第一性原理，重新审视一些作为依赖管理器合理但作为项目管理器却不合适的决策，例如使用编译型语言作为定义项目的接口。

> [!TIP]
> **仅将 SwiftPM 作为依赖管理器**
>
> Tuist 将 Swift Package Manager 视为依赖管理器，而且它在这方面表现出色。我们使用它来解析和构建依赖。我们不使用它来定义项目，因为它并非为此而设计。如需并排对比，请参阅 [Swift Package Manager 与 Tuist 对比](https://tuist.dev/compare/swift-package-manager).


## 从 Swift Package Manager 迁移到 Tuist {#migrating-from-swift-package-manager-to-tuist}

Swift Package Manager 和 Tuist 之间的相似性使迁移过程变得直接明了。主要区别在于，你将使用 Tuist 的 DSL 而不是 `Package.swift` 来定义项目。.

首先，在 `Package.swift` 文件旁边创建一个 `Project.swift` 文件。`Project.swift` 文件将包含项目的定义。以下是一个 `Project.swift` 文件示例，它定义了一个包含单个 target 的项目：

```swift
import ProjectDescription

let project = Project(
    name: "App",
    targets: [
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.App",
            sources: ["Sources/**/*.swift"]*
        ),
    ]
)
```

需要注意以下几点：

- **ProjectDescription**: 你将使用 `ProjectDescription` 而不是 `PackageDescription`.
- **Project：** 你将导出 `project` 实例，而不是 `package` 实例。
- **Xcode 语言：** 你用来定义项目的基本元素模仿了 Xcode 的语言，因此你会看到 scheme、target 和构建阶段等概念。

然后创建一个包含以下内容的 `Tuist.swift` 文件：

```swift
import ProjectDescription

let tuist = Tuist()
```

`Tuist.swift` 包含项目的配置，其路径用于确定项目的根目录。你可以查阅<.localized_link href="/guides/features/projects/directory-structure">目录结构</.localized_link>文档，进一步了解 Tuist 项目的结构。

## 编辑项目 {#editing-the-project}

你可以使用 <.localized_link href="/guides/features/projects/editing">`tuist edit`</.localized_link> 在 Xcode 中编辑项目。该命令会生成一个 Xcode 项目，你可以打开它并开始工作。

```bash
tuist edit
```

根据项目规模，你可以考虑一次性迁移或增量迁移。我们建议从一个小项目开始，以熟悉 DSL 和工作流。我们的建议是始终从被依赖最多的 target 开始，一直迁移到最顶层的 target。
