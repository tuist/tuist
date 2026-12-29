---
{
  "title": "XcodeGenプロジェクトの移行",
  "titleTemplate": ":title · 移行 · 導入 · プロジェクト · 機能 · ガイド · Tuist",
  "description": "XcodeGenからTuistへプロジェクトを移行する方法を学びましょう。"
}
---
# XcodeGenプロジェクトの移行 {#migrate-an-xcodegen-project}

[XcodeGen](https://github.com/yonaskolb/XcodeGen) は、YAMLを [設定フォーマットとして使用し、](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md) Xcodeプロジェクトを定義するプロジェクト生成ツールです。多くの組織は、 **Xcodeプロジェクトの作業時に頻繁に発生するGitのコンフリクトから逃れるためにこれを採用しました。** しかし、頻繁なGitコンフリクトは、組織が直面する多くの問題の一つに過ぎません。Xcodeは開発者に多くの複雑な仕様や暗黙的な設定を露呈させ、大規模なプロジェクトの維持や最適化を困難にします。XcodeGenはXcodeプロジェクトを生成するツールであり、プロジェクトマネージャーではないため、設計上そこで限界があります。Xcodeプロジェクトの生成以上にサポートしてくれるツールが必要な場合は、Tuistの検討をお勧めします。Tuistの利用にあたって必ずしも移行する必要はありません。 [XcodeGen vs Tuist](https://tuist.dev/compare/xcodegen) では、Xcodeキャッシュやビルドインサイトなどの機能のうち、XcodeGenプロジェクトで利用できるものと、移行を検討すべきタイミングについて説明しています。

> [!TIP]
> **YAMLよりもSwift**
>
> 多くの組織が、設定フォーマットとしてSwiftを使用するTuistをプロジェクト生成ツールとしても好んでいます。Swiftは開発者にとって馴染みのあるプログラミング言語であり、Xcodeのオートコンプリート、型チェック、バリデーション機能を使用できる利便性を提供します。


以下では、XcodeGenからTuistへプロジェクトを移行する際の考慮事項とガイドラインについて説明します。

## プロジェクト生成 {#project-generation}

TuistとXcodeGenの両方に、プロジェクトの宣言をXcodeプロジェクトおよびワークスペースに変換する`generate`コマンドが用意されています。

::: code-group

```bash [XcodeGen]
xcodegen generate
```

```bash [Tuist]
tuist generate
```
<!-- -->
:::

違いは編集体験にあります。Tuistでは、`tuist edit`コマンドを実行して、その場でXcodeプロジェクトを生成し、開いて作業を開始できます。これは、プロジェクトに対して素早く変更を加えたい場合に特に便利です。

## `project.yaml` {#projectyaml}

XcodeGenの`project.yaml`記述ファイルは`Project.swift`になります。さらに、`Workspace.swift`を使用して、ワークスペース内でのプロジェクトのグループ化方法をカスタマイズできます。また、他のプロジェクトのターゲットを参照するターゲットを持つプロジェクト`Project.swift`を持つこともできます。そのような場合、Tuistはすべてのプロジェクトを含むXcodeワークスペースを生成します。

::: code-group

```bash [XcodeGen directory structure]
/
  project.yaml
```

```bash [Tuist directory structure]
/
  Tuist.swift
  Project.swift
  Workspace.swift
```
<!-- -->
:::

> [!TIP]
> **Xcodeの言語**
>
> XcodeGenとTuistはどちらも、Xcodeの言語と概念を採用しています。しかし、TuistのSwiftベースの設定は、Xcodeのオートコンプリート、型チェック、バリデーション機能を使用できる利便性を提供します。


## 仕様のテンプレート {#spec-templates}

プロジェクト設定用の言語としてのYAMLの欠点の一つは、YAMLファイル間での再利用性をデフォルトでサポートしていないことです。これはプロジェクトを記述する際によくある要件であり、XcodeGenはこれを独自のソリューションである *"テンプレート"*. で解決する必要がありました。Tuistでは、再利用性は言語自体であるSwiftに組み込まれており、さらに <.localized_link href="/guides/features/projects/code-sharing">project description helpers</.localized_link>というSwiftモジュールを通じて、すべてのマニフェストファイル間でコードを再利用できます。

::: code-group
```swift [Tuist/ProjectDescriptionHelpers/Target+Features.swift]
import ProjectDescription

extension Target {
  /**
    This function is a factory of targets that together represent a feature.
  */
  static func featureTargets(name: String) -> [Target] {
    // ...
  }
}
```
```swift [Project.swift]
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project(name: "MyProject",
                      targets: Target.featureTargets(name: "MyFeature"))
```
:::
