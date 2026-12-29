---
{
  "title": "模板",
  "titleTemplate": ":title · 项目 · 功能 · 指南 · Tuist",
  "description": "了解如何在 Tuist 中创建和使用模板，以便在项目中生成代码。"
}
---
# 模板 {#templates}

在架构成熟的项目中，开发者通常需要创建与项目现有规范一致的新组件或功能。通过 `tuist scaffold` 命令，你可以从模板生成文件。你可以自定义模板，也可以使用 Tuist 内置的模板。以下是脚手架功能的一些常见使用场景：

- 创建遵循特定架构的新功能：`tuist scaffold viper --name MyFeature`.
- 创建新项目：`tuist scaffold feature-project --name Home`

> [!NOTE]
> **无强制规范**
>
> Tuist 不会强制规定模板的内容和用途，仅要求将其放置在特定目录中。


## 定义模板 {#defining-a-template}

要定义模板，你可以运行 <.localized_link href="/guides/features/projects/editing">`tuist edit`</.localized_link>，然后在 `Tuist/Templates` 目录下创建一个名为 `name_of_template` 的目录来代表你的模板。模板需要一个清单文件 `name_of_template.swift` 来描述该模板。例如，如果你要创建一个名为 `framework` 的模板，应在 `Tuist/Templates` 下新建一个 `framework` 目录，并在其中创建一个名为 `framework.swift` 的清单文件，其内容如下所示：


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

## 使用模板 {#using-a-template}

定义模板后，可以通过 `scaffold` 命令来使用它：

```bash
tuist scaffold name_of_template --name Name --platform macos
```

> [!NOTE]
> 由于 platform 是可选参数，我们也可以在不带 `--platform macos` 参数的情况下调用该命令。


如果 `.string` 和 `.files` 提供的灵活性不够，你可以利用 [Stencil](https://stencil.fuller.li/en/latest/) 模板语言，通过 `.file` 枚举值来实现。此外，你还可以使用此处定义的额外过滤器。

使用字符串插值时，上面的 `\(nameAttribute)` 会解析为 `{{ name }}`。如果你想在模板定义中使用 Stencil 过滤器，可以手动使用这种插值并添加任意过滤器。例如，你可以使用 `{ { name | lowercase } }` 代替 `\(nameAttribute)` 来获取名称属性的小写值。

你还可以使用 `.directory`，它支持将整个文件夹复制到指定路径。

> [!TIP]
> **项目描述辅助工具**
>
> 模板支持使用 <.localized_link href="/guides/features/projects/code-sharing">项目描述辅助工具</.localized_link>，以便在不同模板间复用代码。

