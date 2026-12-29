---
{
  "title": "Xcodeプロジェクトの移行",
  "titleTemplate": ":title · 移行 · 導入 · プロジェクト · 機能 · ガイド · Tuist",
  "description": "XcodeプロジェクトをTuistプロジェクトに移行する方法を学びます。"
}
---
# Xcodeプロジェクトの移行 {#migrate-an-xcode-project}

新規プロジェクトを <.localized_link href="/guides/features/projects/adoption/new-project">Tuistを使って作成しない限り、</.localized_link>（その場合はすべて自動的に設定されます）、Tuistのプリミティブを使ってXcodeプロジェクトを定義する必要があります。この作業がどれだけ煩雑になるかは、プロジェクトの複雑さに依存します。

ご存知の通り、Xcodeプロジェクトは時間の経過とともに整理されず、複雑になることがあります。ディレクトリ構造と一致しないグループ、ターゲット間で共有されるファイル、存在しないファイルを指すファイル参照などです。こうした蓄積された複雑さにより、プロジェクトを確実に移行するコマンドを提供することが困難になっています。

さらに、手動での移行は、プロジェクトを整理し、シンプルにする優れた作業です。プロジェクトの開発者だけでなく、処理やインデックス作成が高速化されるXcodeも恩恵を受けるでしょう。Tuistを完全に導入すれば、プロジェクトが一貫して定義され、シンプルに保たれるようになります。

この作業を容易にするために、ユーザーからいただいたフィードバックに基づいたガイドラインを提供します。

## プロジェクトのスケルトンを作成する {#create-project-scaffold}

まず、以下のTuistファイルを使用してプロジェクトのスケルトンを作成します。

::: code-group

```js [Tuist.swift]
import ProjectDescription

let tuist = Tuist()
```

```js [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyApp-Tuist",
    targets: [
        /** Targets will go here **/
    ]
)
```

```js [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        // Customize the product types for specific package product
        // Default is .staticFramework
        // productTypes: ["Alamofire": .framework,]
        productTypes: [:]
    )
#endif

let package = Package(
    name: "MyApp",
    dependencies: [
        // Add your own dependencies here:
        // .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
        // You can read more about dependencies here: https://tuist.dev/en/docs/guides/features/projects/dependencies
    ]
)
```
<!-- -->
:::

`Project.swift`はプロジェクトを定義するマニフェストファイルであり、`Package.swift`は依存関係を定義するマニフェストファイルです。`Tuist.swift`ファイルでは、プロジェクトスコープのTuist設定を定義できます。

> [!TIP]
> **プロジェクト名に-Tuistサフィックスを付ける**
>
> 既存のXcodeプロジェクトとの競合を防ぐため、プロジェクト名に`-Tuist`サフィックスを追加することをお勧めします。プロジェクトをTuistに完全に移行したら、サフィックスを削除できます。


## CIでTuistプロジェクトをビルドおよびテストする {#build-and-test-the-tuist-project-in-ci}

各変更の移行が有効であることを確認するため、継続的インテグレーションを拡張して、マニフェストファイルからTuistによって生成されたプロジェクトをビルドおよびテストすることをお勧めします。

```bash
tuist install
tuist generate
xcodebuild build {xcodebuild flags} # or tuist test
```

## プロジェクトのビルド設定を`.xcconfig`ファイルに抽出する {#extract-the-project-build-settings-into-xcconfig-files}

プロジェクトをより軽く、移行しやすくするために、ビルド設定を`.xcconfig`ファイルに抽出します。以下のコマンドを使用して、プロジェクトのビルド設定を`.xcconfig`ファイルに抽出できます。


```bash
mkdir -p xcconfigs/
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -x xcconfigs/MyApp-Project.xcconfig
```

次に、作成した`.xcconfig`ファイルを指すように`Project.swift`ファイルを更新します。

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    settings: .settings(configurations: [
        .debug(name: "Debug", xcconfig: "./xcconfigs/MyApp-Project.xcconfig"),
        .release(name: "Release", xcconfig: "./xcconfigs/MyApp-Project.xcconfig"),
    ]),
    targets: [
        /** Targets will go here **/
    ]
)
```

次に、ビルド設定の変更が直接`.xcconfig`ファイルに行われるように、以下のコマンドを実行するよう継続的インテグレーションパイプラインを拡張します。

```bash
tuist migration check-empty-settings -p Project.xcodeproj
```

## パッケージの依存関係を抽出する {#extract-package-dependencies}

プロジェクトのすべての依存関係を`Tuist/Package.swift`ファイルに抽出します。

```swift
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        // Customize the product types for specific package product
        // Default is .staticFramework
        // productTypes: ["Alamofire": .framework,]
        productTypes: [:]
    )
