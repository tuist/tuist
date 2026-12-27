---
{
  "title": "项目",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Swift 描述 Xcode 项目，并通过 Tuist 保持一致的生成方式。消除合并冲突，将依赖关系建模为图，并解锁模块缓存。"
}
---
# 生成的项目 {#generated-projects}

Tuist 生成的项目是一种可行的替代方案，有助于克服这些挑战，同时将复杂性和成本保持在可接受的水平。它将 Xcode 项目视为基本元素，确保能够抵御未来 Xcode 更新的影响，并利用 Xcode 项目生成为团队提供专注于模块化的声明式 API。Tuist 使用项目声明来简化模块化的复杂性，优化跨各种环境的构建或测试等工作流，并促进和普及 Xcode 项目的演进。

## 工作原理 {#how-does-it-work}

要开始使用生成的项目，你只需使用 **Tuist 的领域特定语言 (DSL)**. 这需要使用 `Workspace.swift` 或 `Project.swift` 等清单文件。如果你之前使用过 Swift Package Manager，这种方式会非常相似。

定义项目后，Tuist 提供多种工作流来管理和操作项目：

- **生成：** 这是一个基础工作流。使用它来创建与 Xcode 兼容的 Xcode 项目。
- **<.localized_link href="/cli/build">构建</.localized_link>:** 此工作流不仅生成 Xcode 项目，还使用 `xcodebuild` 进行编译。
- **<.localized_link href="/cli/test">测试</.localized_link>:** 与构建工作流类似，此工作流不仅生成 Xcode 项目，还利用 `xcodebuild` 进行测试。

## Xcode 项目面临的挑战 {#challenges-with-xcode-projects}

随着 Xcode 项目的增长， **组织可能会面临生产力下降的问题** ，原因包括不可靠的增量构建、开发者遇到问题时频繁清理 Xcode 的全局缓存，以及脆弱的项目配置。为了保持快速的功能开发，组织通常会探索各种策略。

一些组织选择通过使用基于 JavaScript 的动态运行时来抽象平台，从而绕过编译器，例如 [React Native](https://reactnative.dev/)。虽然这种方法可能有效，但它 [增加了访问平台原生功能的复杂性](https://shopify.engineering/building-app-clip-react-native)。其他组织则选择 **将代码库模块化**, ，这有助于建立清晰的边界，使代码库更易于使用并提高构建时间的可靠性。然而，Xcode 项目格式并非为模块化而设计，会导致很少有人理解的隐式配置和频繁的冲突。这会导致较差的巴士因子，尽管增量构建可能会有所改善，但开发者在构建失败时可能仍会频繁清理 Xcode 的构建缓存（即派生数据）。为了解决这个问题，一些组织选择 **放弃 Xcode 的构建系统** 并采用诸如 [Buck](https://buck.build/) 或 [Bazel](https://bazel.build/)。然而，这会带来 [极高的复杂性和维护负担](https://bazel.build/migrate/xcode).


## 替代方案 {#alternatives}

### Swift Package Manager {#swift-package-manager}

虽然 Swift Package Manager (SPM) 主要关注依赖项，但 Tuist 提供了不同的方法。使用 Tuist，你不仅为 SPM 集成定义包，还可以使用项目、工作区、目标和方案等熟悉的概念来塑造你的项目。

### XcodeGen {#xcodegen}

[XcodeGen](https://github.com/yonaskolb/XcodeGen) 是一个专用的项目生成器，旨在减少协作 Xcode 项目中的冲突并简化 Xcode 内部工作的一些复杂性。然而，项目是使用可序列化格式定义的，例如 [YAML](https://yaml.org/)。与 Swift 不同，这不允许开发者在不引入额外工具的情况下基于抽象或检查进行构建。虽然 XcodeGen 确实提供了一种将依赖项映射到内部表示以进行验证和优化的方法，但它仍然使开发者暴露于 Xcode 的细微差别中。这可能使 XcodeGen 成为 [构建工具](https://github.com/MobileNativeFoundation/rules_xcodeproj)，正如 Bazel 社区所见，但这并不利于旨在保持健康高效环境的包容性项目演进。如果你现在使用 XcodeGen， [XcodeGen 与 Tuist](https://tuist.dev/compare/xcodegen) 介绍了哪些 Tuist 功能可与现有的 XcodeGen 项目配合使用；若要迁移到 Tuist 生成的项目，请参阅 <.localized_link href="/guides/features/projects/adoption/migrate/xcodegen-project">迁移指南</.localized_link>.

### Bazel {#bazel}

[Bazel](https://bazel.build) 是一款先进的构建系统，以其远程缓存功能而闻名，并主要凭借此功能在 Swift 社区中日益普及。然而，鉴于 Xcode 及其构建系统的可扩展性有限，用 Bazel 的系统替代它需要付出巨大的努力和维护成本。只有少数资源充足的公司才能承担这种开销，从那些大力投资将 Bazel 与 Xcode 集成的公司名单中便可见一斑。有趣的是，社区创建了一个 [工具](https://github.com/MobileNativeFoundation/rules_xcodeproj) ，它使用 Bazel 的 XcodeGen 来生成 Xcode 项目。这导致了一系列复杂的转换过程：从 Bazel 文件到 XcodeGen YAML，最后再到 Xcode 项目。这种多层间接通常会增加故障排除的复杂性，使问题更难诊断和解决。
