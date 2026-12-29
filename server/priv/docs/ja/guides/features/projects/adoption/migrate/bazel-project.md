---
{
  "title": "Bazelプロジェクトの移行",
  "titleTemplate": ":title · 移行 · 導入 · プロジェクト · 機能 · ガイド · Tuist",
  "description": "BazelからTuistへプロジェクトを移行する方法を学びましょう。"
}
---
# Bazelプロジェクトの移行 {#migrate-a-bazel-project}

[Bazel](https://bazel.build) は、2015年にGoogleがオープンソース化したビルドシステムです。あらゆる規模のソフトウェアを迅速かつ確実にビルドおよびテストできる強力なツールです。次のような大規模な組織が [Spotify](https://engineering.atspotify.com/2023/10/switching-build-systems-seamlessly/), [Tinder](https://medium.com/tinder/bazel-hermetic-toolchain-and-tooling-migration-c244dc0d3ae)、または [Lyft](https://semaphoreci.com/blog/keith-smiley-bazel) を利用していますが、導入と維持には事前の投資（技術の学習など）と継続的な投資（Xcodeのアップデートへの追従など）が必要です。これを横断的な関心事として扱う組織ではうまく機能する場合もありますが、製品開発に注力したい組織には最適ではないかもしれません。例えば、iOSプラットフォームチームがBazelを導入したが、その取り組みを主導したエンジニアが退職した後に放棄せざるを得なくなった組織もあります。Xcodeとビルドシステムの強い結合に関するAppleのスタンスも、Bazelプロジェクトを長期的に維持することを困難にするもう一つの要因です。

> [!TIP]
> **Tuistの独自性は、その巧みな設計にある**
>
> Tuistは、XcodeやXcodeプロジェクトと戦うのではなく、それらを受け入れます。同じ概念（ターゲット、スキーム、ビルド設定など）、馴染みのある言語（Swift）、そしてシンプルで快適な体験により、プロジェクトの維持とスケーリングをiOSプラットフォームチームだけでなく、全員の仕事にします。


## ルール {#rules}

Bazelはルールを使用してソフトウェアのビルドおよびテスト方法を定義します。ルールは [Starlark](https://github.com/bazelbuild/starlark)というPythonに似た言語で記述されます。Tuistは設定言語としてSwiftを使用しており、開発者はXcodeのオートコンプリート、型チェック、および検証機能を利用できるという利便性を得られます。例えば、次のルールはBazelでSwiftライブラリをビルドする方法を示しています：

::: code-group
```txt [BUILD (Bazel)]
swift_library(
    name = "MyLibrary.library",
    srcs = glob(["**/*.swift"]),
    module_name = "MyLibrary"
)
```

```swift [Project.swift (Tuist)]
let project = Project(
    // ...
    targets: [
        .target(
            name: "MyLibrary",
            destinations: .iOS,
            product: .staticLibrary,
            bundleId: "dev.tuist.MyLibrary",
            sources: ["**/*.swift"]
        )
    ]
)
```
<!-- -->
:::

次は、BazelとTuistでユニットテストを定義する方法を比較した別の例です：

::: code-group
```txt [BUILD (Bazel)]
ios_unit_test(
    name = "MyLibraryTests",
    bundle_id = "dev.tuist.MyLibraryTests",
    minimum_os_version = "16.0",
    test_host = "//MyApp:MyLibrary",
    deps = [":MyLibraryTests.library"],
)

```
```swift [Project.swift (Tuist)]
let project = Project(
    // ...
    targets: [
        .target(
            name: "MyLibraryTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.MyLibraryTests",
            sources: "Tests/MyLibraryTests/**",
            dependencies: [
                .target(name: "MyLibrary"),
            ]
        )
    ]
)
```
<!-- -->
:::


## Swift Package Managerの依存関係 {#swift-package-manager-dependencies}

Bazelでは、 [`rules_swift_package_manager`](https://github.com/cgrindel/rules_swift_package_manager) [Gazelle](https://github.com/bazelbuild/bazel-gazelle/blob/master/extend.md) プラグインを使用して、Swiftパッケージを依存関係として利用できます。このプラグインは、依存関係の信頼できる情報源として`Package.swift`を必要とします。その意味で、TuistのインターフェースはBazelと似ています。`tuist install`コマンドを使用して、パッケージの依存関係を解決し、取得できます。解決が完了したら、`tuist generate`コマンドでプロジェクトを生成できます。

```bash
tuist install # Fetch dependencies defined in Tuist/Package.swift
tuist generate # Generate an Xcode project
```

## プロジェクトの生成 {#project-generation}

コミュニティは、一連のルールである [rules_xcodeproj](https://github.com/MobileNativeFoundation/rules_xcodeproj)を提供しており、Bazelで宣言されたプロジェクトからXcodeプロジェクトを生成できます。`BUILD`ファイルに何らかの設定を追加する必要があるBazelとは異なり、Tuistは全く設定を必要としません。プロジェクトのルートディレクトリで`tuist generate`を実行するだけで、TuistがXcodeプロジェクトを生成してくれます。
