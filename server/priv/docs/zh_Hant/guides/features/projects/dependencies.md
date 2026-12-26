---
{
  "title": "相依性",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "瞭解如何在 Tuist 專案中宣告相依性。"
}
---
# 相依性 {#dependencies}

當專案規模擴大時，通常會將其拆分為多個目標以共用程式碼、定義邊界並改善建置時間。
多個目標意味著需要定義它們之間的相依性，從而形成一個 **相依性圖**, 其中也可能包含外部相依性。

## XcodeProj 程式碼化的圖 {#xcodeprojcodified-graphs}

由於 Xcode 和 XcodeProj 的設計，
維護相依性圖可能是一項繁瑣且容易出錯的工作。
以下是你可能遇到的一些問題範例：

- 由於 Xcode 的建置系統會將專案的所有產出物輸出至衍生資料中的同一個目錄，目標可能會匯入不該匯入的產出物。編譯可能會在 CI 上失敗，因為 CI 更常進行乾淨建置，或者在稍後使用不同設定時失敗。
- 目標的傳遞動態相依性需要複製到 `LD_RUNPATH_SEARCH_PATHS` 建置設定所包含的任何目錄中。如果沒有複製，目標將無法在執行階段找到它們。當圖表較小時，這很容易思考和設定，但隨著圖表變大，這就會成為一個問題。
- 當目標連結靜態 [XCFramework](https://developer.apple.com/documentation/xcode/creating-a-multi-platform-binary-framework-bundle)時，目標需要額外的建置階段，讓 Xcode 處理該 bundle 並擷取適用於目前平台和架構的正確二進位檔。此建置階段不會自動新增，因此很容易忘記新增。

以上只是幾個範例，但多年來我們還遇到了更多問題。
想像一下，如果需要專門的工程師團隊來維護相依性圖並確保其有效性。
或更糟的是，
這些複雜問題是由一個你無法控制或自訂的封閉原始碼建置系統在建置時解決的。
聽起來很熟悉？這就是 Apple 在 Xcode 和 XcodeProj 中採用的方法，也是 Swift Package Manager 所繼承的方式。

我們堅信相依性圖應該是 **明確** 和 **靜態** 的，因為只有這樣才能 **驗證** 和 **最佳化**.
使用 Tuist，只需專注於描述相依關係，我們會處理其餘的工作。
複雜的細節與實作細節皆已抽象化，無需你操心。

在以下章節中，將學習如何在專案中宣告相依性。

> [!TIP]
> **圖表驗證**
>
> Tuist 在產生專案時會驗證圖表，以確保沒有迴圈且所有相依性都有效。得益於此，任何團隊都能參與演進相依性圖，而無需擔心破壞它。


## 本地相依性 {#local-dependencies}

目標可以相依於相同或不同專案中的其他目標，也可以相依於二進位檔。
在實體化 `Target` 時，可傳入 `dependencies` 引數並使用以下任何選項：

- `Target`：宣告與同一專案中目標的相依性。
- `Project`：宣告與不同專案中目標的相依性。
- `Framework`：宣告與二進位框架的相依性。
- `Library`：宣告與二進位函式庫的相依性。
- `XCFramework`：宣告與二進位 XCFramework 的相依性。
- `SDK`：宣告與系統 SDK 的相依性。
- `XCTest`：宣告與 XCTest 的相依性。
- `Macro`：宣告與同一專案中定義的 Swift 巨集目標的相依性（請參閱 [Swift 巨集](#swift-macros)).

> [!NOTE]
> **相依性條件**
>
> 每種相依性類型都接受 `condition` 選項，以根據平台條件式地連結相依性。預設情況下，它會為目標支援的所有平台連結該相依性。


## 外部相依性 {#external-dependencies}

Tuist 也允許你在專案中宣告外部相依性。

### Swift 套件 {#swift-packages}

Swift 套件是我們建議在專案中宣告相依性的方式。Tuist 使用 Swift Package Manager 來解析它們；如需瞭解使用本機套件進行模組化與 Tuist 專案的比較，請參閱 [Swift Package Manager 與 Tuist](https://tuist.dev/compare/swift-package-manager).
你可以使用 Xcode 的預設整合機制，或使用 Tuist 基於 XcodeProj 的整合方式來整合它們。

#### Tuist 基於 XcodeProj 的整合 {#tuists-xcodeprojbased-integration}

Xcode 的預設整合雖然最為便利，
但缺乏中大型專案所需的彈性與控制力。
為了克服這個問題，Tuist 提供了基於 XcodeProj 的整合方式，讓你使用 XcodeProj 的目標來將 Swift 套件整合到專案中。
得益於此，我們不僅能讓你對整合有更多控制權，還能使其與像是 <.localized_link href="/guides/features/cache">快取</.localized_link> 和 <.localized_link href="/guides/features/selective-testing">選擇性測試執行</.localized_link>.

XcodeProj 的整合可能需要更多時間來支援新的 Swift 套件功能或處理更多套件設定。不過，Swift 套件與 XcodeProj 目標之間的對應邏輯是開源的，社群也可以參與貢獻。這與 Xcode 的預設整合不同，後者是閉源的且由 Apple 維護。

若要新增外部相依性，你必須在 `Tuist/` 目錄下或專案根目錄建立 `Package.swift` 檔案。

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
> 包裝在編譯器指令中的 `PackageSettings` 執行個體可讓你設定套件的整合方式。例如，在上述範例中，它用於覆寫套件使用的預設產品類型。預設情況下，你應該不需要使用它。你也可以透過 `expectedSignatures` 來設定 SwiftPM 二進位目標的預期簽名.


### 二進位目標簽名

如果本機或遠端 Swift 套件公開了二進位 XCFramework 目標，你可以使用 `PackageSettings.expectedSignatures` 來設定其預期簽名:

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
> 如果你的專案使用自訂建置設定（標準 `Debug` 和 `Release` 以外的設定），你必須使用 `baseSettings` 在 `PackageSettings` 中指定它們。外部相依性需要了解你專案的設定才能正確建置。例如：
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
> 請參閱 [#8345](https://github.com/tuist/tuist/issues/8345) 以瞭解更多詳情。

`Package.swift` 檔案只是一個用於宣告外部相依性的介面，別無其他。這就是為什麼你不會在套件中定義任何目標或產品。一旦定義好相依性，你就可以執行以下命令來解析並將相依性拉取到 `Tuist/Dependencies` 目錄中：

```bash
tuist install
# Resolving and fetching dependencies.
# Installing Swift Package Manager dependencies.
```

你或許已經注意到，我們採用了類似 [CocoaPods](https://cocoapods.org)，其中相依性解析是一個獨立的指令。這讓使用者可以掌控相依性解析和更新的時機，並允許在 Xcode 中開啟專案並準備好進行編譯。我們認為，隨著專案規模增長，Apple 與 Swift Package Manager 整合所提供的開發者體驗會在這個方面逐漸下降。

接著，你可以從專案的 target 中使用 `TargetDependency.external` 相依性類型來引用這些相依性：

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
> **不為外部套件產生 scheme**
>
> 一般 **scheme** 不會自動為 Swift Package 專案建立，以保持 scheme 清單的整潔。你可以透過 Xcode 的 UI 來建立它們。


#### Xcode 的預設整合 {#xcodes-default-integration}

如果你想使用 Xcode 的預設整合機制，可以在實體化專案時傳入 `packages` 清單：

```swift
let project = Project(name: "MyProject", packages: [
    .package(url: "https://github.com/krzyzanowskim/CryptoSwift", .exact("1.8.0"))
])
```

然後從你的 target 中引用它們：

```swift
let target: Target = .target(name: "MyTarget", destinations: .iOS, product: .framework, bundleId: "dev.tuist.MyTarget", dependencies: [
    .package(product: "CryptoSwift", type: .runtime)
])
```

當透過 Xcode 的預設整合來整合來自外部 Swift Package 的 Swift Macro 或 Build Tool Plugin 時，請分別使用 `.macro` 和 `.plugin` 類型來宣告。Macro 也可以透過 [Tuist 基於 XcodeProj 的整合](#tuists-xcodeprojbased-integration)來使用，如果你想定義自己的 Swift macro 而不是使用套件中的 macro，請參閱 [Swift 巨集](#swift-macros).

> [!WARNING]
> **SPM build tool plugin**
>
> SPM build tool plugin 必須使用 [Xcode 的預設整合](#xcodes-default-integration) 機制來宣告，即使使用的是 Tuist 的 [基於 XcodeProj 的整合](#tuists-xcodeprojbased-integration) 來處理專案相依性。

SPM build tool plugin 是 Xcode 和 SwiftPM 執行的 Swift 程式，用於探索 target 應該執行的具體建置指令。
這些指令可能依賴套件圖形、target 檔案、plugin 工作目錄、已解析的 plugin 工具，以及 plugin 宣告的輸出。
有些 plugin 還會產生必須成為同一個 target 建置一部分的檔案。

當對應是靜態時，例如函式庫、二進位檔、可執行檔和 macro，Tuist 基於 XcodeProj 的整合會將套件產品對應為原生的 Xcode target。
在 Xcode 的 SwiftPM 整合之外，Build tool plugin 沒有等效的原生 Xcode 專案基本元件。
雖然 plugin 最終可以執行可執行檔，但從一般的腳本建置階段呼叫該可執行檔並不等於執行 plugin：Tuist 必須先評估 plugin 的 Swift 程式碼、重現 SwiftPM 的 plugin 上下文、探索指令、對宣告的輸入和輸出進行建模，並在 Xcode 規劃建置前將任何產生的檔案新增至 target 圖形中。

因此，不支援僅在 `Tuist/Package.swift` 中宣告 plugin 套件並透過 `.external(name:)` 來使用它。
支援的替代方案是在 `Project.packages` 中宣告套件，並使用 `.package(product:type: .plugin)` 將 plugin 產品新增至使用的 target.
這可讓 plugin 作為 Swift Package 產品相依性附加到產生的 Xcode 專案，以便 Xcode 和 SwiftPM 可以使用原生的 plugin 上下文來執行它。

取捨在於 Xcode 會接管該 plugin 的整合：

- Xcode 會透過其 SwiftPM 整合來解析並建置 plugin 套件。
- 該套件在產生的專案中會顯示為 Swift Package 參考，而不是 Tuist 產生的外部 target。
- Tuist 無法為 plugin 提供與靜態對應的套件產品相同等級的控制、驗證、快取和選擇性測試行為。
- CI 和本機建置必須允許 Xcode 對這些 plugin 套件進行套件解析。

由於這些影響，我們通常不建議在 Tuist 專案中使用 SPM build tool plugin。
盡可能優先使用在 target 中宣告的建置階段腳本，或在呼叫 Tuist 或 Xcode 之前從產生的 Xcode 專案外部的腳本執行該工具。

SPM build tool plugin 的一個實際應用是在 Xcode 的「Run Build Tool Plug-ins」建置階段期間執行程式碼 linting。
若要產生保留 build tool plugin 的 Xcode 專案，請在專案 manifest 的 `packages` 陣列中宣告套件，然後在 target 的相依性中包含類型為 `.plugin` 的套件。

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

### Carthage {#carthage}

由於 [Carthage](https://github.com/carthage/carthage) 輸出 `frameworks` 或 `xcframeworks`，你可以執行 `carthage update` 將相依性輸出至 `Carthage/Build` 目錄，然後使用 `.framework` 或 `.xcframework` 目標相依性類型在目標中宣告該相依性。你可以將此步驟包裝在腳本中，以便在產生專案前執行。

```bash
#!/usr/bin/env bash

carthage update
tuist generate
```

> [!WARNING]
> **建置與測試**
>
> 如果你透過 `xcodebuild build` 和 `tuist test` 來建置和測試專案，同樣需要在建置或測試前執行 `carthage update` 指令，以確保 Carthage 解析的相依性已準備就緒。


### CocoaPods {#cocoapods}

[CocoaPods](https://cocoapods.org) 需要 Xcode 專案來整合相依性。你可以使用 Tuist 產生專案，然後執行 `pod install`，透過建立包含你的專案與 Pods 相依性的工作區來整合相依性。你可以將此步驟包裝在腳本中，以便在產生專案前執行。

```bash
#!/usr/bin/env bash

tuist generate
pod install
```

> [!WARNING]
> CocoaPods 相依性與在產生專案後立即執行 `xcodebuild` 的 `build` 或 `test` 等工作流程不相容。由於指紋識別邏輯未將 Pods 相依性納入考量，它們也與二進位快取和選擇性測試不相容。


## Swift 巨集 {#swift-macros}

在 Tuist 專案中使用 [Swift 巨集](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/macros/) 時，有兩種不同的情境，值得明確指出你目前處於哪一種：

- **使用外部 Swift Package 中定義的巨集。** 這兩種整合機制都支援巨集。使用 [Tuist 基於 XcodeProj 的整合](#tuists-xcodeprojbased-integration)時，你在 `Tuist/Package.swift` 中宣告套件，並使用 `.external(name:)` 依賴它 - Tuist 會將巨集產品映射為原生目標。使用 [Xcode 的預設整合](#xcodes-default-integration)時，你使用 `.package(product:type: .macro)` 宣告相依性。與建置工具外掛不同，巨集不受限於 Xcode 的預設整合。
- **定義自己的巨集** 作為專案的一部分 - 例如在 monorepo 中的共用程式庫。你不需要為此使用 `Package.swift`：Tuist 提供原生的 `.macro` 產品類型，因此你可以直接在 manifest 中宣告巨集目標。

### 定義自己的巨集 {#defining-your-own-macro}

Swift 巨集是一種編譯器外掛：一個由 Swift 編譯器在編譯時載入並執行的可執行檔。Tuist 透過 `.macro` 產品類型以原生方式對此進行建模。雖然 Apple 未在 Xcode 專案中公開 Swift 巨集目標類型，但 Tuist 透過產生命令列工具目標、將其設定為使用該巨集之目標的相依性，並將 `-load-plugin-executable` 旗標注入其 Swift 編譯器設定來實現此功能。所有這些底層細節都由 Tuist 為你處理。

典型的巨集會拆分為兩個目標： **外掛** 目標，用於實作巨集 (`product: .macro`)；以及 **程式庫** 目標，用於宣告巨集的公開介面 (`@attached`/`@freestanding` 宣告)，並透過 `.macro(name:)` 依賴外掛。由於外掛在建置機器上執行，其目標僅限於主機 (macOS)。

巨集實作依賴 [swift-syntax](https://github.com/swiftlang/swift-syntax)，你可以在 `Tuist/Package.swift` 中將其宣告為一般的外部相依性:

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

接著，你可以直接在專案中定義巨集外掛和程式庫目標：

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

任何連結 `MyLibrary` 的目標現在都可以使用該巨集 - Tuist 會傳遞外掛，以便編譯器可以載入它。


## 靜態或動態 {#static-or-dynamic}

框架和程式庫可以靜態或動態方式連結， **這個選擇會對應用程式大小和啟動時間等方面產生重大影響**. 儘管此決定至關重要，但往往缺乏深思熟慮。

一般 **經驗法則** 是在 Release 建置中盡可能多地採用靜態連結以加快啟動速度，並在 Debug 建置中盡可能多地採用動態連結以加快迭代速度。

在專案圖中切換靜態與動態連結的挑戰在於，這在 Xcode 中並非易事，因為任何變更都會對整個圖產生連鎖效應（例如：函式庫不能包含資源，靜態框架不需要嵌入）。Apple 曾嘗試透過編譯時解決方案來解決此問題，例如 Swift Package Manager 自動決定靜態或動態連結，或是 [可合併函式庫](https://developer.apple.com/documentation/xcode/configuring-your-project-to-use-mergeable-libraries)。然而，這會為編譯圖引入新的動態變數，增加非確定性的來源，並可能導致依賴編譯圖的功能（如 Swift Previews）變得不穩定。

幸運的是，Tuist 在概念上簡化了靜態與動態切換的複雜性，並自動生成 <.localized_link href="/guides/features/projects/synthesized-files#bundle-accessors">套件存取子</.localized_link> ，使其在所有連結類型中保持一致。結合 <.localized_link href="/guides/features/projects/dynamic-configuration">透過環境變數的動態設定</.localized_link>，你可以在執行時傳入連結類型，並在 manifest 中使用該值來設定 target 的產品類型。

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

請注意，Tuist <.localized_link href="/guides/features/projects/cost-of-convenience">考量到潛在成本，預設不透過隱式設定來提供便利</.localized_link>。這意味著我們需要你自行設定連結類型，以及有時需要的額外建置設定，例如 [`-ObjC` 連結器旗標](https://github.com/pointfreeco/swift-composable-architecture/discussions/1657#discussioncomment-4119184)，以確保產生的二進位檔正確無誤。因此，我們的立場是為你提供必要的資源（通常是透過文件），協助你做出正確的決定。

> [!TIP]
> **範例：The Composable Architecture**
>
> 許多專案整合的一個 Swift Package 是 [The Composable Architecture](https://github.com/pointfreeco/swift-composable-architecture)。更多詳細資訊請參閱 [此章節](#the-composable-architecture).


### 情境 {#scenarios}

在某些情境下，將連結完全設定為靜態或動態並不可行，也不是個好主意。以下列舉部分可能需要混合靜態與動態連結的情境：

- **包含擴充功能的 App：** 由於 App 與其擴充功能需要共用程式碼，你可能需要將這些 target 設為動態。否則，相同的程式碼會同時存在於 App 和擴充功能中，導致二進位檔體積增加。
- **預先編譯的外部相依性：** 有時你會取得預先編譯的二進位檔，其可能是靜態或動態。靜態二進位檔可以包裝在動態框架或函式庫中，以進行動態連結。

在變更專案圖時，Tuist 會進行分析，若偵測到「靜態副作用」便會顯示警告。此警告旨在協助你識別潛在問題：當一個 target 透過動態 target 傳遞相依於靜態 target，卻被設為靜態連結時，可能引發的問題。這些副作用通常表現為二進位檔體積增加，最糟的情況甚至會導致執行時崩潰。

## 疑難排解 {#troubleshooting}

### Objective-C 相依性 {#objectivec-dependencies}

整合 Objective-C 相依性時，可能需要在消費端 target 加入特定旗標，以避免執行時崩潰，詳細資訊請參閱 [Apple Technical Q&A QA1490](https://developer.apple.com/library/archive/qa/qa1490/_index.html).

由於建置系統與 Tuist 無法自動推斷是否需要該旗標，且該旗標可能帶來不良副作用，因此 Tuist 不會自動套用任何相關旗標。此外，因為 Swift Package Manager 將 `-ObjC` 視為透過 `.unsafeFlag` 引入，多數套件在需要時也無法將其納入預設連結設定中。

Objective-C 相依性的消費端（或內部 Objective-C target）應在必要時，於消費端 target 上設定 `OTHER_LDFLAGS` 來套用 `-ObjC` 或 `-force_load` 旗標。

### Firebase 與其他 Google 函式庫 {#firebase-other-google-libraries}

Google 的開源函式庫雖然強大，但在 Tuist 中整合時可能較為困難，因為其建置方式經常採用非標準的架構與技術。

以下提供幾項整合 Firebase 及 Google 其他 Apple 平台函式庫時可能需要遵循的建議：

#### 確保 `-ObjC` 已新增至 `OTHER_LDFLAGS` {#ensure-objc-is-added-to-other_ldflags}

Google 的許多函式庫都是以 Objective-C 撰寫。因此，任何使用這些函式庫的 target 都需要在其 `OTHER_LDFLAGS` 建置設定中包含 `-ObjC` 標籤。這可以在 `.xcconfig` 檔案中設定，或在 Tuist manifest 的 target 設定中手動指定。範例如下：

```swift
Target.target(
    ...
    settings: .settings(
        base: ["OTHER_LDFLAGS": "$(inherited) -ObjC"]
    )
    ...
)
```

請參閱上方的 [Objective-C 相依性](#objectivec-dependencies) 章節以瞭解更多詳細資訊。

#### 將 `FBLPromises` 的產品類型設定為動態 framework {#set-the-product-type-for-fblpromises-to-dynamic-framework}

某些 Google 函式庫相依於 `FBLPromises`，這是 Google 的另一個函式庫。你可能會遇到提及 `FBLPromises` 的當機，看起來像這樣：

```
NSInvalidArgumentException. Reason: -[FBLPromise HTTPBody]: unrecognized selector sent to instance 0x600000cb2640.
```

在 `Package.swift` 檔案中明確將 `FBLPromises` 的產品類型設定為 `.framework` 應該能解決此問題：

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

如 [此處](https://github.com/pointfreeco/swift-composable-architecture/discussions/1657#discussioncomment-4119184) 與 [疑難排解章節](#troubleshooting)所述，在靜態連結套件時（這是 Tuist 的預設連結類型），你需要將 `OTHER_LDFLAGS` 建置設定為 `$(inherited) -ObjC`。或者，你可以將套件的產品類型覆寫為動態。
靜態連結時，測試和 app target 通常能正常運作，但 SwiftUI 預覽會失效。這可以透過將所有內容動態連結來解決。在以下範例中， [Sharing](https://github.com/pointfreeco/swift-sharing) 也被新增為相依性，因為它經常與 The Composable Architecture 一起使用，並且有其自身的 [設定陷阱](https://github.com/pointfreeco/swift-sharing/issues/150#issuecomment-2797107032).

以下設定將動態連結所有內容，因此 app + 測試 target 和 SwiftUI 預覽都能正常運作。

> [!TIP]
> **靜態或動態**
>
> 動態連結並非總是建議使用。請參閱 [靜態或動態](#static-or-dynamic) 章節以瞭解更多詳細資訊。在此範例中，為了簡化，所有相依性都在無條件的情況下進行動態連結。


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
> 你必須使用 `import SwiftSharing` 而不是 `import Sharing`。


### 透過 `.swiftmodule` 洩漏的傳遞靜態相依性 {#transitive-static-dependencies-leaking-through-swiftmodule}

當動態框架或函式庫透過 `import StaticSwiftModule` 相依於靜態框架或函式庫時，其符號會被包含在動態框架或函式庫的 `.swiftmodule` 中，可能<.localized_link href="https://forums.swift.org/t/compiling-a-dynamic-framework-with-a-statically-linked-library-creates-dependencies-in-swiftmodule-file/22708/1">導致編譯失敗</.localized_link>。為避免此問題，必須使用 <.localized_link href="https://github.com/swiftlang/swift-evolution/blob/main/proposals/0409-access-level-on-imports.md">`internal import`</.localized_link> 來匯入靜態相依性。:

```swift
internal import StaticModule
```

> [!NOTE]
> 匯入的存取層級已包含在 Swift 6 中。如果你使用的是較舊版本的 Swift，則需要使用 <.localized_link href="https://github.com/apple/swift/blob/main/docs/ReferenceGuides/UnderscoredAttributes.md#_implementationonly">`@_implementationOnly`</.localized_link> 取代：


```swift
@_implementationOnly import StaticModule
```

## 相關內容 {#related}

閱讀 [monday.com 如何採用 Tuist 建構模組化專案圖](https://tuist.dev/customers/monday)，從相依性最少的 target 開始。
