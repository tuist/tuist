---
{
  "title": "合成文件",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "了解 Tuist 项目中的合成文件。"
}
---
# 合成文件 {#synthesized-files}

Tuist 可以在生成时生成文件和代码，为管理和使用 Xcode 项目带来便利。在本页面中，你将了解此功能以及如何在项目中使用它。

## Target 资源 {#target-resources}

Xcode 项目支持向 Target 添加资源。然而，这会给团队带来一些挑战，尤其是在处理模块化项目时，因为源码和资源经常需要移动：

- **运行时访问不一致**: 资源在最终产物中的位置以及访问方式取决于 Target 产物。例如，如果你的 Target 代表一个应用程序，资源会被复制到应用程序包中。这会导致访问资源的代码对包结构做出假设，这并不理想，因为它使代码更难理解，也让资源难以移动。
- **不支持资源的产物**: 某些产物（如静态库）不是包，因此不支持资源。因此，你不得不使用其他产物类型，例如 framework，这可能会给你的项目或应用增加一些开销。例如，静态 framework 会静态链接到最终产物，并且需要一个构建阶段来专门将资源复制到最终产物中。或者使用动态 framework，Xcode 会将二进制文件和资源都复制到最终产物中，但这会增加应用的启动时间，因为 framework 需要动态加载。
- **容易出现运行时错误**: 资源通过其名称和扩展名（字符串）进行标识。因此，任何拼写错误都会导致在尝试访问资源时出现运行时错误。这并不理想，因为它在编译时无法被捕获，并可能导致发布版本崩溃。

Tuist 通过 **合成统一的接口来访问包和资源** 从而屏蔽实现细节。

> [!WARNING]
> **建议**
>
> 尽管通过 Tuist 合成的接口访问资源不是强制性的，但我们建议使用它，因为它使代码更易于理解，也让资源更易于移动。


## 资源 {#resources}

Tuist 提供了在 Swift 中声明 `Info.plist` 或 entitlements 等文件内容的接口。
这有助于确保跨 Target 和项目的一致性，
并利用编译器在编译时捕获问题。
你还可以创建自己的抽象来对内容进行建模，并在 Target 和项目之间共享。

当生成项目时，
Tuist 将合成这些文件的内容，并将它们写入相对于定义它们的项目所在目录的 `Derived` 目录中。

> [!TIP]
> **将 Derived 目录加入 Gitignore**
>
> 我们建议将 `Derived` 目录添加到项目的 `.gitignore` 文件中。


## Bundle 访问器 {#bundle-accessors}

Tuist 会合成一个接口，用于访问包含 Target 资源的 bundle。

### Swift {#swift}

Target 将包含一个 `Bundle` 类型的扩展，用于暴露该 bundle：

```swift
let bundle = Bundle.module
```

### Objective-C {#objectivec}

在 Objective-C 中，你将获得一个 `{Target}Resources` 接口来访问 bundle：

```objc
NSBundle *bundle = [MyFeatureResources bundle];
```

> [!WARNING]
> **内部 Target 的限制**
>
> 目前，Tuist 不会为仅包含 Objective-C 源码的内部 Target 生成资源 bundle 访问器。这是一个已知的限制，记录在 [issue #6456](https://github.com/tuist/tuist/issues/6456).


> [!TIP]
> **通过 bundle 在库中支持资源**
>
> 如果 Target 产物（例如库）不支持资源，Tuist 会将资源包含在产品类型为 `bundle` 的 Target 中，确保它最终出现在最终产物中，并且接口指向正确的 bundle。这些合成的 bundle 会自动标记为 `tuist:synthesized`，并继承其父 Target 的所有标签，允许你在 <.localized_link href="/guides/features/projects/metadata-tags#system-tags">缓存配置</.localized_link> 中针对它们进行配置。.


## 资源访问器 {#resource-accessors}

资源通过字符串形式的名称和扩展名进行标识。这并不理想，因为这类错误无法在编译时被捕获，可能会导致发布版本崩溃。为了防止这种情况，Tuist 集成了 [SwiftGen](https://github.com/SwiftGen/SwiftGen) 到项目生成流程中，从而合成访问资源的接口。这样一来，你可以放心地访问资源，并利用编译器来捕获任何问题。

Tuist 包含 [模板](https://github.com/tuist/tuist/tree/main/cli/Sources/TuistGenerator/Templates) ，默认情况下为以下资源类型合成访问器：

| 资源类型 | 合成文件 |
| --- | ---- |
| 图片和颜色 | `Assets+{Target}.swift` |
| 字符串 | `Strings+{Target}.swift` |
| Plists | `{NameOfPlist}.swift` |
| 字体 | `Fonts+{Target}.swift` |
| 文件 | `Files+{Target}.swift` |

> 注意：你可以通过将 `disableSynthesizedResourceAccessors` 选项传递给项目选项，在每个项目的基础上禁用资源访问器的合成。

### 自定义模板 {#custom-templates}

如果你想提供自己的模板来为其他资源类型合成访问器，
这些资源类型必须受 [SwiftGen](https://github.com/SwiftGen/SwiftGen),
支持，你可以在 `Tuist/ResourceSynthesizers/{name}.stencil` 创建它们，,
其中 name 是资源名称的驼峰式版本。

| 资源 | 模板名称 |
| --- | --- |
| strings | `Strings.stencil` |
| assets | `Assets.stencil` |
| plists | `Plists.stencil` |
| fonts | `Fonts.stencil` |
| coreData | `CoreData.stencil` |
| interfaceBuilder | `InterfaceBuilder.stencil` |
| json | `JSON.stencil` |
| yaml | `YAML.stencil` |
| files | `Files.stencil` |

如果你想配置要合成访问器的资源类型列表，
可以使用 `Project.resourceSynthesizers` 属性，传入你要使用的资源合成器列表：

```swift
let project = Project(name: "App", resourceSynthesizers: [.strings(), .fonts()])
```

> [!NOTE]
> **参考**
>
> 你可以查看 [此示例](https://github.com/tuist/tuist/tree/main/examples/xcode/generated_ios_app_with_templates) ，了解如何使用自定义模板为资源合成访问器的示例。

