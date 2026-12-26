---
{
  "title": "使用 Xcode 套件整合嘅生成專案",
  "titleTemplate": ":title · Swift · Package Registries · Features · Guides · Tuist",
  "description": "了解如何喺使用 Xcode 套件整合嘅生成 Xcode 專案入面使用 Tuist Registry。"
}
---
# 使用 Xcode 套件整合嘅生成專案 {#generated-project-with-xcode-based-integration}

如果你用緊 <.localized_link href="/guides/features/projects/dependencies#xcodes-default-integration">Xcode 預設嘅整合方式</.localized_link> 嚟處理 Tuist Projects 嘅套件，加入套件時需要使用 Registry 識別碼而唔係 URL：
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

> [提示]
> 你唔需要逐一使用 registry identifier 加入套件。喺專案生成後執行 `tuist registry setup`，亦會設定 Xcode 解析透過 registry source control URL 宣告嘅套件，而單靠 `registryEnabled` 係做唔到嘅。請參閱<.localized_link href="/guides/features/package-registries/swift/xcode-project#resolving-source-control-packages">解析 source control 套件</.localized_link>。.
