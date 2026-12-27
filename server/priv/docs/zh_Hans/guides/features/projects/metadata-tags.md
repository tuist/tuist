---
{
  "title": "元数据标签",
  "titleTemplate": ":title · 项目 · 功能 · 指南 · Tuist",
  "description": "了解如何使用目标元数据标签来组织并聚焦于项目的特定部分"
}
---
# 元数据标签 {#metadata-tags}

随着项目规模和复杂性的增加，同时处理整个代码库可能会变得低效。Tuist 提供 **元数据标签** 作为一种将目标组织为逻辑分组并在开发期间聚焦于项目特定部分的方法。

## 什么是元数据标签？ {#what-are-metadata-tags}

元数据标签是可以附加到项目目标上的字符串标签。它们作为标记，允许你：

- **对相关目标进行分组** - 为属于同一功能、团队或架构层的目标添加标签
- **聚焦工作区** - 生成仅包含带有特定标签的目标的项目
- **优化工作流** - 处理特定功能，而无需加载代码库中不相关的部分
- **选择保留为源的目标** - 选择在缓存时希望保留为源的目标组

标签使用目标上的 `metadata` 属性进行定义，并存储为字符串数组。

## 定义元数据标签 {#defining-metadata-tags}

你可以为项目清单中的任何目标添加标签：

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "Authentication",
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.authentication",
            sources: ["Sources/**"],
            metadata: .metadata(tags: ["feature:auth", "team:identity"])
        ),
        .target(
            name: "Payment",
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.payment",
            sources: ["Sources/**"],
            metadata: .metadata(tags: ["feature:payment", "team:commerce"])
        ),
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "com.example.app",
            sources: ["Sources/**"],
            dependencies: [
                .target(name: "Authentication"),
                .target(name: "Payment")
            ]
        )
    ]
)
```

## 聚焦于已标记的目标 {#focusing-on-tagged-targets}

为目标添加标签后，你可以使用 `tuist generate` 命令创建一个聚焦的项目，该项目仅包含特定目标：

### 按标签聚焦

使用 `tag:` 前缀生成包含匹配特定标签的所有目标的项目：

```bash
# Generate project with all authentication-related targets
tuist generate tag:feature:auth

# Generate project with all targets owned by the identity team
tuist generate tag:team:identity
```

### 按名称聚焦

你还可以按名称聚焦于特定目标：

```bash
# Generate project with the Authentication target
tuist generate Authentication
```

### 聚焦的工作原理

当你聚焦于目标时：

1. **包含的目标** - 匹配查询的目标将包含在生成的项目中
2. **依赖** - 聚焦目标的所有依赖项都会自动包含在内
3. **测试目标** - 包含聚焦目标的测试目标
4. **排除** - 所有其他目标都从工作区中排除

这意味着你将获得一个更小、更易于管理的工作区，其中仅包含开发功能所需的内容。

## 标签命名约定 {#tag-naming-conventions}

虽然你可以使用任何字符串作为标签，但遵循一致的命名约定有助于保持标签井然有序：

```swift
// Organize by feature
metadata: .metadata(tags: ["feature:authentication", "feature:payment"])

// Organize by team ownership
metadata: .metadata(tags: ["team:identity", "team:commerce"])

// Organize by architectural layer
metadata: .metadata(tags: ["layer:ui", "layer:business", "layer:data"])

// Organize by platform
metadata: .metadata(tags: ["platform:ios", "platform:macos"])

