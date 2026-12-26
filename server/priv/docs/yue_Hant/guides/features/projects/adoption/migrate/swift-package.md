---
{
  "title": "遷移 Swift Package",
  "titleTemplate": ":title · 遷移 · 採用 · 專案 · 功能 · 指南 · Tuist",
  "description": "從 Swift Package Manager 專案管理遷移到 Tuist。"
}
---
# 遷移 Swift Package {#migrate-a-swift-package}

Swift Package Manager 最初係為 Swift 程式碼而設嘅依賴管理器，但無意中變成咗解決專案管理同支援 Objective-C 等其他編程語言嘅工具。由於呢個工具嘅設計初衷唔同，要用佢嚟大規模管理專案會相當困難，因為佢缺乏 Tuist 所提供嘅靈活性、效能同能力。呢點喺 [Bumble 擴展 iOS 規模](https://medium.com/bumble-tech/scaling-ios-at-bumble-239e0fa009f2) 文章中，當中包含以下比較 Swift Package Manager 同原生 Xcode 專案效能嘅表格：

<img style="max-width: 400px;" alt="A table that compares the regression in performance when using SPM over native Xcode projects" src="/images/guides/start/migrate/performance-table.webp">

我哋經常遇到有開發者同機構質疑 Tuist 嘅必要性，認為 Swift Package Manager 可以擔當類似嘅專案管理角色。有啲人嘗試遷移，但後來先發現開發者體驗大幅倒退。例如，重新命名一個檔案可能要花長達 15 秒嚟重新索引。15 秒！

**Apple 會唔會將 Swift Package Manager 打造成專為大規模而設嘅專案管理器，目前仲未確定。** 不過，我哋冇睇到任何呢方面嘅跡象。事實剛剛相反。佢哋正做出受 Xcode 啟發嘅決定，例如透過隱式設定嚟達致便利，而 <.localized_link href="/guides/features/projects/cost-of-convenience">正如你所知，</.localized_link> 係大規模複雜化嘅根源。我哋認為 Apple 需要回歸第一性原理，重新檢視啲作為依賴管理器合理但作為專案管理器唔合理嘅決定，例如使用編譯語言作為定義專案嘅介面。

> [!TIP]
> **將 SwiftPM 僅作為依賴管理器**
>
> Tuist 將 Swift Package Manager 視為依賴管理器，而且佢係一個好好嘅依賴管理器。我哋用佢嚟解析同構建依賴。我哋唔會用佢嚟定義專案，因為佢唔係為呢個目的而設計。如需並排比較，請參閱 [Swift Package Manager 對比 Tuist](https://tuist.dev/compare/swift-package-manager).


## 從 Swift Package Manager 遷移到 Tuist {#migrating-from-swift-package-manager-to-tuist}

Swift Package Manager 同 Tuist 之間嘅相似之處令遷移過程相當直接。主要分別在於你會使用 Tuist 嘅 DSL 嚟定義專案，而唔係 `Package.swift`.

首先，喺你嘅 `Package.swift` 檔案旁邊建立一個 `Project.swift` 檔案。`Project.swift` 檔案會包含你專案嘅定義。以下係一個 `Project.swift` 檔案嘅例子，入面定義咗一個得一個 target 嘅專案：

```swift
import ProjectDescription

let project = Project(
    name: "App",
    targets: [
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.App",
            sources: ["Sources/**/*.swift"]*
        ),
    ]
)
```

有幾點要注意：

- **ProjectDescription**: 你唔會使用 `PackageDescription`，而係使用 `ProjectDescription`.
- **Project:** 你唔會匯出一個 `package` 實例，而係匯出一個 `project` 實例。
- **Xcode language:** 你用嚟定義專案嘅基本元素模仿咗 Xcode 嘅語言，所以你會搵到 schemes、targets 同 build phases 等元素。

然後建立一個包含以下內容嘅 `Tuist.swift` 檔案：

```swift
import ProjectDescription

let tuist = Tuist()
```

`Tuist.swift` 包含你專案嘅設定，佢嘅路徑會作為參考用嚟決定專案嘅根目錄。你可以查閱<.localized_link href="/guides/features/projects/directory-structure">目錄結構</.localized_link>文件，深入了解 Tuist 專案嘅結構。

## 編輯專案 {#editing-the-project}

你可以使用 <.localized_link href="/guides/features/projects/editing">`tuist edit`</.localized_link> 嚟喺 Xcode 入面編輯專案。呢個指令會產生一個 Xcode 專案，你可以開啟佢並開始工作。

```bash
tuist edit
```

視乎專案嘅大小，你可以考慮一次過或者逐步使用。我哋建議由一個細專案開始，熟悉下 DSL 同工作流程。我哋嘅建議係永遠從最被依賴嘅 target 開始，一路向上做到最頂層嘅 target。