#endif

let package = Package(
    name: "MyApp",
    dependencies: [
        // Add your own dependencies here:
        // .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
        // You can read more about dependencies here: https://tuist.dev/en/docs/guides/features/projects/dependencies
        .package(url: "https://github.com/onevcat/Kingfisher", .upToNextMajor(from: "7.12.0"))
    ]
)
```

> [!TIP]
> **プロダクトタイプ**
>
> `PackageSettings`構造体の`productTypes`辞書に追加することで、特定のパッケージのプロダクトタイプをオーバーライドできます。デフォルトでは、Tuistはすべてのパッケージを静的フレームワークとみなします。


## 移行順序を決定する {#determine-the-migration-order}

最も依存されているターゲットから、最も依存されていないターゲットの順に移行することをお勧めします。以下のコマンドを使用して、依存関係の数でソートされたプロジェクトのターゲットをリストできます。

```bash
tuist migration list-targets -p Project.xcodeproj
```

リストの上部からターゲットの移行を開始します。これらは最も依存されているターゲットだからです。


## ターゲットを移行する {#migrate-targets}

ターゲットを1つずつ移行します。変更がマージされる前にレビューおよびテストされることを確認するために、ターゲットごとにプルリクエストを作成することをお勧めします。

### ターゲットのビルド設定を`.xcconfig`ファイルに抽出する {#extract-the-target-build-settings-into-xcconfig-files}

プロジェクトのビルド設定と同様に、ターゲットをより軽く、移行しやすくするために、ターゲットのビルド設定を`.xcconfig`ファイルに抽出します。以下のコマンドを使用して、ターゲットのビルド設定を`.xcconfig`ファイルに抽出できます。

```bash
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -t TargetX -x xcconfigs/TargetX.xcconfig
```

### `Project.swift`ファイルでターゲットを定義する {#define-the-target-in-the-projectswift-file}

`Project.targets`でターゲットを定義する:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    settings: .settings(configurations: [
        .debug(name: "Debug", xcconfig: "./xcconfigs/Project.xcconfig"),
        .release(name: "Release", xcconfig: "./xcconfigs/Project.xcconfig"),
    ]),
    targets: [
        .target(
            name: "TargetX",
            destinations: .iOS,
            product: .framework, // or .staticFramework, .staticLibrary...
            bundleId: "dev.tuist.targetX",
            sources: ["Sources/TargetX/**"],
            dependencies: [
                /** Dependencies go here **/
                /** .external(name: "Kingfisher") **/
                /** .target(name: "OtherProjectTarget") **/
            ],
            settings: .settings(configurations: [
                .debug(name: "Debug", xcconfig: "./xcconfigs/TargetX.xcconfig"),
                .release(name: "Release", xcconfig: "./xcconfigs/TargetX.xcconfig"),
            ])
        ),
    ]
)
```

> [!NOTE]
> **テストターゲット**
>
> ターゲットに関連付けられたテストターゲットがある場合は、同じ手順を繰り返して`Project.swift`ファイルで定義する必要があります。


### ターゲットの移行を検証する {#validate-the-target-migration}

プロジェクトがビルドされることを確認するために`tuist generate`の後に`xcodebuild build`を実行し、テストがパスすることを確認するために`tuist test`を実行します。さらに、以下を使用できます [xcdiff](https://github.com/bloomberg/xcdiff) 生成されたXcodeプロジェクトと既存のプロジェクトを比較して、変更が正しいことを確認します。

### 繰り返す {#repeat}

すべてのターゲットの移行が完了するまで繰り返します。完了後、CI/CDパイプラインを更新し、`tuist generate`、`xcodebuild build`、`tuist test`の順に実行してプロジェクトのビルドとテストを行うことをお勧めします。.

## トラブルシューティング {#troubleshooting}

### ファイル不足によるコンパイルエラー {#compilation-errors-due-to-missing-files}

Xcodeプロジェクトのターゲットに関連付けられたファイルが、ターゲットに対応するファイルシステム上のディレクトリにすべて含まれていない場合、コンパイルできないプロジェクトになる可能性があります。Tuistでプロジェクトを生成した後のファイルリストがXcodeプロジェクトのものと一致していることを確認し、この機会にファイル構造をターゲット構造に合わせて整理することをお勧めします。
