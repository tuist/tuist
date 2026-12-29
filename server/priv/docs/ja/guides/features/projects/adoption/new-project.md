---
{
  "title": "新しいプロジェクトを作成する",
  "titleTemplate": ":title · 導入 · プロジェクト · 機能 · ガイド · Tuist",
  "description": "Tuistで新しいプロジェクトを作成する方法を学びましょう。"
}
---
# 新しいプロジェクトを作成する {#create-a-new-project}

Tuistで新しいプロジェクトを開始する最も簡単な方法は、`tuist init`コマンドを使用することです。このコマンドはインタラクティブなCLIを起動し、プロジェクトのセットアップを案内します。プロンプトが表示されたら、「生成されるプロジェクト」を作成するオプションを選択してください。

次に、`tuist edit` を実行して<.localized_link href="/guides/features/projects/editing">プロジェクトを編集</.localized_link>します。これにより Xcode が開き、プロジェクトの編集が可能になります。生成されるファイルの1つである `Project.swift` には、プロジェクトの定義が記述されています。Swift Package Manager に精通している方であれば、Xcode プロジェクトの用語で記述された `Package.swift` のようなものだとイメージすると分かりやすいでしょう。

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
> メンテナンスのオーバーヘッドを最小限に抑えるため、利用可能なテンプレートのリストは意図的に短くしています。アプリケーションではないプロジェクト（例えばフレームワークなど）を作成したい場合は、`tuist init`を出発点として使用し、生成されたプロジェクトをニーズに合わせて修正できます。


## プロジェクトを手動で作成する {#manually-creating-a-project}

あるいは、プロジェクトを手動で作成することもできます。ただし、Tuistとその概念にすでに精通している場合にのみお勧めします。まず最初に行うのは、プロジェクト構造用の追加ディレクトリを作成することです。

```bash
mkdir MyFramework
cd MyFramework
```

次に、Tuistの設定を行い、プロジェクトのルートディレクトリの決定に使用される`Tuist.swift`ファイルと、プロジェクトの定義を記述する`Project.swift`ファイルを作成します。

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
> Tuistは`Tuist/`ディレクトリをプロジェクトのルートとして認識し、そこからディレクトリをグロビングして他のマニフェストファイルを探します。これらのファイルは任意のエディタで作成することをお勧めします。作成後は、`tuist edit`を使用してXcodeでプロジェクトを編集できます。

