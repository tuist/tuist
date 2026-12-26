---
{
  "title": "使用 Xcode 包集成的生成项目",
  "titleTemplate": ":title · Swift · 包注册表 · 功能 · 指南 · Tuist",
  "description": "了解如何在带有 Xcode 包集成的生成 Xcode 项目中使用 Tuist Registry。"
}
---
# 使用 Xcode 包集成的生成项目 {#generated-project-with-xcode-based-integration}

如果你使用的是 <.localized_link href="/guides/features/projects/dependencies#xcodes-default-integration">Xcode 的默认集成</.localized_link> 方式将包与 Tuist 项目结合，在添加包时需要使用注册表标识符而不是 URL：
```swift
import ProjectDescription

let project = Project(
    name: "MyProject",
    packages: [
        // Source control resolution
        // .package(url: "https://github.com/pointfreeco/swift-composable-architecture", from: "1.0.0")
        // Registry resolution
        .package(id: "pointfreeco.swift-composable-architecture", from: "1.0.0")
    ],
    targets: [
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.App",
            dependencies: [
                .package(product: "ComposableArchitecture"),
            ]
        )
    ]
)
```

> [!TIP]
> 无需通过 Registry 标识符添加每个包。在项目生成后运行 `tuist registry setup` 还会配置 Xcode，使其能够解析通过 Registry 中的源代码管理 URL 声明的包，而仅启用 `registryEnabled` 无法实现此功能。请参阅<.localized_link href="/guides/features/package-registries/swift/xcode-project#resolving-source-control-packages">解析源代码管理包</.localized_link>.
