---
{
  "title": "遷移 Xcode 專案",
  "titleTemplate": ":title · 遷移 · 採用 · 專案 · 功能 · 指南 · Tuist",
  "description": "了解如何將 Xcode 專案遷移到 Tuist 專案。"
}
---
# 遷移 Xcode 專案 {#migrate-an-xcode-project}

除非你 <.localized_link href="/guides/features/projects/adoption/new-project">使用 Tuist 建立新專案</.localized_link>，喺呢種情況下所有嘢都會自動設定好，否則你需要使用 Tuist 嘅基本元件嚟定義你嘅 Xcode 專案。呢個過程有幾繁瑣，取決於你嘅專案有幾複雜。

你可能都知道，Xcode 專案隨住時間推移會變得混亂同複雜：例如群組同目錄結構唔匹配、檔案喺唔同 target 之間共用，或者檔案引用指向唔存在嘅檔案（只係舉幾個例子）。呢啲累積返嚟嘅複雜度，令我哋好難提供一個可靠嘅指令嚟遷移專案。

而且，手動遷移係一個清理同簡化專案嘅好機會。唔單止專案入面嘅開發者會多謝你，Xcode 處理同索引佢哋嘅速度都會更快。一旦你全面採用 Tuist，佢會確保專案定義一致，並且保持簡單。

為咗減輕呢項工作嘅負擔，我哋根據用戶收到嘅反饋，提供咗一啲指引。

## 建立專案骨架 {#create-project-scaffold}

首先，使用以下 Tuist 檔案為你嘅專案建立骨架：

::: code-group

```js [Tuist.swift]
import ProjectDescription

let tuist = Tuist()
```

```js [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyApp-Tuist",
    targets: [
        /** Targets will go here **/
    ]
)
```

```js [Tuist/Package.swift]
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
    ]
)
```
<!-- -->
:::

`Project.swift` 係你用嚟定義專案嘅 manifest 檔案，而 `Package.swift` 係你用嚟定義依賴嘅 manifest 檔案。`Tuist.swift` 檔案則係你用嚟為專案定義專案範圍內嘅 Tuist 設定。

> [!TIP]
> **專案名稱加上 -Tuist 後綴**
>
> 為咗避免同現有嘅 Xcode 專案衝突，我哋建議喺專案名稱加上 `-Tuist` 後綴。當你完全將專案遷移到 Tuist 之後，就可以移除佢。


## 喺 CI 中 build 同測試 Tuist 專案 {#build-and-test-the-tuist-project-in-ci}

為咗確保每次更改嘅遷移都有效，我哋建議擴展你嘅持續整合，嚟 build 同測試 Tuist 從你嘅 manifest 檔案生成嘅專案：

```bash
tuist install
tuist generate
xcodebuild build {xcodebuild flags} # or tuist test
```

## 將專案 build settings 提取到 `.xcconfig` 檔案 {#extract-the-project-build-settings-into-xcconfig-files}

將專案嘅 build settings 提取到 `.xcconfig` 檔案，令專案更精簡同易於遷移。你可以使用以下指令將專案嘅 build settings 提取到 `.xcconfig` 檔案：


```bash
mkdir -p xcconfigs/
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -x xcconfigs/MyApp-Project.xcconfig
```

