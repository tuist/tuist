---
{
  "title": "最佳实践",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "了解使用 Tuist 生成项目的最佳实践。"
}
---
# 最佳实践 {#best-practices}

多年来，在与不同团队和项目的合作中，我们总结了一套在使用 Tuist 和 Xcode 项目时推荐遵循的最佳实践。这些实践并非强制要求，但能帮助你更好地组织项目结构，使其更易于维护和扩展。

## Xcode {#xcode}

### 不推荐的做法 {#discouraged-patterns}

#### 用于模拟远程环境的配置 {#configurations-to-model-remote-environments}

许多组织使用构建配置来模拟不同的远程环境（例如 `Debug-Production` 或 `Release-Canary`），但这种做法存在一些缺点：

- **不一致性：** 如果整个依赖图中存在配置不一致的情况，构建系统可能会为某些构建目标使用错误的配置。
- **复杂性：** 项目最终可能会包含一长串本地配置和远程环境，难以理解和维护。

构建配置的设计初衷是体现不同的构建设置，项目通常只需要 `Debug` 和 `Release`。模拟不同环境的需求可以通过其他方式实现：

- **在 Debug 构建中：** 你可以在应用中包含所有在开发期间需要访问的配置（例如端点），并在运行时进行切换。切换可以通过 scheme 启动环境变量，或者通过应用内的 UI 来实现。
- **在 Release 构建中：** 对于 release 构建，你可以只包含该构建所绑定的配置，并使用编译器指令排除用于切换配置的运行时逻辑。

> [!NOTE]
> **非标准配置**
>
> 虽然 Tuist 支持非标准配置，并且与原生 Xcode 项目相比更易于管理，但如果整个依赖图中的配置不一致，你仍会收到警告。这有助于确保构建的可靠性并防止配置相关的问题。


## 生成的项目

### 可构建文件夹

Tuist 4.62.0 增加了对 **可构建文件夹** （Xcode 的同步组）的支持，这是 Xcode 16 引入的一项旨在减少合并冲突的功能。

虽然 Tuist 的通配符模式（例如 `Sources/**/*.swift`）已经消除了生成项目中的合并冲突，但可构建文件夹提供了额外的优势：

- **自动同步**: 你的项目结构与文件系统保持同步，添加或删除文件时无需重新生成
- **对 AI 友好的工作流**: 编码助手和智能体可以修改你的代码库，而不会触发项目重新生成
- **更简单的配置**: 定义文件夹路径，而不是管理显式的文件列表

我们建议采用可构建文件夹，而不是传统的 `Target.sources` 和 `Target.resources` 属性，以获得更流畅的开发体验。

::: code-group

```swift [With buildable folders]
let target: Target = .target(
  name: "App",
  destinations: .iOS,
  product: .app,
  bundleId: "dev.tuist.App",
  buildableFolders: ["App/Sources", "App/Resources"]
)
```

```swift [Without buildable folders]
let target: Target = .target(
  name: "App",
  destinations: .iOS,
  product: .app,
  bundleId: "dev.tuist.App",
  sources: ["App/Sources/**"],
  resources: ["App/Resources/**"]
)
```
<!-- -->
:::

### 依赖

#### 在 CI 上强制使用已解析的版本

在 CI 上安装 Swift Package Manager 依赖时，我们建议使用 `--force-resolved-versions` 标志以确保确定性构建：

```bash
tuist install --force-resolved-versions
```

此标志确保使用 `Package.resolved` 中固定的确切版本来解析依赖，从而消除依赖解析中非确定性引起的问题。这在 CI 上尤为重要，因为可重现的构建至关重要。

#### 在 GitHub Actions 上缓存依赖安装 {#dependency-cache-volumes}

