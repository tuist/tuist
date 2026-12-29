---
{
  "title": "メタデータタグ",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "ターゲットのメタデータタグを使用してプロジェクトを整理し、特定の部分に集中する方法を理解する"
}
---
# メタデータタグ {#metadata-tags}

プロジェクトの規模と複雑さが増すにつれ、コードベース全体を一度に扱うことは非効率になることがあります。Tuistは **メタデータタグ** ターゲットを論理的なグループに整理し、開発中にプロジェクトの特定の部分に集中するための方法として提供しています。

## メタデータタグとは {#what-are-metadata-tags}

メタデータタグは、プロジェクト内のターゲットに付与できる文字列ラベルです。これらはマーカーとして機能し、以下のことを可能にします。

- **関連するターゲットのグループ化** - 同じ機能、チーム、またはアーキテクチャ層に属するターゲットにタグを付ける
- **ワークスペースの絞り込み** - 特定のタグを持つターゲットのみを含むプロジェクトを生成する
- **ワークフローの最適化** - コードベースの無関係な部分を読み込まずに、特定の機能に取り組む
- **ソースとして保持するターゲットの選択** - キャッシュ時にソースとして保持したいターゲットのグループを選択する

タグはターゲットの `metadata` プロパティを使用して定義され、文字列の配列として保存されます。

## メタデータタグの定義 {#defining-metadata-tags}

プロジェクトマニフェスト内の任意のターゲットにタグを追加できます。

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "Authentication",
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.authentication",
            sources: ["Sources/**"],
            metadata: .metadata(tags: ["feature:auth", "team:identity"])
        ),
        .target(
            name: "Payment",
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.payment",
            sources: ["Sources/**"],
            metadata: .metadata(tags: ["feature:payment", "team:commerce"])
        ),
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "com.example.app",
            sources: ["Sources/**"],
            dependencies: [
                .target(name: "Authentication"),
                .target(name: "Payment")
            ]
        )
    ]
)
```

## タグ付きターゲットへの絞り込み {#focusing-on-tagged-targets}

ターゲットにタグを付けたら、`tuist generate` コマンドを使用して、特定のターゲットのみを含む絞り込まれたプロジェクトを作成できます。

### タグによる絞り込み

`tag:` プレフィックスを使用して、特定のタグに一致するすべてのターゲットを含むプロジェクトを生成します。

```bash
# Generate project with all authentication-related targets
tuist generate tag:feature:auth

# Generate project with all targets owned by the identity team
tuist generate tag:team:identity
```

### 名前による絞り込み

名前で特定のターゲットに絞り込むこともできます。

```bash
# Generate project with the Authentication target
tuist generate Authentication
```

### 絞り込みの仕組み

ターゲットに絞り込むと、次のようになります。

1. **含まれるターゲット** - クエリに一致するターゲットが生成されたプロジェクトに含まれます
2. **依存関係** - 絞り込まれたターゲットのすべての依存関係が自動的に含まれます
3. **テストターゲット** - 絞り込まれたターゲットのテストターゲットが含まれます
4. **除外** - その他のすべてのターゲットはワークスペースから除外されます

これにより、機能の開発に必要なものだけを含む、より小さく管理しやすいワークスペースが得られます。

## タグの命名規則 {#tag-naming-conventions}

タグには任意の文字列を使用できますが、一貫した命名規則に従うことで、タグを整理しやすくなります。

```swift
// Organize by feature
metadata: .metadata(tags: ["feature:authentication", "feature:payment"])

// Organize by team ownership
metadata: .metadata(tags: ["team:identity", "team:commerce"])

// Organize by architectural layer
metadata: .metadata(tags: ["layer:ui", "layer:business", "layer:data"])

// Organize by platform
metadata: .metadata(tags: ["platform:ios", "platform:macos"])

