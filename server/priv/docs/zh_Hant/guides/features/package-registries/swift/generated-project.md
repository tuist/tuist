---
{
  "title": "搭配 Xcode 套件整合的生成專案",
  "titleTemplate": ":title · Swift · Package Registries · Features · Guides · Tuist",
  "description": "了解如何在搭配 Xcode 套件整合的生成專案中使用 Tuist Registry。"
}
---
# 搭配 Xcode 套件整合的生成專案 {#generated-project-with-xcode-based-integration}

若你使用的是 <.localized_link href="/guides/features/projects/dependencies#xcodes-default-integration">Xcode 的預設整合</.localized_link> 方式來處理 Tuist 專案的套件，在新增套件時需使用 Registry 識別碼而非 URL：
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
> 不必使用 Registry 識別碼來新增每個套件。在專案產生後執行 `tuist registry setup`，同時也會設定 Xcode 解析透過 Registry 之原始碼控制 URL 宣告的套件，而 `registryEnabled` 本身無法做到這點。請參閱<.localized_link href="/guides/features/package-registries/swift/xcode-project#resolving-source-control-packages">解析原始碼控制套件</.localized_link>。.
