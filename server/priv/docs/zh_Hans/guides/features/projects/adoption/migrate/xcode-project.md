---
{
  "title": "迁移 Xcode 项目",
  "titleTemplate": ":title · 迁移 · 采用 · 项目 · 功能 · 指南 · Tuist",
  "description": "了解如何将 Xcode 项目迁移到 Tuist 项目。"
}
---
# 迁移 Xcode 项目 {#migrate-an-xcode-project}

除非你 <.localized_link href="/guides/features/projects/adoption/new-project">使用 Tuist 创建新项目</.localized_link>，这种情况下所有配置都会自动完成，否则你需要使用 Tuist 的基础组件来定义 Xcode 项目。这个过程的繁琐程度取决于项目的复杂性。

你可能知道，Xcode 项目随着时间推移会变得混乱和复杂：目录结构不匹配的分组、跨 target 共享的文件，或者指向不存在文件的引用（仅举几例）。所有这些累积的复杂性使我们很难提供一个能可靠迁移项目的命令。

此外，手动迁移也是清理和简化项目的绝佳实践。这不仅会让项目中的开发者受益，Xcode 处理和索引项目的速度也会更快。全面采用 Tuist 后，它能确保项目定义的一致性并保持简洁。

为了简化这项工作，我们根据收到的用户反馈提供了一些指南。

## 创建项目脚手架 {#create-project-scaffold}

首先，使用以下 Tuist 文件为你的项目创建脚手架：

::: code-group

```js [Tuist.swift]
import ProjectDescription

let tuist = Tuist()
```

```js [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyApp-Tuist",
    targets: [
        /** Targets will go here **/
    ]
)
```

```js [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        // Customize the product types for specific package product
        // Default is .staticFramework
        // productTypes: ["Alamofire": .framework,]
        productTypes: [:]
    )
#endif

let package = Package(
    name: "MyApp",
    dependencies: [
        // Add your own dependencies here:
        // .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
        // You can read more about dependencies here: https://tuist.dev/en/docs/guides/features/projects/dependencies
    ]
)
```
<!-- -->
:::

`Project.swift` 是定义项目的清单文件，`Package.swift` 是定义依赖的清单文件。`Tuist.swift` 文件用于定义项目作用域的 Tuist 设置。

> [!TIP]
> **使用 -Tuist 后缀的项目名称**
>
> 为了防止与现有的 Xcode 项目冲突，我们建议在项目名称中添加 `-Tuist` 后缀。完全迁移到 Tuist 后，你可以去掉它。


## 在 CI 中构建和测试 Tuist 项目 {#build-and-test-the-tuist-project-in-ci}

为了确保每次更改的迁移都有效，我们建议扩展持续集成流程，以构建和测试 Tuist 从清单文件生成的项目：

```bash
tuist install
tuist generate
xcodebuild build {xcodebuild flags} # or tuist test
```

## 将项目构建设置提取到 `.xcconfig` 文件中 {#extract-the-project-build-settings-into-xcconfig-files}

将项目的构建设置提取到 `.xcconfig` 文件中，使项目更精简且更易于迁移。你可以使用以下命令将项目的构建设置提取到 `.xcconfig` 文件中：


```bash
mkdir -p xcconfigs/
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -x xcconfigs/MyApp-Project.xcconfig
```

然后更新 `Project.swift` 文件，使其指向刚创建的 `.xcconfig` 文件：

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    settings: .settings(configurations: [
        .debug(name: "Debug", xcconfig: "./xcconfigs/MyApp-Project.xcconfig"),
        .release(name: "Release", xcconfig: "./xcconfigs/MyApp-Project.xcconfig"),
    ]),
    targets: [
        /** Targets will go here **/
    ]
)
```

然后扩展持续集成流水线以运行以下命令，确保对构建设置的更改直接应用于 `.xcconfig` 文件：

```bash
tuist migration check-empty-settings -p Project.xcodeproj
```

## 提取包依赖 {#extract-package-dependencies}

将项目的所有依赖提取到 `Tuist/Package.swift` 文件中：

```swift
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        // Customize the product types for specific package product
        // Default is .staticFramework
        // productTypes: ["Alamofire": .framework,]
        productTypes: [:]
    )