// Combine multiple dimensions
metadata: .metadata(tags: ["feature:auth", "team:identity", "layer:ui"])
```

使用 `feature:` 等前缀, `team:` 或 `layer:` 可以更轻松地理解每个标签的用途并避免命名冲突。

## 系统标签 {#system-tags}

Tuist 使用 `tuist:` 前缀表示系统管理的标签。这些标签由 Tuist 自动应用，可用于缓存配置文件中以定位特定类型的生成内容。

### 可用的系统标签

| 标签 | 描述 |
| --- | --- |
| `tuist:synthesized` | 应用于 Tuist 为静态库和静态框架中的资源处理而创建的合成 bundle target。出于历史原因，这些 bundle 用于提供资源访问 API。 |

### 在缓存配置文件中使用系统标签

你可以在缓存配置文件中使用系统标签来包含或排除合成的 target：

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        cacheOptions: .options(
            profiles: .profiles(
                [
                    "development": .profile(
                        .onlyExternal,
                        and: ["tag:tuist:synthesized"]  // Also cache synthesized bundles
                    )
                ],
                default: .onlyExternal
            )
        )
    )
)
```

> [!提示]
> **合成的 bundle 继承父级标签**
>
> 合成的 bundle target 除了接收 `tuist:synthesized` 标签外，还会继承其父级 target 的所有标签。这意味着，如果你为静态库添加了 `feature:auth` 标签，其合成的资源 bundle 将同时拥有 `feature:auth` 和 `tuist:synthesized` 标签。


## 在项目描述辅助工具中使用标签 {#using-tags-with-helpers}

你可以利用<.localized_link href="/guides/features/projects/code-sharing">项目描述辅助工具</.localized_link>来标准化整个项目中应用标签的方式：

```swift
// Tuist/ProjectDescriptionHelpers/Project+Templates.swift
import ProjectDescription

extension Target {
    public static func feature(
        name: String,
        team: String,
        dependencies: [TargetDependency] = []
    ) -> Target {
        .target(
            name: name,
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.\(name.lowercased())",
            sources: ["Sources/**"],
            dependencies: dependencies,
            metadata: .metadata(tags: [
                "feature:\(name.lowercased())",
                "team:\(team.lowercased())"
            ])
        )
    }
}
```

然后在 manifest 中使用它：

```swift
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project(
    name: "Features",
    targets: [
        .feature(name: "Authentication", team: "Identity"),
        .feature(name: "Payment", team: "Commerce"),
    ]
)
```

## 使用元数据标签的优势 {#benefits}

### 改善开发体验

通过专注于项目的特定部分，你可以：

- **减小 Xcode 项目大小** - 使用更小的项目，打开和导航速度更快
- **加快构建速度** - 仅构建当前工作所需的内容
- **提升专注度** - 避免无关代码的干扰
- **优化索引** - Xcode 索引的代码更少，使自动补全更快

### 更好的项目组织

标签提供了一种灵活的方式来组织代码库：

- **多维度** - 按功能、团队、层级、平台或任何其他维度为 target 添加标签
- **无需更改结构** - 在不更改目录布局的情况下添加组织结构
- **横切关注点** - 单个 target 可以属于多个逻辑组

### 与缓存集成

元数据标签与<.localized_link href="/guides/features/cache">Tuist 的缓存功能</.localized_link>无缝集成:

```bash
# Cache all targets
tuist cache

# Focus on targets with a specific tag and use cached dependencies
tuist generate tag:feature:payment
```

## 最佳实践 {#best-practices}

1. **从简单开始** - 从单一的标签维度（例如功能）开始，并根据需要进行扩展
2. **保持一致** - 在所有 manifest 中使用相同的命名约定
3. **记录你的标签** - 在项目文档中维护可用标签及其含义的列表
4. **使用辅助函数** - 利用项目描述辅助函数统一标签应用
5. **定期审查** - 随着项目演进，审查并更新标签策略

## 相关功能 {#related-features}

- <.localized_link href="/guides/features/projects/code-sharing">代码共享</.localized_link> - 使用项目描述辅助函数统一标签用法
- <.localized_link href="/guides/features/cache">缓存</.localized_link> - 结合标签与缓存以优化构建性能
- <.localized_link href="/guides/features/selective-testing">选择性测试</.localized_link> - 仅对发生更改的 target 运行测试
