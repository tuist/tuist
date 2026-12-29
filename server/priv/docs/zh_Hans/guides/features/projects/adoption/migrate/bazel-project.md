---
{
  "title": "迁移 Bazel 项目",
  "titleTemplate": ":title · 迁移 · 采用 · 项目 · 功能 · 指南 · Tuist",
  "description": "了解如何将项目从 Bazel 迁移到 Tuist。"
}
---
# 迁移 Bazel 项目 {#migrate-a-bazel-project}

[Bazel](https://bazel.build) 是 Google 于 2015 年开源的构建系统。它是一个强大的工具，能让你快速、可靠地构建和测试任意规模的软件。一些大型组织如 [Spotify](https://engineering.atspotify.com/2023/10/switching-build-systems-seamlessly/), [Tinder](https://medium.com/tinder/bazel-hermetic-toolchain-and-tooling-migration-c244dc0d3ae)或 [Lyft](https://semaphoreci.com/blog/keith-smiley-bazel) 使用了它，但引入和维护它需要前期（即学习该技术）和持续的投入（即跟进 Xcode 更新）。虽然这对一些将其视为跨领域基础建设的组织有效，但对于希望专注于产品开发的其他组织来说，这可能不是最佳选择。例如，我们看到有些组织的 iOS 平台团队引入了 Bazel，但在主导该工作的工程师离职后不得不放弃。苹果对 Xcode 与构建系统强耦合的立场，是另一个导致 Bazel 项目难以长期维护的因素。

> [提示]
> **Tuist 的独特之处在于其巧妙的设计**
>
> Tuist 没有与 Xcode 及其项目对抗，而是选择拥抱它。它使用相同的概念（如 target、scheme、构建设置）、熟悉的语言（即 Swift），并提供简单愉悦的体验，让维护和扩展项目成为每个人的工作，而不仅仅是 iOS 平台团队的职责。


## 规则 {#rules}

Bazel 使用规则来定义如何构建和测试软件。这些规则使用 [Starlark](https://github.com/bazelbuild/starlark)编写，这是一种类似 Python 的语言。Tuist 使用 Swift 作为配置语言，让开发者能够便捷地使用 Xcode 的自动补全、类型检查和验证功能。例如，以下规则描述了如何在 Bazel 中构建 Swift 库：

::: code-group
```txt [BUILD (Bazel)]
swift_library(
    name = "MyLibrary.library",
    srcs = glob(["**/*.swift"]),
    module_name = "MyLibrary"
)
```

```swift [Project.swift (Tuist)]
let project = Project(
    // ...
    targets: [
        .target(
            name: "MyLibrary",
            destinations: .iOS,
            product: .staticLibrary,
            bundleId: "dev.tuist.MyLibrary",
            sources: ["**/*.swift"]
        )
    ]
)
```
<!-- -->
:::

下面是另一个示例，对比了在 Bazel 和 Tuist 中如何定义单元测试：

::: code-group
```txt [BUILD (Bazel)]
ios_unit_test(
    name = "MyLibraryTests",
    bundle_id = "dev.tuist.MyLibraryTests",
    minimum_os_version = "16.0",
    test_host = "//MyApp:MyLibrary",
    deps = [":MyLibraryTests.library"],
)

```
```swift [Project.swift (Tuist)]
let project = Project(
    // ...
    targets: [
        .target(
            name: "MyLibraryTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.MyLibraryTests",
            sources: "Tests/MyLibraryTests/**",
            dependencies: [
                .target(name: "MyLibrary"),
            ]
        )
    ]
)
```
<!-- -->
:::


## Swift Package Manager 依赖 {#swift-package-manager-dependencies}

在 Bazel 中，你可以使用 [`rules_swift_package_manager`](https://github.com/cgrindel/rules_swift_package_manager) [Gazelle](https://github.com/bazelbuild/bazel-gazelle/blob/master/extend.md) 插件来将 Swift Packages 作为依赖使用。该插件需要 `Package.swift` 作为依赖的唯一数据源。在这方面，Tuist 的接口与 Bazel 类似。你可以使用 `tuist install` 命令来解析和拉取包的依赖。解析完成后，你可以使用 `tuist generate` 命令生成项目。

```bash
tuist install # Fetch dependencies defined in Tuist/Package.swift
tuist generate # Generate an Xcode project
```

## 项目生成 {#project-generation}

社区提供了一组规则， [rules_xcodeproj](https://github.com/MobileNativeFoundation/rules_xcodeproj)，用于基于 Bazel 声明的项目生成 Xcode 项目。与 Bazel 不同，在 Bazel 中你需要在 `BUILD` 文件中添加一些配置，而 Tuist 完全不需要任何配置。你可以在项目的根目录下运行 `tuist generate`，Tuist 会为你生成一个 Xcode 项目。
