---
{
  "title": "生成されたプロジェクトを作成する",
  "titleTemplate": ":title · Xcode · チュートリアル · Tuist",
  "description": "最初の Tuist で生成された Xcode プロジェクトを作成し、依存関係を追加する方法を学びます"
}
---
# 生成されたプロジェクトを作成する {#create-a-generated-project}

空のディレクトリまたは既存のプロジェクトのディレクトリで `tuist init` を実行します。

::: code-group

```bash [Mise]
mise x tuist@latest -- tuist init
```

```bash [Global Tuist (Homebrew)]
tuist init
```
<!-- -->
:::

このコマンドは、<.localized_link href="/guides/features/projects">生成されたプロジェクトを作成する</.localized_link>か、既存の Xcode プロジェクトまたはワークスペースを統合するための手順を案内します。セットアップをリモートサーバーに接続し、<.localized_link href="/guides/features/selective-testing">選択的テスト</.localized_link>, 、<.localized_link href="/guides/features/previews">Previews</.localized_link>、および<.localized_link href="/guides/features/package-registries/swift">Registry</.localized_link>などの機能へのアクセスを可能にします。.

> [!NOTE]
> **既存のプロジェクトを移行する**
>
> 開発者体験を向上させ、<.localized_link href="/guides/features/cache">キャッシュ</.localized_link>を活用するために、既存のプロジェクトを生成されたプロジェクトに移行したい場合は、<.localized_link href="/guides/features/projects/adoption/migrate/xcode-project">移行ガイド</.localized_link>を確認してください。.


## 依存関係を追加する {#add-dependencies}

プロジェクトで追加機能を提供するためにサードパーティライブラリに依存することはよくあります。そのためには、プロジェクトを最適に編集するために、以下のコマンドを実行します。

```bash
tuist edit
```

プロジェクトファイルを含む Xcode プロジェクトが開きます。`Tuist/Package.swift` を編集し、Kingfisher を追加します。

```swift
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        // Customize the product types for specific package product
        // Default is .staticFramework
        // productTypes: ["Alamofire": .framework,]
        productTypes: [:]
    )
#endif

let package = Package(
    name: "MyApp",
    dependencies: [
        // Add your own dependencies here:
        // .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
        // You can read more about dependencies here: https://tuist.dev/en/docs/guides/features/projects/dependencies
        .package(url: "https://github.com/onevcat/Kingfisher", .upToNextMajor(from: "7.12.0"))
    ]
)
```

次に、プロジェクト内のアプリケーションターゲットを編集し、`Kingfisher` を依存関係として宣言します。

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "MyApp",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.MyApp",
            infoPlist: .extendingDefault(
                with: [
                    "UILaunchStoryboardName": "LaunchScreen.storyboard",
                ]
            ),
            buildableFolders: [
                "MyApp/Sources",
                "MyApp/Resources",
            ],
            dependencies: [
                .external(name: "Kingfisher")
            ]
        ),
        .target(
            name: "MyAppTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.MyAppTests",
            infoPlist: .default,
            sources: ["MyApp/Tests/**"],
            resources: [],
            dependencies: [.target(name: "MyApp")]
        ),
    ]
)
```

次に、`tuist install` を実行して、 [Swift Package Manager を使用して依存関係を解決し、取得します。](https://www.swift.org/documentation/package-manager/).

> [!NOTE]
> **依存関係リゾルバーとしての SwiftPM**
>
> Tuist が推奨する依存関係のアプローチでは、Swift Package Manager (SPM) を依存関係の解決のみに使用します。その後、Tuist がそれらを Xcode プロジェクトおよびターゲットに変換し、最大限の設定可能性と制御を実現します。


## プロジェクトを可視化する {#visualize-the-project}

以下のコマンドを実行して、プロジェクト構造を可視化できます。

```bash
tuist graph
```

このコマンドは、プロジェクトのディレクトリに `graph.png` ファイルを出力し、開きます。

![プロジェクトグラフ](/images/guides/quick-start/graph.png)

## 依存関係を使用する {#use-the-dependency}

`tuist generate` を実行して Xcode でプロジェクトを開き、`ContentView.swift` ファイルに以下の変更を加えます。

```swift
import SwiftUI
import Kingfisher

public struct ContentView: View {
    public init() {}

    public var body: some View {
        KFImage(URL(string: "https://tuist.dev/images/tuist_logo_32x32@2x.png")!)
    }
}


struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
```

Xcode からアプリを実行すると、URL から読み込まれた画像が表示されるはずです。
