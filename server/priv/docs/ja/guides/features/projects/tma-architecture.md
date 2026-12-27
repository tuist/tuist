---
{
  "title": "モジュラーアーキテクチャ (TMA)",
  "titleTemplate": ":title · プロジェクト · 機能 · ガイド · Tuist",
  "description": "モジュラーアーキテクチャ (TMA) と、それを使用したプロジェクトの構成方法について解説します。"
}
---
# モジュラーアーキテクチャ (TMA) {#the-modular-architecture-tma}

TMA は、スケーラビリティの確保、ビルドおよびテストサイクルの最適化、チームにおけるベストプラクティスの徹底を目的とした、アプリケーションを構造化するアーキテクチャアプローチです。その中核となる考え方は、明確で簡潔な API で相互接続される独立した機能をビルドすることで、アプリケーションを構築することです。

本ガイドラインでは、アーキテクチャの原則を紹介し、アプリケーションの機能を異なるレイヤーに識別・整理する方法を解説します。また、本アーキテクチャの導入を検討している方向けに、ヒント、ツール、アドバイスも提供します。

> [!NOTE]
> **µFeatures**
>
> このアーキテクチャは以前、µFeatures と呼ばれていました。その目的と背後にある原則をより適切に反映させるため、モジュラーアーキテクチャ (TMA) に名称を変更しました。


## 基本原則 {#core-principle}

開発者は以下のことができる必要があります **ビルド、テスト、動作確認** を、メインアプリから独立して迅速に実行し、UI プレビュー、コード補完、デバッグなどの Xcode 機能が確実に動作するようにする必要があります。

## モジュールとは {#what-is-a-module}

モジュールはアプリケーションの機能を表し、次の 5 つのターゲット（target は Xcode のターゲットを指します）の組み合わせです。

- **ソース:** 機能のソースコード (Swift、Objective-C、C++、JavaScript...) とそのリソース (画像、フォント、ストーリーボード、xib) を含みます。
- **インターフェース:** 機能のパブリックインターフェースとモデルを含むコンパニオンターゲットです。
- **テスト:** 機能のユニットテストと統合テストを含みます。
- **Testing:** テストやサンプルアプリで使用できるテストデータを提供します。また、後で見るように、他の機能で使用できるモジュールのクラスとプロトコルのモックも提供します。
- **サンプル:** 開発者が特定の条件 (異なる言語、画面サイズ、設定) で機能を試すために使用できるサンプルアプリを含みます。

ターゲットの命名規則に従うことをお勧めします。Tuist の DSL を使用すると、プロジェクトでこれを強制できます。

| ターゲット | 依存関係 | 内容 |
| ---- | ---- | ---- |
| `Feature` | `FeatureInterface` | ソースコードとリソース |
| `FeatureInterface` | - | パブリックインターフェースとモデル |
| `FeatureTests` | `Feature`, `FeatureTesting` | ユニットテストと統合テスト |
| `FeatureTesting` | `FeatureInterface` | テストデータとモック |
| `FeatureExample` | `FeatureTesting`, `Feature` | サンプルアプリ |

> [!TIP]
> **UI プレビュー**
>
> `Feature` は `FeatureTesting` を Development Asset として使用して、UI プレビューを有効にできます


> [!WARNING]
> **テストターゲットの代わりにコンパイラディレクティブを使用する**
>
> 代わりに、コンパイラディレクティブを使用して、`Debug` 用にコンパイルするときにテストデータとモックを `Feature` または `FeatureInterface` ターゲットに含めることもできます。グラフは簡素化されますが、アプリの実行に不要なコードをコンパイルすることになります。


## モジュールが必要な理由 {#why-a-module}

### 明確で簡潔な API {#clear-and-concise-apis}

アプリのソースコードがすべて同じターゲットに存在する場合、コード内に暗黙の依存関係が生まれやすく、いわゆるスパゲッティコードに陥りがちです。すべてが強く結合され、状態は予測不可能になり、新しい変更を加えることは悪夢となります。機能を独立したターゲットで定義する際、機能の実装の一環として公開APIを設計する必要があります。何を公開し、機能をどのように利用させるか、何を非公開にするかを決定しなければなりません。機能のクライアントがどのように機能を利用するかをより細かく制御でき、安全なAPIを設計することで良いプラクティスを強制できます。

### 小さなモジュール {#small-modules}

