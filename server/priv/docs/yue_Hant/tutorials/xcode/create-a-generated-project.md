---
{
  "title": "建立生成嘅專案",
  "titleTemplate": ":title · Xcode · Tutorials · Tuist",
  "description": "學習如何建立你第一個由 Tuist 生成嘅 Xcode 專案，並為佢加入依賴項"
}
---
# 建立生成嘅專案 {#create-a-generated-project}

喺空目錄或現有專案嘅目錄入面執行 `tuist init`：

::: code-group

```bash [Mise]
mise x tuist@latest -- tuist init
```

```bash [Global Tuist (Homebrew)]
tuist init
```
<!-- -->
:::

呢個指令會引導你完成<.localized_link href="/guides/features/projects">建立生成專案</.localized_link>或整合現有 Xcode 專案或 workspace 嘅步驟。佢會幫你將設定連接至遠端伺服器，令你可以使用<.localized_link href="/guides/features/selective-testing">選擇性測試</.localized_link>等功能, <.localized_link href="/guides/features/previews">預覽</.localized_link>同<.localized_link href="/guides/features/package-registries/swift">Registry</.localized_link>.

> [!NOTE]
> **遷移現有專案**
>
> 如果你想將現有專案遷移至生成專案，以改善開發者體驗並利用我哋嘅<.localized_link href="/guides/features/cache">快取</.localized_link>功能，請查閱我哋嘅<.localized_link href="/guides/features/projects/adoption/migrate/xcode-project">遷移指南</.localized_link>.


## 加入依賴項 {#add-dependencies}

專案通常會依賴第三方程式庫嚟提供額外功能。要咁做，請執行以下指令，以獲得編輯專案嘅最佳體驗：

```bash
tuist edit
```

Xcode 會開啟一個包含你專案檔案嘅專案。編輯 `Tuist/Package.swift` 並加入 Kingfisher：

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

然後編輯專案入面嘅 application target，將 `Kingfisher` 宣告為依賴項：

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

然後執行 `tuist install` 嚟解析並拉取依賴項，使用 [Swift Package Manager](https://www.swift.org/documentation/package-manager/).

> [!NOTE]
> **將 SwiftPM 作為依賴項解析器**
>
> Tuist 建議嘅依賴項處理方法係只使用 Swift Package Manager (SPM) 嚟解析依賴項。然後 Tuist 會將佢哋轉換為 Xcode 專案同 target，以獲得最大嘅可設定性同控制權。


## 將專案視覺化 {#visualize-the-project}

你可以透過執行以下指令嚟將專案結構視覺化：

```bash
tuist graph
```

該指令會輸出並喺專案目錄入面開啟一個 `graph.png` 檔案：

![專案關聯圖](/images/guides/quick-start/graph.png)

## 使用依賴項 {#use-the-dependency}

執行 `tuist generate` 喺 Xcode 入面開啟專案，並對 `ContentView.swift` 檔案作出以下修改：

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

喺 Xcode 入面執行應用程式，你應該會見到從 URL 載入嘅圖片。