#endif

let package = Package(
    name: "MyApp",
    dependencies: [
        // Add your own dependencies here:
        // .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
        // You can read more about dependencies here: https://tuist.dev/en/docs/guides/features/projects/dependencies
        .package(url: "https://github.com/onevcat/Kingfisher", .upToNextMajor(from: "7.12.0"))
    ]
)
```

> [!TIP]
> **产品类型**
>
> 你可以通过将特定包添加到 `PackageSettings` 结构体的 `productTypes` 字典中来覆盖其产品类型。默认情况下，Tuist 假设所有包都是静态框架。


## 确定迁移顺序 {#determine-the-migration-order}

我们建议按照依赖程度从高到低的顺序迁移 target。你可以使用以下命令列出项目的 target，并按依赖数量排序：

```bash
tuist migration list-targets -p Project.xcodeproj
```

从列表顶部开始迁移 target，因为它们是依赖最多的。


## 迁移 target {#migrate-targets}

逐个迁移 target。我们建议为每个 target 提交一个 pull request，以确保在合并前对更改进行审查和测试。

### 将 target 构建设置提取到 `.xcconfig` 文件中 {#extract-the-target-build-settings-into-xcconfig-files}

与项目构建设置类似，将 target 的构建设置提取到 `.xcconfig` 文件中，使 target 更精简且更易于迁移。你可以使用以下命令将 target 的构建设置提取到 `.xcconfig` 文件中：

```bash
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -t TargetX -x xcconfigs/TargetX.xcconfig
```

### 在 `Project.swift` 文件中定义 target {#define-the-target-in-the-projectswift-file}

在 `Project.targets` 中定义 target:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    settings: .settings(configurations: [
        .debug(name: "Debug", xcconfig: "./xcconfigs/Project.xcconfig"),
        .release(name: "Release", xcconfig: "./xcconfigs/Project.xcconfig"),
    ]),
    targets: [
        .target(
            name: "TargetX",
            destinations: .iOS,
            product: .framework, // or .staticFramework, .staticLibrary...
            bundleId: "dev.tuist.targetX",
            sources: ["Sources/TargetX/**"],
            dependencies: [
                /** Dependencies go here **/
                /** .external(name: "Kingfisher") **/
                /** .target(name: "OtherProjectTarget") **/
            ],
            settings: .settings(configurations: [
                .debug(name: "Debug", xcconfig: "./xcconfigs/TargetX.xcconfig"),
                .release(name: "Release", xcconfig: "./xcconfigs/TargetX.xcconfig"),
            ])
        ),
    ]
)
```

> [!NOTE]
> **测试 target**
>
> 如果该 target 有关联的测试 target，你也应该在 `Project.swift` 文件中定义它，并重复相同的步骤。


### 验证 target 迁移 {#validate-the-target-migration}

运行 `tuist generate`，然后运行 `xcodebuild build` 以确保项目能够构建，并运行 `tuist test` 以确保测试通过。此外，你还可以使用 [xcdiff](https://github.com/bloomberg/xcdiff) 用于将生成的 Xcode 项目与现有项目进行比较，以确保更改正确无误。

### 重复 {#repeat}

重复此过程，直到所有 target 完全迁移完成。完成后，建议更新 CI 和 CD 流水线，使用 `tuist generate` 生成项目，然后依次执行 `xcodebuild build` 和 `tuist test` 来构建和测试项目。.

## 故障排除 {#troubleshooting}

### 因文件缺失导致的编译错误 {#compilation-errors-due-to-missing-files}

如果你的 Xcode 项目 target 关联的文件没有全部包含在代表该 target 的文件系统目录中，可能会导致生成的项目无法编译。请确保使用 Tuist 生成项目后的文件列表与 Xcode 项目中的文件列表一致，并借此机会使文件结构与 target 结构对齐。
