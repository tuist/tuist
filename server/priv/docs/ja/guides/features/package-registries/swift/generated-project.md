---
{
  "title": "Xcodeパッケージ統合による生成プロジェクト",
  "titleTemplate": ":title · Swift · パッケージレジストリ · 機能 · ガイド · Tuist",
  "description": "Xcodeパッケージ統合を使用した生成プロジェクトでTuist Registryを利用する方法を説明します。"
}
---
# Xcodeパッケージ統合による生成プロジェクト {#generated-project-with-xcode-based-integration}

以下を使用している場合、 <.localized_link href="/guides/features/projects/dependencies#xcodes-default-integration">Xcodeのデフォルト統合</.localized_link> をTuist Projectsで使用している場合、パッケージを追加する際はURLの代わりにレジストリ識別子を使用する必要があります。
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
> すべてのパッケージをレジストリ識別子で追加する必要はありません。プロジェクト生成後に `tuist registry setup` を実行すると、レジストリのソースコントロール URL で宣言されたパッケージを Xcode が解決できるように設定されます。これは `registryEnabled` だけでは実現できません。<.localized_link href="/guides/features/package-registries/swift/xcode-project#resolving-source-control-packages">ソースコントロールパッケージの解決</.localized_link> を参照してください。.
