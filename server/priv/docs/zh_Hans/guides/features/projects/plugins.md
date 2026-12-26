---
{
  "title": "插件",
  "titleTemplate": ":title · 项目 · 功能 · 指南 · Tuist",
  "description": "了解如何在 Tuist 中创建和使用插件以扩展其功能。"
}
---
# 插件 {#plugins}

插件是一种在多个项目间共享和复用 Tuist 产物的工具。支持以下产物：

- 跨多个项目的<.localized_link href="/guides/features/projects/code-sharing">项目描述辅助工具</.localized_link>。
- 跨多个项目的<.localized_link href="/guides/features/projects/templates">模板</.localized_link>。
- 跨多个项目的任务。
- 跨多个项目的<.localized_link href="/guides/features/projects/synthesized-files">资源访问器</.localized_link>模板

请注意，插件旨在以简单的方式扩展 Tuist 的功能。因此存在 **一些需要考虑的限制**:

- 插件不能依赖其他插件。
- 插件不能依赖第三方 Swift 包
- 插件无法使用引用该插件的项目中的项目描述辅助工具。

如果需要更高的灵活性，建议为该工具提交功能建议，或基于 Tuist 的生成框架构建自己的解决方案， [`TuistGenerator`](https://github.com/tuist/tuist/tree/main/cli/Sources/TuistGenerator).

## 插件类型 {#plugin-types}

### 项目描述辅助工具插件 {#project-description-helper-plugin}

项目描述辅助工具插件由一个目录表示，该目录包含一个声明插件名称的 `Plugin.swift` 清单文件，以及一个包含辅助 Swift 文件的 `ProjectDescriptionHelpers` 目录。

::: code-group
```bash [Plugin.swift]
import ProjectDescription

let plugin = Plugin(name: "MyPlugin")
```
```bash [Directory structure]
.
├── ...
├── Plugin.swift
├── ProjectDescriptionHelpers
└── ...
```
<!-- -->
:::

### 资源访问器模板插件 {#resource-accessor-templates-plugin}

如果需要共享<.localized_link href="/guides/features/projects/synthesized-files#resource-accessors">合成的资源访问器</.localized_link>，可以使用
此类插件。该插件由一个目录表示，该目录包含一个声明插件名称的 `Plugin.swift` 清单文件，以及一个包含资源访问器模板文件的 `ResourceSynthesizers` 目录。


::: code-group
```bash [Plugin.swift]
import ProjectDescription

let plugin = Plugin(name: "MyPlugin")
```
```bash [Directory structure]
.
├── ...
├── Plugin.swift
├── ResourceSynthesizers
├───── Strings.stencil
├───── Plists.stencil
├───── CustomTemplate.stencil
└── ...
```
<!-- -->
:::

模板名称为资源类型的 [驼峰命名](https://en.wikipedia.org/wiki/Camel_case) 形式：

| 资源类型 | 模板文件名 |
| ------------- | ------------------ |
| Strings | Strings.stencil |
| Assets | Assets.stencil |
| 属性列表 | Plists.stencil |
| 字体 | Fonts.stencil |
| Core Data | CoreData.stencil |
| Interface Builder | InterfaceBuilder.stencil |
| JSON | JSON.stencil |
| YAML | YAML.stencil |

在项目中定义资源合成器时，你可以指定插件名称以使用该插件中的模板：

```swift
let project = Project(resourceSynthesizers: [.strings(plugin: "MyPlugin")])
```

### Task 插件 <Badge type="warning" text="deprecated" /> {#task-plugin-badge-typewarning-textdeprecated-}

> [!WARNING]
> **已弃用**
>
> Task 插件已弃用。请查阅 [这篇博客文章](https://tuist.dev/blog/2025/04/15/automation-in-swift-projects) 以寻找适合你项目的自动化解决方案。


Task 是暴露在 `$PATH` 中的可执行文件，只要遵循 `tuist-<task-name>` 命名约定，就可以通过 `tuist` 命令调用。在早期版本中，Tuist 在 `tuist plugin` 下提供了一些基础的约定和工具来 `build`, `run`, `test` 和 `archive` 任务，这些任务由 Swift Packages 中的可执行文件表示，但我们已弃用此功能，因为它增加了工具的维护负担和复杂性。

如果你之前将 Task 作为插件分发，请改为将它们构建为独立的可执行文件：

- 你可以继续使用随每个 Tuist 版本分发的 `ProjectAutomation.xcframework`，通过 `let graph = try Tuist.graph()` 从逻辑中访问项目图。它将 `tuist` 作为子进程运行，并返回项目图的内存表示。
- 为了分发 Task，我们建议在 GitHub Releases 中发布支持 `arm64` 和 `x86_64` 的通用二进制文件，并使用 [Mise](https://mise.jdx.dev) 作为安装工具。要指导 Mise 如何安装你的工具，你需要一个插件仓库。你可以使用 [Tuist 的](https://github.com/asdf-community/asdf-tuist) 作为参考。
- 如果你将工具命名为 `tuist-{xxx}` 并且用户可以通过运行 `mise install` 来安装它，他们可以直接调用它，也可以通过 `tuist xxx` 来运行它.

> [!NOTE]
> **ProjectAutomation 的未来**
>
> 我们计划将 `ProjectAutomation` 和 `XcodeGraph` 的模型合并为一个向后兼容的单一框架，向用户公开完整的项目图。此外，我们将把生成逻辑提取到一个新层 `XcodeGraph` 中，你也可以从自己的 CLI 中使用它。你可以将其视为构建你自己的 Tuist。


## 使用插件 {#using-plugins}

要使用插件，你必须将其添加到项目的 [`Tuist.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) 清单文件中：

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .local(path: "/Plugins/MyPlugin")
    ])
)
```

如果你想在位于不同仓库的项目中重用插件，可以将插件推送到 Git 仓库，并在 `Tuist.swift` 文件中引用它：

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .git(url: "https://url/to/plugin.git", tag: "1.0.0"),
        .git(url: "https://url/to/plugin.git", sha: "e34c5ba")
    ])
)
```

添加插件后，`tuist install` 会将插件获取到全局缓存目录中。

> [!NOTE]
> **无版本解析**
>
> 你可能已经注意到，我们不为插件提供版本解析。我们建议使用 Git 标签或 SHA 来确保可重复性。


> [!TIP]
> **项目描述辅助插件**
>
> 使用项目描述辅助插件时，包含辅助工具的模块名称即为插件名称
> ```swift
> import ProjectDescription
> import MyTuistPlugin
> let project = Project.app(name: "MyCoolApp", platform: .iOS)
> ```

