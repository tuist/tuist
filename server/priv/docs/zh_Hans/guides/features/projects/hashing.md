---
{
  "title": "哈希",
  "titleTemplate": ":title · 项目 · 功能 · 指南 · Tuist",
  "description": "了解 Tuist 的哈希机制如何为二进制缓存和选择性测试提供支持。"
}
---
# 哈希 {#hashing}

诸如 <.localized_link href="/guides/features/cache">缓存</.localized_link> 或选择性测试执行等功能，需要一种方法来确定目标是否已更改。Tuist 会计算依赖图中每个目标的哈希值，以判断目标是否发生变化。该哈希值基于以下属性计算：

- 目标的属性（例如名称、平台、产品等）
- 目标的文件
- 目标依赖项的哈希值

## 缓存属性 {#cache-attributes}

此外，在计算 <.localized_link href="/guides/features/cache">缓存</.localized_link>的哈希值时，我们还会对以下属性进行哈希计算。

### Swift 版本 {#swift-version}

我们会对运行命令 `/usr/bin/xcrun swift --version` 获取的 Swift 版本进行哈希计算，以防止目标与二进制文件之间的 Swift 版本不匹配而导致编译错误。

> [!NOTE]
> **模块稳定性**
>
> 早期版本的二进制缓存依赖 `BUILD_LIBRARY_FOR_DISTRIBUTION` 构建设置来启用 [模块稳定性](https://www.swift.org/blog/library-evolution#enabling-library-evolution-support) 并支持使用任意编译器版本的二进制文件。然而，这会在包含不支持模块稳定性的目标的项目中引发编译问题。生成的二进制文件与用于编译它们的 Swift 版本绑定，且 Swift 版本必须与用于编译项目的版本一致。


### 配置 {#configuration}

在计算缓存哈希值时，Tuist 会将每个项目和目标的设置限定在已解析的构建配置范围内。即通过 `--configuration` 指定的配置，否则为项目的 `defaultConfiguration`，再否则为第一个 debug 配置。Tuist 会将该配置的名称、变体、构建设置和配置文件内容，以及适用于它的共享基础设置一起进行哈希计算。添加、删除或更改其他配置不会影响已解析配置的缓存哈希值。由于只有已解析的配置才重要，因此使用显式 `--configuration` 填充的缓存可被解析为相同配置且未传递该标志的命令读取。

## 调试 {#debugging}

如果在跨环境或多次调用中使用缓存时观察到非确定性行为，这可能与跨环境的差异或哈希逻辑中的 bug 有关。我们建议按照以下步骤调试该问题：

1. 运行 `tuist hash cache` 或 `tuist hash selective-testing`（分别为<.localized_link href="/guides/features/cache">二进制缓存</.localized_link>或<.localized_link href="/guides/features/selective-testing">选择性测试</.localized_link>生成哈希值），复制生成的哈希值，重命名项目目录，然后再次运行该命令。两次生成的哈希值应当一致。
2. 如果哈希值不匹配，说明生成的项目可能依赖于环境。请在两种情况下分别运行 `tuist graph --format json` 并比较生成的图。或者，生成项目并使用诸如 之类的差异工具比较其 `project.pbxproj` 文件 [Diffchecker](https://www.diffchecker.com).
3. 如果哈希值相同，但在不同环境（例如 CI 和本地）下却不同，请确保相同的 [配置](#configuration) 和 [Swift 版本](#swift-version) 。Swift 版本与 Xcode 版本绑定，因此请确认 Xcode 版本一致。

如果哈希值仍然具有非确定性，请联系我们，我们可以协助调试。


> [!NOTE]
> **计划改进调试体验**
>
> 改进调试体验已列入我们的路线图。缺乏理解差异上下文的 print-hashes 命令将被一个更用户友好的命令取代，该命令使用树状结构来显示哈希值之间的差异。
