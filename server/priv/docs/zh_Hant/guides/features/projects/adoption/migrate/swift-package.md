---
{
  "title": "遷移 Swift Package",
  "titleTemplate": ":title · 遷移 · 採用 · 專案 · 功能 · 指南 · Tuist",
  "description": "從 Swift Package Manager 專案管理遷移至 Tuist。"
}
---
# 遷移 Swift Package {#migrate-a-swift-package}

Swift Package Manager 最初是作為 Swift 程式碼的相依性管理工具而誕生，卻意外地承擔起管理專案及支援 Objective-C 等其他程式語言的任務。由於該工具的設計初衷並非如此，在擴展規模時使用它來管理專案會面臨挑戰，因為它缺乏 Tuist 所提供的彈性、效能與強大功能。這在 [Bumble 的 iOS 擴展之路](https://medium.com/bumble-tech/scaling-ios-at-bumble-239e0fa009f2) 一文中得到了充分體現，該文章包含以下比較 Swift Package Manager 與原生 Xcode 專案效能的表格：

<img style="max-width: 400px;" alt="A table that compares the regression in performance when using SPM over native Xcode projects" src="/images/guides/start/migrate/performance-table.webp">

我們經常遇到一些開發者和組織質疑 Tuist 的必要性，認為 Swift Package Manager 可以承擔類似的專案管理工作。有些人嘗試遷移，後來卻發現開發者體驗顯著下降。例如，重新命名一個檔案可能需要長達 15 秒的時間來重新建立索引。15 秒！

**Apple 是否會將 Swift Package Manager 打造成專為擴展規模設計的專案管理工具，目前仍是未知數。** 然而，我們並沒有看到任何這方面的跡象。事實上，情況恰恰相反。他們正在做出借鑑 Xcode 的決策，例如透過隱含設定來實現便利性，而這 <.localized_link href="/guides/features/projects/cost-of-convenience">正如你所知，</.localized_link> 正是大規模開發時產生複雜問題的根源。我們認為 Apple 需要回歸第一性原理，重新審視一些作為相依性管理工具合理但作為專案管理工具卻不合理的決策，例如使用編譯語言作為定義專案的介面。

> [!TIP]
> **將 SwiftPM 僅作為相依性管理工具**
>
> Tuist 將 Swift Package Manager 視為相依性管理工具，而且它在這方面表現出色。我們使用它來解析相依性並進行建置。我們不使用它來定義專案，因為它並非為此而設計。如需並排比較，請參閱 [Swift Package Manager 與 Tuist 的比較](https://tuist.dev/compare/swift-package-manager).


## 從 Swift Package Manager 遷移至 Tuist {#migrating-from-swift-package-manager-to-tuist}

Swift Package Manager 與 Tuist 的相似之處使遷移過程十分直接。主要差異在於你將使用 Tuist 的 DSL 來定義專案，而不是使用 `Package.swift`.

首先，在 `Package.swift` 檔案旁邊建立一個 `Project.swift` 檔案。`Project.swift` 檔案將包含你的專案定義。以下是定義單一 target 的 `Project.swift` 檔案範例：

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

需要注意以下幾點：

- **ProjectDescription**: 你將使用 `ProjectDescription` 而不是 `PackageDescription`.
- **Project：** 你將匯出 `project` 執行個體，而不是 `package` 執行個體。
- **Xcode 語言：** 你用來定義專案的基礎建構模組模擬了 Xcode 的語言，因此你會發現配置、目標和建置階段等元素。

接著，建立一個包含以下內容的 `Tuist.swift` 檔案：

```swift
import ProjectDescription

let tuist = Tuist()
```

`Tuist.swift` 包含專案設定，其路徑可作為判斷專案根目錄的參考。你可以參閱<.localized_link href="/guides/features/projects/directory-structure">目錄結構</.localized_link>文件，以進一步了解 Tuist 專案的結構。

## 編輯專案 {#editing-the-project}

你可以使用 <.localized_link href="/guides/features/projects/editing">`tuist edit`</.localized_link> 在 Xcode 中編輯專案。該指令會產生一個 Xcode 專案，你可以開啟它並開始工作。

```bash
tuist edit
```

根據專案的規模，你可以考慮一次性遷移或逐步遷移。我們建議從一個小專案開始，以熟悉 DSL 和工作流程。我們的建議是始終從最被依賴的 target 開始，一路向上處理到最上層的 target。
