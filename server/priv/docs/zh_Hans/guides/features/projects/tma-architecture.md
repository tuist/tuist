---
{
  "title": "模块化架构 (TMA)",
  "titleTemplate": ":title · 项目 · 功能 · 指南 · Tuist",
  "description": "了解模块化架构 (TMA) 以及如何使用它来组织你的项目。"
}
---
# 模块化架构 (TMA) {#the-modular-architecture-tma}

TMA 是一种应用架构方法，旨在实现可扩展性、优化构建和测试周期，并确保团队遵循良好实践。其核心理念是通过构建独立的功能模块来构建应用，这些模块通过清晰简洁的 API 相互连接。

本指南介绍了该架构的原则，帮助你识别并在不同层级中组织应用功能。如果你决定采用此架构，本指南还提供了相关的技巧、工具和建议。

> [!NOTE]
> **µFeatures**
>
> 该架构以前被称为 µFeatures。我们将其重命名为模块化架构 (TMA)，以更好地反映其目的和背后的原则。


## 核心原则 {#core-principle}

开发者应该能够 **构建、测试和试用** 各自的功能模块，过程快速且独立于主应用，同时确保 UI 预览、代码补全和调试等 Xcode 功能可靠运行。

## 什么是模块 {#what-is-a-module}

模块代表一个应用功能，由以下五个 target 组合而成（此处的 target 指 Xcode target）：

- **源码：** 包含功能源码（Swift、Objective-C、C++、JavaScript 等）及其资源（图片、字体、故事板、xib）。
- **接口：** 这是一个辅助 target，包含该功能的公共接口和模型。
- **测试：** 包含该功能的单元测试和集成测试。
- **测试支持：** 提供可在测试和示例应用使用的测试数据。它还提供模块类和协议的 mock，可供其他功能使用，后文会详细介绍。
- **示例：** 包含一个示例应用，开发者可以在特定条件（不同语言、屏幕尺寸、设置）下使用它来试用该功能。

我们建议遵循 target 的命名规范，借助 Tuist 的 DSL，你可以在项目中强制执行这一规范。

| Target | 依赖 | 内容 |
| ---- | ---- | ---- |
| `Feature` | `FeatureInterface` | 源码和资源 |
| `FeatureInterface` | - | 公共接口和模型 |
| `FeatureTests` | `Feature`, `FeatureTesting` | 单元测试和集成测试 |
| `FeatureTesting` | `FeatureInterface` | 测试数据和 mock |
| `FeatureExample` | `FeatureTesting`, `Feature` | 示例应用 |

> [!TIP]
> **UI 预览**
>
> `Feature` 可以将 `FeatureTesting` 用作 Development Asset，以支持 UI 预览


> [!WARNING]
> **使用编译指令代替测试 target**
>
> 或者，你可以在为 `Debug` 编译时，使用编译指令将测试数据和 mock 包含在 `Feature` 或 `FeatureInterface` target 中。这简化了依赖图，但会导致编译运行应用时不需要的代码。


## 为什么使用模块 {#why-a-module}

### 清晰简洁的 API {#clear-and-concise-apis}

当所有应用源代码都位于同一个 target 中时，很容易在代码中产生隐式依赖，最终导致众所周知的“面条代码”。一切高度耦合，状态有时难以预测，引入新变更简直是一场噩梦。当我们在独立的 target 中定义功能时，需要将设计公共 API 作为功能实现的一部分。我们需要决定哪些内容应该是公开的、我们的功能应如何被使用、哪些内容应保持私有。我们能更好地控制功能客户端如何使用该功能，并通过设计安全的 API 来推行最佳实践。

### 小型模块 {#small-modules}