[分割統治](https://en.wikipedia.org/wiki/Divide_and_conquer). 小さなモジュールで作業することで、より集中でき、機能を分離してテストや試行が可能になります。さらに、必要なコンポーネントのみをコンパイルする選択的コンパイルにより、開発サイクルは大幅に高速化します。アプリ全体のコンパイルが必要になるのは、最後に機能をアプリに統合する作業の最終段階のみです。

### 再利用性 {#reusability}

フレームワークやライブラリを使用することで、アプリや拡張機能などの他のプロダクト間でコードを再利用することが推奨されます。モジュールとして構築することで、その再利用は非常に簡単になります。既存のモジュールを組み合わせ、 _（必要に応じて）_ プラットフォーム固有のUIレイヤー。

## 依存関係 {#dependencies}

モジュールが別のモジュールに依存する場合、そのインターフェースターゲットに対して依存関係を宣言します。これには2つの利点があります。1つは、モジュールの実装が別のモジュールの実装に結合されるのを防ぎ、もう1つは、機能の実装と直接および推移的な依存関係のインターフェースのみをコンパイルすればよいため、クリーンビルドが高速化することです。このアプローチは、SwiftRockの [Interface Modulesを使用したiOSビルド時間の短縮](https://swiftrocks.com/reducing-ios-build-times-by-using-interface-targets).

インターフェースに依存する場合、アプリは実行時に実装のグラフを構築し、それを必要とするモジュールに依存性注入する必要があります。TMAはこれを行う方法について特定の意見はありませんが、ビルド時の間接参照を追加しない依存性注入ソリューションやパターン、またはこの目的のために設計されていないプラットフォームAPIを使用するソリューションを使用することをお勧めします。

## プロダクトタイプ {#product-types}

モジュールを構築する際、 **ライブラリとフレームワーク**, 、および **静的リンクと動的リンク** からターゲットに対して選択できます。Tuistがなければ、依存関係グラフを手動で設定する必要があるため、この決定はもう少し複雑になります。しかし、Tuist Projectsのおかげで、これはもはや問題ではありません。

開発中は、<.localized_link href="/guides/features/projects/synthesized-files#bundle-accessors">bundle accessors</.localized_link>を使用して動的ライブラリまたはフレームワークを使用し、バンドルにアクセスするロジックをターゲットのライブラリまたはフレームワークの性質から切り離すことをお勧めします。これは、高速なコンパイル時間と、 [SwiftUI Previews](https://developer.apple.com/documentation/swiftui/previews-in-xcode) が確実に動作するために重要です。また、リリースビルドではアプリの高速な起動を確保するために静的ライブラリまたはフレームワークを使用します。<.localized_link href="/guides/features/projects/dynamic-configuration#configuration-through-environment-variables">dynamic configuration</.localized_link>を活用して、生成時にプロダクトタイプを変更できます。

```bash
# You'll have to read the value of the variable from the manifest
# and use it to change the linking type
TUIST_PRODUCT_TYPE=static-library tuist generate
```

```swift
// You can place this in your manifest files or helpers
// and use the returned value when instantiating targets.
func productType() -> Product {
    if case let .string(productType) = Environment.productType {
        return productType == "static-library" ? .staticLibrary : .framework
    } else {
        return .framework
    }
}
```


> [!WARNING]
> **マージ可能なライブラリ**
>
> Appleは、静的ライブラリと動的ライブラリ間の切り替えの煩雑さを軽減するために、 [マージ可能なライブラリ](https://developer.apple.com/documentation/xcode/configuring-your-project-to-use-mergeable-libraries)を導入しようとしました。しかし、これによりビルド時の非決定性が導入され、ビルドが再現不可能になり、最適化が難しくなるため、使用はお勧めしません。


## コード {#code}

TMAはモジュールのコードアーキテクチャやパターンについて特定の意見はありません。しかし、私たちの経験に基づいたいつかのヒントを共有したいと思います。

- **コンパイラを活用することは素晴らしいです。** コンパイラを活用しすぎると、生産性が低下し、プレビューなどの一部のXcode機能が不安定に動作する原因になる可能性があります。コンパイラを使用して良いプラクティスを強制し、早期にエラーを検出することをお勧めしますが、コードの読みやすさや保守性を損なうほどではありません。
- **Swift Macrosは控えめに使用してください。** 非常に強力ですが、コードの読みやすさや保守性を損なう可能性もあります。
- **プラットフォームと言語を受け入れ、抽象化しないでください。** 精巧な抽象化レイヤーを作成しようとすると、逆効果になる可能性があります。プラットフォームと言語は、追加の抽象化レイヤーを必要とせずに優れたアプリを構築できるほど強力です。機能を構築する際の参考として、優れたプログラミングおよびデザインパターンを使用してください。


## リソース {#resources}

- [µFeaturesの構築](https://speakerdeck.com/pepibumur/building-ufeatures)
- [フレームワーク指向プログラミング](https://speakerdeck.com/pepibumur/framework-oriented-programming-mobilization-dot-pl)
- [フレームワークとSwiftへの旅](https://speakerdeck.com/pepibumur/a-journey-into-frameworks-and-swift)
- [フレームワークを活用してiOS開発を高速化する - パート1](https://developers.soundcloud.com/blog/leveraging-frameworks-to-speed-up-our-development-on-ios-part-1)
- [ライブラリ指向プログラミング](https://academy.realm.io/posts/justin-spahr-summers-library-oriented-programming/)
- [モダンフレームワークの構築](https://developer.apple.com/videos/play/wwdc2014/416/)
- [xcconfigファイルの非公式ガイド](https://pewpewthespells.com/blog/xcconfig_guide.html)
- [静的ライブラリと動的ライブラリ](https://pewpewthespells.com/blog/static_and_dynamic_libraries.html)
