---
{
  "title": "迁移 XcodeGen 项目",
  "titleTemplate": ":title · 迁移 · 采用 · 项目 · 功能 · 指南 · Tuist",
  "description": "了解如何将项目从 XcodeGen 迁移到 Tuist。"
}
---
# 迁移 XcodeGen 项目 {#migrate-an-xcodegen-project}

[XcodeGen](https://github.com/yonaskolb/XcodeGen) 是一个使用 YAML 作为 [配置格式](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md) 来定义 Xcode 项目的工具。许多组织 **采用它，试图摆脱在使用 Xcode 项目时频繁出现的 Git 冲突。** 然而，频繁的 Git 冲突只是组织面临的众多问题之一。Xcode 向开发者暴露了大量复杂性和隐式配置，使得在大规模环境下维护和优化项目变得困难。XcodeGen 在这方面天生存在不足，因为它只是一个生成 Xcode 项目的工具，而不是项目管理者。如果你需要一个不仅能生成 Xcode 项目，还能提供更多帮助的工具，可以考虑使用 Tuist。你不必迁移也能使用 Tuist： [XcodeGen 与 Tuist 对比](https://tuist.dev/compare/xcodegen) 介绍了哪些功能（如 Xcode 缓存和构建洞察）可以在 XcodeGen 项目中使用，以及何时值得进行迁移。

> [!TIP]
> **选择 Swift 而非 YAML**
>
> 许多组织也喜欢将 Tuist 作为项目生成工具，因为它使用 Swift 作为配置格式。Swift 是开发者熟悉的编程语言，它提供了使用 Xcode 自动补全、类型检查和验证功能的便利。


以下是一些注意事项和指南，可帮助你从 XcodeGen 迁移项目到 Tuist。

## 项目生成 {#project-generation}

Tuist 和 XcodeGen 都提供了 `generate` 命令，可将项目声明转换为 Xcode 项目和工作区。

::: code-group

```bash [XcodeGen]
xcodegen generate
```

```bash [Tuist]
tuist generate
```
<!-- -->
:::

两者的区别在于编辑体验。使用 Tuist，你可以运行 `tuist edit` 命令，它会即时生成一个 Xcode 项目，你可以直接打开并开始工作。当你想对项目进行快速修改时，这特别有用。

## `project.yaml` {#projectyaml}

XcodeGen 的 `project.yaml` 描述文件会变为 `Project.swift`。此外，你可以使用 `Workspace.swift` 来自定义项目在工作区中的分组方式。你还可以创建一个包含 target 的 `Project.swift` 项目，这些 target 可以引用其他项目中的 target。在这些情况下，Tuist 会生成一个包含所有项目的 Xcode 工作区。

::: code-group

```bash [XcodeGen directory structure]
/
  project.yaml
```

```bash [Tuist directory structure]
/
  Tuist.swift
  Project.swift
  Workspace.swift
```
<!-- -->
:::

> [!TIP]
> **Xcode 的语言**
>
> XcodeGen 和 Tuist 都采用了 Xcode 的语言和概念。不过，Tuist 基于 Swift 的配置为你提供了使用 Xcode 自动补全、类型检查和验证功能的便利。


## 规范模板 {#spec-templates}

YAML 作为项目配置语言的一个缺点是，它本身不支持跨 YAML 文件复用。在描述项目时，这是一个常见需求，XcodeGen 不得不使用其专有的解决方案来解决这个问题，该方案名为 *“模板”*. 而在 Tuist 中，复用性直接内置于语言本身（即 Swift）中，并通过一个名为 <.localized_link href="/guides/features/projects/code-sharing">project description helpers</.localized_link>的 Swift 模块，允许在所有清单文件中复用代码。

::: code-group
```swift [Tuist/ProjectDescriptionHelpers/Target+Features.swift]
import ProjectDescription

extension Target {
  /**
    This function is a factory of targets that together represent a feature.
  */
  static func featureTargets(name: String) -> [Target] {
    // ...
  }
}
```
```swift [Project.swift]
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project(name: "MyProject",
                      targets: Target.featureTargets(name: "MyFeature"))
```
:::
