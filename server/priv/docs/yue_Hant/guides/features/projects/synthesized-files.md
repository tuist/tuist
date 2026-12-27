---
{
  "title": "合成檔案",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "了解 Tuist 專案中的合成檔案。"
}
---
# 合成檔案 {#synthesized-files}

Tuist 可以喺生成時產生檔案同程式碼，為管理同處理 Xcode 專案帶來便利。喺呢一頁，你會了解呢個功能，以及點樣喺你嘅專案中使用佢。

## 目標資源 {#target-resources}

Xcode 專案支援將資源加入至 target。不過，佢哋會為團隊帶來幾個挑戰，特別係處理模組化專案時，因為來源同資源經常需要搬嚟搬去：

- **執行時期存取不一致**: 資源最終存放喺最終產品嘅邊個位置，以及你點樣存取佢哋，取決於 target 產品。例如，如果你嘅 target 代表一個應用程式，資源會被複製到應用程式 bundle 入面。這會導致存取資源嘅程式碼對 bundle 結構作出假設，這並唔理想，因為佢會令程式碼更難理解，亦令資源更難搬遷。
- **唔支援資源嘅產品**: 有某啲產品例如靜態函式庫並唔係 bundle，因此唔支援資源。正因如此，你要么轉用其他產品類型，例如 framework，這可能會為你嘅專案或應用程式增加額外開銷。例如，靜態 framework 會靜態連結到最終產品，並且需要一個 build phase 嚟專門將資源複製到最終產品。或者使用動態 framework，Xcode 會將二元檔同資源都複製到最終產品入面，但這會增加應用程式嘅啟動時間，因為 framework 需要動態載入。
- **容易出現執行時期錯誤**: 資源係透過佢哋嘅名稱同副檔名（字串）嚟識別。因此，任何拼寫錯誤都會導致嘗試存取資源時出現執行時期錯誤。這並唔理想，因為呢啲錯誤無法喺編譯時被捕捉，並可能導致正式版崩潰。

Tuist 透過 **合成統一介面嚟存取 bundle 同資源** ，將實現細節抽象化。

> [!WARNING]
> **建議**
>
> 雖然透過 Tuist 合成介面存取資源並非強制要求，但我哋建議咁做，因為咁樣可以令程式碼更易理解，資源亦更易搬遷。


## 資源 {#resources}

Tuist 提供介面，讓你用 Swift 宣告 `Info.plist` 或 entitlements 等檔案嘅內容。
這有助於確保跨 target 同專案嘅一致性，
並利用編譯器喺編譯時捕捉問題。
你亦可以建立自己嘅抽象化嚟建模內容，並喺唔同 target 同專案之間共用。

當你嘅專案生成時，
Tuist 會合成呢啲檔案嘅內容，並將佢哋寫入相對於定義佢哋嘅專案目錄嘅 `Derived` 目錄中。

> [!TIP]
> **將 Derived 目錄加入 .gitignore**
>
> 我哋建議將 `Derived` 目錄加入至你專案嘅 `.gitignore` 檔案中。


## Bundle 存取子 {#bundle-accessors}

Tuist 會合成一個介面，嚟存取包含 target 資源嘅 bundle。

### Swift {#swift}

Target 會包含一個 `Bundle` 類型嘅 extension，嚟公開 bundle：

```swift
let bundle = Bundle.module
```

### Objective-C {#objectivec}

喺 Objective-C 中，你會獲得一個 `{Target}Resources` 介面嚟存取 bundle：

```objc
NSBundle *bundle = [MyFeatureResources bundle];
```

> [!WARNING]
> **內部 target 嘅限制**
>
> 目前，Tuist 唔會為只包含 Objective-C 來源嘅內部 target 生成資源 bundle 存取子。呢個係一個已知限制，可喺以下 issue 追蹤： [issue #6456](https://github.com/tuist/tuist/issues/6456).


> [!TIP]
> **透過 bundle 喺函式庫中支援資源**
>
> 如果 target 產品（例如函式庫）唔支援資源，Tuist 會將資源包含喺產品類型為 `bundle` 嘅 target 中，確保佢最終會存在於最終產品入面，並且介面指向正確嘅 bundle。呢啲合成嘅 bundle 會自動標記為 `tuist:synthesized`，並繼承其父 target 嘅所有標籤，讓你可以喺 <.localized_link href="/guides/features/projects/metadata-tags#system-tags">快取設定檔</.localized_link> 中針對佢哋進行設定.


## 資源存取器 {#resource-accessors}

資源透過字串以名稱和副檔名來識別。呢個做法唔係最理想，因為編譯時無法檢查出錯誤，可能會導致正式版崩潰。為咗避免呢個問題，Tuist 整合咗 [SwiftGen](https://github.com/SwiftGen/SwiftGen) 入專案生成流程，合成一個存取資源嘅介面。咁樣你就可以放心存取資源，並利用編譯器嚟捕捉任何問題。

Tuist 內置咗 [範本](https://github.com/tuist/tuist/tree/main/cli/Sources/TuistGenerator/Templates) 預設為以下資源類型合成存取器：

| 資源類型 | 合成檔案 |
| --- | ---- |
| 圖片和顏色 | `Assets+{Target}.swift` |
| 字串 | `Strings+{Target}.swift` |
| Plists | `{NameOfPlist}.swift` |
| 字型 | `Fonts+{Target}.swift` |
| 檔案 | `Files+{Target}.swift` |

> 注意：你可以透過將 `disableSynthesizedResourceAccessors` 選項傳入專案選項，喺每個專案嘅基礎上停用資源存取器嘅合成功能。

### 自訂範本 {#custom-templates}

如果你想提供自己嘅範本嚟為其他資源類型合成存取器，
呢啲類型必須受 [SwiftGen](https://github.com/SwiftGen/SwiftGen),
支援，你可以喺 `Tuist/ResourceSynthesizers/{name}.stencil` 建立佢哋，,
其中名稱係資源嘅駝峰命名版本。

| 資源 | 範本名稱 |
| --- | --- |
| strings | `Strings.stencil` |
| assets | `Assets.stencil` |
| plists | `Plists.stencil` |
| fonts | `Fonts.stencil` |
| coreData | `CoreData.stencil` |
| interfaceBuilder | `InterfaceBuilder.stencil` |
| json | `JSON.stencil` |
| yaml | `YAML.stencil` |
| files | `Files.stencil` |

如果你想設定要合成存取器嘅資源類型列表，
你可以使用 `Project.resourceSynthesizers` 屬性，傳入你想使用嘅資源合成器列表：

```swift
let project = Project(name: "App", resourceSynthesizers: [.strings(), .fonts()])
```

> [!NOTE]
> **參考**
>
> 你可以查看 [呢個範例](https://github.com/tuist/tuist/tree/main/examples/xcode/generated_ios_app_with_templates) 嚟了解如何使用自訂範本為資源合成存取器。

