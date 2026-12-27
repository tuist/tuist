---
{
  "title": "資訊清單",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "定義 Tuist 專案、工作區與生成設定的資訊清單檔案。"
}
---
# 資訊清單 {#manifests}

Tuist 預設使用 Swift 檔案作為定義專案與工作區，以及設定生成流程的主要方式。這些檔案在文件中被稱為 **資訊清單檔案** 整份文件中。

使用 Swift 的決定是受到 [Swift Package Manager](https://www.swift.org/documentation/package-manager/)的啟發，它同樣使用 Swift 檔案來定義套件。得益於 Swift 的使用，我們可以利用編譯器來驗證內容的正確性，並在不同的資訊清單檔案之間重用程式碼，同時借助語法標示、自動補全和驗證功能，利用 Xcode 提供一流的編輯體驗。

> [!NOTE]
> **快取**
>
> 由於資訊清單檔案是需要編譯的 Swift 檔案，Tuist 會快取編譯結果以加快解析流程。因此，你會注意到第一次執行 Tuist 時，生成專案可能需要較長的時間。後續的執行會更快。


## Project.swift {#projectswift}

此 [`Project.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/project) 資訊清單會宣告一個 Xcode 專案。該專案會生成在資訊清單檔案所在的同一目錄中，名稱由 `name` 屬性指定。

```swift
// Project.swift
let project = Project(
    name: "App",
    targets: [
        // ....
    ]
)
```


> [!WARNING]
> **根變數**
>
> 資訊清單根層級唯一允許的變數是 `let project = Project(...)`。如果你需要在資訊清單的各個部分重用程式碼，可以使用 Swift 函式。


## Workspace.swift {#workspaceswift}

預設情況下，Tuist 會生成一個 [Xcode 工作區](https://developer.apple.com/documentation/xcode/projects-and-workspaces) ，其中包含正在生成的專案及其相依性的專案。如果出於任何原因你想要自訂工作區以新增其他專案或包含檔案與群組，可以透過定義一個 [`Workspace.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/workspace) 資訊清單來實現。

```swift
// Workspace.swift
import ProjectDescription

let workspace = Workspace(
    name: "App-Workspace",
    projects: [
        "./App", // Path to directory containing the Project.swift file
    ]
)
```

> [!NOTE]
> Tuist 會解析相依性圖形，並將相依性的專案包含在工作區中。你不需要手動包含它們。這是建置系統正確解析相依性所必需的。


### 多專案或單專案 {#multi-or-monoproject}

一個常見的問題是應該在工作區中使用單個專案還是多個專案。在沒有 Tuist 的世界裡，單專案設定會導致頻繁的 Git 衝突，因此鼓勵使用工作區。然而，由於我們不建議將 Tuist 生成的 Xcode 專案包含在 Git 儲存庫中，因此 Git 衝突不是問題。因此，在工作區中使用單個專案還是多個專案的決定取決於你。

在 Tuist 專案中，我們傾向於使用單專案，因為冷啟動生成時間更快（需要編譯的資訊清單檔案較少），並且我們利用<.localized_link href="/guides/features/projects/code-sharing">專案描述輔助工具</.localized_link>作為封裝單元。不過，你可能會希望使用 Xcode 專案作為封裝單元來代表應用程式的不同領域，這更符合 Xcode 建議的專案結構。

## Tuist.swift {#tuistswift}

Tuist 提供<.localized_link href="/contributors/principles#default-to-conventions">合理的預設值</.localized_link>來簡化專案設定。不過，你可以透過在專案根目錄定義一個 [`Tuist.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) 來進行自訂，Tuist 會藉此判斷專案的根目錄。

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(generationOptions: .options(registryEnabled: true))
)
```
