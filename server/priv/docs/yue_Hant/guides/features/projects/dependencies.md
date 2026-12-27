---
{
  "title": "依賴",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "了解如何喺你嘅 Tuist 專案中宣告依賴。"
}
---
# 依賴 {#dependencies}

當專案規模擴大，通常會將佢拆分成多個 target 嚟共享程式碼、劃分邊界同埋縮短建構時間。
多個 target 意味著要定義佢哋之間嘅依賴，從而形成一個 **依賴圖**, 入面亦可能包含外部依賴。

## XcodeProj 編碼化嘅圖 {#xcodeprojcodified-graphs}

由於 Xcode 同 XcodeProj 嘅設計，
維護依賴圖可能係一項繁瑣且容易出錯嘅工作。
以下係你可能會遇到嘅一啲問題例子：

- 由於 Xcode 嘅建構系統會將專案所有產出物輸出至 derived data 嘅同一個目錄，target 可能會匯入唔應該匯入嘅產出物。建構可能會喺 CI 環境失敗，因為 CI 更常進行乾淨建構，或者喺之後使用唔同設定時失敗。
- target 嘅傳遞動態依賴需要複製到 `LD_RUNPATH_SEARCH_PATHS` 建構設定包含嘅任何目錄中。如果冇咁做，target 就無法喺執行時搵到佢哋。當依賴圖細嘅時候，呢件事好容易理解同設定，但隨著依賴圖變大，就會變成一個問題。
- 當 target 連結靜態 [XCFramework](https://developer.apple.com/documentation/xcode/creating-a-multi-platform-binary-framework-bundle)時，target 需要額外嘅建構階段，等 Xcode 處理 bundle 並提取適合目前平台同架構嘅二進制檔。呢個建構階段唔會自動加入，好容易漏咗加。

以上只係幾個例子，但多年來我哋遇到過更多類似問題。
想像一下，如果你需要一個工程師團隊嚟維護依賴圖並確保其有效性。
或者更糟糕嘅係，
呢啲複雜嘅細節係喺建構時由一個你無法控制或自訂嘅閉源建構系統嚟解決。
聽落好熟悉？呢個就係 Apple 喺 Xcode 同 XcodeProj 採用嘅做法，亦係 Swift Package Manager 繼承落嚟嘅方式。

我哋深信依賴圖應該係 **明確** 同 **靜態** 嘅，因為只有咁先可以 **驗證** 同 **最佳化**.
使用 Tuist，你只需要專注描述邊個依賴邊個，其餘嘅交俾我哋處理。
複雜嘅細節同實作細節都會被抽象化處理。

喺以下章節，你會學習到如何喺專案中宣告依賴。

> [!TIP]
> **依賴圖驗證**
>
> Tuist 會喺產生專案時驗證依賴圖，確保冇循環依賴且所有依賴都有效。多得呢個機制，任何團隊都可以參與演進依賴圖，而唔使擔心破壞佢。


## 本地依賴 {#local-dependencies}

Target 可以依賴同一個或唔同專案中嘅其他 target，亦可以依賴二進制檔。
當實體化 `Target` 時，你可以傳入 `dependencies` 參數，並使用以下任何選項：

- `Target`：宣告與同一專案內 target 嘅依賴。
- `Project`：宣告與唔同專案內 target 嘅依賴。
- `Framework`：宣告與二進制 framework 嘅依賴。
- `Library`：宣告同二進制函式庫嘅依賴關係。
- `XCFramework`：宣告同二進制 XCFramework 嘅依賴關係。
- `SDK`：宣告同系統 SDK 嘅依賴關係。
- `XCTest`：宣告同 XCTest 嘅依賴關係。
- `Macro`：宣告同喺同一個專案入面定義嘅 Swift macro target 嘅依賴關係（請參閱 [使用外部 Swift Package 入面定義嘅 macro。](#swift-macros)).

> [!NOTE]
> **依賴條件**
>
> 每個依賴類型都接受一個 `condition` 選項，可以根據平台條件式連結依賴。預設情況下，它會為目標支援嘅所有平台連結依賴。


## 外部依賴 {#external-dependencies}

Tuist 亦允許你喺專案中宣告外部依賴。

### Swift Packages {#swift-packages}

Swift Packages 係我哋推薦喺專案中宣告依賴嘅方式。Tuist 使用 Swift Package Manager 嚟解析佢哋；想了解使用本地套件模組化同 Tuist 專案嘅比較，請參閱 [Swift Package Manager 對比 Tuist](https://tuist.dev/compare/swift-package-manager).
你可以使用 Xcode 嘅預設整合機制，或者使用 Tuist 基於 XcodeProj 嘅整合方式嚟整合佢哋。

#### Xcode 嘅預設整合 {#tuists-xcodeprojbased-integration}

Xcode 嘅預設整合雖然最方便，
但缺乏中大型專案所需嘅彈性同控制力。
為咗克服呢個問題，Tuist 提供咗基於 XcodeProj 嘅整合方式，允許你使用 XcodeProj 嘅目標嚟將 Swift Packages 整合到專案中。
正因如此，我哋唔單止可以畀你更多整合控制權，仲可以令佢兼容以下工作流程，例如 <.localized_link href="/guides/features/cache">快取</.localized_link> 同 <.localized_link href="/guides/features/selective-testing">選擇性測試執行</.localized_link>.

XcodeProj 嘅整合可能需要更多時間嚟支援新嘅 Swift Package 功能或處理更多套件設定。不過，Swift Packages 同 XcodeProj 目標之間嘅映射邏輯係開源嘅，社群可以參與貢獻。呢點同 Xcode 嘅預設整合相反，後者係閉源嘅並且由 Apple 維護。

要新增外部依賴，你必須喺 `Tuist/` 目錄下或專案根目錄建立一個 `Package.swift` 檔案。

::: code-group
```swift [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription
    import ProjectDescriptionHelpers

    let packageSettings = PackageSettings(
        productTypes: [
            "Alamofire": .framework, // default is .staticFramework
        ]
    )

#endif

let package = Package(
    name: "PackageName",
    dependencies: [
        .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
    ],
    targets: [
        .binaryTarget(
            name: "Sentry",
            url: "https://github.com/getsentry/sentry-cocoa/releases/download/8.40.1/Sentry.xcframework.zip",
            checksum: "db928e6fdc30de1aa97200576d86d467880df710cf5eeb76af23997968d7b2c7"
        ),
    ]
)
```
<!-- -->
:::

> [!TIP]
> **套件設定**
>
> 包喺編譯器指令入面嘅 `PackageSettings` 實例允許你設定套件嘅整合方式。例如，喺上面嘅例子中，佢用嚟覆蓋套件使用嘅預設產品類型。預設情況下，你應該唔需要用到佢。你亦可以用佢透過 `expectedSignatures` 嚟設定 SwiftPM 二進制目標嘅預期簽名.


### 二進制目標簽名

如果本地或遠端 Swift 套件公開咗一個二進制 XCFramework 目標，你可以使用 `PackageSettings.expectedSignatures` 嚟設定佢嘅預期簽名:

```swift
#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        expectedSignatures: [
            "SelfSignedXCFramework": .selfSigned(
                fingerprint: "EF61C3C0339FC84805357AFEC2E0BB0E6A0D5EE64165B333F934BF9E282785BC"
            ),
        ]
    )
#endif
```

> [!IMPORTANT] 自訂建置設定
> 如果你嘅專案使用自訂建置設定（標準 `Debug` 同 `Release` 以外嘅設定），你必須使用 `baseSettings` 喺 `PackageSettings` 中指定佢哋。外部依賴需要知道你嘅專案設定先至可以正確建置。例如：
>
> ```swift
> #if TUIST
>     import ProjectDescription
>
>     let packageSettings = PackageSettings(
>         productTypes: [:],
>         baseSettings: .settings(configurations: [
>             .debug(name: "Base"),
>             .release(name: "Production")
>         ])
>     )
> #endif
> ```
>
> 請參閱 [#8345](https://github.com/tuist/tuist/issues/8345) 以了解詳情。

`Package.swift` 檔案只係用嚟宣告外部依賴嘅介面，冇其他作用。呢個就係點解你唔需要喺套件入面定義任何目標或產品。一旦定義好依賴，你就可以執行以下指令嚟解析並將依賴拉入 `Tuist/Dependencies` 目錄：

```bash
tuist install
# Resolving and fetching dependencies.
# Installing Swift Package Manager dependencies.
```

正如你可能會留意到，我哋採用咗類似 [!WARNING](https://cocoapods.org)，其中依賴項解析係一個獨立嘅指令。呢個設計俾用戶可以控制何時解析同更新依賴項，並允許打開 Xcode 專案時直接準備好編譯。我哋認為，隨住專案規模擴大，Apple 同 Swift Package Manager 整合所提供嘅開發者體驗會逐漸變差。

然後你可以喺專案 target 入面，使用 `TargetDependency.external` 依賴類型嚟引用呢啲依賴項：

::: code-group
```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "App",
    organizationName: "tuist.io",
    targets: [
        .target(
            name: "App",
            destinations: [.iPhone],
            product: .app,
            bundleId: "dev.tuist.app",
            deploymentTargets: .iOS("13.0"),
            infoPlist: .default,
            sources: ["Targets/App/Sources/**"],
            dependencies: [
                .external(name: "Alamofire"),
            ]
        ),
    ]
)
```
<!-- -->
:::

> [!NOTE]
> **唔會為外部套件生成 scheme**
>
> 呢個 **scheme** 唔會為 Swift Package 專案自動生成，以保持 scheme 列表整潔。你可以透過 Xcode 嘅 UI 嚟建立佢哋。


#### 定義你自己嘅 macro {#xcodes-default-integration}

如果你想使用 Xcode 嘅預設整合機制，可以喺實例化專案時傳入 `packages` 列表：

```swift
let project = Project(name: "MyProject", packages: [
    .package(url: "https://github.com/krzyzanowskim/CryptoSwift", .exact("1.8.0"))
])
```

然後喺你嘅 target 入面引用佢哋：

```swift
let target: Target = .target(name: "MyTarget", destinations: .iOS, product: .framework, bundleId: "dev.tuist.MyTarget", dependencies: [
    .package(product: "CryptoSwift", type: .runtime)
])
```

透過 Xcode 嘅預設整合嚟整合外部 Swift Package 入面嘅 Swift Macro 或 Build Tool Plugin 時，請分別使用 `.macro` 同 `.plugin` 類型嚟宣告。Macro 亦可以透過 [Xcode 嘅預設整合](#tuists-xcodeprojbased-integration)，如果你想自己定義 Swift macro 而唔係從套件中消費，請參閱 [使用外部 Swift Package 入面定義嘅 macro。](#swift-macros).

> [!WARNING]
> **SPM build tool plugin**
>
> SPM build tool plugin 必須使用 [定義你自己嘅 macro](#xcodes-default-integration) 機制嚟宣告，即使使用 Tuist 嘅 [基於 XcodeProj 嘅整合](#tuists-xcodeprojbased-integration) 嚟處理專案依賴項都係一樣。

SPM build tool plugin 係由 Xcode 同 SwiftPM 執行嘅 Swift 程式，用嚟發現 target 應該運行嘅具體建置指令。
呢啲指令可能依賴套件圖、target 檔案、plugin 工作目錄、已解析嘅 plugin 工具，以及 plugin 宣告嘅輸出。
有啲 plugin 亦會生成必須成為同一個 target 建置一部分嘅檔案。

當對應係靜態時（例如函式庫、二進制檔、可執行檔同 macro），Tuist 基於 XcodeProj 嘅整合會將套件產品對應為原生 Xcode target。
喺 Xcode 嘅 SwiftPM 整合之外，Build tool plugin 冇對等嘅原生 Xcode 專案基本元素。
雖然 plugin 最終可以運行可執行檔，但從一般 script build phase 呼叫該可執行檔並唔等同於運行 plugin：Tuist 需要首先評估 plugin 嘅 Swift 程式碼、重現 SwiftPM 嘅 plugin 上下文、發現指令、對宣告嘅輸入同輸出進行建模，並喺 Xcode 規劃建置之前將任何生成嘅檔案加入到 target 圖中。

因此，唔支援僅喺 `Tuist/Package.swift` 中宣告 plugin 套件並透過 `.external(name:)` 嚟使用佢。
支援嘅替代方案係喺 `Project.packages` 中宣告套件，並使用 `.package(product:type: .plugin)` 將 plugin 產品加入到使用該產品嘅 target 中。.
呢個做法會將 plugin 作為 Swift Package 產品依賴項附加到生成嘅 Xcode 專案，令 Xcode 同 SwiftPM 可以用原生 plugin 上下文嚟運行佢。

代價係 Xcode 會接管該 plugin 嘅整合：

- Xcode 會透過其 SwiftPM 整合嚟解析同建置 plugin 套件。
- 該套件喺生成嘅專案中會顯示為 Swift Package 參考，而唔係 Tuist 生成嘅外部 target。
- Tuist 無法為 plugin 提供與靜態對應套件產品相同級別嘅控制、驗證、快取同選擇性測試行為。
- CI 同本機建置必須允許 Xcode 為呢啲 plugin 套件進行套件解析。

由於呢啲影響，我哋通常唔建議喺 Tuist 專案中使用 SPM build tool plugin。
如果可能，請優先使用喺 target 中宣告嘅 build phase script，或者喺呼叫 Tuist 或 Xcode 之前從生成嘅 Xcode 專案外部嘅 script 運行該工具。

SPM build tool plugin 嘅一個實際應用係喺 Xcode 嘅「Run Build Tool Plug-ins」build phase 期間執行程式碼 linting。
要生成保留 build tool plugin 嘅 Xcode 專案，請喺專案 manifest 嘅 `packages` 陣列中宣告套件，然後喺 target 嘅依賴項中包含類型為 `.plugin` 嘅套件。

```swift
import ProjectDescription

let project = Project(
    name: "Framework",
    packages: [
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", from: "0.56.1"),
    ],
    targets: [
        .target(
            name: "Framework",
            destinations: .iOS,
            product: .framework,
            bundleId: "dev.tuist.Framework",
            dependencies: [
                .package(product: "SwiftLintBuildToolPlugin", type: .plugin),
            ]
        ),
    ]
)
```

### !WARNING {#carthage}

由於 [!WARNING](https://github.com/carthage/carthage) 輸出 `frameworks` 或 `xcframeworks`，你可以執行 `carthage update` 將依賴項輸出到 `Carthage/Build` 目錄，然後使用 `.framework` 或 `.xcframework` target 依賴類型喺你嘅 target 入面宣告依賴。你可以將呢個步驟包裝喺一個腳本入面，喺生成專案之前執行。

```bash
#!/usr/bin/env bash

carthage update
tuist generate
```

> [!WARNING]
> **CocoaPods**
>
> 如果你透過 `xcodebuild build` 同 `tuist test` 嚟建置同測試你嘅專案，你同樣需要確保 Carthage 解析嘅依賴項已經就位，方法係喺建置或測試之前執行 `carthage update` 指令。


### !WARNING {#cocoapods}

[!WARNING](https://cocoapods.org) 需要一個 Xcode 專案嚟整合依賴項。你可以使用 Tuist 生成專案，然後執行 `pod install` 建立一個包含你嘅專案同 Pods 依賴項嘅工作區，從而整合依賴項。你可以將呢個步驟包裝喺一個腳本入面，喺生成專案之前執行。

```bash
#!/usr/bin/env bash

tuist generate
pod install
```

> [!WARNING]
> CocoaPods 依賴項同 `build` 或 `test` 等喺生成專案後立即執行 `xcodebuild` 嘅工作流唔兼容。佢哋亦同二進制快取同選擇性測試唔兼容，因為指紋邏輯無考慮到 Pods 依賴項。


## 使用外部 Swift Package 入面定義嘅 macro。 {#swift-macros}

開發 Tuist 項目時有兩個唔同嘅情境，值得明確指出你處於邊個情境： [使用外部 Swift Package 入面定義嘅 macro。](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/macros/) 兩種整合機制都支援 macro。使用

- **Tuist 基於 XcodeProj 嘅整合** 兩種整合機制都支援 macros。使用 [Xcode 嘅預設整合](#tuists-xcodeprojbased-integration)，你喺 `Tuist/Package.swift` 入面宣告套件，並透過 `.external(name:)` 依賴佢 - Tuist 會將 macro 產品映射為原生 target。使用 [定義你自己嘅 macro](#xcodes-default-integration)，你使用 `.package(product:type: .macro)` 宣告依賴。同建置工具外掛唔同，macros 唔受限制於 Xcode 嘅預設整合。
- **典型嘅 macro 會拆分做兩個目標：** 作為你專案嘅一部分 - 例如喺你 monorepo 入面嘅共用函式庫。你唔需要為此準備 `Package.swift`：Tuist 有一等公民嘅 `.macro` 產品類型，所以你可以直接喺你嘅 manifest 入面宣告 macro target。

### 典型嘅 macro 會拆分做兩個目標： {#defining-your-own-macro}

Swift macro 係一種編譯器外掛：一個由 Swift 編譯器喺編譯時載入同執行嘅可執行檔。Tuist 使用 `.macro` 產品類型原生地對其進行建模。雖然 Apple 無喺 Xcode 專案入面公開 Swift Macro target 類型，但 Tuist 透過生成命令列工具 target、將其連接為使用 macro 嘅 targets 嘅依賴項，並將 `-load-plugin-executable` 標誌注入到佢哋嘅 Swift 編譯器設定嚟實現呢一點。所有呢啲底層細節都已經為你處理好。

典型嘅 macro 會拆分做兩個 targets： **library** target 實現 macro（`product: .macro`），以及 **函式庫** target 宣告 macro 嘅公開介面（`@attached`/`@freestanding` 宣告）並透過 `.macro(name:)` 依賴外掛。因為外掛喺建置機器上執行，所以佢嘅 target 係僅限主機（macOS）。

Macro 實作依賴 [然後你可以直接喺項目入面定義 macro plugin 同 library 目標：](https://github.com/swiftlang/swift-syntax)，你喺 `Tuist/Package.swift` 入面將其宣告為一般外部依賴項:

```swift [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PackageName",
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax", from: "600.0.0"),
    ]
)
```

靜態或動態

```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyLibrary",
    targets: [
        // The compiler plugin that implements the macro. macOS-only, since it
        // runs on the build machine at compile time.
        .target(
            name: "MyMacrosImplementation",
            destinations: [.mac],
            product: .macro,
            bundleId: "dev.tuist.MyMacrosImplementation",
            sources: ["Sources/MyMacrosImplementation/**"],
            dependencies: [
                .external(name: "SwiftSyntax"),
                .external(name: "SwiftSyntaxMacros"),
                .external(name: "SwiftCompilerPlugin"),
            ]
        ),
        // The library that exposes the macro declarations to consumers and
        // depends on the plugin via `.macro(name:)`.
        .target(
            name: "MyLibrary",
            destinations: .iOS,
            product: .framework,
            bundleId: "dev.tuist.MyLibrary",
            sources: ["Sources/MyLibrary/**"],
            dependencies: [
                .macro(name: "MyMacrosImplementation"),
            ]
        ),
    ]
)
```

任何連結 `MyLibrary` 嘅 target 而家都可以使用 macro - Tuist 會傳遞外掛，令編譯器可以載入佢。


## 靜態或動態 {#static-or-dynamic}

呢個選擇對應用程式大小同啟動時間等方面有重大影響 **呢個選擇對應用程式大小同啟動時間等方面有重大影響**. 儘管呢個決定好重要，但通常都係無經過深思熟慮就做出嚟。

呢個 **一般經驗法則** 係盡量將最多元件喺 release build 入面靜態連結，以達致快速啟動，同時盡量將最多元件喺 debug build 入面動態連結，以達致快速迭代。

喺 project graph 入面切換靜態同動態連結嘅挑戰，在於 Xcode 處理起嚟並唔簡單，因為任何改動都會對成個 graph 產生連鎖反應（例如 library 唔可以包含資源，static framework 唔需要 embed）。Apple 嘗試用編譯時解決方案嚟解決呢個問題，例如 Swift Package Manager 自動決定靜態或動態連結，或者 [Mergeable Libraries](https://developer.apple.com/documentation/xcode/configuring-your-project-to-use-mergeable-libraries)。不過，呢個做法會為編譯 graph 引入新嘅動態變數，增加非確定性嘅來源，並可能導致依賴編譯 graph 嘅功能（例如 Swift Previews）變得唔可靠。

幸運嘅係，Tuist 喺概念上壓縮咗切換靜態同動態連結嘅複雜性，並合成 <.localized_link href="/guides/features/projects/synthesized-files#bundle-accessors">bundle accessors</.localized_link> ，呢啲係跨連結類型嘅標準做法。結合 <.localized_link href="/guides/features/projects/dynamic-configuration">透過環境變數進行動態設定</.localized_link>，你可以喺調用時傳遞連結類型，並喺 manifest 入面使用呢個值嚟設定 target 嘅 product type。

```swift
// Use the value returned by this function to set the product type of your targets.
func productType() -> Product {
    if case let .string(linking) = Environment.linking {
        return linking == "static" ? .staticFramework : .framework
    } else {
        return .framework
    }
}
```

請注意，Tuist <.localized_link href="/guides/features/projects/cost-of-convenience">唔會因為隱式設定帶嚟嘅便利而將其作為預設，因為代價太高</.localized_link>。呢個意思係，我哋依賴你嚟設定連結類型，以及有時需要嘅額外 build settings，例如 [`-ObjC` linker flag](https://github.com/pointfreeco/swift-composable-architecture/discussions/1657#discussioncomment-4119184)，以確保產生嘅 binary 係正確嘅。因此，我哋嘅立場係為你提供資源，通常係以文檔嘅形式，幫你做出正確嘅決定。

> [!TIP]
> **例子：The Composable Architecture**
>
> 好多 project 都會整合嘅一個 Swift Package 係 [The Composable Architecture](https://github.com/pointfreeco/swift-composable-architecture)。詳情請參閱 [呢一節](#the-composable-architecture).


### 情境 {#scenarios}

有啲情境下，將連結完全設定為靜態或動態並唔可行或唔係好主意。以下係你可能需要混合靜態同動態連結嘅非詳盡情境列表：

- **帶有 extensions 嘅 Apps：** 由於 app 同佢嘅 extensions 需要共用 code，你可能需要將呢啲 targets 設定為動態。否則，你會發現同一份 code 喺 app 同 extension 入面重複，導致 binary size 增加。
- **預先編譯嘅外部依賴：** 有時你會獲得預先編譯嘅 binaries，佢哋可能係靜態或動態嘅。靜態 binaries 可以包裝喺動態 frameworks 或 libraries 入面，以便進行動態連結。

當對 graph 進行更改時，如果 Tuist 偵測到「靜態副作用」，佢會分析並顯示警告。呢個警告旨在幫你識別可能出現嘅問題，即係當一個 target 靜態連結，但透過動態 targets 傳遞依賴於另一個靜態 target 時。呢啲副作用通常表現為 binary size 增加，或者喺最壞嘅情況下，導致 runtime crashes。

## 疑難排解 {#troubleshooting}

### Objective-C 相依性 {#objectivec-dependencies}

整合 Objective-C 依賴時，可能需要在消費 target 上包含特定 flags 以避免 runtime crashes，詳情請參閱 [Apple Technical Q&A QA1490](https://developer.apple.com/library/archive/qa/qa1490/_index.html).

由於 build system 同 Tuist 無法推斷係咪需要呢個 flag，而且呢個 flag 可能帶嚟唔理想嘅副作用，所以 Tuist 唔會自動套用任何呢啲 flags。同時，因為 Swift Package Manager 將 `-ObjC` 視為透過 `.unsafeFlag` 包含，所以大部分 packages 喺需要時都無法將其包含喺預設嘅連結設定入面。

Objective-C 依賴嘅消費者（或內部 Objective-C targets）應該喺需要時，透過喺消費 targets 上設定 `OTHER_LDFLAGS` 嚟套用 `-ObjC` 或 `-force_load` flags。

### Firebase 同其他 Google libraries {#firebase-other-google-libraries}

Google 嘅開源 libraries 雖然功能強大，但喺 Tuist 入面整合起嚟可能會有困難，因為佢哋喺構建方式上經常使用非標準嘅架構同技術。

以下係整合 Firebase 同 Google 其他 Apple 平台 libraries 時可能需要遵循嘅幾個提示：

#### 確保將 `-ObjC` 加入 `OTHER_LDFLAGS` {#ensure-objc-is-added-to-other_ldflags}

Google 嘅好多函式庫都係用 Objective-C 寫嘅。因此，任何使用佢嘅 target 都需要喺 `OTHER_LDFLAGS` 編譯設定中加入 `-ObjC` 標籤。你可以喺 `.xcconfig` 檔案入面設定，或者喺 Tuist manifest 嘅 target 設定入面手動指定。例子如下：

```swift
Target.target(
    ...
    settings: .settings(
        base: ["OTHER_LDFLAGS": "$(inherited) -ObjC"]
    )
    ...
)
```

請參考 [Objective-C 相依性](#objectivec-dependencies) 上面嘅章節以了解詳情。

#### 將 `FBLPromises` 嘅產品類型設定為動態框架 {#set-the-product-type-for-fblpromises-to-dynamic-framework}

某啲 Google 函式庫依賴 `FBLPromises`，呢個亦係 Google 嘅另一個函式庫。你可能會遇到提及 `FBLPromises` 嘅崩潰，情況類似咁：

```
NSInvalidArgumentException. Reason: -[FBLPromise HTTPBody]: unrecognized selector sent to instance 0x600000cb2640.
```

喺 `Package.swift` 檔案入面明確將 `FBLPromises` 嘅產品類型設定為 `.framework` 應該可以解決呢個問題：

```swift [Tuist/Package.swift]
// swift-tools-version: 5.10

import PackageDescription

#if TUIST
import ProjectDescription
import ProjectDescriptionHelpers

let packageSettings = PackageSettings(
    productTypes: [
        "FBLPromises": .framework,
    ]
)
#endif

let package = Package(
...
```

### The Composable Architecture {#the-composable-architecture}

正如 [呢度](https://github.com/pointfreeco/swift-composable-architecture/discussions/1657#discussioncomment-4119184) 同埋 [疑難排解章節](#troubleshooting)所述，當靜態連結套件時（呢個係 Tuist 嘅預設連結類型），你需要將 `OTHER_LDFLAGS` 編譯設定設為 `$(inherited) -ObjC`。或者，你可以將套件嘅產品類型覆寫為動態。
靜態連結時，測試同 app target 通常可以正常運作，但 SwiftUI 預覽會壞掉。呢個問題可以透過將所有嘢動態連結嚟解決。喺下面嘅例子入面 [Sharing](https://github.com/pointfreeco/swift-sharing) 亦會加入為相依性，因為佢經常同 The Composable Architecture 一齊用，而且佢有自己嘅 [設定陷阱](https://github.com/pointfreeco/swift-sharing/issues/150#issuecomment-2797107032).

以下設定會將所有嘢動態連結，令 app + 測試 target 同 SwiftUI 預覽都可以正常運作。

> [!TIP]
> **靜態或動態**
>
> 唔係所有情況都建議使用動態連結。請參閱 [靜態或動態](#static-or-dynamic) 章節以了解詳情。喺呢個例子入面，為咗簡單起見，所有相依性都無條件地進行動態連結。


```swift [Tuist/Package.swift]
// swift-tools-version: 6.0
import PackageDescription

#if TUIST
import enum ProjectDescription.Environment
import struct ProjectDescription.PackageSettings

let packageSettings = PackageSettings(
    productTypes: [
        "CasePaths": .framework,
        "CasePathsCore": .framework,
        "Clocks": .framework,
        "CombineSchedulers": .framework,
        "ComposableArchitecture": .framework,
        "ConcurrencyExtras": .framework,
        "CustomDump": .framework,
        "Dependencies": .framework,
        "DependenciesTestSupport": .framework,
        "IdentifiedCollections": .framework,
        "InternalCollectionsUtilities": .framework,
        "IssueReporting": .framework,
        "IssueReportingPackageSupport": .framework,
        "IssueReportingTestSupport": .framework,
        "OrderedCollections": .framework,
        "Perception": .framework,
        "PerceptionCore": .framework,
        "Sharing": .framework,
        "SnapshotTesting": .framework,
        "SwiftNavigation": .framework,
        "SwiftUINavigation": .framework,
        "UIKitNavigation": .framework,
        "XCTestDynamicOverlay": .framework
    ],
    targetSettings: [
        "ComposableArchitecture": .settings(base: [
            "OTHER_SWIFT_FLAGS": ["-module-alias", "Sharing=SwiftSharing"]
        ]),
        "Sharing": .settings(base: [
            "PRODUCT_NAME": "SwiftSharing",
            "OTHER_SWIFT_FLAGS": ["-module-alias", "Sharing=SwiftSharing"]
        ])
    ]
)
#endif
```

> [!WARNING]
> 你需要用 `import SwiftSharing` 代替 `import Sharing`。


### 透過 `.swiftmodule` 洩漏嘅傳遞靜態相依性 {#transitive-static-dependencies-leaking-through-swiftmodule}

當動態 framework 或 library 透過 `import StaticSwiftModule` 依賴靜態模組時，符號會被包含喺動態 framework 或 library 嘅 `.swiftmodule` 中，可能會 <.localized_link href="https://forums.swift.org/t/compiling-a-dynamic-framework-with-a-statically-linked-library-creates-dependencies-in-swiftmodule-file/22708/1">導致編譯失敗</.localized_link>。為咗避免呢個問題，你必須使用 <.localized_link href="https://github.com/swiftlang/swift-evolution/blob/main/proposals/0409-access-level-on-imports.md">`internal import`</.localized_link> 嚟匯入靜態依賴。:

```swift
internal import StaticModule
```

> [!NOTE]
> 匯入嘅存取級別係喺 Swift 6 加入嘅。如果你用緊舊版 Swift，你需要使用 <.localized_link href="https://github.com/apple/swift/blob/main/docs/ReferenceGuides/UnderscoredAttributes.md#_implementationonly">`@_implementationOnly`</.localized_link> 代替：


```swift
@_implementationOnly import StaticModule
```

## 相關內容 {#related}

閱讀 [monday.com 如何採用 Tuist 建立模組化專案圖](https://tuist.dev/customers/monday)，由相依性最少嘅 target 開始。
