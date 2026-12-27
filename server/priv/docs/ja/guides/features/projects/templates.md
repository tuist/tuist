---
{
  "title": "テンプレート",
  "titleTemplate": ":title · プロジェクト · 機能 · ガイド · Tuist",
  "description": "Tuistでテンプレートを作成・使用して、プロジェクトのコードを生成する方法について学びます。"
}
---
# テンプレート {#templates}

アーキテクチャが確立されたプロジェクトでは、開発者はプロジェクトと一貫性を持つ新しいコンポーネントや機能を素早く作成したいと思うでしょう。`tuist scaffold` を使用すると、テンプレートからファイルを生成できます。独自のテンプレートを定義することも、Tuistに同梱されているテンプレートを使用することもできます。スキャフォールディングが役立つシナリオのいくつかを以下に示します。

- 指定されたアーキテクチャに従う新しい機能を作成する: `tuist scaffold viper --name MyFeature`.
- 新しいプロジェクトを作成する: `tuist scaffold feature-project --name Home`

> [!NOTE]
> **特定の構成を強制しない**
>
> Tuistはテンプレートの内容や用途について特定の構成を強制しません。テンプレートは特定のディレクトリに配置されていることだけが要件です。


## テンプレートの定義 {#defining-a-template}

テンプレートを定義するには、<.localized_link href="/guides/features/projects/editing">`tuist edit`</.localized_link> を実行し、`Tuist/Templates` 配下にテンプレートを表す `name_of_template` という名前のディレクトリを作成します。テンプレートには、テンプレートを記述するマニフェストファイル `name_of_template.swift` が必要です。たとえば、`framework` という名前のテンプレートを作成する場合、`Tuist/Templates` に新しい `framework` ディレクトリを作成し、以下のような `framework.swift` という名前のマニフェストファイルを配置します。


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

## テンプレートの使用 {#using-a-template}

テンプレートを定義した後、`scaffold` コマンドから使用できます。

```bash
tuist scaffold name_of_template --name Name --platform macos
```

> [!NOTE]
> platformはオプションの引数であるため、`--platform macos`引数を指定せずにコマンドを実行することもできます。


`.string` と `.files` で十分な柔軟性が得られない場合は、 [Stencil](https://stencil.fuller.li/en/latest/) テンプレート言語を `.file` ケース経由で利用できます。それに加えて、こちらで定義されている追加のフィルタを使用することもできます。

文字列補間を使用すると、上記の `\(nameAttribute)` は `{{ name }}` に解決されます。テンプレート定義で Stencil フィルタを使用する場合は、この補間を手動で行い、任意のフィルタを追加できます。たとえば、name属性の値を小文字化するには、`\(nameAttribute)` の代わりに `{ { name | lowercase } }` を使用します。

また、`.directory` を使用すると、フォルダ全体を指定されたパスにコピーできます。

> [!TIP]
> **プロジェクト記述ヘルパー**
>
> テンプレートでは、<.localized_link href="/guides/features/projects/code-sharing">プロジェクト記述ヘルパー</.localized_link>を使用して、テンプレート間でコードを再利用できます。

