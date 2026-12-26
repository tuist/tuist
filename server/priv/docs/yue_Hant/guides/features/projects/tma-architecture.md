---
{
  "title": "模組化架構 (TMA)",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "了解模組化架構 (TMA) 以及如何用它嚟建構你嘅專案。"
}
---
# 模組化架構 (TMA) {#the-modular-architecture-tma}

TMA 係一種應用架構方法，用嚟建構應用程式以實現可擴展性、優化構建同測試週期，並確保團隊遵循良好實踐。其核心理念係透過構建獨立功能，並使用清晰簡潔嘅 API 將佢哋連接起嚟建構你嘅應用程式。

呢啲指引介紹咗該架構嘅原則，幫助你喺唔同層級識別同組織應用程式功能。如果你決定使用呢種架構，佢亦都會介紹一啲提示、工具同建議。

> [!NOTE]
> **µFeatures**
>
> 呢種架構以前稱為 µFeatures。我哋將佢重新命名為模組化架構 (TMA)，以更好咁反映其目的同背後嘅原則。


## 核心原則 {#core-principle}

開發者應該能夠 **構建、測試同試用** 佢哋嘅功能，快速咁獨立於主應用程式進行，同時確保 Xcode 嘅 UI 預覽、代碼補全同除錯等功能可靠運作。

## 模組係咩 {#what-is-a-module}

模組代表一個應用程式功能，係以下五個目標嘅組合（其中目標指 Xcode 目標）：

- **原始碼：** 包含功能原始碼（Swift、Objective-C、C++、JavaScript...）同佢嘅資源（圖片、字體、storyboard、xib）。
- **介面：** 佢係一個伴隨目標，包含該功能嘅公開介面同模型。
- **測試：** 包含功能嘅單元測試同整合測試。
- **測試資料：** 提供可用於測試同範例應用程式嘅測試資料。佢亦都提供模組類別同協議嘅 mock，可供其他功能使用，我哋稍後會講到。
- **範例：** 包含一個範例應用程式，開發者可以用佢嚟喺特定條件下（唔同語言、螢幕大小、設定）試用該功能。

我哋建議遵循目標嘅命名慣例，藉助 Tuist 嘅 DSL，你可以喺專案中強制執行呢個慣例。

| 目標 | 依賴 | 內容 |
| ---- | ---- | ---- |
| `Feature` | `FeatureInterface` | 原始碼同資源 |
| `FeatureInterface` | - | 公開介面同模型 |
| `FeatureTests` | `Feature`, `FeatureTesting` | 單元測試同整合測試 |
| `FeatureTesting` | `FeatureInterface` | 測試資料同 mock |
| `FeatureExample` | `FeatureTesting`, `Feature` | 範例應用程式 |

> [!TIP]
> **UI 預覽**
>
> `Feature` 可以使用 `FeatureTesting` 作為 Development Asset 嚟實現 UI 預覽


> [!WARNING]
> **使用編譯器指令代替測試目標**
>
> 或者，你可以使用編譯器指令，喺編譯 `Debug` 時將測試資料同 mock 包含喺 `Feature` 或 `FeatureInterface` 目標中。咁樣可以簡化依賴圖，但最終你會編譯到運行應用程式時唔需要嘅代碼。


## 點解要用模組 {#why-a-module}

### 清晰簡潔嘅 API {#clear-and-concise-apis}

當所有應用程式原始碼都放喺同一個 target 入面，好容易會喺程式碼產生隱式依賴，最後變成出名嘅意大利麵式程式碼。所有嘢都強耦合，狀態有時難以預測，引入新改動簡直係噩夢。當我哋喺獨立 target 定義功能時，需要設計公開 API 作為功能實現嘅一部分。我哋要決定邊啲應該公開、功能應該點樣被使用、邊啲應該保持私有。我哋可以更好咁控制功能客戶端點樣使用功能，並透過設計安全嘅 API 嚟強制執行良好實踐。

### 小型模組 {#small-modules}

