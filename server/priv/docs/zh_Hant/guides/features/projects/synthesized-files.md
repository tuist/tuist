---
{
  "title": "合成檔案",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "了解 Tuist 專案中的合成檔案。"
}
---
# 合成檔案 {#synthesized-files}

Tuist 可以在生成時產生檔案和程式碼，為管理和使用 Xcode 專案帶來便利。在本頁中，你將了解此功能以及如何在專案中使用它。

## 目標資源 {#target-resources}

Xcode 專案支援將資源新增至目標。然而，這會為團隊帶來一些挑戰，特別是在處理模組化專案時，來源和資源經常需要移動：

- **執行時期存取不一致**: 資源最終存放在最終產品中的位置以及存取方式取決於目標產品。例如，如果你的目標代表應用程式，資源會被複製到應用程式套件中。這會導致存取資源的程式碼對套件結構做出假設，這並不理想，因為它會使程式碼更難理解，且資源難以移動。
- **不支援資源的產品**: 有些產品（如靜態函式庫）不是套件，因此不支援資源。因此，你必須改用其他產品類型，例如框架，這可能會為專案或應用程式增加一些額外負擔。例如，靜態框架會靜態連結至最終產品，且需要建置階段才能將資源複製到最終產品。或者是動態框架，Xcode 會將二進位檔和資源都複製到最終產品中，但這會增加應用程式的啟動時間，因為框架需要動態載入。
- **容易發生執行時期錯誤**: 資源透過其名稱和副檔名（字串）來識別。因此，其中任何拼字錯誤都會導致在嘗試存取資源時發生執行時期錯誤。這並不理想，因為它無法在編譯時期被發現，並可能導致正式版崩潰。

Tuist 透過 **合成統一的介面來存取套件和資源** 以隱藏實作細節。

> [!WARNING]
> **建議**
>
> 雖然透過 Tuist 合成的介面存取資源並非強制要求，但我們建議這樣做，因為它能使程式碼更易於理解，且資源更易於移動。


## 資源 {#resources}

Tuist 提供介面，讓你可以使用 Swift 宣告 `Info.plist` 或權限等檔案的內容。
這有助於確保目標和專案之間的一致性，
並利用編譯器在編譯時期發現問題。
你還可以建立自己的抽象層來為內容建模，並在目標和專案之間共用。

當你的專案生成時，
Tuist 會合成這些檔案的內容，並將它們寫入相對於定義該專案之目錄的 `Derived` 目錄中。

> [!TIP]
> **將 Derived 目錄加入 Gitignore**
>
> 我們建議將 `Derived` 目錄新增至專案的 `.gitignore` 檔案中。


## 套件存取子 {#bundle-accessors}

Tuist 會合成一個介面，用於存取包含目標資源的套件。

### Swift {#swift}

目標將包含 `Bundle` 類型的擴充，以公開該套件：

```swift
let bundle = Bundle.module
```

### Objective-C {#objectivec}

在 Objective-C 中，你將獲得 `{Target}Resources` 介面來存取套件：

```objc
NSBundle *bundle = [MyFeatureResources bundle];
```

> [!WARNING]
> **內部目標的限制**
>
> 目前，Tuist 不會為僅包含 Objective-C 來源的內部目標產生資源套件存取子。這是一個已知的限制，記錄於 [issue #6456](https://github.com/tuist/tuist/issues/6456).


> [!TIP]
> **透過套件在函式庫中支援資源**
>
> 如果目標產品（例如函式庫）不支援資源，Tuist 會將資源包含在產品類型為 `bundle` 的目標中，確保它們最終會出現在最終產品中，且介面指向正確的套件。這些合成的套件會自動標記為 `tuist:synthesized`，並繼承其父目標的所有標籤，讓你可以在<.localized_link href="/guides/features/projects/metadata-tags#system-tags">快取設定檔</.localized_link>中針對它們進行設定.


## 資源存取子 {#resource-accessors}

資源透過字串以其名稱和副檔名來識別。這並不理想，因為編譯時期無法檢查出錯誤，且可能導致正式版崩潰。為了避免這種情況，Tuist 整合了 [SwiftGen](https://github.com/SwiftGen/SwiftGen) 至專案生成流程中，以合成存取資源的介面。藉此，你可以放心地存取資源，並利用編譯器來捕捉任何問題。

Tuist 包含 [範本](https://github.com/tuist/tuist/tree/main/cli/Sources/TuistGenerator/Templates) 來預設為以下資源類型合成存取子：

| 資源類型 | 合成檔案 |
| --- | ---- |
| 圖片與顏色 | `Assets+{Target}.swift` |
| 字串 | `Strings+{Target}.swift` |
| Plists | `{NameOfPlist}.swift` |
| 字型 | `Fonts+{Target}.swift` |
| 檔案 | `Files+{Target}.swift` |

> 注意：你可以透過將 `disableSynthesizedResourceAccessors` 選項傳遞至專案選項，以逐一專案的方式停用資源存取子的合成。

### 自訂範本 {#custom-templates}

如果你想提供自己的範本來為其他資源類型合成存取子，
這些類型必須受 [SwiftGen](https://github.com/SwiftGen/SwiftGen),
支援，你可以在 `Tuist/ResourceSynthesizers/{name}.stencil` 建立它們，,
其中名稱為資源的駝峰命名版本。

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

如果你想設定要合成存取子的資源類型清單，
你可以使用 `Project.resourceSynthesizers` 屬性並傳入要使用的資源合成器清單：

```swift
let project = Project(name: "App", resourceSynthesizers: [.strings(), .fonts()])
```

> [!NOTE]
> **參考資料**
>
> 你可以查看 [此範例](https://github.com/tuist/tuist/tree/main/examples/xcode/generated_ios_app_with_templates) 以了解如何使用自訂範本為資源合成存取子的範例。

