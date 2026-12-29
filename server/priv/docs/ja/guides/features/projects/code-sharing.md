---
{
  "title": "コード共有",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "マニフェストファイル間でコードを共有し、重複を減らして一貫性を確保する方法について学びます"
}
---
# コード共有 {#code-sharing}

大規模なプロジェクトでXcodeを使用する際の不満点の一つは、`.xcconfig`ファイルを介したビルド設定以外では、プロジェクトの要素を再利用できないことです。プロジェクト定義を再利用できることは、以下の理由で役立ちます。

- 以下を容易にします： **メンテナンス** 。変更を一箇所に適用するだけで、すべてのプロジェクトに自動的に変更が反映されるためです。
- 以下を定義可能にします： **規約** 。新しいプロジェクトがこれに従えるようにします。
- プロジェクトはより **一貫性を持ち** 、そのため、不整合によるビルド失敗の可能性が大幅に減少します。
- 既存のロジックを再利用できるため、新しいプロジェクトの追加も簡単な作業になります。

Tuistでは、以下の概念のおかげで、マニフェストファイル間でのコードの再利用が可能です： **プロジェクト記述ヘルパー**.

> [!TIP]
> **Tuistの独自の強み**
>
> 多くの組織がTuistを気に入っているのは、プロジェクト記述ヘルパーを、プラットフォームチームが独自の規約をコード化し、プロジェクトを記述するための独自の言語を生み出すためのプラットフォームと捉えているからです。例えば、YAMLベースのプロジェクトジェネレーターは、独自のYAMLベースのプロプライエタリなテンプレートソリューションを生み出すか、組織にそのツールを基盤としてツールを構築させる必要があります。


## プロジェクト記述ヘルパー {#project-description-helpers}

プロジェクト記述ヘルパーは、マニフェストファイルがインポートできる`ProjectDescriptionHelpers`モジュールにコンパイルされるSwiftファイルです。このモジュールは、`Tuist/ProjectDescriptionHelpers`ディレクトリ内のすべてのファイルを集めてコンパイルされます。

ファイルの先頭にimport文を追加することで、マニフェストファイルにインポートできます。

```swift
// Project.swift
import ProjectDescription
import ProjectDescriptionHelpers
```

`ProjectDescriptionHelpers`は、以下のマニフェストで利用できます。
- `Project.swift`
- `Package.swift`（`#TUIST`コンパイラフラグが有効な場合のみ）
- `Workspace.swift`

## 例 {#example}

以下のスニペットには、`Project`モデルを拡張して静的コンストラクタを追加し、それを`Project.swift`ファイルから使用する方法の例が含まれています。

::: code-group
```swift [Tuist/Project+Templates.swift]
import ProjectDescription

extension Project {
  public static func featureFramework(name: String, dependencies: [TargetDependency] = []) -> Project {
    return Project(
        name: name,
        targets: [
            .target(
                name: name,
                destinations: .iOS,
                product: .framework,
                bundleId: "dev.tuist.\(name)",
                infoPlist: "\(name).plist",
                sources: ["Sources/\(name)/**"],
                resources: ["Resources/\(name)/**",],
                dependencies: dependencies
            ),
            .target(
                name: "\(name)Tests",
                destinations: .iOS,
                product: .unitTests,
                bundleId: "dev.tuist.\(name)Tests",
                infoPlist: "\(name)Tests.plist",
                sources: ["Sources/\(name)Tests/**"],
                resources: ["Resources/\(name)Tests/**",],
                dependencies: [.target(name: name)]
            )
        ]
    )
  }
}
```

```swift {2} [Project.swift]
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project.featureFramework(name: "MyFeature")
```
<!-- -->
:::

> [!TIP]
> **規約を確立するためのツール**
>
> この関数を通じて、ターゲット名、バンドル識別子、フォルダ構造に関する規約をどのように定義しているかに注目してください。

