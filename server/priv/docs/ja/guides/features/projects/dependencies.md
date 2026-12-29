---
{
  "title": "依存関係",
  "titleTemplate": ":title · プロジェクト · 機能 · ガイド · Tuist",
  "description": "Tuistプロジェクトでの依存関係の宣言方法を学びましょう。"
}
---
# 依存関係 {#dependencies}

プロジェクトが成長するにつれて、コードを共有し、境界を定義し、ビルド時間を改善するために、複数のターゲットに分割するのが一般的です。
複数のターゲットがあるということは、それらの間に依存関係を定義し、 **依存関係グラフ**, を形成することを意味し、そこには外部の依存関係も含まれる可能性があります。

## XcodeProjでコード化されたグラフ {#xcodeprojcodified-graphs}

XcodeとXcodeProjの設計上、
依存関係グラフのメンテナンスは退屈でエラーが発生しやすい作業になり得ます。
以下に、発生する可能性のある問題の例をいくつか示します。

- Xcodeのビルドシステムはプロジェクトのすべての成果物をDerived Data内の同じディレクトリに出力するため、ターゲットが本来インポートすべきでない成果物をインポートできてしまう可能性があります。クリーンビルドがより一般的なCI環境や、後で別の設定が使用された際にコンパイルが失敗する場合があります。
- ターゲットの推移的な動的依存関係は、`LD_RUNPATH_SEARCH_PATHS`ビルド設定に含まれるいずれかのディレクトリにコピーする必要があります。コピーされていない場合、ターゲットは実行時にそれらを見つけることができません。グラフが小さい場合は考慮や設定が簡単ですが、グラフが成長するにつれて問題になります。
- ターゲットが静的な [XCFramework](https://developer.apple.com/documentation/xcode/creating-a-multi-platform-binary-framework-bundle)をリンクする場合、ターゲットにはXcodeがバンドルを処理し、現在のプラットフォームとアーキテクチャに適したバイナリを抽出するための追加のビルドフェーズが必要です。このビルドフェーズは自動では追加されないため、追加し忘れることがよくあります。

上記はいくつかの例に過ぎませんが、これまでに出くわした問題は他にも多数あります。
依存関係グラフをメンテナンスし、その妥当性を確保するためにエンジニアのチームが必要だと想像してみてください。
あるいはさらに悪いことに、
その複雑さが、制御もカスタマイズもできないクローズドソースのビルドシステムによってビルド時に解決されるとしたらどうでしょう。
心当たりはありませんか？これはAppleがXcodeとXcodeProjで採用し、Swift Package Managerが受け継いできたアプローチです。

私たちは依存関係グラフが **明示的** および **静的** であるべきだと強く信じています。なぜなら、そうして初めて **検証** および **最適化**.
が可能になるからです。Tuistでは、何が何に依存しているかを記述することに集中でき、残りの処理は私たちが行います。
複雑な部分や実装の詳細は抽象化され、意識する必要はありません。

以下のセクションでは、プロジェクトで依存関係を宣言する方法を学びます。

> [!TIP]
> **グラフの検証**
>
> Tuistはプロジェクトの生成時にグラフを検証し、循環参照がなく、すべての依存関係が有効であることを確認します。これにより、どのチームでも依存関係グラフを壊すことを心配せずに、その進化に参加することができます。


## ローカル依存関係 {#local-dependencies}

ターゲットは、同じプロジェクトや異なるプロジェクト内の他のターゲット、およびバイナリに依存できます。
`Target`をインスタンス化する際、`dependencies`引数に以下のいずれかのオプションを渡すことができます。

- `Target`: 同じプロジェクト内のターゲットとの依存関係を宣言します。
- `Project`: 異なるプロジェクト内のターゲットとの依存関係を宣言します。
- `Framework`: バイナリフレームワークとの依存関係を宣言します。
- `Library`: バイナリライブラリとの依存関係を宣言します。
- `XCFramework`: バイナリXCFrameworkとの依存関係を宣言します。
- `SDK`: システムSDKとの依存関係を宣言します。
- `XCTest`: XCTestとの依存関係を宣言します。
- `Macro`: 同じプロジェクト内で定義されたSwiftマクロターゲットとの依存関係を宣言します（ [外部のSwiftパッケージで定義されたマクロを使用する。](#swift-macros)).

> [!NOTE]
> **依存関係の条件**
>
> すべての依存関係タイプは、`condition`オプションを受け取り、プラットフォームに基づいて依存関係を条件付きでリンクできます。デフォルトでは、ターゲットがサポートするすべてのプラットフォームに対して依存関係がリンクされます。


## 外部依存関係 {#external-dependencies}

Tuistでは、プロジェクト内で外部依存関係を宣言することもできます。

### Swift Packages {#swift-packages}

Swift Packagesは、プロジェクトで依存関係を宣言するための推奨方法です。TuistはSwift Package Managerを使用してこれらを解決します。ローカルパッケージによるモジュール化とTuistプロジェクトの比較については、 [Swift Package ManagerとTuistの比較](https://tuist.dev/compare/swift-package-manager).
Xcodeのデフォルトの統合メカニズム、またはTuistのXcodeProjベースの統合を使用して統合できます。

#### Xcodeのデフォルトの統合 {#tuists-xcodeprojbased-integration}

Xcodeのデフォルトの統合は最も便利ですが、
中規模および大規模プロジェクトに必要な柔軟性と制御が欠けています。
これを克服するため、TuistはXcodeProjベースの統合を提供しており、XcodeProjのターゲットを使用してプロジェクト内のSwift Packagesを統合できます。
これにより、統合に対するより多くの制御を提供できるだけでなく、以下のようなワークフローとも互換性を持たせることができます。 <.localized_link href="/guides/features/cache">キャッシュ</.localized_link> および <.localized_link href="/guides/features/selective-testing">選択的テスト実行</.localized_link>.

XcodeProjの統合は、新しいSwift Packageの機能をサポートしたり、より多くのパッケージ構成を処理したりするのに時間がかかる可能性があります。しかし、Swift PackagesとXcodeProjターゲット間のマッピングロジックはオープンソースであり、コミュニティからコントリビュートできます。これは、クローズドソースでAppleによってメンテナンスされているXcodeのデフォルトの統合とは対照的です。

外部依存関係を追加するには、`Tuist/`ディレクトリ下またはプロジェクトのルートに`Package.swift`を作成する必要があります。

::: code-group
```swift [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription
    import ProjectDescriptionHelpers

    let packageSettings = PackageSettings(
        productTypes: [
            "Alamofire": .framework, // default is .staticFramework
        ]
    )

#endif

let package = Package(
    name: "PackageName",
    dependencies: [
        .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
    ],
    targets: [
        .binaryTarget(
            name: "Sentry",
            url: "https://github.com/getsentry/sentry-cocoa/releases/download/8.40.1/Sentry.xcframework.zip",
            checksum: "db928e6fdc30de1aa97200576d86d467880df710cf5eeb76af23997968d7b2c7"
        ),
    ]
)
```
<!-- -->
:::

> [!TIP]
> **パッケージの設定**
>
> コンパイラディレクティブでラップされた`PackageSettings`インスタンスを使用すると、パッケージの統合方法を設定できます。たとえば、上記の例では、パッケージに使用されるデフォルトの製品タイプをオーバーライドするために使用されています。デフォルトでは、これは必要ありません。また、`expectedSignatures`を介してSwiftPMバイナリターゲットの期待される署名を設定するためにも使用できます。.


### バイナリターゲットの署名

ローカルまたはリモートのSwiftパッケージがバイナリXCFrameworkターゲットを公開している場合、`PackageSettings.expectedSignatures`を使用して期待される署名を設定できます。:

```swift
#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        expectedSignatures: [
            "SelfSignedXCFramework": .selfSigned(
                fingerprint: "EF61C3C0339FC84805357AFEC2E0BB0E6A0D5EE64165B333F934BF9E282785BC"
            ),
        ]
    )
#endif
```

> [!IMPORTANT] カスタムビルド構成
> プロジェクトでカスタムビルド構成（標準の`Debug`および`Release`以外の構成）を使用している場合は、`baseSettings`を使用して`PackageSettings`でそれらを指定する必要があります。外部依存関係が正しくビルドされるためには、プロジェクトの構成について知っている必要があります。以下に例を示します。
>
> ```swift
> #if TUIST
>     import ProjectDescription
>
>     let packageSettings = PackageSettings(
>         productTypes: [:],
>         baseSettings: .settings(configurations: [
>             .debug(name: "Base"),
>             .release(name: "Production")
>         ])
>     )
> #endif
> ```
>
> 詳細については、 [#8345](https://github.com/tuist/tuist/issues/8345) を参照してください。

`Package.swift`ファイルは、外部依存関係を宣言するための単なるインターフェースであり、それ以外のものではありません。そのため、パッケージ内でターゲットや製品を定義することはありません。依存関係が定義されたら、次のコマンドを実行して依存関係を解決し、`Tuist/Dependencies`ディレクトリにプルできます。

```bash
tuist install
# Resolving and fetching dependencies.
# Installing Swift Package Manager dependencies.
```

お気づきのように、Tuistは [!WARNING](https://cocoapods.org)、依存関係の解決が独立したコマンドとして提供されます。これにより、依存関係の解決と更新のタイミングを自由に制御でき、プロジェクトをXcodeで開いてすぐにコンパイルできる状態にできます。これは、Swift Package ManagerとAppleの統合によって提供される開発者体験が、プロジェクトの成長とともに低下していく領域だと考えられます。

プロジェクトのターゲットからは、`TargetDependency.external` 依存関係タイプを使用してこれらの依存関係を参照できます。

::: code-group
```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "App",
    organizationName: "tuist.io",
    targets: [
        .target(
            name: "App",
            destinations: [.iPhone],
            product: .app,
            bundleId: "dev.tuist.app",
            deploymentTargets: .iOS("13.0"),
            infoPlist: .default,
            sources: ["Targets/App/Sources/**"],
            dependencies: [
                .external(name: "Alamofire"),
            ]
        ),
    ]
)
```
<!-- -->
:::

> [!NOTE]
> **外部パッケージに対してはスキームが生成されません**
>
> その **スキーム** は、スキームリストをクリーンに保つために、Swift Packageプロジェクト用に自動作成されません。XcodeのUIから作成できます。


#### 独自のマクロを定義する {#xcodes-default-integration}

Xcodeのデフォルトの統合メカニズムを使用する場合は、プロジェクトのインスタンス化時に `packages` リストを渡すことができます。

```swift
let project = Project(name: "MyProject", packages: [
    .package(url: "https://github.com/krzyzanowskim/CryptoSwift", .exact("1.8.0"))
])
```

その後、ターゲットから参照します。

```swift
let target: Target = .target(name: "MyTarget", destinations: .iOS, product: .framework, bundleId: "dev.tuist.MyTarget", dependencies: [
    .package(product: "CryptoSwift", type: .runtime)
])
```

Xcodeのデフォルトの統合を通じて外部Swift PackageからSwift MacroまたはBuild Tool Pluginを統合する場合は、それぞれ `.macro` および `.plugin` タイプで宣言します。マクロは次の方法でも利用できます。 [Xcodeのデフォルトの統合](#tuists-xcodeprojbased-integration)。パッケージから利用するのではなく、独自のSwiftマクロを定義する場合は、 [外部のSwiftパッケージで定義されたマクロを使用する。](#swift-macros).

> [!WARNING]
> **SPMビルドツールプラグイン**
>
> SPMビルドツールプラグインは、 [独自のマクロを定義する](#xcodes-default-integration) メカニズムを使用して宣言する必要があります。これは、Tuistの [XcodeProjベースの統合](#tuists-xcodeprojbased-integration) をプロジェクトの依存関係に使用している場合でも同様です。

SPMビルドツールプラグインは、ターゲットに対して実行すべき具体的なビルドコマンドを発見するために、XcodeとSwiftPMによって実行されるSwiftプログラムです。
これらのコマンドは、パッケージグラフ、ターゲットファイル、プラグインの作業ディレクトリ、解決済みのプラグインツール、およびプラグインによって宣言された出力に依存する場合があります。
一部のプラグインは、同じターゲットのビルドの一部となるファイルを生成することもあります。

TuistのXcodeProjベースの統合は、マッピングが静的な場合、たとえばライブラリ、バイナリ、実行ファイル、およびマクロの場合、パッケージ製品をネイティブのXcodeターゲットにマッピングします。
ビルドツールプラグインには、XcodeのSwiftPM統合の外側には、同等のネイティブXcodeプロジェクトプリミティブが存在しません。
プラグインは最終的に実行ファイルを実行できますが、通常のスクリプトビルドフェーズからその実行ファイルを呼び出すことは、プラグインを実行することと同等ではありません。Tuistはまず、プラグインのSwiftコードを評価し、SwiftPMのプラグインコンテキストを再現し、コマンドを発見し、宣言された入力と出力をモデル化し、Xcodeがビルドを計画する前に、生成されたファイルをターゲットグラフに追加する必要があります。

このため、`Tuist/Package.swift` でのみプラグインパッケージを宣言し、`.external(name:)` を通じて利用することはサポートされていません。
サポートされている代替方法は、`Project.packages` にパッケージを宣言し、`.package(product:type: .plugin)` を使用してプラグイン製品を利用するターゲットに追加することです。.
これにより、プラグインは生成されたXcodeプロジェクトにSwift Package製品の依存関係として関連付けられたままになり、XcodeとSwiftPMはネイティブのプラグインコンテキストでそれを実行できます。

ただし、トレードオフとして、Xcodeがそのプラグイン統合を管理することになります。

- XcodeはSwiftPM統合を通じてプラグインパッケージを解決およびビルドします。
- パッケージは、生成されたプロジェクトにおいて、Tuistが生成した外部ターゲットではなく、Swift Packageリファレンスとして表示されます。
- Tuistは、静的にマッピングされたパッケージ製品に対して提供できるのと同じレベルの制御、検証、キャッシュ、および選択的テストの動作をプラグインに提供することはできません。
- CIおよびローカルビルドでは、それらのプラグインパッケージに対してXcodeのパッケージ解決を許可する必要があります。

これらの影響により、TuistプロジェクトでのSPMビルドツールプラグインの使用は一般的に推奨されません。
可能な場合は、ターゲットで宣言されたビルドフェーズスクリプトを使用するか、TuistまたはXcodeを呼び出す前に、生成されたXcodeプロジェクトの外部のスクリプトからツールを実行することをお勧めします。

SPMビルドツールプラグインの実用的な応用例として、Xcodeの「Run Build Tool Plug-ins」ビルドフェーズ中にコードのリンティングを実行することが挙げられます。
ビルドツールプラグインをそのまま保持したXcodeプロジェクトを生成するには、プロジェクトマニフェストの `packages` 配列にパッケージを宣言し、ターゲットの依存関係にタイプが `.plugin` のパッケージを含めます。

```swift
import ProjectDescription

let project = Project(
    name: "Framework",
    packages: [
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", from: "0.56.1"),
    ],
    targets: [
        .target(
            name: "Framework",
            destinations: .iOS,
            product: .framework,
            bundleId: "dev.tuist.Framework",
            dependencies: [
                .package(product: "SwiftLintBuildToolPlugin", type: .plugin),
            ]
        ),
    ]
)
```

### !WARNING {#carthage}

Since [!WARNING](https://github.com/carthage/carthage) `frameworks` または `xcframeworks` を出力するため、`carthage update` を実行して `Carthage/Build` ディレクトリに依存関係を出力し、`.framework` または `.xcframework` ターゲット依存関係タイプを使用してターゲットへの依存関係を宣言できます。これは、プロジェクト生成前に実行するスクリプトでラップできます。

```bash
#!/usr/bin/env bash

carthage update
tuist generate
```

> [!WARNING]
> **CocoaPods**
>
> `xcodebuild build` と `tuist test` を使用してプロジェクトのビルドとテストを行う場合も、ビルドまたはテストの前に `carthage update` コマンドを実行して、Carthageで解決された依存関係が存在することを確認する必要があります。


### !WARNING {#cocoapods}

[!WARNING](https://cocoapods.org) は、依存関係を統合するためにXcodeプロジェクトを想定しています。Tuistを使用してプロジェクトを生成し、次に `pod install` を実行して、プロジェクトとPodsの依存関係を含むワークスペースを作成することで依存関係を統合できます。これは、プロジェクト生成前に実行するスクリプトでラップできます。

```bash
#!/usr/bin/env bash

tuist generate
pod install
```

> [!WARNING]
> CocoaPodsの依存関係は、プロジェクト生成直後に `xcodebuild` を実行する `build` や `test` などのワークフローと互換性がありません。また、フィンガープリントロジックがPodsの依存関係を考慮しないため、バイナリキャッシュや選択的テストとも互換性がありません。


## 外部のSwiftパッケージで定義されたマクロを使用する。 {#swift-macros}

Tuistプロジェクトにおいて、自分がどのシナリオに該当するかを明確にしておく価値があります。 [外部のSwiftパッケージで定義されたマクロを使用する。](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/macros/) どちらの統合メカニズムもマクロをサポートしています。

- **TuistのXcodeProjベースの統合** どちらの統合メカニズムもマクロをサポートしています。 [Xcodeのデフォルトの統合](#tuists-xcodeprojbased-integration)、パッケージを `Tuist/Package.swift` で宣言し、`.external(name:)` で依存します — Tuistはマクロ製品をネイティブターゲットにマッピングします。 [独自のマクロを定義する](#xcodes-default-integration)、依存関係を `.package(product:type: .macro)` で宣言します。ビルドツールプラグインとは異なり、マクロはXcodeのデフォルトの統合に制限されません。
- **典型的なマクロは2つのターゲットに分割されます。** をプロジェクトの一部として — たとえば、モノレポ内の共有ライブラリとして。これには `Package.swift` は必要ありません。Tuistにはファーストクラスの `.macro` 製品タイプがあるため、マクロターゲットをマニフェストで直接宣言できます。

### 典型的なマクロは2つのターゲットに分割されます。 {#defining-your-own-macro}

Swiftマクロはコンパイラプラグインです。つまり、Swiftコンパイラがコンパイル時にロードして実行する実行ファイルです。Tuistはこれを `.macro` 製品タイプでネイティブにモデル化します。AppleはXcodeプロジェクトでSwift Macroターゲットタイプを公開していませんが、Tuistはコマンドラインツールターゲットを生成し、マクロを使用するターゲットの依存関係として接続し、Swiftコンパイラ設定に `-load-plugin-executable` フラグを注入することでこれを可能にします。このような配線処理はすべて自動で行われます。

一般的なマクロは2つのターゲットに分割されます。 **library** マクロを実装するターゲット（`product: .macro`）と、 **ライブラリ** マクロのパブリックインターフェースを宣言するターゲット（`@attached`/`@freestanding` 宣言）を含み、`.macro(name:)` を介してプラグインに依存します。プラグインはビルドマシンで実行されるため、そのターゲットはホスト専用（macOS）です。

マクロの実装は [次に、マクロプラグインとライブラリのターゲットをプロジェクト内で直接定義できます。](https://github.com/swiftlang/swift-syntax)に依存しており、これは `Tuist/Package.swift` で通常の外部依存関係として宣言します。:

```swift [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PackageName",
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax", from: "600.0.0"),
    ]
)
```

静的または動的

```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyLibrary",
    targets: [
        // The compiler plugin that implements the macro. macOS-only, since it
        // runs on the build machine at compile time.
        .target(
            name: "MyMacrosImplementation",
            destinations: [.mac],
            product: .macro,
            bundleId: "dev.tuist.MyMacrosImplementation",
            sources: ["Sources/MyMacrosImplementation/**"],
            dependencies: [
                .external(name: "SwiftSyntax"),
                .external(name: "SwiftSyntaxMacros"),
                .external(name: "SwiftCompilerPlugin"),
            ]
        ),
        // The library that exposes the macro declarations to consumers and
        // depends on the plugin via `.macro(name:)`.
        .target(
            name: "MyLibrary",
            destinations: .iOS,
            product: .framework,
            bundleId: "dev.tuist.MyLibrary",
            sources: ["Sources/MyLibrary/**"],
            dependencies: [
                .macro(name: "MyMacrosImplementation"),
            ]
        ),
    ]
)
```

`MyLibrary` をリンクする任意のターゲットでマクロを使用できるようになりました。Tuistがプラグインを伝播させるため、コンパイラがそれをロードできます。


## 静的または動的 {#static-or-dynamic}

フレームワークとライブラリは静的または動的にリンクできます。 **アプリのサイズや起動時間などに大きな影響を与える選択肢**. その重要性にもかかわらず、この決定はあまり考慮されずに行われることが多い。

その **一般的な経験則** は、リリースビルドでは起動時間を短縮するためにできるだけ多くのものを静的リンクし、デバッグビルドではイテレーション時間を短縮するためにできるだけ多くのものを動的リンクすることです。

プロジェクトグラフ内で静的リンクと動的リンクを切り替える際の課題は、変更がグラフ全体に連鎖的な影響を与えるため（例：ライブラリはリソースを含められない、静的フレームワークは埋め込む必要がない）、Xcodeでは容易ではないことです。Appleは、Swift Package Managerによる静的リンクと動的リンクの自動決定や、 [Mergeable Libraries](https://developer.apple.com/documentation/xcode/configuring-your-project-to-use-mergeable-libraries)などのコンパイル時ソリューションでこの問題を解決しようとしました。しかし、これによりコンパイルグラフに新しい動的変数が追加され、非決定性の新たな原因となり、コンパイルグラフに依存するSwift Previewsなどの一部の機能が不安定になる可能性があります。

幸いなことに、Tuistは静的リンクと動的リンクの切り替えに伴う複雑さを概念的に圧縮し、 <.localized_link href="/guides/features/projects/synthesized-files#bundle-accessors">バンドルアクセサ</.localized_link> を生成します。これらはリンクタイプを問わず標準化されており、 <.localized_link href="/guides/features/projects/dynamic-configuration">環境変数による動的設定</.localized_link>と組み合わせることで、呼び出し時にリンクタイプを渡し、マニフェスト内の値を使用してターゲットの製品タイプを設定できます。

```swift
// Use the value returned by this function to set the product type of your targets.
func productType() -> Product {
    if case let .string(linking) = Environment.linking {
        return linking == "static" ? .staticFramework : .framework
    } else {
        return .framework
    }
}
```

Tuistは <.localized_link href="/guides/features/projects/cost-of-convenience">そのコストのため、暗黙的な設定による利便性をデフォルトとしません</.localized_link>。これは、リンクタイプと、場合によっては必要になる追加のビルド設定（例： [`-ObjC`リンカフラグ](https://github.com/pointfreeco/swift-composable-architecture/discussions/1657#discussioncomment-4119184)）をユーザーが設定することに依存していることを意味します。その結果生成されるバイナリが正しくなるようにするためです。したがって、私たちが取っている姿勢は、適切な判断を下せるように、通常はドキュメントの形でリソースを提供することです。

> [!TIP]
> **例：The Composable Architecture**
>
> 多くのプロジェクトに統合されているSwift Packageは [The Composable Architecture](https://github.com/pointfreeco/swift-composable-architecture)です。詳細は [このセクション](#the-composable-architecture).


### シナリオ {#scenarios}

リンクを完全に静的または動的に設定することが現実的でない、または適切でないシナリオがいくつかあります。以下は、静的リンクと動的リンクを混在させる必要があるシナリオの網羅的でないリストです。

- **拡張機能を持つアプリ：** アプリとその拡張機能はコードを共有する必要があるため、それらのターゲットを動的にする必要がある場合があります。そうしないと、アプリと拡張機能の両方に同じコードが複製され、バイナリサイズが増加してしまいます。
- **事前コンパイルされた外部依存関係：** 静的または動的な事前コンパイル済みバイナリが提供されることがあります。静的バイナリは、動的にリンクされるように動的フレームワークやライブラリでラップできます。

グラフに変更を加えると、Tuistはそれを分析し、「静的サイドエフェクト」を検出すると警告を表示します。この警告は、動的ターゲットを介して静的ターゲットに推移的に依存するターゲットを静的にリンクすることによって発生する可能性のある問題を特定するのに役立ちます。これらのサイドエフェクトは、多くの場合、バイナリサイズの増加として、あるいは最悪の場合、実行時クラッシュとして現れます。

## トラブルシューティング {#troubleshooting}

### Objective-Cの依存関係 {#objectivec-dependencies}

Objective-C依存関係を統合する際、実行時クラッシュを回避するために、消費するターゲットに特定のフラグを含める必要がある場合があります。詳細は [Apple Technical Q&A QA1490](https://developer.apple.com/library/archive/qa/qa1490/_index.html).

ビルドシステムとTuistのいずれもフラグが必要かどうかを推測する方法がなく、またフラグには望ましくないサイドエフェクトが伴う可能性があるため、Tuistはこれらのフラグを自動的に適用しません。さらに、Swift Package Managerは `-ObjC` を `.unsafeFlag` 経由で含められるものとみなしているため、ほとんどのパッケージは必要であってもデフォルトのリンク設定の一部としてそれを含めることができません。

Objective-C依存関係のコンシューマー（または内部Objective-Cターゲット）は、必要に応じて消費するターゲットで `OTHER_LDFLAGS` を設定することで、 `-ObjC` または `-force_load` フラグを適用する必要があります。

### Firebaseとその他のGoogleライブラリ {#firebase-other-google-libraries}

Googleのオープンソースライブラリは強力ですが、ビルド方法に非標準のアーキテクチャや技術を使用していることが多いため、Tuist内での統合が難しい場合があります。

FirebaseとGoogleの他のAppleプラットフォーム向けライブラリを統合するために必要な場合があるいくつかのヒントを以下に示します。

#### `OTHER_LDFLAGS` に `-ObjC` が追加されていることを確認する {#ensure-objc-is-added-to-other_ldflags}

Googleのライブラリの多くはObjective-Cで記述されています。そのため、それを利用するターゲットは、ビルド設定の `OTHER_LDFLAGS` に `-ObjC` フラグを含める必要があります。これは `.xcconfig` ファイルで設定するか、Tuistのマニフェスト内のターゲット設定で手動で指定します。例:

```swift
Target.target(
    ...
    settings: .settings(
        base: ["OTHER_LDFLAGS": "$(inherited) -ObjC"]
    )
    ...
)
```

詳細は、 [Objective-Cの依存関係](#objectivec-dependencies) セクションを参照してください。

#### `FBLPromises` のプロダクトタイプを動的フレームワークに設定する {#set-the-product-type-for-fblpromises-to-dynamic-framework}

一部のGoogleライブラリは、別のGoogleライブラリである `FBLPromises` に依存しています。 `FBLPromises` に言及するクラッシュが発生する場合があります。その例は次のようになります。

```
NSInvalidArgumentException. Reason: -[FBLPromise HTTPBody]: unrecognized selector sent to instance 0x600000cb2640.
```

`Package.swift` ファイルで `FBLPromises` のプロダクトタイプを明示的に `.framework` に設定することで、この問題を解決できるはずです。

```swift [Tuist/Package.swift]
// swift-tools-version: 5.10

import PackageDescription

#if TUIST
import ProjectDescription
import ProjectDescriptionHelpers

let packageSettings = PackageSettings(
    productTypes: [
        "FBLPromises": .framework,
    ]
)
#endif

let package = Package(
...
```

### The Composable Architecture {#the-composable-architecture}

次のように、 [こちら](https://github.com/pointfreeco/swift-composable-architecture/discussions/1657#discussioncomment-4119184) および [トラブルシューティングセクション](#troubleshooting)で説明されているように、パッケージを静的にリンクする場合は、 `OTHER_LDFLAGS` ビルド設定を `$(inherited) -ObjC` に設定する必要があります。これはTuistのデフォルトのリンクタイプです。あるいは、パッケージのプロダクトタイプを動的にオーバーライドすることもできます。
静的リンクの場合、テストターゲットとアプリターゲットは通常問題なく動作しますが、SwiftUIプレビューが壊れます。これはすべてを動的にリンクすることで解決できます。以下の例では、 [Sharing](https://github.com/pointfreeco/swift-sharing) も依存関係として追加されています。これは、The Composable Architectureと一緒によく使用され、独自の [設定上の落とし穴](https://github.com/pointfreeco/swift-sharing/issues/150#issuecomment-2797107032).

以下の設定ではすべてが動的にリンクされるため、アプリターゲット、テストターゲット、およびSwiftUIプレビューが正常に動作します。

> [!TIP]
> **静的または動的**
>
> 動的リンクが常に推奨されるわけではありません。詳細は [静的または動的](#static-or-dynamic) セクションを参照してください。この例では、簡単のためにすべての依存関係が無条件で動的にリンクされています。


```swift [Tuist/Package.swift]
// swift-tools-version: 6.0
import PackageDescription

#if TUIST
import enum ProjectDescription.Environment
import struct ProjectDescription.PackageSettings

let packageSettings = PackageSettings(
    productTypes: [
        "CasePaths": .framework,
        "CasePathsCore": .framework,
        "Clocks": .framework,
        "CombineSchedulers": .framework,
        "ComposableArchitecture": .framework,
        "ConcurrencyExtras": .framework,
        "CustomDump": .framework,
        "Dependencies": .framework,
        "DependenciesTestSupport": .framework,
        "IdentifiedCollections": .framework,
        "InternalCollectionsUtilities": .framework,
        "IssueReporting": .framework,
        "IssueReportingPackageSupport": .framework,
        "IssueReportingTestSupport": .framework,
        "OrderedCollections": .framework,
        "Perception": .framework,
        "PerceptionCore": .framework,
        "Sharing": .framework,
        "SnapshotTesting": .framework,
        "SwiftNavigation": .framework,
        "SwiftUINavigation": .framework,
        "UIKitNavigation": .framework,
        "XCTestDynamicOverlay": .framework
    ],
    targetSettings: [
        "ComposableArchitecture": .settings(base: [
            "OTHER_SWIFT_FLAGS": ["-module-alias", "Sharing=SwiftSharing"]
        ]),
        "Sharing": .settings(base: [
            "PRODUCT_NAME": "SwiftSharing",
            "OTHER_SWIFT_FLAGS": ["-module-alias", "Sharing=SwiftSharing"]
        ])
    ]
)
#endif
```

> [!WARNING]
> `import Sharing` の代わりに `import SwiftSharing` を使用する必要があります。


### `.swiftmodule` を介して漏洩する推移的な静的依存関係 {#transitive-static-dependencies-leaking-through-swiftmodule}

動的フレームワークまたはライブラリが `import StaticSwiftModule` を介して静的モジュールに依存している場合、そのシンボルは動的フレームワークまたはライブラリの `.swiftmodule` に含まれ、<.localized_link href="https://forums.swift.org/t/compiling-a-dynamic-framework-with-a-statically-linked-library-creates-dependencies-in-swiftmodule-file/22708/1">コンパイルが失敗する可能性</.localized_link>があります。これを防ぐには、静的依存関係を <.localized_link href="https://github.com/swiftlang/swift-evolution/blob/main/proposals/0409-access-level-on-imports.md">`internal import`</.localized_link> を使用してインポートする必要があります。:

```swift
internal import StaticModule
```

> [!NOTE]
> インポートのアクセスレベルはSwift 6で導入されました。それ以前のバージョンのSwiftを使用している場合は、次の代わりに <.localized_link href="https://github.com/apple/swift/blob/main/docs/ReferenceGuides/UnderscoredAttributes.md#_implementationonly">`@_implementationOnly`</.localized_link> を使用してください。


```swift
@_implementationOnly import StaticModule
```

## 関連項目 {#related}

読む： [Tuistでモジュラープロジェクトグラフを採用したmonday.comの事例](https://tuist.dev/customers/monday)。依存関係が最も少ないターゲットから始めています。
