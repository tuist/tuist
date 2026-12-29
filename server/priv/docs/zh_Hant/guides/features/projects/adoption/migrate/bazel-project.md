---
{
  "title": "遷移 Bazel 專案",
  "titleTemplate": ":title · 遷移 · 採用 · 專案 · 功能 · 指南 · Tuist",
  "description": "了解如何將專案從 Bazel 遷移至 Tuist。"
}
---
# 遷移 Bazel 專案 {#migrate-a-bazel-project}

[Bazel](https://bazel.build) 是 Google 於 2015 年開源的建置系統。它是一個強大的工具，可讓你快速且可靠地建置和測試各種規模的軟體。一些大型組織如 [Spotify](https://engineering.atspotify.com/2023/10/switching-build-systems-seamlessly/), [Tinder](https://medium.com/tinder/bazel-hermetic-toolchain-and-tooling-migration-c244dc0d3ae) 或  [Lyft](https://semaphoreci.com/blog/keith-smiley-bazel) 使用它，然而引入和維護它需要前期（即學習該技術）和持續的投資（即跟上 Xcode 更新）。雖然這對一些將其視為跨領域關注點的組織有效，但對於其他希望專注於產品開發的組織來說，這可能不是最佳選擇。例如，我們曾見過一些組織的 iOS 平台團隊引入了 Bazel，但在主導該工作的工程師離開公司後不得不放棄它。Apple 對 Xcode 與建置系統之間緊密耦合的立場，是另一個使長期維護 Bazel 專案變得困難的因素。

> [!提示]
> **Tuist 的獨特性在於其精巧設計**
>
> Tuist 不是與 Xcode 和 Xcode 專案對抗，而是擁抱它們。它使用相同的概念（例如 target、scheme、建置設定）、熟悉的語言（即 Swift），以及簡單愉快的體驗，讓維護和擴展專案成為每個人的工作，而不僅僅是 iOS 平台團隊的責任。


## 規則 {#rules}

Bazel 使用規則來定義如何建置和測試軟體。這些規則使用 [Starlark](https://github.com/bazelbuild/starlark)編寫，這是一種類似 Python 的語言。Tuist 使用 Swift 作為配置語言，為開發者提供使用 Xcode 自動完成、型別檢查和驗證功能的便利。例如，以下規則描述了如何在 Bazel 中建置 Swift 函式庫：

::: code-group
```txt [BUILD (Bazel)]
swift_library(
    name = "MyLibrary.library",
    srcs = glob(["**/*.swift"]),
    module_name = "MyLibrary"
)
```

```swift [Project.swift (Tuist)]
let project = Project(
    // ...
    targets: [
        .target(
            name: "MyLibrary",
            destinations: .iOS,
            product: .staticLibrary,
            bundleId: "dev.tuist.MyLibrary",
            sources: ["**/*.swift"]
        )
    ]
)
```
<!-- -->
:::

這裡有另一個範例，比較如何在 Bazel 和 Tuist 中定義單元測試：

::: code-group
```txt [BUILD (Bazel)]
ios_unit_test(
    name = "MyLibraryTests",
    bundle_id = "dev.tuist.MyLibraryTests",
    minimum_os_version = "16.0",
    test_host = "//MyApp:MyLibrary",
    deps = [":MyLibraryTests.library"],
)

```
```swift [Project.swift (Tuist)]
let project = Project(
    // ...
    targets: [
        .target(
            name: "MyLibraryTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.MyLibraryTests",
            sources: "Tests/MyLibraryTests/**",
            dependencies: [
                .target(name: "MyLibrary"),
            ]
        )
    ]
)
```
<!-- -->
:::


## Swift Package Manager 相依性 {#swift-package-manager-dependencies}

在 Bazel 中，你可以使用 [`rules_swift_package_manager`](https://github.com/cgrindel/rules_swift_package_manager) [Gazelle](https://github.com/bazelbuild/bazel-gazelle/blob/master/extend.md) 外掛程式來使用 Swift Packages 作為相依性。該外掛程式需要 `Package.swift` 作為相依性的真實來源。在這方面，Tuist 的介面與 Bazel 類似。你可以使用 `tuist install` 指令來解析並拉取套件相依性。解析完成後，你可以使用 `tuist generate` 指令來生成專案。

```bash
tuist install # Fetch dependencies defined in Tuist/Package.swift
tuist generate # Generate an Xcode project
```

## 專案生成 {#project-generation}

社群提供了一組規則， [rules_xcodeproj](https://github.com/MobileNativeFoundation/rules_xcodeproj)，用於從 Bazel 宣告的專案生成 Xcode 專案。與 Bazel 不同，在 Bazel 中你需要在 `BUILD` 檔案中添加一些配置，而 Tuist 完全不需要任何配置。你可以在專案的根目錄執行 `tuist generate`，Tuist 會為你生成一個 Xcode 專案。