[分而治之](https://en.wikipedia.org/wiki/Divide_and_conquer). 在小型模块中工作能让你更加专注，并独立地测试和尝试功能。此外，开发周期会大大缩短，因为我们能够进行更具选择性的编译，仅编译让功能运行所必需的组件。只有在工作的最后阶段，当我们需要将功能集成到应用中时，才需要编译整个应用。

### 可复用性 {#reusability}

鼓励使用 framework 或 library 在应用和扩展等其他产品之间复用代码。通过构建模块，复用变得非常直接。我们可以仅通过组合现有模块并添加 _（必要时）_ 特定平台的 UI 层来构建 iMessage 扩展、Today Extension 或 watchOS 应用。

## 依赖 {#dependencies}

当一个模块依赖另一个模块时，它会声明对其接口 target 的依赖。这样做有两个好处。它防止了一个模块的实现与另一个模块的实现耦合，并加快了 clean build 的速度，因为它们只需编译我们功能的实现，以及直接和传递依赖的接口。这种方法受启发于 SwiftRock 提出的 [使用接口模块减少 iOS 构建时间](https://swiftrocks.com/reducing-ios-build-times-by-using-interface-targets).

依赖接口要求应用在运行时构建实现图，并将其依赖注入到需要它的模块中。虽然 TMA 对如何执行此操作没有强制要求，但我们建议使用依赖注入解决方案或模式，或者使用不会增加构建时间接层或未为此目的设计的平台 API 的解决方案。

## 产品类型 {#product-types}

构建模块时，你可以在 **library 和 framework**, 以及 **静态和动态链接** 之间为 target 做出选择。如果没有 Tuist，做出这个决定会稍微复杂一些，因为你需要手动配置依赖图。但是，得益于 Tuist Projects，这不再是问题。

我们建议在开发期间使用动态 library 或 framework，并利用<.localized_link href="/guides/features/projects/synthesized-files#bundle-accessors">bundle 访问器</.localized_link>将 bundle 访问逻辑与 target 的 library 或 framework 属性解耦。这对于加快编译速度和确保 [SwiftUI 预览](https://developer.apple.com/documentation/swiftui/previews-in-xcode) 可靠运行至关重要。对于 release 构建，则使用静态 library 或 framework 以确保应用快速启动。你可以利用<.localized_link href="/guides/features/projects/dynamic-configuration#configuration-through-environment-variables">动态配置</.localized_link>在生成时更改产品类型：

```bash
# You'll have to read the value of the variable from the manifest
# and use it to change the linking type
TUIST_PRODUCT_TYPE=static-library tuist generate
```

```swift
// You can place this in your manifest files or helpers
// and use the returned value when instantiating targets.
func productType() -> Product {
    if case let .string(productType) = Environment.productType {
        return productType == "static-library" ? .staticLibrary : .framework
    } else {
        return .framework
    }
}
```


> [!WARNING]
> **可合并库**
>
> Apple 试图通过引入 [可合并库](https://developer.apple.com/documentation/xcode/configuring-your-project-to-use-mergeable-libraries). 然而，这会引入构建时的不确定性，使你的构建不可重现且更难优化，因此我们不建议使用它。


## 代码 {#code}

TMA 对模块的代码架构和模式没有强制要求。不过，我们想根据经验分享一些建议：

- **充分利用编译器非常有用。** 过度依赖编译器可能会适得其反，并导致预览等某些 Xcode 功能运行不可靠。我们建议使用编译器来推行最佳实践并尽早发现错误，但不要过度到让代码变得难以阅读和维护。
- **谨慎使用 Swift 宏。** 它们可能非常强大，但也可能使代码变得难以阅读和维护。
- **拥抱平台和语言，不要过度抽象。** 试图构建复杂的抽象层可能会适得其反。平台和语言本身足够强大，无需额外的抽象层即可构建出色的应用。请以优秀的编程和设计模式为参考来构建你的功能。


## 资源 {#resources}

- [构建 µFeatures](https://speakerdeck.com/pepibumur/building-ufeatures)
- [面向框架编程](https://speakerdeck.com/pepibumur/framework-oriented-programming-mobilization-dot-pl)
- [深入探索 framework 与 Swift](https://speakerdeck.com/pepibumur/a-journey-into-frameworks-and-swift)
- [利用 framework 加速 iOS 开发 - 第 1 部分](https://developers.soundcloud.com/blog/leveraging-frameworks-to-speed-up-our-development-on-ios-part-1)
- [面向库编程](https://academy.realm.io/posts/justin-spahr-summers-library-oriented-programming/)
- [构建现代框架](https://developer.apple.com/videos/play/wwdc2014/416/)
- [xcconfig 文件非官方指南](https://pewpewthespells.com/blog/xcconfig_guide.html)
- [静态与动态库](https://pewpewthespells.com/blog/static_and_dynamic_libraries.html)
