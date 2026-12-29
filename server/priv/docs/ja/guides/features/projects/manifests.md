---
{
  "title": "マニフェスト",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "Tuistのプロジェクト、ワークスペース、生成設定を定義するマニフェストファイル。"
}
---
# マニフェスト {#manifests}

Tuistはデフォルトで、プロジェクトとワークスペースの定義、および生成プロセスの設定にSwiftファイルを使用します。これらのファイルはドキュメント全体で **マニフェストファイル** と呼ばれます。

Swiftを使用する決定は、 [Swift Package Manager](https://www.swift.org/documentation/package-manager/)にインスピレーションを得たもので、同様にSwiftファイルを使用してパッケージを定義します。Swiftを使用することで、コンパイラを活用してコンテンツの正当性を検証したり、異なるマニフェストファイル間でコードを再利用したりできます。また、シンタックスハイライト、オートコンプリート、検証により、Xcodeで第一級の編集体験を提供できます。

> [!NOTE]
> **キャッシュ**
>
> マニフェストファイルはコンパイルが必要なSwiftファイルであるため、Tuistは解析プロセスを高速化するためにコンパイル結果をキャッシュします。そのため、Tuistを初めて実行する際は、プロジェクトの生成に少し時間がかかることに気づくでしょう。その後の実行はより高速になります。


## Project.swift {#projectswift}

その [`Project.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/project) マニフェストはXcodeプロジェクトを宣言します。プロジェクトは、マニフェストファイルと同じディレクトリに、`name`プロパティで指定された名前で生成されます。

```swift
// Project.swift
let project = Project(
    name: "App",
    targets: [
        // ....
    ]
)
```


> [!WARNING]
> **ルート変数**
>
> マニフェストのルートに配置すべき唯一の変数は、`let project = Project(...)`です。マニフェストのさまざまな部分でコードを再利用する必要がある場合は、Swift関数を使用できます。


## Workspace.swift {#workspaceswift}

デフォルトでは、Tuistは [Xcodeワークスペース](https://developer.apple.com/documentation/xcode/projects-and-workspaces) 生成対象のプロジェクトとその依存プロジェクトを含むものを生成します。何らかの理由でワークスペースをカスタマイズして追加のプロジェクトを追加したり、ファイルやグループを含めたりしたい場合は、 [`Workspace.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/workspace) マニフェスト

```swift
// Workspace.swift
import ProjectDescription

let workspace = Workspace(
    name: "App-Workspace",
    projects: [
        "./App", // Path to directory containing the Project.swift file
    ]
)
```

> [!NOTE]
> Tuistは依存関係グラフを解決し、依存プロジェクトをワークスペースに含めます。手動で含める必要はありません。これは、ビルドシステムが依存関係を正しく解決するために必要です。


### マルチプロジェクトまたはモノプロジェクト {#multi-or-monoproject}

よくある質問は、ワークスペースで単一のプロジェクトを使用するか、複数のプロジェクトを使用するかです。Tuistのない世界では、モノプロジェクト構成は頻繁なGitコンフリクトを引き起こすため、ワークスペースの使用が推奨されます。しかし、Tuistで生成されたXcodeプロジェクトをGitリポジトリに含めることは推奨していないため、Gitコンフリクトは問題になりません。したがって、単一のプロジェクトを使用するか、ワークスペースで複数のプロジェクトを使用するかは、ユーザーの判断に委ねられます。

Tuistプロジェクトでは、コールド生成時間が高速であり（コンパイルするマニフェストファイルが少ないため）、<.localized_link href="/guides/features/projects/code-sharing">プロジェクト記述ヘルパー</.localized_link>をカプセル化の単位として活用できるため、モノプロジェクトを採用しています。ただし、アプリケーションの異なるドメインを表現するためにXcodeプロジェクトをカプセル化の単位として使用したい場合もあるでしょう。これは、Xcodeが推奨するプロジェクト構造により密接に整合しています。

## Tuist.swift {#tuistswift}

Tuistはプロジェクト設定を簡素化するための<.localized_link href="/contributors/principles#default-to-conventions">適切なデフォルト</.localized_link>を提供します。ただし、 [`Tuist.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) をプロジェクトのルートに定義することで設定をカスタマイズできます。これはTuistがプロジェクトのルートを特定するために使用されます。

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(generationOptions: .options(registryEnabled: true))
)
```
