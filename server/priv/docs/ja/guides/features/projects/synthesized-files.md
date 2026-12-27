---
{
  "title": "合成ファイル",
  "titleTemplate": ":title · プロジェクト · 機能 · ガイド · Tuist",
  "description": "Tuistプロジェクトの合成ファイルについて解説します。"
}
---
# 合成ファイル {#synthesized-files}

Tuistは、Xcodeプロジェクトの管理と作業をより便利にするため、生成時にファイルやコードを自動生成できます。このページでは、この機能とプロジェクトでの活用方法について解説します。

## ターゲットリソース {#target-resources}

Xcodeプロジェクトでは、ターゲットにリソースを追加できます。しかし、ソースやリソースが頻繁に移動するモジュラープロジェクトで作業する場合など、チームはいくつかの課題に直面します。

- **一貫性のないランタイムアクセス**: リソースが最終プロダクトのどこに配置され、どのようにアクセスするかは、ターゲットのプロダクトタイプによって異なります。例えば、ターゲットがアプリケーションを表す場合、リソースはアプリケーションバンドルにコピーされます。これにより、バンドル構造を前提としたリソースアクセスコードが生まれ、コードの推論が難しくなり、リソースの移動も困難になるため、理想的ではありません。
- **リソースをサポートしないプロダクト**: 静的ライブラリなどの特定のプロダクトはバンドルではないため、リソースをサポートしません。そのため、フレームワークなど別のプロダクトタイプに頼らざるを得なくなりますが、これはプロジェクトやアプリにオーバーヘッドを追加する可能性があります。例えば、静的フレームワークは最終プロダクトに静的にリンクされ、リソースのみを最終プロダクトにコピーするためのビルドフェーズが必要になります。あるいは動的フレームワークの場合、Xcodeはバイナリとリソースの両方を最終プロダクトにコピーしますが、フレームワークを動的にロードする必要があるため、アプリの起動時間が長くなります。
- **ランタイムエラーが発生しやすい**: リソースは名前と拡張子（文字列）によって識別されます。そのため、これらのいずれかにタイプミスがあると、リソースにアクセスしようとした際にランタイムエラーが発生します。コンパイル時に検出されず、リリース後にクラッシュを引き起こす可能性があるため、理想的ではありません。

Tuistは、 **バンドルとリソースにアクセスするための統一インターフェースを合成することで** 実装の詳細を抽象化します。

> [!WARNING]
> **推奨**
>
> Tuistが合成したインターフェースを通じてリソースにアクセスすることは必須ではありませんが、コードの推論を容易にし、リソースの移動をスムーズにするため、推奨します。


## リソース {#resources}

Tuistは、Swiftで `Info.plist` やエンタイトルメントなどのファイルの内容を宣言するためのインターフェースを提供します。
これは、ターゲットやプロジェクト間の一貫性を確保し、
コンパイラを活用してコンパイル時に問題を検出するのに役立ちます。
独自に抽象化を行って内容をモデル化し、ターゲットやプロジェクト間で共有することもできます。

プロジェクトが生成される際、
Tuistはそれらのファイルの内容を合成し、それらを定義するプロジェクトを含むディレクトリからの相対パスにある `Derived` ディレクトリに書き込みます。

> [!TIP]
> **DerivedディレクトリをGitignoreする**
>
> プロジェクトの `.gitignore` ファイルに `Derived` ディレクトリを追加することをお勧めします。


## バンドルアクセサ {#bundle-accessors}

Tuistは、ターゲットリソースを含むバンドルにアクセスするためのインターフェースを合成します。

### Swift {#swift}

ターゲットには、バンドルを公開する `Bundle` 型のエクステンションが含まれます。

```swift
let bundle = Bundle.module
```

### Objective-C {#objectivec}

Objective-Cでは、バンドルにアクセスするための `{Target}Resources` インターフェースが提供されます。

```objc
NSBundle *bundle = [MyFeatureResources bundle];
```

> [!WARNING]
> **内部ターゲットの制限**
>
> 現在、TuistはObjective-Cのソースのみを含む内部ターゲットに対してリソースバンドルアクセサを生成しません。これは既知の制限であり、次のissueで管理されています。 [issue #6456](https://github.com/tuist/tuist/issues/6456).


> [!TIP]
> **バンドルを介したライブラリでのリソースサポート**
>
> ターゲットのプロダクト（例えばライブラリ）がリソースをサポートしていない場合、Tuistはリソースをプロダクトタイプが `bundle` のターゲットに含め、最終プロダクトに確実に含まれ、インターフェースが正しいバンドルを指すようにします。これらの合成バンドルには自動的に `tuist:synthesized` タグが付けられ、親ターゲットのすべてのタグを継承するため、<.localized_link href="/guides/features/projects/metadata-tags#system-tags">キャッシュプロファイル</.localized_link>でそれらをターゲットにすることができます。.


## リソースアクセサー {#resource-accessors}

リソースは文字列を使用して名前と拡張子で識別されます。これはコンパイル時に検出されず、リリース時にクラッシュを引き起こす可能性があるため、理想的ではありません。これを防ぐため、Tuistは [SwiftGen](https://github.com/SwiftGen/SwiftGen) をプロジェクト生成プロセスに統合し、リソースにアクセスするためのインターフェースを合成します。これにより、コンパイラを活用して問題を確実に検出し、安心してリソースにアクセスできます。

Tuistには [テンプレートが](https://github.com/tuist/tuist/tree/main/cli/Sources/TuistGenerator/Templates) デフォルトで以下のリソースタイプに対するアクセサーを合成するために用意されています:

| リソースタイプ | 合成されるファイル |
| --- | ---- |
| 画像とカラー | `Assets+{Target}.swift` |
| 文字列 | `Strings+{Target}.swift` |
| Plist | `{NameOfPlist}.swift` |
| フォント | `Fonts+{Target}.swift` |
| ファイル | `Files+{Target}.swift` |

> 注: プロジェクトオプションに`disableSynthesizedResourceAccessors`オプションを渡すことで、プロジェクトごとにリソースアクセサーの合成を無効にできます。

### カスタムテンプレート {#custom-templates}

他のリソースタイプに対するアクセサーを合成するために独自のテンプレートを提供したい場合、
それは [SwiftGen](https://github.com/SwiftGen/SwiftGen),
でサポートされている必要があります。`Tuist/ResourceSynthesizers/{name}.stencil`に作成できます。,
nameはリソースのキャメルケース表記になります。

| リソース | テンプレート名 |
| --- | --- |
| strings | `Strings.stencil` |
| assets | `Assets.stencil` |
| plists | `Plists.stencil` |
| fonts | `Fonts.stencil` |
| coreData | `CoreData.stencil` |
| interfaceBuilder | `InterfaceBuilder.stencil` |
| json | `JSON.stencil` |
| yaml | `YAML.stencil` |
| files | `Files.stencil` |

アクセサーを合成するリソースタイプのリストを設定したい場合、
使用するリソースシンセサイザーのリストを渡して`Project.resourceSynthesizers`プロパティを使用できます:

```swift
let project = Project(name: "App", resourceSynthesizers: [.strings(), .fonts()])
```

> [注]
> **リファレンス**
>
> 以下の [こちらのサンプル](https://github.com/tuist/tuist/tree/main/examples/xcode/generated_ios_app_with_templates) で、カスタムテンプレートを使用してリソースへのアクセサーを合成する方法の例を確認できます。

