---
{
  "title": "Swift",
  "titleTemplate": ":title · パッケージレジストリ · 機能 · ガイド · Tuist",
  "description": "TuistのSwiftパッケージレジストリとTuistのグローバルキャッシュネットワークにより、Swift Package Managerの依存関係解決を数分から数秒に高速化します。"
}
---
# Swiftパッケージレジストリ {#swift-package-registry}

依存関係の数が増えるにつれて、その解決にかかる時間も増大します。他のパッケージマネージャーである [CocoaPods](https://cocoapods.org/) または [npm](https://www.npmjs.com/) は中央集権型ですが、Swift Package Managerはそうではありません。そのため、SwiftPMは各リポジトリをディープクローンして依存関係を解決する必要があり、時間がかかり、中央集権型のアプローチよりも多くのメモリを消費します。これに対処するため、Tuistは [パッケージレジストリ](https://github.com/swiftlang/swift-package-manager/blob/main/Documentation/PackageRegistry/PackageRegistryUsage.md)の実装を提供しているため、実際に必要な _コミットのみをダウンロードできます。_. レジストリのパッケージは [Swift Package Index](https://swiftpackageindex.com/) に基づいています。そこでパッケージが見つかれば、そのパッケージはTuist Registryでも利用可能です。さらに、パッケージはエッジストレージを使用して世界中に分散されており、解決時のレイテンシを最小限に抑えます。

## 使い方 {#usage}

レジストリをセットアップするには、次の2つの方法があります。

### オプション1: 生成時の自動セットアップ（推奨） {#automatic-setup}

Tuistを使用してプロジェクトを生成している場合、 `registryEnabled` オプションを `Tuist.swift` 設定に指定することで、レジストリを有効にできます。

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            registryEnabled: true
        )
    )
)
```

このオプションを使用すると、 `tuist generate` ワークスペースにレジストリ設定ファイルが自動的に作成されます。これにより、 `tuist registry setup` を個別に実行する必要がなくなります。

> [!TIP]
> `registryEnabled` さらに、TuistのXcodeProjベースの統合ではなく、XcodeのデフォルトのSwift Package Manager統合を通じて依存関係を統合するプロジェクトのレジストリも設定します。ただし、レジストリからソースコントロールURLで宣言されたパッケージを解決するようにXcodeを設定するわけではありません。そのためには、 `tuist registry setup` を各マシンで一度実行します。詳細は <.localized_link href="/guides/features/package-registries/swift/xcode-project#resolving-source-control-packages">ソースコントロールパッケージの解決</.localized_link>.


### オプション2: 手動セットアップ {#manual-setup}

レジストリを手動でセットアップするには、プロジェクトのディレクトリで次のコマンドを実行します。

```bash
tuist registry setup
```

このコマンドは、プロジェクトのレジストリを有効にするレジストリ設定ファイルを生成します。チームメンバーもレジストリの恩恵を受けられるように、このファイルがコミットされていることを確認してください。

### 認証（オプション） {#authentication}

認証は **オプションです**. 認証なしでも、レート制限 **1分あたり1,000リクエスト** （IPアドレスごと）でレジストリを利用できます。より高いレート制限である **1分あたり20,000リクエスト**, を取得するには、次のコマンドを実行して認証を行います。

```bash
tuist registry login
```

> [!NOTE]
> 認証には <.localized_link href="/guides/server/accounts-and-projects">Tuistアカウントとプロジェクトが必要です</.localized_link>.


### 依存関係の解決 {#resolving-dependencies}

ソースコントロールではなくレジストリから依存関係を解決するには、プロジェクトの設定に応じて以下の手順をお読みください。
- <.localized_link href="/guides/features/package-registries/swift/xcode-project">Xcodeプロジェクト</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/generated-project">Xcodeパッケージ統合を使用した生成済みプロジェクト</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/xcodeproj-integration">XcodeProjベースのパッケージ統合を使用した生成済みプロジェクト</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/swift-package">Swiftパッケージ</.localized_link>

CIでレジストリを設定するには、次のガイドに従ってください。 <.localized_link href="/guides/features/package-registries/swift/continuous-integration">継続的インテグレーション</.localized_link>.

### パッケージレジストリ識別子 {#package-registry-identifiers}

パッケージレジストリ識別子を `Package.swift` または `Project.swift` ファイルで使用する場合は、パッケージのURLをレジストリの規約に変換する必要があります。レジストリ識別子は常に `{organization}.{repository}`の形式です。たとえば、 `https://github.com/pointfreeco/swift-composable-architecture` パッケージのレジストリを使用する場合、パッケージレジストリ識別子は `pointfreeco.swift-composable-architecture`.

> [!NOTE]
> 識別子に含めることができるドットは1つだけです。リポジトリ名にドットが含まれている場合は、アンダースコアに置き換えられます。
> たとえば、 `https://github.com/groue/GRDB.swift` パッケージのレジストリ識別子は `groue.GRDB_swift`.

