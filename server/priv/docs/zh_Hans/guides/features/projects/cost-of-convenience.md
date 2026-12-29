---
{
  "title": "便利的代价",
  "titleTemplate": ":title · 项目 · 功能 · 指南 · Tuist",
  "description": "Xcode 的隐式行为如何引发问题，以及 Tuist 如何避免这些问题。"
}
---
# 便利的代价 {#the-cost-of-convenience}

设计一款适用于 **各种规模的项目，从小型到大型**, 是一项极具挑战性的任务。
许多工具通过分层解决方案并提供可扩展性来解决这个问题。最底层非常低级且接近底层构建系统，而最顶层则是使用方便但灵活性较差的高级抽象。
通过这种方式，它们让简单的事情变得容易，让其他一切成为可能。

然而，
**[Apple](https://www.apple.com) 决定在 Xcode 中采用不同的方法**.
具体原因尚不清楚，但优化大规模项目所带来的挑战可能一直都不是他们的目标。
他们过度投资于小型项目的便利性，
提供的灵活性很少，
并将工具与底层构建系统紧密耦合。
为了实现这种便利性，他们提供了合理的默认值，你可以轻松替换这些默认值，
并添加了大量在构建时隐式解析的行为，这些行为正是大规模场景下许多问题的根源。

## 显式化与规模化 {#explicitness-and-scale}

在大规模开发时， **显式化是关键**.
它允许构建系统提前分析和理解项目结构与依赖关系，
并执行否则无法实现的优化。
同样的显式化也是确保以下编辑器功能（如 [SwiftUI 预览](https://developer.apple.com/documentation/swiftui/previews-in-xcode) 或 [Swift 宏](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/macros/) ）可靠且可预测地运行。
由于 Xcode 和 Xcode 项目将隐式化作为实现便利性的有效设计选择，
而 Swift Package Manager 也继承了这一原则，
因此使用 Xcode 时遇到的困难在 Swift Package Manager 中同样存在。

> [!NOTE]
> **Tuist 的作用**
>
> 我们可以将 Tuist 的作用总结为：防止隐式定义的项目，并利用显式化来提供更好的开发者体验（例如验证和优化）。像 [Bazel](https://bazel.build) 这样的工具则更进一步，将其下沉到构建系统层面。


这是一个在社区中鲜少被讨论的问题，但它却至关重要。
在开发 Tuist 的过程中，
我们注意到许多组织和开发者认为他们当前面临的挑战将通过 [Swift Package Manager](https://www.swift.org/documentation/package-manager/),
来解决，但他们没有意识到，由于它建立在相同的原则之上，
尽管它缓解了众所周知的 Git 冲突，
它们会降低其他方面的开发者体验，并继续导致项目无法优化。

在接下来的章节中，我们将讨论一些实际的例子，说明隐式依赖如何影响开发者体验和项目健康度。这份列表并不详尽，但能让你很好地了解在使用 Xcode 项目或 Swift Package 时可能面临的挑战。

## 便利性反而成为阻碍 {#convenience-getting-in-your-way}

### 共享的构建产品目录 {#shared-built-products-directory}

Xcode 会在派生数据目录中为每个产品使用一个专属目录。
该目录用于存储构建产物，例如编译后的二进制文件、dSYM 文件和日志。
由于项目的所有产品都存放在同一个目录中，
并且默认情况下其他 target 可以看到并链接该目录，
**你最终可能会得到相互隐式依赖的 target。**
虽然当只有少量 target 时这可能不是问题，
但随着项目规模扩大，它可能会表现为难以调试的构建失败。

这种设计决策的后果是，许多项目在编译时无意中使用了定义不明确的依赖图。

> [!TIP]
> **Tuist 检测隐式依赖**
>
> Tuist 提供了一个 <.localized_link href="/guides/features/projects/inspect/implicit-dependencies">命令</.localized_link> 来检测隐式依赖。你可以使用该命令在 CI 中验证所有依赖都是显式的。


### 在 scheme 中查找隐式依赖 {#find-implicit-dependencies-in-schemes}

随着项目规模扩大，在 Xcode 中定义和维护依赖图会变得越来越困难。
困难在于它们被编码在 `.pbxproj` 文件中作为构建阶段和构建设置，
没有工具可以可视化并操作依赖图，
并且依赖图中的更改（例如添加新的动态预编译框架），
可能需要在上游进行配置更改（例如添加新的构建阶段以将框架复制到 bundle 中）。

Apple 在某个时候决定，与其将依赖图模型演进为更易于管理的形态，
不如添加一个选项在构建时解析隐式依赖。
这又是一个值得商榷的设计选择，因为你最终可能会面临更慢的构建速度或不可预测的构建结果。
例如，由于派生数据中的某些状态，构建可能在本地通过，
它充当了一个 [单例](https://en.wikipedia.org/wiki/Singleton_pattern),
但在 CI 上却因状态不同而编译失败。

> [!TIP]
> 我们建议在项目 scheme 中禁用此功能，并使用 Tuist 等工具来简化依赖图的管理。


### SwiftUI Previews 与静态库/框架 {#swiftui-previews-and-static-librariesframeworks}

一些编辑器功能（如 SwiftUI Previews 或 Swift Macros）需要从正在编辑的文件编译整个依赖图。这种编辑器集成要求构建系统解析所有隐式依赖，并输出这些功能正常工作所需的正确产物。你可以想象， **依赖图越隐式，构建系统面临的挑战就越大，**, 因此许多这些功能无法可靠运行也就不足为奇了。我们经常听到开发者说他们很早就停止使用 SwiftUI Previews，因为它们太不稳定了。相反，他们要么使用示例应用，要么避免某些做法，比如使用静态库或脚本构建阶段，因为这些做法会导致该功能崩溃。

### 可合并库 {#mergeable-libraries}

动态框架虽然更灵活、更易于使用，但会对应用的启动时间产生负面影响。另一方面，静态库启动更快，但会影响编译时间，并且使用起来稍微困难一些，尤其是在复杂的依赖图场景中。 *如果能根据配置在两者之间切换，那岂不是很好？* Apple 在决定开发可合并库时一定也是这么想的。但他们再次将更多的构建时推断推迟到了构建时。如果在推理依赖图时，还要考虑 target 的静态或动态特性将根据某些 target 中的构建设置在构建时解析，你可以想象这有多复杂。祝你在确保 SwiftUI Previews 等功能不崩溃的同时，还能让这一切可靠运行。

**许多用户找到 Tuist，想要使用可合并库，而我们的回答始终如一：你不需要这么做。** 你可以在生成时控制 target 的静态或动态特性，从而生成一个在编译前就已确定依赖图的项目。无需在构建时解析任何变量。

```bash
# The value of TUIST_DYNAMIC can be read from the project {#the-value-of-tuist_dynamic-can-be-read-from-the-project}
# to set the product as static or dynamic based on the value.
TUIST_DYNAMIC=1 tuist generate
```

## 明确、明确、再明确 {#explicit-explicit-and-explicit}

如果有一个重要的不成文原则，我们推荐给所有希望扩展 Xcode 开发规模的开发者或组织，那就是他们应该拥抱明确性。如果在使用原生 Xcode 项目时难以管理明确性，他们应该考虑其他方案，比如 [Tuist](https://tuist.dev) 或 [Bazel](https://bazel.build). **只有这样，才能实现可靠性、可预测性和优化。**

## 未来 {#future}

Apple 是否会采取措施来防止上述所有问题，目前尚不清楚。
他们嵌入到 Xcode 和 Swift Package Manager 中的一系列决策并没有表明他们会这么做。
一旦你将隐式配置视为一种有效状态，
**就很难在不引入破坏性变更的情况下做出改变。**
回归第一性原理并重新思考工具的设计，可能会导致许多多年来“碰巧”能编译的 Xcode 项目崩溃。想象一下如果发生这种情况，社区会有多么哗然。

Apple 发现自己陷入了一个先有鸡还是先有蛋的困境。
便利性有助于开发者快速上手，并为他们的生态系统构建更多应用。
但他们为了在这种规模下提供便利体验而做出的决策，
却使得他们难以确保某些 Xcode 功能能够可靠地工作。

由于未来充满未知，
我们努力 **尽可能贴近行业标准和 Xcode 项目**.
我们避免了上述问题，
并利用我们的专业知识提供更好的开发者体验。
理想情况下，我们不必为此诉诸项目生成，
但 Xcode 和 Swift Package Manager 缺乏可扩展性，使其成为唯一可行的选择。
这也是一个安全的选择，因为他们必须破坏 Xcode 项目才能破坏 Tuist 项目。

理想情况下， **构建系统应该更具可扩展性，**,
但如果插件/扩展与一个充满隐式的世界打交道，这难道不是一个坏主意吗？
这似乎不是一个好主意。
所以看起来我们需要像 Tuist 或 [Bazel](https://bazel.build) 这样的外部工具来提供更好的开发者体验。
或者也许 Apple 会给我们带来惊喜，让 Xcode 变得更具可扩展性和明确性……

在那之前，你必须做出选择：是拥抱 Xcode 的便利并承担随之而来的技术债务，还是信任我们，与我们一起踏上提供更好的开发者体验的旅程。
我们不会让你失望。
