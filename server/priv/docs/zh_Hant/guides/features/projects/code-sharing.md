---
{
  "title": "程式碼共用",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "瞭解如何跨 manifest 檔案共用程式碼，以減少重複並確保一致性"
}
---
# 程式碼共用 {#code-sharing}

在使用 Xcode 處理大型專案時，其中一個不便之處是它不允許複用專案元素，只能透過 `.xcconfig` 檔案複用建置設定。能夠複用專案定義有以下幾個好處：

- 它簡化了 **維護工作** ，因為只需在一處套用變更，所有專案就會自動獲得更新。
- 它使得定義 **規範** 成為可能，新專案可以遵循這些規範。
- 專案更加 **一致** ，因此因不一致而導致建置失敗的機率大幅降低。
- 新增專案變得輕而易舉，因為我們可以複用現有的邏輯。

在 Tuist 中，得益於 **專案描述輔助工具**.

> [!TIP]
> **Tuist 的獨特優勢**
>
> 許多組織喜歡 Tuist，因為他們認為專案描述輔助工具提供了一個平台，讓平台團隊可以將自己的規範編碼，並創造出專屬的專案描述語言。例如，基於 YAML 的專案產生器必須開發自己專有的 YAML 範本解決方案，或者迫使組織在其基礎上建構自己的工具。


## 專案描述輔助工具 {#project-description-helpers}

專案描述輔助工具是 Swift 檔案，會被編譯成一個名為 `ProjectDescriptionHelpers` 的模組，manifest 檔案可以匯入該模組。該模組透過收集 `Tuist/ProjectDescriptionHelpers` 目錄中的所有檔案來編譯。

你可以在檔案頂部新增 import 語句，將其匯入到你的 manifest 檔案中：

```swift
// Project.swift
import ProjectDescription
import ProjectDescriptionHelpers
```

`ProjectDescriptionHelpers` 可在以下 manifest 中使用：
- `Project.swift`
- `Package.swift` (僅在啟用 `#TUIST` 編譯器旗標時可用)
- `Workspace.swift`

## 範例 {#example}

以下程式碼片段包含了一個範例，展示我們如何擴充 `Project` 模型以新增靜態建構子，以及如何從 `Project.swift` 檔案中使用它們：

::: code-group
```swift [Tuist/Project+Templates.swift]
import ProjectDescription

extension Project {
  public static func featureFramework(name: String, dependencies: [TargetDependency] = []) -> Project {
    return Project(
        name: name,
        targets: [
            .target(
                name: name,
                destinations: .iOS,
                product: .framework,
                bundleId: "dev.tuist.\(name)",
                infoPlist: "\(name).plist",
                sources: ["Sources/\(name)/**"],
                resources: ["Resources/\(name)/**",],
                dependencies: dependencies
            ),
            .target(
                name: "\(name)Tests",
                destinations: .iOS,
                product: .unitTests,
                bundleId: "dev.tuist.\(name)Tests",
                infoPlist: "\(name)Tests.plist",
                sources: ["Sources/\(name)Tests/**"],
                resources: ["Resources/\(name)Tests/**",],
                dependencies: [.target(name: name)]
            )
        ]
    )
  }
}
```

```swift {2} [Project.swift]
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project.featureFramework(name: "MyFeature")
```
<!-- -->
:::

> [!TIP]
> **建立規範的工具**
>
> 請注意，我們如何透過該函式定義關於 target 名稱、bundle 識別碼和資料夾結構的規範。

