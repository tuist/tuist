---
{
  "title": "依赖",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "了解如何在 Tuist 项目中声明依赖。"
}
---
# 依赖 {#dependencies}

随着项目规模的增长，通常会将其拆分为多个 target 以共享代码、定义边界并缩短构建时间。
多个 target 意味着需要定义它们之间的依赖关系，从而形成一个 **依赖图**, 其中也可能包含外部依赖。

## XcodeProj 编码的依赖图 {#xcodeprojcodified-graphs}

由于 Xcode 和 XcodeProj 的设计，
依赖图的维护可能是一项繁琐且容易出错的任务。
以下是你可能遇到的一些问题示例：

- 由于 Xcode 的构建系统将项目的所有产物输出到 derived data 的同一个目录中，target 可能会导入不该导入的产物。在更常见的干净构建的 CI 环境中，或者在稍后使用不同配置时，编译可能会失败。
- target 的传递动态依赖需要复制到 `LD_RUNPATH_SEARCH_PATHS` 构建设置包含的任意目录中。如果未复制，target 在运行时将无法找到它们。当依赖图较小时，这很容易理解和设置，但随着依赖图的增长，这就会成为一个问题。
- 当 target 链接静态 [XCFramework](https://developer.apple.com/documentation/xcode/creating-a-multi-platform-binary-framework-bundle) 时，target 需要一个额外的构建阶段，以便 Xcode 处理 bundle 并为当前平台和架构提取正确的二进制文件。此构建阶段不会自动添加，很容易被遗漏。

以上只是几个示例，多年来我们还遇到过许多其他问题。
想象一下，如果你需要一支工程师团队来维护依赖图并确保其有效性。
或者更糟的是，
这些复杂问题由一个你无法控制或定制的闭源构建系统在构建时解决。
听起来很熟悉？这正是 Apple 在 Xcode 和 XcodeProj 中采用的方法，也是 Swift Package Manager 所继承的方式。

我们坚信依赖图应该是 **显式** 和 **静态** 的，因为只有这样才能对其进行 **验证** 和 **优化**.
使用 Tuist，你只需专注于描述依赖关系，其余的交给我们来处理。
复杂的细节和实现细节都为你抽象掉了。

在接下来的部分中，你将学习如何在项目中声明依赖。

> [!TIP]
> **依赖图验证**
>
> Tuist 在生成项目时会验证依赖图，以确保没有循环依赖且所有依赖都有效。得益于此，任何团队都可以参与演进依赖图，而无需担心破坏它。


## 本地依赖 {#local-dependencies}

Target 可以依赖于同一项目和不同项目中的其他 target，也可以依赖于二进制文件。
在实例化 `Target` 时，你可以传递 `dependencies` 参数，并使用以下任意选项：

- `Target`：声明与同一项目中 target 的依赖。
- `Project`：声明与不同项目中 target 的依赖。
- `Framework`：声明与二进制 framework 的依赖。
- `Library`：声明一个二进制库依赖。
- `XCFramework`：声明一个二进制 XCFramework 依赖。
- `SDK`：声明一个系统 SDK 依赖。
- `XCTest`：声明一个 XCTest 依赖。
- `Macro`：声明一个在同一项目中定义的 Swift 宏目标依赖（参见 [Swift 宏](#swift-macros)).

> [!NOTE]
> **依赖条件**
>
> 每种依赖类型都接受一个 `condition` 选项，用于根据平台有条件地链接依赖。默认情况下，它会为目标支持的所有平台链接该依赖。


## 外部依赖 {#external-dependencies}

Tuist 还允许你在项目中声明外部依赖。

### Swift 包 {#swift-packages}

Swift 包是我们在项目中声明依赖的推荐方式。Tuist 使用 Swift Package Manager 来解析它们；有关使用本地包进行模块化与 Tuist 项目的对比，请参阅 [Swift Package Manager 与 Tuist](https://tuist.dev/compare/swift-package-manager).
你可以使用 Xcode 的默认集成机制，或使用 Tuist 基于 XcodeProj 的集成方式来集成它们。

#### Tuist 基于 XcodeProj 的集成 {#tuists-xcodeprojbased-integration}

Xcode 的默认集成虽然是最便捷的方式，
但缺乏中大型项目所需的灵活性和控制力。
为了克服这一问题，Tuist 提供了基于 XcodeProj 的集成，允许你使用 XcodeProj 的目标在项目中集成 Swift 包。
得益于此，我们不仅能让你对集成过程有更多控制，还能使其兼容诸如 <.localized_link href="/guides/features/cache">缓存</.localized_link> 和 <.localized_link href="/guides/features/selective-testing">选择性测试运行</.localized_link>.

XcodeProj 的集成可能需要更多时间来支持新的 Swift 包特性或处理更多的包配置。不过，Swift 包与 XcodeProj 目标之间的映射逻辑是开源的，社区可以为其做出贡献。这与 Xcode 的默认集成相反，后者是闭源的且由 Apple 维护。

要添加外部依赖，你必须在 `Tuist/` 目录下或项目根目录创建一个 `Package.swift` 文件。

::: code-group
```swift [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription
    import ProjectDescriptionHelpers

    let packageSettings = PackageSettings(
        productTypes: [
            "Alamofire": .framework, // default is .staticFramework
        ]
    )

#endif

let package = Package(
    name: "PackageName",
    dependencies: [
        .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
    ],
    targets: [
        .binaryTarget(
            name: "Sentry",
            url: "https://github.com/getsentry/sentry-cocoa/releases/download/8.40.1/Sentry.xcframework.zip",
            checksum: "db928e6fdc30de1aa97200576d86d467880df710cf5eeb76af23997968d7b2c7"
        ),
    ]
)
```
<!-- -->
:::

> [!TIP]
> **包设置**
>
> 包裹在编译器指令中的 `PackageSettings` 实例允许你配置包的集成方式。例如，在上面的示例中，它用于覆盖包使用的默认产品类型。默认情况下，你不需要使用它。你还可以通过 `expectedSignatures` 使用它来配置 SwiftPM 二进制目标的预期签名.


### 二进制目标签名

如果本地或远程 Swift 包公开了一个二进制 XCFramework 目标，你可以使用 `PackageSettings.expectedSignatures` 配置其预期签名:

```swift
#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        expectedSignatures: [
            "SelfSignedXCFramework": .selfSigned(
                fingerprint: "EF61C3C0339FC84805357AFEC2E0BB0E6A0D5EE64165B333F934BF9E282785BC"
            ),
        ]
    )
#endif
```

> [!IMPORTANT] 自定义构建配置
> 如果你的项目使用自定义构建配置（标准 `Debug` 和 `Release` 之外的配置），则必须在 `PackageSettings` 中使用 `baseSettings` 指定它们。外部依赖需要了解你项目的配置才能正确构建。例如：
>
> ```swift
> #if TUIST
>     import ProjectDescription
>
>     let packageSettings = PackageSettings(
>         productTypes: [:],
>         baseSettings: .settings(configurations: [
>             .debug(name: "Base"),
>             .release(name: "Production")
>         ])
>     )
> #endif
> ```
>
> 请参阅 [#8345](https://github.com/tuist/tuist/issues/8345) 了解更多详情。

`Package.swift` 文件只是一个用于声明外部依赖的接口，仅此而已。这就是为什么你不需要在包中定义任何目标或产品。定义好依赖后，你可以运行以下命令来解析并将依赖拉取到 `Tuist/Dependencies` 目录中：

```bash
tuist install
# Resolving and fetching dependencies.
# Installing Swift Package Manager dependencies.
```

你可能已经注意到，我们采用了类似于 [CocoaPods](https://cocoapods.org)，其中依赖解析是一个独立的命令。这让用户能够控制依赖解析和更新的时机，并允许在 Xcode 中打开项目并直接进行编译。我们认为，随着项目规模的增长，Apple 与 Swift Package Manager 的集成所提供的开发者体验在这一方面会逐渐下降。

然后，你可以在项目的 target 中使用 `TargetDependency.external` 依赖类型来引用这些依赖：

::: code-group
```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "App",
    organizationName: "tuist.io",
    targets: [
        .target(
            name: "App",
            destinations: [.iPhone],
            product: .app,
            bundleId: "dev.tuist.app",
            deploymentTargets: .iOS("13.0"),
            infoPlist: .default,
            sources: ["Targets/App/Sources/**"],
            dependencies: [
                .external(name: "Alamofire"),
            ]
        ),
    ]
)
```
<!-- -->
:::

> [!NOTE]
> **不为外部包生成 scheme**
>
> 通常的 **scheme** 不会为 Swift Package 项目自动创建，以保持 scheme 列表的整洁。你可以通过 Xcode 的 UI 来创建它们。


#### Xcode 的默认集成 {#xcodes-default-integration}

如果你想使用 Xcode 的默认集成机制，可以在实例化项目时传入 `packages` 列表：

```swift
let project = Project(name: "MyProject", packages: [
    .package(url: "https://github.com/krzyzanowskim/CryptoSwift", .exact("1.8.0"))
])
```

然后从你的 target 中引用它们：

```swift
let target: Target = .target(name: "MyTarget", destinations: .iOS, product: .framework, bundleId: "dev.tuist.MyTarget", dependencies: [
    .package(product: "CryptoSwift", type: .runtime)
])
```

当通过 Xcode 的默认集成从外部 Swift Package 集成 Swift 宏或构建工具插件时，请分别使用 `.macro` 和 `.plugin` 类型进行声明。宏也可以通过 [Tuist 基于 XcodeProj 的集成](#tuists-xcodeprojbased-integration)来使用。如果你想定义自己的 Swift 宏而不是从包中使用，请参阅 [Swift 宏](#swift-macros).

> [!WARNING]
> **SPM 构建工具插件**
>
> SPM 构建工具插件必须使用 [Xcode 的默认集成](#xcodes-default-integration) 机制进行声明，即使在使用 Tuist 的 [基于 XcodeProj 的集成](#tuists-xcodeprojbased-integration) 来处理项目依赖时也是如此。

SPM 构建工具插件是由 Xcode 和 SwiftPM 执行的 Swift 程序，用于发现 target 应该运行的具体构建命令。
这些命令可能依赖于包图、target 文件、插件工作目录、已解析的插件工具以及插件声明的输出。
有些插件还会生成必须成为同一 target 构建一部分的文件。

当映射是静态的（例如库、二进制文件、可执行文件和宏）时，Tuist 基于 XcodeProj 的集成会将包产品映射为原生 Xcode target。
在 Xcode 的 SwiftPM 集成之外，构建工具插件没有等效的原生 Xcode 项目基元。
尽管插件最终可以运行可执行文件，但从常规脚本构建阶段调用该可执行文件并不等同于运行插件：Tuist 需要首先评估插件的 Swift 代码，重现 SwiftPM 的插件上下文，发现命令，对声明的输入和输出进行建模，并在 Xcode 规划构建之前将任何生成的文件添加到 target 图中。

因此，不支持仅在 `Tuist/Package.swift` 中声明插件包并通过 `.external(name:)` 使用它。
受支持的替代方法是在 `Project.packages` 中声明该包，并使用 `.package(product:type: .plugin)` 将插件产品添加到消费它的 target 中。.
这会将插件作为 Swift Package 产品依赖项附加到生成的 Xcode 项目中，以便 Xcode 和 SwiftPM 可以使用原生插件上下文运行它。

这样做的代价是 Xcode 将接管该插件的集成：

- Xcode 通过其 SwiftPM 集成解析并构建插件包。
- 该包在生成的项目中显示为 Swift Package 引用，而不是 Tuist 生成的外部 target。
- Tuist 无法为插件提供与静态映射的包产品相同级别的控制、验证、缓存和选择性测试行为。
- CI 和本地构建必须允许 Xcode 对这些插件包进行包解析。

由于这些影响，我们通常不建议在 Tuist 项目中使用 SPM 构建工具插件。
在可能的情况下，优先使用在 target 中声明的构建阶段脚本，或者在调用 Tuist 或 Xcode 之前从生成的 Xcode 项目外部的脚本运行该工具。

SPM 构建工具插件的一个实际应用是在 Xcode 的“Run Build Tool Plug-ins”构建阶段执行代码检查。
要生成包含完整构建工具插件的 Xcode 项目，请在项目清单的 `packages` 数组中声明该包，然后在 target 的依赖项中包含一个类型为 `.plugin` 的包。

```swift
import ProjectDescription

let project = Project(
    name: "Framework",
    packages: [
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", from: "0.56.1"),
    ],
    targets: [
        .target(
            name: "Framework",
            destinations: .iOS,
            product: .framework,
            bundleId: "dev.tuist.Framework",
            dependencies: [
                .package(product: "SwiftLintBuildToolPlugin", type: .plugin),
            ]
        ),
    ]
)
```

### Carthage {#carthage}

由于 [Carthage](https://github.com/carthage/carthage) 输出 `frameworks` 或 `xcframeworks`，你可以运行 `carthage update` 将依赖项输出到 `Carthage/Build` 目录中，然后使用 `.framework` 或 `.xcframework` 目标依赖类型在目标中声明该依赖。你可以将此过程封装在一个脚本中，以便在生成项目之前运行。

```bash
#!/usr/bin/env bash

carthage update
tuist generate
```

> [!WARNING]
> **构建和测试**
>
> 如果你通过 `xcodebuild build` 和 `tuist test` 来构建和测试项目，同样需要在构建或测试前运行 `carthage update` 命令，以确保 Carthage 解析的依赖项已就绪。


### CocoaPods {#cocoapods}

[CocoaPods](https://cocoapods.org) 需要一个 Xcode 项目来集成依赖项。你可以使用 Tuist 生成项目，然后运行 `pod install`，通过创建一个包含你的项目和 Pods 依赖项的工作区来集成这些依赖。你可以将此过程封装在一个脚本中，以便在生成项目之前运行。

```bash
#!/usr/bin/env bash

tuist generate
pod install
```

> [!WARNING]
> CocoaPods 依赖项与在生成项目后立即运行 `xcodebuild` 的 `build` 或 `test` 等工作流不兼容。它们也不兼容二进制缓存和选择性测试，因为指纹逻辑不会考虑 Pods 依赖项。


## Swift 宏 {#swift-macros}

在使用 [Swift 宏](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/macros/) 时，有两种截然不同的场景，值得明确你处于哪种场景：

- **使用外部 Swift 包中定义的宏。** 这两种集成机制都支持宏。使用 [Tuist 基于 XcodeProj 的集成](#tuists-xcodeprojbased-integration)时，你在 `Tuist/Package.swift` 中声明包，并通过 `.external(name:)` 依赖它，Tuist 会将宏产品映射为原生目标。使用 [Xcode 的默认集成](#xcodes-default-integration)时，你通过 `.package(product:type: .macro)` 声明依赖。与构建工具插件不同，宏并不局限于 Xcode 的默认集成。
- **定义你自己的宏** 作为项目的一部分，例如在单体仓库中的共享库中。你不需要为此使用 `Package.swift`：Tuist 原生支持 `.macro` 产品类型，因此你可以直接在清单中声明宏目标。

### 定义你自己的宏 {#defining-your-own-macro}

Swift 宏是一种编译器插件：一个在编译时由 Swift 编译器加载并运行的可执行文件。Tuist 通过 `.macro` 产品类型原生地对这一概念进行建模。尽管 Apple 没有在 Xcode 项目中公开 Swift 宏目标类型，但 Tuist 通过生成命令行工具目标、将其作为使用宏的目标的依赖项进行连接，并将 `-load-plugin-executable` 标志注入到它们的 Swift 编译器设置中来实现这一点。所有这些底层细节都已为你处理妥当。

一个典型的宏被拆分为两个目标： **插件** 目标用于实现宏（`product: .macro`），以及 **库** 目标用于声明宏的公共接口（`@attached`/、`@freestanding` 声明），并通过 `.macro(name:)` 依赖插件。由于插件在构建机器上运行，其目标仅限宿主机（macOS）。

宏的实现依赖于 [swift-syntax](https://github.com/swiftlang/swift-syntax)，你可以在 `Tuist/Package.swift` 中将其声明为常规外部依赖:

```swift [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PackageName",
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax", from: "600.0.0"),
    ]
)
```

然后，你可以直接在项目中定义宏插件和库目标：

```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyLibrary",
    targets: [
        // The compiler plugin that implements the macro. macOS-only, since it
        // runs on the build machine at compile time.
        .target(
            name: "MyMacrosImplementation",
            destinations: [.mac],
            product: .macro,
            bundleId: "dev.tuist.MyMacrosImplementation",
            sources: ["Sources/MyMacrosImplementation/**"],
            dependencies: [
                .external(name: "SwiftSyntax"),
                .external(name: "SwiftSyntaxMacros"),
                .external(name: "SwiftCompilerPlugin"),
            ]
        ),
        // The library that exposes the macro declarations to consumers and
        // depends on the plugin via `.macro(name:)`.
        .target(
            name: "MyLibrary",
            destinations: .iOS,
            product: .framework,
            bundleId: "dev.tuist.MyLibrary",
            sources: ["Sources/MyLibrary/**"],
            dependencies: [
                .macro(name: "MyMacrosImplementation"),
            ]
        ),
    ]
)
```

任何链接了 `MyLibrary` 的目标现在都可以使用该宏，Tuist 会传播插件以便编译器加载它。


## 静态或动态 {#static-or-dynamic}

框架和库可以静态链接，也可以动态链接， **这一选择对应用体积和启动时间等方面有重大影响**. 尽管这一决策至关重要，但在实际操作中往往缺乏深思熟虑。

通常的 **经验法则** 是尽可能在 Release 构建中采用静态链接以加快启动速度，并尽可能在 Debug 构建中采用动态链接以加快迭代速度。

在项目图中切换静态链接和动态链接的挑战在于，这在 Xcode 中并非易事，因为任何更改都会对整个图产生级联影响（例如，库不能包含资源，静态框架不需要嵌入）。Apple 曾尝试通过编译时方案来解决这个问题，比如 Swift Package Manager 在静态和动态链接之间自动决策，或者使用 [可合并库](https://developer.apple.com/documentation/xcode/configuring-your-project-to-use-mergeable-libraries)。然而，这会给编译图引入新的动态变量，增加新的不确定性来源，并可能导致依赖编译图的一些功能（如 Swift Previews）变得不可靠。

幸运的是，Tuist 在概念上压缩了静态和动态切换相关的复杂性，并合成 <.localized_link href="/guides/features/projects/synthesized-files#bundle-accessors">bundle 访问器</.localized_link> ，这些访问器在所有链接类型中都是标准的。结合 <.localized_link href="/guides/features/projects/dynamic-configuration">通过环境变量进行动态配置</.localized_link>，你可以在调用时传递链接类型，并在清单中使用该值来设置 target 的 product 类型。

```swift
// Use the value returned by this function to set the product type of your targets.
func productType() -> Product {
    if case let .string(linking) = Environment.linking {
        return linking == "static" ? .staticFramework : .framework
    } else {
        return .framework
    }
}
```

请注意，Tuist <.localized_link href="/guides/features/projects/cost-of-convenience">不会默认通过隐式配置来提供便利，因为这会带来代价</.localized_link>。这意味着我们依赖你来设置链接类型以及有时需要的任何额外构建设置，例如 [`-ObjC` 链接器标志](https://github.com/pointfreeco/swift-composable-architecture/discussions/1657#discussioncomment-4119184)，以确保生成的二进制文件正确无误。因此，我们的立场是为你提供必要的资源（通常是文档形式），帮助你做出正确的决策。

> [!TIP]
> **示例：The Composable Architecture**
>
> 许多项目集成的一个 Swift Package 是 [The Composable Architecture](https://github.com/pointfreeco/swift-composable-architecture)。更多详情请参阅 [此部分](#the-composable-architecture).


### 场景 {#scenarios}

在某些场景下，将链接完全设置为静态或动态并不可行，也不是个好主意。以下是一个非详尽的场景列表，在这些场景中你可能需要混合使用静态和动态链接：

- **包含扩展的 App：** 由于 App 及其扩展需要共享代码，你可能需要将这些 target 设置为动态。否则，相同的代码会在 App 和扩展中重复，导致二进制文件体积增大。
- **预编译的外部依赖：** 有时你会获得预编译的二进制文件，它们可能是静态的或动态的。静态二进制文件可以包装在动态框架或库中，以便进行动态链接。

在对图进行更改时，Tuist 会对其进行分析，如果检测到“静态副作用”，则会显示警告。此警告旨在帮助你识别以下问题：将某个 target 静态链接，而该 target 通过动态 target 传递依赖于另一个静态 target。这些副作用通常表现为二进制文件体积增大，在最坏的情况下会导致运行时崩溃。

## 故障排除 {#troubleshooting}

### Objective-C 依赖 {#objectivec-dependencies}

集成 Objective-C 依赖时，可能需要在消费 target 中包含某些标志以避免运行时崩溃，详见 [Apple Technical Q&A QA1490](https://developer.apple.com/library/archive/qa/qa1490/_index.html).

由于构建系统和 Tuist 无法推断是否需要该标志，并且该标志可能带来不良副作用，Tuist 不会自动应用这些标志。此外，由于 Swift Package Manager 将 `-ObjC` 视为通过 `.unsafeFlag` 包含，大多数包在需要时无法将其作为默认链接设置的一部分。

Objective-C 依赖的使用者（或内部 Objective-C target）应在需要时通过在消费 target 上设置 `OTHER_LDFLAGS` 来应用 `-ObjC` 或 `-force_load` 标志。

### Firebase 及其他 Google 库 {#firebase-other-google-libraries}

Google 的开源库虽然功能强大，但由于其构建方式通常采用非标准的架构和技术，因此在 Tuist 中集成可能会比较困难。

以下是一些集成 Firebase 及 Google 其他 Apple 平台库时可能需要遵循的建议：

#### 确保将 `-ObjC` 添加到 `OTHER_LDFLAGS` {#ensure-objc-is-added-to-other_ldflags}

Google 的许多库都是用 Objective-C 编写的。因此，任何依赖这些库的 target 都需要在其 `OTHER_LDFLAGS` 构建设置中包含 `-ObjC` 标记。这可以在 `.xcconfig` 文件中设置，也可以在 Tuist manifest 的 target 设置中手动指定。示例如下：

```swift
Target.target(
    ...
    settings: .settings(
        base: ["OTHER_LDFLAGS": "$(inherited) -ObjC"]
    )
    ...
)
```

请参阅 [Objective-C 依赖](#objectivec-dependencies) 部分了解更多详情。

#### 将 `FBLPromises` 的产品类型设置为动态 framework {#set-the-product-type-for-fblpromises-to-dynamic-framework}

某些 Google 库依赖于 `FBLPromises`，这是 Google 的另一个库。你可能会遇到提及 `FBLPromises` 的崩溃，错误信息大致如下：

```
NSInvalidArgumentException. Reason: -[FBLPromise HTTPBody]: unrecognized selector sent to instance 0x600000cb2640.
```

在 `Package.swift` 文件中将 `FBLPromises` 的产品类型显式设置为 `.framework` 应该可以解决此问题：

```swift [Tuist/Package.swift]
// swift-tools-version: 5.10

import PackageDescription

#if TUIST
import ProjectDescription
import ProjectDescriptionHelpers

let packageSettings = PackageSettings(
    productTypes: [
        "FBLPromises": .framework,
    ]
)
#endif

let package = Package(
...
```

### The Composable Architecture {#the-composable-architecture}

如 [此处](https://github.com/pointfreeco/swift-composable-architecture/discussions/1657#discussioncomment-4119184) 以及 [故障排除部分](#troubleshooting)所述，在静态链接包时（这是 Tuist 的默认链接类型），你需要将 `OTHER_LDFLAGS` 构建设置为 `$(inherited) -ObjC`。或者，你也可以将包的产品类型覆盖为动态。
静态链接时，测试和 app target 通常可以正常工作，但 SwiftUI 预览会失效。这可以通过全部动态链接来解决。在以下示例中， [Sharing](https://github.com/pointfreeco/swift-sharing) 也被添加为依赖项，因为它经常与 The Composable Architecture 一起使用，并且有其自身的 [配置陷阱](https://github.com/pointfreeco/swift-sharing/issues/150#issuecomment-2797107032).

以下配置将动态链接所有内容，从而确保 app 和测试 target 以及 SwiftUI 预览正常工作。

> [!TIP]
> **静态或动态**
>
> 并不总是推荐动态链接。请参阅 [静态或动态](#static-or-dynamic) 部分了解更多详情。为简单起见，本示例中的所有依赖项均无条件动态链接。


```swift [Tuist/Package.swift]
// swift-tools-version: 6.0
import PackageDescription

#if TUIST
import enum ProjectDescription.Environment
import struct ProjectDescription.PackageSettings

let packageSettings = PackageSettings(
    productTypes: [
        "CasePaths": .framework,
        "CasePathsCore": .framework,
        "Clocks": .framework,
        "CombineSchedulers": .framework,
        "ComposableArchitecture": .framework,
        "ConcurrencyExtras": .framework,
        "CustomDump": .framework,
        "Dependencies": .framework,
        "DependenciesTestSupport": .framework,
        "IdentifiedCollections": .framework,
        "InternalCollectionsUtilities": .framework,
        "IssueReporting": .framework,
        "IssueReportingPackageSupport": .framework,
        "IssueReportingTestSupport": .framework,
        "OrderedCollections": .framework,
        "Perception": .framework,
        "PerceptionCore": .framework,
        "Sharing": .framework,
        "SnapshotTesting": .framework,
        "SwiftNavigation": .framework,
        "SwiftUINavigation": .framework,
        "UIKitNavigation": .framework,
        "XCTestDynamicOverlay": .framework
    ],
    targetSettings: [
        "ComposableArchitecture": .settings(base: [
            "OTHER_SWIFT_FLAGS": ["-module-alias", "Sharing=SwiftSharing"]
        ]),
        "Sharing": .settings(base: [
            "PRODUCT_NAME": "SwiftSharing",
            "OTHER_SWIFT_FLAGS": ["-module-alias", "Sharing=SwiftSharing"]
        ])
    ]
)
#endif
```

> [!WARNING]
> 你需要使用 `import SwiftSharing` 而不是 `import Sharing`。


### 通过 `.swiftmodule` 泄漏的传递性静态依赖 {#transitive-static-dependencies-leaking-through-swiftmodule}

当动态框架或库通过 `import StaticSwiftModule` 依赖静态库时，其符号会被包含在该动态框架或库的 `.swiftmodule` 文件中，从而可能<.localized_link href="https://forums.swift.org/t/compiling-a-dynamic-framework-with-a-statically-linked-library-creates-dependencies-in-swiftmodule-file/22708/1">导致编译失败</.localized_link>。为避免此问题，你需要使用<.localized_link href="https://github.com/swiftlang/swift-evolution/blob/main/proposals/0409-access-level-on-imports.md">`internal import`</.localized_link>来导入静态依赖。:

```swift
internal import StaticModule
```

> [!NOTE]
> Swift 6 引入了导入的访问级别。如果你使用的是较旧版本的 Swift，则需要使用 <.localized_link href="https://github.com/apple/swift/blob/main/docs/ReferenceGuides/UnderscoredAttributes.md#_implementationonly">`@_implementationOnly`</.localized_link> 代替：


```swift
@_implementationOnly import StaticModule
```

## 相关内容 {#related}

阅读 [monday.com 如何使用 Tuist 采用模块化项目图](https://tuist.dev/customers/monday)，从依赖最少的 target 开始。
