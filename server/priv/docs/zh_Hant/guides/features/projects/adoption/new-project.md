---
{
  "title": "建立新專案",
  "titleTemplate": ":title · 導入 · 專案 · 功能 · 指南 · Tuist",
  "description": "了解如何使用 Tuist 建立新專案。"
}
---
# 建立新專案 {#create-a-new-project}

使用 Tuist 啟動新專案最直接的方法是使用 `tuist init` 指令。此指令會啟動互動式 CLI，引導你完成專案設定。出現提示時，請確保選擇建立「生成的專案」的選項。

接著，你可以執行 `tuist edit` 來<.localized_link href="/guides/features/projects/editing">編輯專案</.localized_link>，Xcode 會開啟一個專案供你進行編輯。產生的檔案之一是 `Project.swift`，其中包含你的專案定義。如果你熟悉 Swift Package Manager，可以將其視為 `Package.swift`，只是採用了 Xcode 專案的慣用語。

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

> [!NOTE]
> 我們刻意保持可用範本清單簡短，以最小化維護開銷。如果你想建立不代表應用程式的專案（例如框架），可以使用 `tuist init` 作為起點，然後修改生成的專案以符合你的需求。


## 手動建立專案 {#manually-creating-a-project}

或者，你可以手動建立專案。我們建議僅在你已經熟悉 Tuist 及其概念時才這麼做。你需要做的第一件事是為專案結構建立額外的目錄：

```bash
mkdir MyFramework
cd MyFramework
```

然後建立 `Tuist.swift` 檔案，用於設定 Tuist 並讓 Tuist 用來判斷專案的根目錄，以及建立 `Project.swift` 檔案，用於宣告你的專案：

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

> [!WARNING]
> Tuist 使用 `Tuist/` 目錄來判斷專案的根目錄，並從該處透過 glob 匹配目錄以尋找其他 manifest 檔案。我們建議使用你慣用的編輯器建立這些檔案，之後就可以使用 `tuist edit` 在 Xcode 中編輯專案。

