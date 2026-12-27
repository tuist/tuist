---
{
  "title": "範本",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "了解如何在 Tuist 建立同使用範本，為你嘅專案產生程式碼。"
}
---
# 範本 {#templates}

喺有既定架構嘅專案入面，開發者可能會想建立同專案一致嘅新元件或功能。透過 `tuist scaffold`，你可以從範本產生檔案。你可以定義自己嘅範本，或者使用 Tuist 內置嘅範本。以下係一啲 scaffolding 可能派上用場嘅場景：

- 建立遵循特定架構嘅新功能：`tuist scaffold viper --name MyFeature`.
- 建立新專案：`tuist scaffold feature-project --name Home`

> [!NOTE]
> **無特定限制**
>
> Tuist 對你範本嘅內容同用途沒有任何限制。唯一要求係佢哋必須放喺特定目錄入面。


## 定義範本 {#defining-a-template}

要定義範本，你可以執行 <.localized_link href="/guides/features/projects/editing">`tuist edit`</.localized_link>，然後喺 `Tuist/Templates` 下建立一個名為 `name_of_template` 嘅目錄嚟代表你嘅範本。範本需要一個 manifest 檔案 `name_of_template.swift` 嚟描述該範本。例如，如果你要建立一個名為 `framework` 嘅範本，你應該喺 `Tuist/Templates` 建立一個新目錄 `framework`，入面放一個名為 `framework.swift` 嘅 manifest 檔案，內容可以如下所示：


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

定義好範本後，我哋可以透過 `scaffold` 指令嚟使用佢：

```bash
tuist scaffold name_of_template --name Name --platform macos
```

> [!NOTE]
> 由於 platform 係可選參數，我哋亦可以唔加 `--platform macos` 參數嚟呼叫該指令。


如果 `.string` 同 `.files` 唔夠靈活，你可以利用 [Stencil](https://stencil.fuller.li/en/latest/) 範本語言，透過 `.file` case 嚟使用。除此之外，你仲可以使用此處定義嘅額外 filters。

使用字串插值，上面嘅 `\(nameAttribute)` 會解析為 `{{ name }}`。如果你想喺範本定義中使用 Stencil filters，你可以手動使用該插值並加入任何你喜歡嘅 filters。例如，你可以使用 `{ { name | lowercase } }` 代替 `\(nameAttribute)` 嚟取得 name 屬性嘅小寫值。

你亦可以使用 `.directory`，佢允許將整個資料夾複製到指定路徑。

> [!TIP]
> **專案描述輔助工具**
>
> 範本支援使用<.localized_link href="/guides/features/projects/code-sharing">專案描述輔助工具</.localized_link>，以便喺唔同範本之間重用程式碼。

