---
{
  "title": "程式碼共用",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "了解如何跨 manifest 檔案共用程式碼，以減少重複並確保一致性"
}
---
# 程式碼共用 {#code-sharing}

當我哋將 Xcode 用於大型專案時，其中一個不便之處係佢唔允許重用專案元素，除咗透過 `.xcconfig` 檔案重用建置設定之外。能夠重用專案定義有以下好處：

- 佢令 **維護** 更加輕鬆，因為只需喺一個地方套用變更，所有專案就會自動接收變更。
- 佢令定義 **慣例** 成為可能，新專案可以遵循呢啲慣例。
- 專案會更加 **一致** ，因此因為不一致而導致建置失敗嘅機會大幅降低。
- 新增專案變得簡單，因為我哋可以重用現有邏輯。

喺 Tuist 中，多得 **專案描述輔助工具**.

> [!TIP]
> **Tuist 嘅獨特優勢**
>
> 許多機構喜歡 Tuist，因為佢哋認為專案描述輔助工具係一個平台，俾平台團隊將佢哋自己嘅慣例編寫成程式碼，並創造自己嘅語言嚟描述專案。例如，基於 YAML 嘅專案產生器必須想出自己專屬嘅 YAML 範本解決方案，或者迫使機構基於佢哋嚟建構工具。


## 專案描述輔助工具 {#project-description-helpers}

專案描述輔助工具係 Swift 檔案，會編譯成一個名為 `ProjectDescriptionHelpers` 嘅模組，manifest 檔案可以匯入呢個模組。呢個模組係透過收集 `Tuist/ProjectDescriptionHelpers` 目錄中嘅所有檔案嚟編譯嘅。

你可以喺檔案頂部加入 import 語句，將佢哋匯入你嘅 manifest 檔案：

```swift
// Project.swift
import ProjectDescription
import ProjectDescriptionHelpers
```

`ProjectDescriptionHelpers` 可用於以下 manifest：
- `Project.swift`
- `Package.swift`（僅喺 `#TUIST` 編譯器旗標下可用）
- `Workspace.swift`

## 範例 {#example}

以下片段包含一個範例，說明我哋點樣擴展 `Project` 模型以加入靜態建構函式，以及點樣從 `Project.swift` 檔案使用佢哋：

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
> **建立慣例嘅工具**
>
> 請注意，我哋點樣透過呢個函式定義 target 名稱、bundle identifier 同資料夾結構嘅慣例。