[分而治之](https://en.wikipedia.org/wiki/Divide_and_conquer)。喺小型模組入面工作可以令你更專注，並獨立測試同嘗試功能。此外，開發週期會快好多，因為我哋有更具選擇性嘅編譯，只編譯讓功能運作所需嘅組件。整個應用程式嘅編譯只喺我哋工作嘅最後階段先需要，即係當我哋需要將功能整合到應用程式入面嗰陣。

### 可重用性 {#reusability}

鼓勵使用 framework 或 library 跨應用程式同其他產品（例如 extension）重用程式碼。透過構建模組，重用佢哋非常直接。我哋可以透過組合現有模組並加入 _（如有需要）_ 特定平台嘅 UI 層。

## 依賴 {#dependencies}

當一個模組依賴另一個模組時，佢會針對其 interface target 聲明依賴。呢個做法有雙重好處。佢防止一個模組嘅實現與另一個模組嘅實現耦合，並加快 clean build 速度，因為只需要編譯我哋功能嘅實現，以及直接同傳遞依賴嘅 interface。呢個方法靈感嚟自 SwiftRock 嘅概念 [使用 Interface Modules 減少 iOS Build 時間](https://swiftrocks.com/reducing-ios-build-times-by-using-interface-targets).

依賴 interface 要求應用程式喺運行時構建實現圖，並將依賴注入到需要佢嘅模組中。雖然 TMA 對點樣做冇特定要求，但我哋建議使用依賴注入解決方案或模式，或者唔會增加 build-time 間接層或使用非為此目的設計嘅平台 API 嘅解決方案。

## 產品類型 {#product-types}

構建模組時，你可以選擇 **library 同 framework**, 同 **靜態同動態連結** 作為 target。如果冇 Tuist，做呢個決定會複雜啲，因為你需要手動設定依賴圖。不過，多得 Tuist Projects，呢個已經唔再係問題。

我哋建議喺開發期間使用動態 library 或 framework，並使用 <.localized_link href="/guides/features/projects/synthesized-files#bundle-accessors">bundle accessors</.localized_link> 將 bundle 存取邏輯與 target 嘅 library 或 framework 性質解耦。呢個係快速編譯同確保 [SwiftUI Previews](https://developer.apple.com/documentation/swiftui/previews-in-xcode) 可靠運作嘅關鍵。而 release build 則使用靜態 library 或 framework 以確保應用程式快速啟動。你可以利用 <.localized_link href="/guides/features/projects/dynamic-configuration#configuration-through-environment-variables">dynamic configuration</.localized_link> 喺 generation-time 更改產品類型：

```bash
# You'll have to read the value of the variable from the manifest
# and use it to change the linking type
TUIST_PRODUCT_TYPE=static-library tuist generate
```

```swift
// You can place this in your manifest files or helpers
// and use the returned value when instantiating targets.
func productType() -> Product {
    if case let .string(productType) = Environment.productType {
        return productType == "static-library" ? .staticLibrary : .framework
    } else {
        return .framework
    }
}
```


> [!WARNING]
> **可合併 library**
>
> Apple 嘗試減輕喺靜態同動態 library 之間切換嘅繁瑣，方法係引入 [可合併 library](https://developer.apple.com/documentation/xcode/configuring-your-project-to-use-mergeable-libraries)。不過，咁會引入 build-time 非確定性，令你嘅 build 無法重現同更難優化，所以我哋唔建議使用。


## 程式碼 {#code}

TMA 對你模組嘅程式碼架構同模式冇特定要求。不過，我哋想根據我哋嘅經驗分享一啲貼士：

- **善用 compiler 非常好。** 過度依賴 compiler 可能會適得其反，並導致 previews 等一啲 Xcode 功能運作唔可靠。我哋建議使用 compiler 嚟強制執行良好實踐同及早捕捉錯誤，但唔好去到令程式碼更難閱讀同維護嘅地步。
- **謹慎使用 Swift Macros。** 佢哋可以非常強大，但亦會令程式碼更難閱讀同維護。
- **擁抱平台同語言，唔好將佢哋抽象化。** 嘗試構建複雜嘅抽象層可能會適得其反。平台同語言已經足夠強大，可以構建出色嘅應用程式而唔需要額外嘅抽象層。以良好嘅編程同設計模式作為參考嚟構建你嘅功能。


## 資源 {#resources}

- [構建 µFeatures](https://speakerdeck.com/pepibumur/building-ufeatures)
- [Framework Oriented Programming](https://speakerdeck.com/pepibumur/framework-oriented-programming-mobilization-dot-pl)
- [探索 frameworks 同 Swift 之旅](https://speakerdeck.com/pepibumur/a-journey-into-frameworks-and-swift)
- [利用 frameworks 加速我哋嘅 iOS 開發 - 第 1 部分](https://developers.soundcloud.com/blog/leveraging-frameworks-to-speed-up-our-development-on-ios-part-1)
- [Library Oriented Programming](https://academy.realm.io/posts/justin-spahr-summers-library-oriented-programming/)
- [建構現代框架](https://developer.apple.com/videos/play/wwdc2014/416/)
- [xcconfig 檔案非官方指南](https://pewpewthespells.com/blog/xcconfig_guide.html)
- [靜態與動態程式庫](https://pewpewthespells.com/blog/static_and_dynamic_libraries.html)
