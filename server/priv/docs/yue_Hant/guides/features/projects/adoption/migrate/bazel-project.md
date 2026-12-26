---
{
  "title": "遷移 Bazel 專案",
  "titleTemplate": ":title · 遷移 · 採用 · 專案 · 功能 · 指南 · Tuist",
  "description": "了解如何將你嘅專案由 Bazel 遷移到 Tuist。"
}
---
# 遷移 Bazel 專案 {#migrate-a-bazel-project}

[Bazel](https://bazel.build) 係 Google 喺 2015 年開源嘅建構系統。佢係一個強大嘅工具，可以讓你快速可靠地建構同測試任何規模嘅軟件。一啲大型機構例如 [Spotify](https://engineering.atspotify.com/2023/10/switching-build-systems-seamlessly/), [Tinder](https://medium.com/tinder/bazel-hermetic-toolchain-and-tooling-migration-c244dc0d3ae)、或者 [Lyft](https://semaphoreci.com/blog/keith-smiley-bazel) 都有使用，不過引入同維護佢需要前期（例如學習呢項技術）同持續（例如緊貼 Xcode 更新）嘅投資。雖然對於將佢視為跨領域關注點嘅機構嚟講呢個做法行得通，但對於想專注產品開發嘅機構嚟講，未必係最適合。例如，我哋見過有機構嘅 iOS 平台團隊引入咗 Bazel，但喺主導呢項工作嘅工程師離職後就不得不放棄。Apple 對 Xcode 同建構系統之間緊密耦合嘅立場，亦係另一個令 Bazel 專案難以長期維護嘅因素。

> [!TIP]
> **Tuist 嘅獨特之處在於其巧妙設計**
>
> Tuist 唔係同 Xcode 同 Xcode 專案對抗，而係擁抱佢哋。佢使用相同嘅概念（例如 targets、schemes、build settings）、熟悉嘅語言（即 Swift），以及簡單愉快嘅體驗，令維護同擴展專案成為每個人嘅工作，而唔僅僅係 iOS 平台團隊嘅責任。


## 規則 {#rules}

Bazel 使用規則嚟定義如何建構同測試軟件。規則係用 [Starlark](https://github.com/bazelbuild/starlark)編寫嘅，呢係一種類似 Python 嘅語言。Tuist 使用 Swift 作為設定語言，為開發者提供使用 Xcode 自動完成、類型檢查同驗證功能嘅便利。例如，以下規則描述咗如何喺 Bazel 中建構 Swift 程式庫：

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

呢度有另一個例子，比較咗如何喺 Bazel 同 Tuist 中定義單元測試：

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


## Swift Package Manager 依賴項 {#swift-package-manager-dependencies}

喺 Bazel 中，你可以使用 [`rules_swift_package_manager`](https://github.com/cgrindel/rules_swift_package_manager) [Gazelle](https://github.com/bazelbuild/bazel-gazelle/blob/master/extend.md) 外掛程式嚟使用 Swift Packages 作為依賴項。呢個外掛程式需要一個 `Package.swift` 作為依賴項嘅單一真實來源。Tuist 嘅介面喺呢方面同 Bazel 類似。你可以使用 `tuist install` 指令嚟解析同拉取套件嘅依賴項。解析完成後，你就可以用 `tuist generate` 指令嚟生成專案。

```bash
tuist install # Fetch dependencies defined in Tuist/Package.swift
tuist generate # Generate an Xcode project
```

## 專案生成 {#project-generation}

社群提供咗一組規則， [rules_xcodeproj](https://github.com/MobileNativeFoundation/rules_xcodeproj)，用嚟根據 Bazel 宣告嘅專案生成 Xcode 專案。同 Bazel 唔同，Bazel 需要你喺 `BUILD` 檔案中加入一啲設定，而 Tuist 完全唔需要任何設定。你只需要喺專案嘅根目錄執行 `tuist generate`，Tuist 就會為你生成一個 Xcode 專案。