// Combine multiple dimensions
metadata: .metadata(tags: ["feature:auth", "team:identity", "layer:ui"])
```

`feature:` のようなプレフィックスを使用する, `team:` や `layer:` のようなプレフィックスを使用すると、各タグの目的を理解しやすくなり、命名の競合を避けることができます。

## システムタグ {#system-tags}

Tuistはシステム管理タグに`tuist:`プレフィックスを使用します。これらのタグはTuistによって自動的に適用され、キャッシュプロファイルで特定の種類の生成コンテンツをターゲットにするために使用できます。

### 利用可能なシステムタグ

| タグ | 説明 |
| --- | --- |
| `tuist:synthesized` | 静的ライブラリと静的フレームワークのリソース処理用にTuistが作成する合成バンドルターゲットに適用されます。これらのバンドルは、リソースアクセサAPIを提供するために歴史的な理由で存在しています。 |

### キャッシュプロファイルでのシステムタグの使用

キャッシュプロファイルでシステムタグを使用して、合成ターゲットを含めたり除外したりできます。

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        cacheOptions: .options(
            profiles: .profiles(
                [
                    "development": .profile(
                        .onlyExternal,
                        and: ["tag:tuist:synthesized"]  // Also cache synthesized bundles
                    )
                ],
                default: .onlyExternal
            )
        )
    )
)
```

> [!TIP]
> **合成バンドルは親タグを継承する**
>
> 合成バンドルターゲットは、`tuist:synthesized`タグを受け取ることに加えて、親ターゲットからのすべてのタグを継承します。つまり、静的ライブラリに`feature:auth`タグを付けると、その合成リソースバンドルには`feature:auth`タグと`tuist:synthesized`タグの両方が付けられます。


## プロジェクト記述ヘルパーでのタグの使用 {#using-tags-with-helpers}

<.localized_link href="/guides/features/projects/code-sharing">プロジェクト記述ヘルパー</.localized_link>を活用して、プロジェクト全体でのタグの適用方法を標準化できます。

```swift
// Tuist/ProjectDescriptionHelpers/Project+Templates.swift
import ProjectDescription

extension Target {
    public static func feature(
        name: String,
        team: String,
        dependencies: [TargetDependency] = []
    ) -> Target {
        .target(
            name: name,
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.\(name.lowercased())",
            sources: ["Sources/**"],
            dependencies: dependencies,
            metadata: .metadata(tags: [
                "feature:\(name.lowercased())",
                "team:\(team.lowercased())"
            ])
        )
    }
}
```

次に、マニフェストで使用します。

```swift
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project(
    name: "Features",
    targets: [
        .feature(name: "Authentication", team: "Identity"),
        .feature(name: "Payment", team: "Commerce"),
    ]
)
```

## メタデータタグを使用する利点 {#benefits}

### 開発体験の向上

プロジェクトの特定の部分に焦点を当てることで、次のことが可能になります。

- **Xcodeプロジェクトサイズの削減** - 起動やナビゲーションがより高速な小規模なプロジェクトで作業する
- **ビルドの高速化** - 現在の作業に必要なものだけをビルドする
- **集中力向上** - 無関係なコードによる注意散漫を避ける
- **インデックス作成の最適化** - Xcodeがインデックスを作成するコードが減り、オートコンプリートが高速化される

### プロジェクトの整理

タグは、コードベースを整理するための柔軟な方法を提供します。

- **多角的な分類** - 機能、チーム、レイヤー、プラットフォーム、またはその他の任意の側面でターゲットをタグ付けする
- **構造変更なし** - ディレクトリ構造を変更せずに分類構造を追加する
- **横断的な関心事** - 1つのターゲットが複数の論理グループに属することができる

### キャッシュとの統合

メタデータタグは<.localized_link href="/guides/features/cache">Tuistのキャッシュ機能</.localized_link>とシームレスに連携します。:

```bash
# Cache all targets
tuist cache

# Focus on targets with a specific tag and use cached dependencies
tuist generate tag:feature:payment
```

## ベストプラクティス {#best-practices}

1. **シンプルに始める** - 単一のタグ付け側面（例：機能）から始め、必要に応じて拡張する
2. **一貫性を保つ** - すべてのマニフェストで同じ命名規則を使用する
3. **タグをドキュメント化する** - 利用可能なタグとその意味の一覧をプロジェクトのドキュメントに記載する
4. **ヘルパーの活用** - プロジェクト記述ヘルパーを活用し、タグの適用を標準化する
5. **定期的な見直し** - プロジェクトの変化に合わせてタグ付け戦略を見直し、更新する

## 関連機能 {#related-features}

- <.localized_link href="/guides/features/projects/code-sharing">コード共有</.localized_link> - プロジェクト記述ヘルパーを活用してタグの使い方を標準化する
- <.localized_link href="/guides/features/cache">キャッシュ</.localized_link> - タグとキャッシュを組み合わせて最適なビルドパフォーマンスを実現する
- <.localized_link href="/guides/features/selective-testing">選択的テスト</.localized_link> - 変更されたターゲットに対してのみテストを実行する
