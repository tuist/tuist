---
{
  "title": "遷移 Xcode 專案",
  "titleTemplate": ":title · 遷移 · 採用 · 專案 · 功能 · 指南 · Tuist",
  "description": "瞭解如何將 Xcode 專案遷移至 Tuist 專案。"
}
---
# 遷移 Xcode 專案 {#migrate-an-xcode-project}

除非你 <.localized_link href="/guides/features/projects/adoption/new-project">使用 Tuist 建立新專案</.localized_link>，這種情況下所有設定都會自動完成，否則你必須使用 Tuist 的基本元件來定義 Xcode 專案。這個過程有多繁瑣，取決於你的專案有多複雜。

你可能知道，Xcode 專案隨著時間推移可能會變得混亂且複雜：群組與目錄結構不符、檔案在多個 target 之間共用，或是檔案參照指向不存在的檔案（僅列舉幾項）。所有這些累積的複雜性，使我們難以提供一個能可靠遷移專案的指令。

此外，手動遷移是清理和簡化專案的絕佳練習。不僅專案中的開發人員會為此感謝你，Xcode 在處理和索引時也會更快。一旦你全面採用 Tuist，它將確保專案定義的一致性並保持簡潔。

為了簡化這項工作，我們根據收到的使用者回饋提供一些指南。

## 建立專案骨架 {#create-project-scaffold}

首先，使用以下 Tuist 檔案為你的專案建立骨架：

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

`Project.swift` 是你定義專案的 manifest 檔案，而 `Package.swift` 是你定義相依性的 manifest 檔案。`Tuist.swift` 檔案則是用來定義專案範圍的 Tuist 設定。

> [!TIP]
> **專案名稱加上 -Tuist 後綴**
>
> 為避免與現有的 Xcode 專案衝突，我們建議在專案名稱加上 `-Tuist` 後綴。當你將專案完全遷移至 Tuist 後，即可移除此後綴。


## 在 CI 中建置並測試 Tuist 專案 {#build-and-test-the-tuist-project-in-ci}

為確保每次變更的遷移都有效，我們建議擴充你的持續整合流程，以建置並測試 Tuist 從 manifest 檔案產生的專案：

```bash
tuist install
tuist generate
xcodebuild build {xcodebuild flags} # or tuist test
```

## 將專案建置設定擷取至 `.xcconfig` 檔案 {#extract-the-project-build-settings-into-xcconfig-files}

將專案的建置設定擷取至 `.xcconfig` 檔案，使專案更精簡且易於遷移。你可以使用以下指令將專案的建置設定擷取至 `.xcconfig` 檔案：


```bash
mkdir -p xcconfigs/
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -x xcconfigs/MyApp-Project.xcconfig
```

接著更新你的 `Project.swift` 檔案，使其指向你剛建立的 `.xcconfig` 檔案：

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

然後擴充你的持續整合管線，執行以下指令以確保建置設定的變更直接套用到 `.xcconfig` 檔案：

```bash
tuist migration check-empty-settings -p Project.xcodeproj
```

## 擷取套件相依性 {#extract-package-dependencies}

將專案的所有相依性擷取至 `Tuist/Package.swift` 檔案：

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
> **產品類型**
>
> 你可以透過將特定套件加入 `PackageSettings` 結構中的 `productTypes` 字典來覆寫其產品類型。預設情況下，Tuist 會假設所有套件都是靜態框架。


## 決定遷移順序 {#determine-the-migration-order}

我們建議從依賴度最高到最低的順序遷移 target。你可以使用以下指令列出專案的 target，並依相依性數量排序：

```bash
tuist migration list-targets -p Project.xcodeproj
```

從清單頂端開始遷移 target，因為它們是被依賴最多的。


## 遷移 target {#migrate-targets}

逐一遷移 target。我們建議為每個 target 建立一個 pull request，以確保在合併前進行審查和測試。

### 將 target 建置設定擷取至 `.xcconfig` 檔案 {#extract-the-target-build-settings-into-xcconfig-files}

就像處理專案建置設定一樣，將 target 建置設定擷取至 `.xcconfig` 檔案，使 target 更精簡且易於遷移。你可以使用以下指令將 target 的建置設定擷取至 `.xcconfig` 檔案：

```bash
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -t TargetX -x xcconfigs/TargetX.xcconfig
```

### 在 `Project.swift` 檔案中定義 target {#define-the-target-in-the-projectswift-file}

在 `Project.targets` 中定義 target:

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
> **測試 target**
>
> 如果 target 有相關的測試 target，你也應該在 `Project.swift` 檔案中定義它，並重複相同的步驟。


### 驗證 target 遷移 {#validate-the-target-migration}

執行 `tuist generate`，接著執行 `xcodebuild build` 以確保專案可以建置，並執行 `tuist test` 以確保測試通過。此外，你還可以使用 [xcdiff](https://github.com/bloomberg/xcdiff) 用來比較生成的 Xcode 專案與現有專案，以確保變更正確無誤。

### 重複 {#repeat}

重複此步驟，直到所有目標都完全遷移完畢。完成後，建議更新你的 CI 和 CD 管線，使用 `tuist generate` 接著執行 `xcodebuild build` 和 `tuist test` 來建置並測試專案。.

## 疑難排解 {#troubleshooting}

### 因缺少檔案而導致的編譯錯誤。 {#compilation-errors-due-to-missing-files}

如果與 Xcode 專案目標相關的檔案並未全部包含在代表該目標的檔案系統目錄中，可能會導致專案無法編譯。請確保使用 Tuist 生成專案後的檔案清單與 Xcode 專案中的檔案清單相符，並趁此機會將檔案結構與目標結構對齊。
