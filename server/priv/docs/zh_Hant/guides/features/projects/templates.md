---
{
  "title": "範本",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "瞭解如何在 Tuist 中建立和使用範本，以在專案中產生程式碼。"
}
---
# 範本 {#templates}

在具有既定架構的專案中，開發人員可能希望建立與專案保持一致的新元件或功能。透過 `tuist scaffold`，你可以從範本產生檔案。你可以定義自己的範本，或使用 Tuist 內建的範本。以下是一些範本可能適用的情境：

- 建立遵循特定架構的新功能：`tuist scaffold viper --name MyFeature`.
- 建立新專案：`tuist scaffold feature-project --name Home`

> [!NOTE]
> **無強制規範**
>
> Tuist 不限制範本的內容與用途，僅要求將其放置在特定目錄中。


## 定義範本 {#defining-a-template}

若要定義範本，你可以執行 <.localized_link href="/guides/features/projects/editing">`tuist edit`</.localized_link>，然後在 `Tuist/Templates` 下建立一個名為 `name_of_template` 的目錄來代表你的範本。範本需要一個描述該範本的 manifest 檔案 `name_of_template.swift`。因此，如果你要建立一個名為 `framework` 的範本，應該在 `Tuist/Templates` 建立一個名為 `framework` 的新目錄，並在其中放置一個名為 `framework.swift` 的 manifest 檔案，其內容可能如下所示：


```swift
import ProjectDescription

let nameAttribute: Template.Attribute = .required("name")

let template = Template(
    description: "Custom template",
    attributes: [
        nameAttribute,
        .optional("platform", default: "ios"),
    ],
    items: [
        .string(
            path: "Project.swift",
            contents: "My template contents of name \(nameAttribute)"
        ),
        .file(
            path: "generated/Up.swift",
            templatePath: "generate.stencil"
        ),
        .directory(
            path: "destinationFolder",
            sourcePath: "sourceFolder"
        ),
    ]
)
```

## 使用範本 {#using-a-template}

定義範本後，我們可以透過 `scaffold` 指令來使用它：

```bash
tuist scaffold name_of_template --name Name --platform macos
```

> [!NOTE]
> 由於 platform 是選填參數，我們也可以在不加上 `--platform macos` 參數的情況下呼叫該指令。


如果 `.string` 和 `.files` 無法提供足夠的彈性，你可以利用 [Stencil](https://stencil.fuller.li/en/latest/) 範本語言，並透過 `.file` 案例來使用。除此之外，你還可以使用此處定義的其他篩選器。

使用字串插值時，上述的 `\(nameAttribute)` 會解析為 `{{ name }}`。如果你想在範本定義中使用 Stencil 篩選器，可以手動使用該插值並加入任何你喜歡的篩選器。例如，你可以使用 `{ { name | lowercase } }` 來取代 `\(nameAttribute)`，以取得 name 屬性的小寫值。

你也可以使用 `.directory`，這允許將整個資料夾複製到指定的路徑。

> [!TIP]
> **專案描述輔助工具**
>
> 範本支援使用<.localized_link href="/guides/features/projects/code-sharing">專案描述輔助工具</.localized_link>，以便在多個範本間重複使用程式碼。

