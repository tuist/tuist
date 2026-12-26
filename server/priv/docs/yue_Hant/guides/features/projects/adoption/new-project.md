---
{
  "title": "建立新專案",
  "titleTemplate": ":title · 導入 · 專案 · 功能 · 指南 · Tuist",
  "description": "了解如何使用 Tuist 建立新專案。"
}
---
# 建立新專案 {#create-a-new-project}

用 Tuist 開始新專案最直接嘅方法係執行 `tuist init` 指令。呢個指令會啟動互動式 CLI 引導你設定專案。出現提示時，請記得揀選建立「生成專案」嘅選項。

之後你可以執行 `tuist edit` 嚟<.localized_link href="/guides/features/projects/editing">編輯專案</.localized_link>，Xcode 會開啟一個專案等你進行編輯。其中一個生成嘅檔案係 `Project.swift`，入面包含你專案嘅定義。如果你熟悉 Swift Package Manager，可以將佢理解為 `Package.swift`，只係採用咗 Xcode 專案嘅術語。

::: code-group
```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "MyApp",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.MyApp",
            infoPlist: .extendingDefault(
                with: [
                    "UILaunchScreen": [
                        "UIColorName": "",
                        "UIImageName": "",
                    ],
                ]
            ),
            sources: ["MyApp/Sources/**"],
            resources: ["MyApp/Resources/**"],
            dependencies: []
        ),
        .target(
            name: "MyAppTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.MyAppTests",
            infoPlist: .default,
            sources: ["MyApp/Tests/**"],
            resources: [],
            dependencies: [.target(name: "MyApp")]
        ),
    ]
)
```
<!-- -->
:::

> [注意]
> 我哋特意將可用範本嘅清單保持簡短，以減少維護開銷。如果你想建立一個唔係應用程式嘅專案，例如框架，你可以用 `tuist init` 作為起點，然後修改生成嘅專案嚟配合你嘅需求。


## 手動建立專案 {#manually-creating-a-project}

另外，你都可以手動建立專案。我哋建議只喺你已經熟悉 Tuist 同佢嘅概念時先咁做。你首先要做嘅係為專案結構建立額外嘅目錄：

```bash
mkdir MyFramework
cd MyFramework
```

然後建立 `Tuist.swift` 檔案，用嚟設定 Tuist 並讓 Tuist 用來判斷專案嘅根目錄，同時建立 `Project.swift` 檔案，用嚟宣告你嘅專案：

::: code-group
```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyFramework",
    targets: [
        .target(
            name: "MyFramework",
            destinations: .macOS,
            product: .framework,
            bundleId: "dev.tuist.MyFramework",
            sources: ["MyFramework/Sources/**"],
            dependencies: []
        )
    ]
)
```
```swift [Tuist.swift]
import ProjectDescription

let tuist = Tuist()
```
<!-- -->
:::

> [警告]
> Tuist 會用 `Tuist/` 目錄嚟判斷你專案嘅根目錄，然後從嗰度開始遍歷目錄搵其他 manifest 檔案。我哋建議用你慣用嘅編輯器建立呢啲檔案，之後你就可以用 `tuist edit` 喺 Xcode 入面編輯專案。

