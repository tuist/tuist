---
{
  "title": "プラグイン",
  "titleTemplate": ":title · プロジェクト · 機能 · ガイド · Tuist",
  "description": "Tuistの機能を拡張するプラグインの作成方法と使用方法を学びます。"
}
---
# プラグイン {#plugins}

プラグインは、複数のプロジェクト間でTuistのアーティファクトを共有し、再利用するためのツールです。以下のアーティファクトがサポートされています。

- 複数のプロジェクトにまたがる<.localized_link href="/guides/features/projects/code-sharing">プロジェクト記述ヘルパー</.localized_link>。
- 複数のプロジェクトにまたがる<.localized_link href="/guides/features/projects/templates">テンプレート</.localized_link>。
- 複数のプロジェクトにまたがるタスク。
- 複数のプロジェクトにまたがる<.localized_link href="/guides/features/projects/synthesized-files">リソースアクセサ</.localized_link>テンプレート

プラグインはTuistの機能を拡張するシンプルな方法として設計されていることに注意してください。そのため、以下の **いくつかの制限事項があります。**:

- プラグインは他のプラグインに依存できません。
- プラグインはサードパーティのSwiftパッケージに依存できません。
- プラグインは、そのプラグインを使用するプロジェクトのプロジェクト記述ヘルパーを使用できません。

より多くの柔軟性が必要な場合は、ツールへの機能追加を提案するか、Tuistの生成フレームワーク上に独自のソリューションを構築することを検討してください。 [`TuistGenerator`](https://github.com/tuist/tuist/tree/main/cli/Sources/TuistGenerator).

## プラグインの種類 {#plugin-types}

### プロジェクト記述ヘルパープラグイン {#project-description-helper-plugin}

プロジェクト記述ヘルパープラグインは、プラグイン名を宣言する`Plugin.swift`マニフェストファイルと、ヘルパーのSwiftファイルを含む`ProjectDescriptionHelpers`ディレクトリを含むディレクトリで構成されます。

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

### リソースアクセサテンプレートプラグイン {#resource-accessor-templates-plugin}

<.localized_link href="/guides/features/projects/synthesized-files#resource-accessors">合成されたリソースアクセサ</.localized_link>を共有する必要がある場合は、
このタイプのプラグインを使用できます。このプラグインは、プラグイン名を宣言する`Plugin.swift`マニフェストファイルと、リソースアクセサテンプレートファイルを含む`ResourceSynthesizers`ディレクトリを含むディレクトリで構成されます。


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

テンプレート名は、リソース型の [キャメルケース](https://en.wikipedia.org/wiki/Camel_case) 表記です。

| リソース型 | テンプレートファイル名 |
| ------------- | ------------------ |
| Strings | Strings.stencil |
| Assets | Assets.stencil |
| Property Lists | Plists.stencil |
| Fonts | Fonts.stencil |
| Core Data | CoreData.stencil |
| Interface Builder | InterfaceBuilder.stencil |
| JSON | JSON.stencil |
| YAML | YAML.stencil |

プロジェクトでリソースシンセサイザーを定義する際、プラグイン名を指定してプラグインのテンプレートを使用できます。

```swift
let project = Project(resourceSynthesizers: [.strings(plugin: "MyPlugin")])
```

### タスクプラグイン <Badge type="warning" text="deprecated" /> {#task-plugin-badge-typewarning-textdeprecated-}

> [!WARNING]
> **非推奨**
>
> タスクプラグインは非推奨になりました。プロジェクトの自動化ソリューションをお探しの場合は、 [こちらのブログ記事](https://tuist.dev/blog/2025/04/15/automation-in-swift-projects) をご覧ください。


タスクは、`tuist-<task-name>` という命名規則に従う場合、`$PATH` に公開され、`tuist` コマンドから呼び出せる実行ファイルです。以前のバージョンでは、Tuist は `tuist plugin` 配下にいくつかの簡易的な規則とツールを提供し、`build`, `run`, `test`、`archive` タスクを Swift Packages の実行ファイルとして表現できましたが、ツールのメンテナンス負担と複雑性が増すため、この機能は非推奨となりました。

タスクをプラグインとして配布していた場合は、代わりにスタンドアロンの実行ファイルとしてビルドしてください。

- Tuist の各リリースで配布される `ProjectAutomation.xcframework` を引き続き使用して、ロジックから `let graph = try Tuist.graph()` でプロジェクトグラフにアクセスできます。これは `tuist` をサブプロセスとして実行し、プロジェクトグラフのメモリ内表現を返します。
- タスクを配布するには、GitHub リリースで `arm64` と `x86_64` をサポートするユニバーサルバイナリを公開し、 [Mise](https://mise.jdx.dev) をインストールツールとして使用することをお勧めします。Mise にツールのインストール方法を指示するには、プラグインリポジトリが必要です。 [Tuist の](https://github.com/asdf-community/asdf-tuist) を参考として使用できます。
- ツールに `tuist-{xxx}` という名前を付け、ユーザーが `mise install` を実行してインストールできるようにすると、直接呼び出すか、`tuist xxx` を通じて実行できます。.

> [!NOTE]
> **ProjectAutomation の今後**
>
> `ProjectAutomation` と `XcodeGraph` のモデルを、プロジェクトグラフの全体をユーザーに公開する単一の後方互換フレームワークに統合する予定です。さらに、生成ロジックを新しいレイヤーである `XcodeGraph` に抽出し、独自の CLI から使用できるようにします。独自の Tuist を構築するイメージです。


## プラグインの使用 {#using-plugins}

プラグインを使用するには、プロジェクトの [`Tuist.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) マニフェストファイルに追加する必要があります。

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .local(path: "/Plugins/MyPlugin")
    ])
)
```

異なるリポジトリにある複数のプロジェクト間でプラグインを再利用したい場合は、プラグインを Git リポジトリにプッシュし、`Tuist.swift` ファイル内で参照できます。

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .git(url: "https://url/to/plugin.git", tag: "1.0.0"),
        .git(url: "https://url/to/plugin.git", sha: "e34c5ba")
    ])
)
```

プラグインを追加すると、`tuist install` によってグローバルキャッシュディレクトリにプラグインがフェッチされます。

> [!NOTE]
> **バージョン解決なし**
>
> すでにお気づきかもしれませんが、プラグインのバージョン解決は提供していません。再現性を確保するために、Git タグまたは SHA を使用することをお勧めします。


> [!TIP]
> **プロジェクト記述ヘルパープラグイン**
>
> プロジェクト記述ヘルパープラグインを使用する場合、ヘルパーを含むモジュールの名前はプラグインの名前になります。
> ```swift
> import ProjectDescription
> import MyTuistPlugin
> let project = Project.app(name: "MyCoolApp", platform: .iOS)
> ```

