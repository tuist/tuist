---
{
  "title": "模組化架構 (TMA)",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "了解模組化架構 (TMA) 以及如何使用它來建構你的專案結構。"
}
---
# 模組化架構 (TMA) {#the-modular-architecture-tma}

TMA 是一種應用程式架構方法，旨在實現可擴充性、最佳化建置與測試週期，並確保團隊遵循良好實踐。其核心理念是透過建構獨立的功能，並使用清晰簡潔的 API 將它們相互連接，來建構你的應用程式。

本指南介紹了該架構的原則，協助你識別並在不同層級中組織應用程式功能。如果你決定採用此架構，指南還會提供相關提示、工具與建議。

> [!NOTE]
> **µFeatures**
>
> 此架構先前被稱為 µFeatures。我們將其更名為模組化架構 (TMA)，以更好地反映其目的與背後的原則。


## 核心原則 {#core-principle}

開發者應該能夠 **建置、測試並嘗試** 其功能，且速度要快，獨立於主應用程式之外，同時確保 UI 預覽、程式碼自動完成和除錯等 Xcode 功能可靠運作。

## 什麼是模組 {#what-is-a-module}

模組代表一個應用程式功能，由以下五個目標組合而成（此處的目標指 Xcode 目標）：

- **原始碼:** 包含功能的原始碼 (Swift、Objective-C、C++、JavaScript...) 及其資源 (圖片、字型、分鏡腳本、xib)。
- **介面:** 這是一個伴隨的目標，包含該功能的公開介面與模型。
- **測試:** 包含功能的單元測試與整合測試。
- **測試資料:** 提供可用於測試與範例應用程式的測試資料。它還提供模組類別與協定的 mock，可供其他功能使用，我們稍後會看到。
- **範例:** 包含一個範例應用程式，開發者可以用它在特定條件下（不同語言、螢幕尺寸、設定）測試該功能。

我們建議遵循目標的命名慣例，你可以透過 Tuist 的 DSL 在專案中強制執行此規範。

| 目標 | 相依性 | 內容 |
| ---- | ---- | ---- |
| `Feature` | `FeatureInterface` | 原始碼與資源 |
| `FeatureInterface` | - | 公開介面與模型 |
| `FeatureTests` | `Feature`, `FeatureTesting` | 單元與整合測試 |
| `FeatureTesting` | `FeatureInterface` | 測試資料與 mock |
| `FeatureExample` | `FeatureTesting`, `Feature` | 範例應用程式 |

> [!TIP]
> **UI 預覽**
>
> `Feature` 可以將 `FeatureTesting` 用作 Development Asset 以支援 UI 預覽


> [!WARNING]
> **使用編譯器指示詞取代測試目標**
>
> 或者，你可以在編譯 `Debug` 版本時，使用編譯器指示詞將測試資料與 mock 包含在 `Feature` 或 `FeatureInterface` 目標中。這能簡化依賴圖，但最終會編譯出執行應用程式時不需要的程式碼。


## 為什麼要使用模組 {#why-a-module}

### 清晰簡潔的 API {#clear-and-concise-apis}

當所有應用程式原始碼都位於同一個 target 中時，很容易在程式碼中建立隱含的相依性，最終導致眾所周知的義大利麵式程式碼。一切高度耦合，狀態有時難以預測，引入新變更簡直是一場噩夢。當我們在獨立的 target 中定義功能時，需要設計公開 API 作為功能實作的一部分。我們需要決定哪些內容應該公開、功能應該如何被使用，以及哪些內容應該保持私有。這樣我們能更好地控制功能客戶端如何使用該功能，並透過設計安全的 API 來落實良好的實踐。

### 小型模組 {#small-modules}

