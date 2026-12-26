---
{
  "title": "建立生成的專案",
  "titleTemplate": ":title · Xcode · 教學 · Tuist",
  "description": "學習如何建立你的第一個 Tuist 生成的 Xcode 專案並為其新增相依性"
}
---
# 建立生成的專案 {#create-a-generated-project}

在空目錄或現有專案的目錄中執行 `tuist init`：

::: code-group

```bash [Mise]
mise x tuist@latest -- tuist init
```

```bash [Global Tuist (Homebrew)]
tuist init
```
<!-- -->
:::

該命令將引導你完成<.localized_link href="/guides/features/projects">建立生成的專案</.localized_link>或整合現有 Xcode 專案或工作區的步驟。它能協助你將設定連線到遠端伺服器，讓你使用<.localized_link href="/guides/features/selective-testing">選擇性測試</.localized_link>, <.localized_link href="/guides/features/previews">Previews</.localized_link>以及<.localized_link href="/guides/features/package-registries/swift">Registry</.localized_link>.

> [!NOTE]
> **遷移現有專案**
>
> 如果你想將現有專案遷移至生成的專案以改善開發者體驗並利用我們的<.localized_link href="/guides/features/cache">快取</.localized_link>功能，請參閱我們的<.localized_link href="/guides/features/projects/adoption/migrate/xcode-project">遷移指南</.localized_link>.


## 新增相依性 {#add-dependencies}

專案通常會相依於第三方函式庫以提供額外功能。為此，請執行以下命令以獲得編輯專案的最佳體驗：

```bash
tuist edit
```

將開啟一個包含你專案檔案的 Xcode 專案。編輯 `Tuist/Package.swift` 並新增 Kingfisher：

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

接著編輯專案中的應用程式 target，將 `Kingfisher` 宣告為相依性：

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

然後執行 `tuist install` 以使用 [Swift Package Manager](https://www.swift.org/documentation/package-manager/).

> [!NOTE]
> **SwiftPM 作為相依性解析器**
>
> Tuist 建議的相依性處理方法僅使用 Swift Package Manager (SPM) 來解析相依性。接著，Tuist 會將它們轉換為 Xcode 專案和 targets，以實現最大的可設定性和控制力。


## 視覺化專案 {#visualize-the-project}

你可以透過執行以下命令來視覺化專案結構：

```bash
tuist graph
```

該命令將輸出並在專案目錄中開啟一個 `graph.png` 檔案：

![專案圖表](/images/guides/quick-start/graph.png)

## 使用相依性 {#use-the-dependency}

執行 `tuist generate` 在 Xcode 中開啟專案，並對 `ContentView.swift` 檔案進行以下變更：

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

從 Xcode 執行應用程式，你應該會看到從 URL 載入的圖片。
