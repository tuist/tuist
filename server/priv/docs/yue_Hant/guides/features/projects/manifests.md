---
{
  "title": "Manifests",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "定義 Tuist 專案、workspace 同生成設定嘅 Manifest 檔案。"
}
---
# Manifests {#manifests}

Tuist 預設使用 Swift 檔案作為定義專案同 workspace，以及設定生成過程嘅主要方式。呢啲檔案喺文件中被稱為 **manifest 檔案** 喺成份文件中。

使用 Swift 嘅決定係受到 [Swift Package Manager](https://www.swift.org/documentation/package-manager/)啟發，佢同樣使用 Swift 檔案嚟定義 packages。藉助 Swift，我哋可以利用編譯器驗證內容嘅正確性，並喺唔同嘅 manifest 檔案之間重用代碼，同時利用 Xcode 提供一流嘅編輯體驗，包括語法高亮、自動完成同驗證。

> [!NOTE]
> **快取**
>
> 由於 manifest 檔案係需要編譯嘅 Swift 檔案，Tuist 會快取編譯結果以加快解析過程。因此，你會留意到第一次執行 Tuist 時，生成專案可能需要耐少少。之後嘅執行會快好多。


## Project.swift {#projectswift}

呢個 [`Project.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/project) manifest 會宣告一個 Xcode 專案。專案會喺 manifest 檔案所在嘅同一個目錄中生成，名稱由 `name` 屬性指定。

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
> **Root 變數**
>
> manifest root 層級唯一應該有嘅變數係 `let project = Project(...)`。如果你需要喺 manifest 嘅唔同部分重用代碼，可以使用 Swift 函數。


## Workspace.swift {#workspaceswift}

預設情況下，Tuist 會生成一個 [Xcode Workspace](https://developer.apple.com/documentation/xcode/projects-and-workspaces) ，入面包含正在生成嘅專案同佢依賴嘅專案。如果出於任何原因你想自訂 workspace 以加入額外專案或包含檔案同群組，你可以透過定義一個 [`Workspace.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/workspace) manifest 嚟做到。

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
> Tuist 會解析依賴圖並將依賴嘅專案包含喺 workspace 中。你唔需要手動加入佢哋。呢個係建置系統正確解析依賴所必需嘅。


### 多專案定單專案 {#multi-or-monoproject}

一個常見嘅問題係喺 workspace 中使用單個專案定多個專案。喺冇 Tuist 嘅世界入面，單專案設定會導致頻繁嘅 Git 衝突，所以鼓勵使用 workspace。不過，由於我哋唔建議將 Tuist 生成嘅 Xcode 專案包含喺 Git repository 入面，Git 衝突就唔係問題。因此，喺 workspace 中使用單個專案定多個專案嘅決定由你話事。

喺 Tuist 專案入面，我哋傾向使用單專案，因為冷啟動生成時間更快（需要編譯嘅 manifest 檔案較少），而且我哋利用 <.localized_link href="/guides/features/projects/code-sharing">專案描述 helper</.localized_link> 作為封裝單位。不過，你可能想使用 Xcode 專案作為封裝單位嚟代表應用程式嘅唔同領域，呢個更符合 Xcode 推薦嘅專案結構。

## Tuist.swift {#tuistswift}

Tuist 提供 <.localized_link href="/contributors/principles#default-to-conventions">合理嘅預設值</.localized_link> 嚟簡化專案設定。不過，你可以透過定義一個 [`Tuist.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) 喺專案 root，Tuist 會用佢嚟判斷專案嘅 root。

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(generationOptions: .options(registryEnabled: true))
)
```