[分而治之](https://en.wikipedia.org/wiki/Divide_and_conquer). 在小型模組中開發能讓你更專注，並隔離測試與驗證功能。此外，開發週期會快得多，因為我們可以進行更具選擇性的編譯，只編譯讓功能運作所需的元件。整個應用程式的編譯只在工作最後、需要將功能整合至應用程式時才需要。

### 可重用性 {#reusability}

我們鼓勵使用 framework 或函式庫在應用程式與其他產品（如擴充功能）之間重用程式碼。透過建置模組，重用程式碼變得非常簡單。我們可以建置 iMessage 擴充功能、Today 擴充功能或 watchOS 應用程式，只需組合現有模組並新增 _(必要時)_ 特定平台的 UI 層。

## 相依性 {#dependencies}

當一個模組相依於另一個模組時，它會宣告對其介面 target 的相依性。這有兩大好處。它可以防止模組的實作與另一個模組的實作耦合，並加速 clean build，因為只需編譯我們功能的實作，以及直接和傳遞相依性的介面。這種方法靈感來自 SwiftRock 的理念： [使用介面模組縮短 iOS 建置時間](https://swiftrocks.com/reducing-ios-build-times-by-using-interface-targets).

相依於介面要求應用程式在執行階段建置實作圖，並將依賴注入至需要它的模組中。雖然 TMA 對於具體實作方式沒有特定限制，但我們建議使用依賴注入解決方案或模式，或是避免增加建置時間間接層級、不使用非為此目的設計的平台 API 的解決方案。

## 產品類型 {#product-types}

建置模組時，你可以在 **函式庫與 framework**, 與 **靜態與動態連結** 之間做出選擇。如果沒有 Tuist，做出這個決定會稍微複雜一些，因為你需要手動設定相依性圖。不過，有了 Tuist Projects，這就不再是問題了。

我們建議在開發期間使用動態函式庫或 framework，並透過 <.localized_link href="/guides/features/projects/synthesized-files#bundle-accessors">bundle accessors</.localized_link> 將 bundle 存取邏輯與 target 的函式庫或 framework 性質解耦。這是實現快速編譯並確保 [SwiftUI Previews](https://developer.apple.com/documentation/swiftui/previews-in-xcode) 可靠運作。並在正式版建置中使用靜態函式庫或 framework，以確保應用程式快速啟動。你可以利用 <.localized_link href="/guides/features/projects/dynamic-configuration#configuration-through-environment-variables">dynamic configuration</.localized_link> 在產生時變更產品類型：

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
> **可合併函式庫**
>
> Apple 試圖透過引入 [可合併函式庫](https://developer.apple.com/documentation/xcode/configuring-your-project-to-use-mergeable-libraries)來減輕在靜態與動態函式庫之間切換的繁瑣程度。然而，這會引入建置時的不確定性，使你的建置無法重現且更難最佳化，因此我們不建議使用它。


## 程式碼 {#code}

TMA 對模組的程式碼架構與模式沒有特定限制。不過，我們想根據經驗分享一些建議：

- **善用編譯器非常棒。** 過度依賴編譯器可能會適得其反，並導致 Previews 等部分 Xcode 功能運作不穩定。我們建議使用編譯器來落實良好實踐並及早發現錯誤，但不要過度到讓程式碼更難閱讀與維護。
- **謹慎使用 Swift Macros。** 它們非常強大，但也可能讓程式碼更難閱讀與維護。
- **擁抱平台與語言，不要過度抽象化。** 試圖設計複雜的抽象層可能會適得其反。平台與語言本身已經足夠強大，無需額外的抽象層即可建置出色的應用程式。請以良好的程式設計與設計模式為參考來建置你的功能。


## 資源 {#resources}

- [建置 µFeatures](https://speakerdeck.com/pepibumur/building-ufeatures)
- [Framework 導向程式設計](https://speakerdeck.com/pepibumur/framework-oriented-programming-mobilization-dot-pl)
- [探索 Framework 與 Swift 之旅](https://speakerdeck.com/pepibumur/a-journey-into-frameworks-and-swift)
- [善用 Framework 加速 iOS 開發 - 第 1 部分](https://developers.soundcloud.com/blog/leveraging-frameworks-to-speed-up-our-development-on-ios-part-1)
- [函式庫導向程式設計](https://academy.realm.io/posts/justin-spahr-summers-library-oriented-programming/)
- [建置現代框架](https://developer.apple.com/videos/play/wwdc2014/416/)
- [xcconfig 檔案非官方指南](https://pewpewthespells.com/blog/xcconfig_guide.html)
- [靜態與動態函式庫](https://pewpewthespells.com/blog/static_and_dynamic_libraries.html)
