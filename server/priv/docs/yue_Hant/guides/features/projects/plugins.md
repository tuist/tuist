---
{
  "title": "外掛程式",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "學習如何在 Tuist 建立和使用外掛程式，以擴充其功能。"
}
---
# 外掛程式 {#plugins}

外掛程式係一個用嚟跨多個專案分享同重用 Tuist 產物嘅工具。支援以下產物：

- 跨多個專案嘅<.localized_link href="/guides/features/projects/code-sharing">專案描述輔助工具</.localized_link>。
- 跨多個專案嘅<.localized_link href="/guides/features/projects/templates">範本</.localized_link>。
- 跨多個專案嘅任務。
- 跨多個專案嘅<.localized_link href="/guides/features/projects/synthesized-files">資源存取器</.localized_link>範本

請注意，外掛程式旨在提供一種簡單嘅方法嚟擴充 Tuist 嘅功能。因此有以下 **一啲限制需要考慮**:

- 外掛程式唔可以依賴另一個外掛程式。
- 外掛程式唔可以依賴第三方 Swift 套件
- 外掛程式唔可以使用引用該外掛程式嘅專案中嘅專案描述輔助工具。

如果你需要更多靈活性，可以考慮為該工具建議新功能，或者基於 Tuist 嘅生成框架建構你自己嘅解決方案， [`TuistGenerator`](https://github.com/tuist/tuist/tree/main/cli/Sources/TuistGenerator).

## 外掛程式類型 {#plugin-types}

### 專案描述輔助工具外掛程式 {#project-description-helper-plugin}

專案描述輔助工具外掛程式由一個目錄表示，該目錄包含一個宣告外掛程式名稱嘅 `Plugin.swift` 清單檔案，以及一個包含輔助 Swift 檔案嘅 `ProjectDescriptionHelpers` 目錄。

::: code-group
```bash [Plugin.swift]
import ProjectDescription

let plugin = Plugin(name: "MyPlugin")
```
```bash [Directory structure]
.
├── ...
├── Plugin.swift
├── ProjectDescriptionHelpers
└── ...
```
<!-- -->
:::

### 資源存取器範本外掛程式 {#resource-accessor-templates-plugin}

如果你需要分享<.localized_link href="/guides/features/projects/synthesized-files#resource-accessors">合成資源存取器</.localized_link>，可以使用
呢種類型嘅外掛程式。該外掛程式由一個目錄表示，該目錄包含一個宣告外掛程式名稱嘅 `Plugin.swift` 清單檔案，以及一個包含資源存取器範本檔案嘅 `ResourceSynthesizers` 目錄。


::: code-group
```bash [Plugin.swift]
import ProjectDescription

let plugin = Plugin(name: "MyPlugin")
```
```bash [Directory structure]
.
├── ...
├── Plugin.swift
├── ResourceSynthesizers
├───── Strings.stencil
├───── Plists.stencil
├───── CustomTemplate.stencil
└── ...
```
<!-- -->
:::

範本名稱係資源類型嘅 [駝峰式](https://en.wikipedia.org/wiki/Camel_case) 寫法：

| 資源類型 | 範本檔案名稱 |
| ------------- | ------------------ |
| 字串 | Strings.stencil |
| 素材 | Assets.stencil |
| 屬性列表 | Plists.stencil |
| 字型 | Fonts.stencil |
| Core Data | CoreData.stencil |
| Interface Builder | InterfaceBuilder.stencil |
| JSON | JSON.stencil |
| YAML | YAML.stencil |

喺項目入面定義資源合成器嘅時候，你可以指定插件名稱，嚟使用插件入面嘅模板：

```swift
let project = Project(resourceSynthesizers: [.strings(plugin: "MyPlugin")])
```

### Task 插件 <Badge type="warning" text="deprecated" /> {#task-plugin-badge-typewarning-textdeprecated-}

> [!WARNING]
> **已棄用**
>
> Task 插件已經棄用。請睇下 [呢篇網誌](https://tuist.dev/blog/2025/04/15/automation-in-swift-projects) ，如果你搵緊項目嘅自動化方案。


Tasks 係透過 `$PATH` 公開嘅可執行檔，只要遵循 `tuist-<task-name>` 嘅命名慣例，就可以透過 `tuist` 指令呼叫。喺早期版本中，Tuist 喺 `tuist plugin` 底下提供咗一啲簡單嘅慣例同工具嚟 `build`, `run`, `test` 同 `archive` 任務（由 Swift Packages 中嘅可執行檔表示），但我哋已經棄用呢個功能，因為佢會增加工具嘅維護負擔同複雜度。

如果你之前係以插件形式分發任務，請改為將佢哋構建為獨立可執行檔：

- 你可以繼續使用隨每個 Tuist 版本發布嘅 `ProjectAutomation.xcframework`，喺你嘅邏輯中透過 `let graph = try Tuist.graph()` 存取項目圖。佢會將 `tuist` 作為子進程執行，並返回項目圖嘅記憶體中的表示。
- 為咗分發任務，我哋建議喺 GitHub releases 發布支援 `arm64` 同 `x86_64` 嘅通用二進制檔，並使用 [Mise](https://mise.jdx.dev) 作為安裝工具。要指示 Mise 點樣安裝你嘅工具，你需要一個插件儲存庫。你可以使用 [Tuist 嘅](https://github.com/asdf-community/asdf-tuist) 作為參考。
- 如果你將工具命名為 `tuist-{xxx}` 並且用戶可以透過執行 `mise install` 嚟安裝，佢哋可以直接呼叫，或者透過 `tuist xxx` 嚟執行。.

> [!NOTE]
> **ProjectAutomation 嘅未來**
>
> 我哋計劃將 `ProjectAutomation` 同 `XcodeGraph` 嘅模型合併成單一向後兼容嘅框架，向用戶公開完整嘅項目圖。此外，我哋會將生成邏輯提取到新嘅 `XcodeGraph` 層，你都可以喺自己嘅 CLI 中使用佢。可以將佢理解為構建你自己嘅 Tuist。


## 使用插件 {#using-plugins}

要使用插件，你必須將佢加到項目嘅 [`Tuist.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) manifest 檔案：

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .local(path: "/Plugins/MyPlugin")
    ])
)
```

如果你想喺唔同儲存庫嘅多個項目中重用插件，可以將插件推送到 Git 儲存庫，並喺 `Tuist.swift` 檔案中引用佢：

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .git(url: "https://url/to/plugin.git", tag: "1.0.0"),
        .git(url: "https://url/to/plugin.git", sha: "e34c5ba")
    ])
)
```

加入插件後，`tuist install` 會將插件抓取到全域快取目錄中。

> [!NOTE]
> **無版本解析**
>
> 你可能會注意到，我哋唔會為插件提供版本解析。我哋建議使用 Git tags 或 SHAs 嚟確保可重現性。


> [!TIP]
> **Project description helpers 插件**
>
> 使用 project description helpers 插件時，包含 helpers 嘅模組名稱就係插件嘅名稱
> ```swift
> import ProjectDescription
> import MyTuistPlugin
> let project = Project.app(name: "MyCoolApp", platform: .iOS)
> ```

