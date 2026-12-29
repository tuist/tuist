---
{
  "title": "外掛程式",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "了解如何在 Tuist 中建立和使用外掛程式以擴充其功能。"
}
---
# 外掛程式 {#plugins}

外掛程式是一種在多個專案間分享和重用 Tuist 產物的工具。支援以下產物：

- 跨多個專案的<.localized_link href="/guides/features/projects/code-sharing">專案描述輔助程式</.localized_link>。
- 跨多個專案的<.localized_link href="/guides/features/projects/templates">範本</.localized_link>。
- 跨多個專案的工作。
- 跨多個專案的<.localized_link href="/guides/features/projects/synthesized-files">資源存取器</.localized_link>範本

請注意，外掛程式的設計目的是提供一種簡單的方式來擴充 Tuist 的功能。因此，存在 **一些需要考量的限制**:

- 外掛程式不能相依於其他外掛程式。
- 外掛程式不能相依於第三方 Swift 套件
- 外掛程式不能使用使用該外掛程式之專案中的專案描述輔助程式。

如果需要更高的彈性，建議考慮為該工具提出功能建議，或基於 Tuist 的生成框架建置自己的解決方案， [`TuistGenerator`](https://github.com/tuist/tuist/tree/main/cli/Sources/TuistGenerator).

## 外掛程式類型 {#plugin-types}

### 專案描述輔助程式外掛程式 {#project-description-helper-plugin}

專案描述輔助程式外掛程式由一個目錄表示，該目錄包含宣告外掛程式名稱的 `Plugin.swift` 資訊清單檔案，以及包含輔助 Swift 檔案的 `ProjectDescriptionHelpers` 目錄。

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

如果需要分享<.localized_link href="/guides/features/projects/synthesized-files#resource-accessors">合成的資源存取器</.localized_link>，可以使用
此外掛程式類型。該外掛程式由一個目錄表示，該目錄包含宣告外掛程式名稱的 `Plugin.swift` 資訊清單檔案，以及包含資源存取器範本檔案的 `ResourceSynthesizers` 目錄。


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

範本名稱為資源類型的 [駝峰式](https://en.wikipedia.org/wiki/Camel_case) 命名：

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

在專案中定義資源合成器時，你可以指定外掛程式名稱以使用其中的範本：

```swift
let project = Project(resourceSynthesizers: [.strings(plugin: "MyPlugin")])
```

### 任務外掛程式 <Badge type="warning" text="deprecated" /> {#task-plugin-badge-typewarning-textdeprecated-}

> [!WARNING]
> **已棄用**
>
> 任務外掛程式已棄用。請參閱 [這篇部落格文章](https://tuist.dev/blog/2025/04/15/automation-in-swift-projects) 以尋找適合你專案的自動化解決方案。


任務是暴露在 `$PATH` 中的可執行檔，只要遵循 `tuist-<task-name>` 的命名慣例，就能透過 `tuist` 指令呼叫。在早期版本中，Tuist 在 `tuist plugin` 下提供一些簡單的慣例與工具來 `build`, `run`, `test` 和 `archive` 任務，這些任務由 Swift 套件中的可執行檔表示，但我們已棄用此功能，因為它會增加工具的維護負擔與複雜度。

如果你之前將任務作為外掛程式分發，請改為將它們建置為獨立的可執行檔：

- 你可以繼續使用隨每個 Tuist 版本發布的 `ProjectAutomation.xcframework`，透過 `let graph = try Tuist.graph()` 從你的邏輯中存取專案圖。它會將 `tuist` 作為子程序執行，並回傳專案圖的記憶體表示。
- 若要分發任務，我們建議在 GitHub Releases 中發布支援 `arm64` 和 `x86_64` 的通用二進位檔，並使用 [Mise](https://mise.jdx.dev) 作為安裝工具。若要指示 Mise 如何安裝你的工具，你需要一個外掛程式儲存庫。你可以使用 [Tuist 的](https://github.com/asdf-community/asdf-tuist) 作為參考。
- 如果你將工具命名為 `tuist-{xxx}` 且使用者可以透過執行 `mise install` 來安裝它，他們就可以直接呼叫它，或透過 `tuist xxx` 來執行.

> [!NOTE]
> **ProjectAutomation 的未來**
>
> 我們計畫將 `ProjectAutomation` 和 `XcodeGraph` 的模型整合為單一向後相容的框架，向使用者公開完整的專案圖。此外，我們會將生成邏輯提取到新的 `XcodeGraph` 層中，你也可以從自己的 CLI 使用它。你可以將其視為建置自己的 Tuist。


## 使用外掛程式 {#using-plugins}

若要使用外掛程式，你必須將其新增至專案的 [`Tuist.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) 資訊清單檔案：

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .local(path: "/Plugins/MyPlugin")
    ])
)
```

如果你想在位於不同儲存庫的專案之間重用外掛程式，可以將外掛程式推送到 Git 儲存庫，並在 `Tuist.swift` 檔案中參照它：

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .git(url: "https://url/to/plugin.git", tag: "1.0.0"),
        .git(url: "https://url/to/plugin.git", sha: "e34c5ba")
    ])
)
```

新增外掛程式後，`tuist install` 會將外掛程式擷取到全域快取目錄中。

> [!NOTE]
> **無版本解析**
>
> 正如你可能會注意到的，我們不為外掛程式提供版本解析。我們建議使用 Git 標籤或 SHA 來確保可重現性。


> [!TIP]
> **專案描述輔助外掛程式**
>
> 使用專案描述輔助外掛程式時，包含輔助工具的模組名稱即為外掛程式名稱
> ```swift
> import ProjectDescription
> import MyTuistPlugin
> let project = Project.app(name: "MyCoolApp", platform: .iOS)
> ```