然後更新你嘅 `Project.swift` 檔案，指向你啱啱建立嘅 `.xcconfig` 檔案：

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    settings: .settings(configurations: [
        .debug(name: "Debug", xcconfig: "./xcconfigs/MyApp-Project.xcconfig"),
        .release(name: "Release", xcconfig: "./xcconfigs/MyApp-Project.xcconfig"),
    ]),
    targets: [
        /** Targets will go here **/
    ]
)
```

然後擴展你嘅持續整合 pipeline，執行以下指令以確保對 build settings 嘅更改直接套用喺 `.xcconfig` 檔案：

```bash
tuist migration check-empty-settings -p Project.xcodeproj
```

## 提取 package dependencies {#extract-package-dependencies}

將你專案嘅所有 dependencies 提取到 `Tuist/Package.swift` 檔案：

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

> [!TIP]
> **Product types**
>
> 你可以透過將特定 package 加入到 `PackageSettings` struct 嘅 `productTypes` dictionary 嚟覆蓋佢嘅 product type。預設情況下，Tuist 會假設所有 packages 都係 static frameworks。


## 決定遷移順序 {#determine-the-migration-order}

我哋建議由最多依賴嘅 target 開始遷移，一直到最少依賴嘅。你可以使用以下指令列出專案嘅 targets，並按 dependencies 數量排序：

```bash
tuist migration list-targets -p Project.xcodeproj
```

從列表頂部開始遷移 targets，因為佢哋係最多被依賴嘅。


## 遷移 targets {#migrate-targets}

逐個遷移 targets。我哋建議為每個 target 建立一個 pull request，以確保更改喺合併前經過審查同測試。

### 將 target build settings 提取到 `.xcconfig` 檔案 {#extract-the-target-build-settings-into-xcconfig-files}

同處理專案 build settings 一樣，將 target build settings 提取到 `.xcconfig` 檔案，令 target 更精簡同易於遷移。你可以使用以下指令將 target 嘅 build settings 提取到 `.xcconfig` 檔案：

```bash
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -t TargetX -x xcconfigs/TargetX.xcconfig
```

### 喺 `Project.swift` 檔案入面定義 target {#define-the-target-in-the-projectswift-file}

喺 `Project.targets` 入面定義 target:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    settings: .settings(configurations: [
        .debug(name: "Debug", xcconfig: "./xcconfigs/Project.xcconfig"),
        .release(name: "Release", xcconfig: "./xcconfigs/Project.xcconfig"),
    ]),
    targets: [
        .target(
            name: "TargetX",
            destinations: .iOS,
            product: .framework, // or .staticFramework, .staticLibrary...
            bundleId: "dev.tuist.targetX",
            sources: ["Sources/TargetX/**"],
            dependencies: [
                /** Dependencies go here **/
                /** .external(name: "Kingfisher") **/
                /** .target(name: "OtherProjectTarget") **/
            ],
            settings: .settings(configurations: [
                .debug(name: "Debug", xcconfig: "./xcconfigs/TargetX.xcconfig"),
                .release(name: "Release", xcconfig: "./xcconfigs/TargetX.xcconfig"),
            ])
        ),
    ]
)
```

> [!NOTE]
> **測試 targets**
>
> 如果 target 有相關聯嘅測試 target，你都應該喺 `Project.swift` 檔案入面定義佢，重複同樣嘅步驟。


### 驗證 target 遷移 {#validate-the-target-migration}

執行 `tuist generate` 然後執行 `xcodebuild build` 以確保專案能夠成功 build，再執行 `tuist test` 以確保測試通過。此外，你可以使用 [xcdiff](https://github.com/bloomberg/xcdiff) 用嚟比較生成嘅 Xcode 專案同現有嘅專案，確保改動正確無誤。

### 重複 {#repeat}

重複呢個步驟直到所有 target 完全遷移完畢。完成之後，我哋建議你更新 CI 同 CD pipeline，使用 `tuist generate` 接著 `xcodebuild build` 同 `tuist test` 嚟建構同測試專案。.

## 疑難排解 {#troubleshooting}

### 因缺少檔案導致編譯錯誤 {#compilation-errors-due-to-missing-files}

如果同你 Xcode 專案 target 相關嘅檔案，唔係全部包喺代表該 target 嘅檔案系統目錄入面，你可能會遇到專案無法編譯嘅情況。請確保用 Tuist 生成專案後嘅檔案清單，同 Xcode 專案入面嘅檔案清單一致，並趁呢個機會將檔案結構同 target 結構對齊。