对于生成的项目，使用 [tuist/install](https://github.com/tuist/install) 安装 `Package.resolved` 中锁定的依赖并在多次运行间进行缓存。它会在 Tuist Runners 上自动使用<.localized_link href="/guides/features/runners/cache-volumes">缓存卷</.localized_link>，在其他 Runner 上则使用 GitHub 缓存。

```yaml
name: Generate project
on:
  push:
    branches: [main]
  pull_request:

permissions:
  contents: read

jobs:
  generate:
    runs-on: tuist-macos
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v4
      - uses: tuist/install@v1
      - run: tuist generate --no-open
```

对于子目录中的项目，请传入相对于检出目录的路径：

```yaml
- uses: tuist/install@v1
  with:
    path: apps/ios
```

请参阅 [Action 参考](https://github.com/tuist/install#usage) 以获取更多选项。

### 智能体编码与 worktree {#agentic-coding-and-worktrees}

编码智能体与人类开发者越来越多地并行工作：开发者会保留一个 worktree 来审查功能，同时一个或多个智能体在相邻的 worktree 中迭代自己的分支。合理的项目配置能让这一流程顺畅得多。

#### 为智能体驱动的编辑使用可构建文件夹 {#worktrees-buildable-folders}

当智能体添加或删除文件时，任何依赖 `Project.swift` 中文件列表的内容都需要在再次构建项目前运行 `tuist generate`。 [可构建文件夹](#buildable-folders) 将这一职责下放给 Xcode 的同步组，这样文件树的修改就不再触发重新生成。

将其与 `generated-projects` <.localized_link href="/guides/features/agentic-coding/skills">技能</.localized_link>结合使用，它能教会 AI 代理 Tuist 项目的日常工作流。

#### 不要按 worktree 隔离缓存 {#worktrees-shared-cache}

Tuist 遵循 <.localized_link href="/cli/directories">XDG 基础目录规范</.localized_link>，因此默认情况下，同一台机器上的所有 worktree 共享 `~/.cache/tuist` 和 `~/.local/state/tuist`。这正是你想要的效果：在一个 worktree 中编译的辅助工具、在另一个 worktree 中下载的插件，以及由第三个 worktree 拉取的模块缓存二进制文件，均可重复使用。

跨 worktree 的并发 `tuist` 调用可以安全地并行运行。除非你确实需要隔离，否则请避免将 `TUIST_XDG_CACHE_HOME` 指向 worktree 本地路径；这样做会强制每个 worktree 重新预热辅助工具、插件和二进制文件。

#### 为每个 worktree 保留独立的 SwiftPM scratch 目录 {#worktrees-swiftpm-scratch}

Swift Package Manager 有自己的路径控制。`--scratch-path` 是可变的运行状态，默认为 `.build`，而 `--cache-path` 是共享的缓存目录。当多个 worktree 处于活动状态时，不应将这两个路径同等对待。

Tuist 默认的 `tuist install` 行为已将 SwiftPM scratch 保留在包目录下，因此每个 worktree 都有自己的 `.build`。请保持这种隔离。单一的共享 SwiftPM scratch 目录可能会混合来自不相关分支的检出、构建中间产物、插件、宏和锁文件。

如果通过 `tuist install -- ...` 或 `Tuist.swift` 中的 `installOptions` 传递 SwiftPM 参数，请在需要更快获取依赖时共享 `--cache-path`，但保持 `--scratch-path` 未设置或将其指向 worktree 本地目录：

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        installOptions: .options(
            passthroughSwiftPackageManagerArguments: [
                "--cache-path",
                "/Users/Shared/swiftpm/cache/xcode-16-macos",
            ]
        )
    )
)
```

如果缓存路径需要随 Xcode、Swift 工具链或平台变化，请使用包装脚本或 CI 环境变量。避免将共享的 `--scratch-path` 提交到代码仓库。

如果依赖状态仅在一个 worktree 中看起来已损坏，请删除该 worktree 的 `.build` 目录并再次运行 `tuist install`。如果跨 worktree 的共享 SwiftPM 缓存本身看起来有问题，请在重新安装依赖之前使用 `swift package purge-cache`。

#### 充分利用模块缓存 {#worktrees-module-cache}

<.localized_link href="/guides/features/cache/module-cache">模块缓存</.localized_link>让并行 worktree 变得切实可行。由于 Tuist 会为每个 target 计算确定性的<.localized_link href="/guides/features/projects/hashing">哈希值</.localized_link>，指向共享大部分提交历史的两个分支的两个 worktree 会命中相同的二进制文件。在 CI 中针对 `main` 分支的每次提交运行 `tuist cache`；在本地，每个 worktree 执行 `tuist generate` 时会尽可能从缓存中拉取数据，仅构建当前分支实际修改的部分。

如果 worktree 在你期望缓存命中时回退到源码构建，请遵循 <.localized_link href="/guides/features/projects/hashing#debugging">哈希调试步骤</.localized_link>；非确定性哈希（通常由项目中的绝对路径引起）是最常见的原因，并且在比较两个 worktree 时会非常明显。

#### 使用 Registry 加速 Swift Package 解析 {#worktrees-registry}

每个 worktree 都会独立解析 Swift 包。在具有大型依赖图的项目中，这会迅速累积耗时。切换到 <.localized_link href="/guides/features/package-registries/swift">Tuist Registry</.localized_link> 可以避免重新克隆 Git 历史，并将解析时间从几分钟缩短到几秒。

#### 让代理获取项目洞察 {#worktrees-mcp}

当构建和测试在多个工作树中运行时，代理最有用的能力就是分析 *哪些* 运行出现了回退，哪些测试不稳定，或者包体积发生了怎样的变化。Tuist 通过 <.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link> 和 <.localized_link href="/guides/features/agentic-coding/skills">Skills</.localized_link> 包。每个工作流选择其中一种并坚持使用；在同一任务中混合使用两者往往会导致代理行为不一致。

## 相关内容 {#related}

阅读 [Monzo 如何使用 Tuist 保持不断增长的模块化项目的一致性](https://tuist.dev/customers/monzo) ，了解该团队在大规模应用生成项目方面的经验。
