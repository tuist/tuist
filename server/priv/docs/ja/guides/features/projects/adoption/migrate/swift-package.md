---
{
  "title": "Swift Packageの移行",
  "titleTemplate": ":title · 移行 · 導入 · プロジェクト · 機能 · ガイド · Tuist",
  "description": "Swift Package Managerによるプロジェクト管理からTuistへ移行します。"
}
---
# Swift Packageの移行 {#migrate-a-swift-package}

Swift Package Managerは、Swiftコードの依存関係マネージャーとして登場しましたが、意図せずプロジェクト管理やObjective-Cなどの他のプログラミング言語のサポートという問題を解決することになりました。このツールは別の目的を念頭に設計されているため、大規模なプロジェクト管理には柔軟性、パフォーマンス、Tuistが提供する機能が不足しており、課題が生じることがあります。この状況は、 [BumbleでのiOSのスケーリング](https://medium.com/bumble-tech/scaling-ios-at-bumble-239e0fa009f2) という記事でよく述べられており、Swift Package ManagerとネイティブのXcodeプロジェクトのパフォーマンスを比較した次の表が含まれています。

<img style="max-width: 400px;" alt="A table that compares the regression in performance when using SPM over native Xcode projects" src="/images/guides/start/migrate/performance-table.webp">

Swift Package Managerが同様のプロジェクト管理役割を果たせると考え、Tuistの必要性に疑問を抱く開発者や組織によく遭遇します。中には移行に踏み切るものの、後になって開発者体験が大幅に低下したことに気づくケースもあります。例えば、ファイルの名前変更後にリインデックスに最大15秒かかることがあります。15秒もです！

**AppleがSwift Package Managerを大規模開発向けに最適化されたプロジェクトマネージャーにするかどうかは不透明です。** しかし、そのような兆候は見られません。実際、全く逆の方向に進んでいます。暗黙的な設定による利便性の追求など、Xcodeに影響を受けた意思決定が行われており、 <.localized_link href="/guides/features/projects/cost-of-convenience">ご存知の通り、</.localized_link> これは大規模開発における複雑化の要因となります。Appleには、依存関係マネージャーとしては理にかなっていてもプロジェクトマネージャーとしては適切ではない、例えばプロジェクト定義のインターフェースとしてコンパイル言語を使用するといった、一部の意思決定について第一原理に立ち返って見直す必要があると考えています。

> [!TIP]
> **依存関係マネージャーとしてのSwiftPM**
>
> TuistはSwift Package Managerを依存関係マネージャーとして扱っており、それは非常に優れたものです。依存関係の解決とビルドに使用しますが、プロジェクト定義には使用しません。それはその目的で設計されていないからです。詳細な比較については、 [Swift Package ManagerとTuistの比較](https://tuist.dev/compare/swift-package-manager).


## Swift Package ManagerからTuistへの移行 {#migrating-from-swift-package-manager-to-tuist}

Swift Package ManagerとTuistの類似性により、移行プロセスはスムーズに進みます。主な違いは、`Package.swift`の代わりにTuistのDSLを使用してプロジェクトを定義することです。.

まず、`Package.swift`と同じディレクトリに`Project.swift`ファイルを作成します。`Project.swift`ファイルにはプロジェクトの定義を記述します。以下は、単一のターゲットを持つプロジェクトを定義する`Project.swift`ファイルの例です。

```swift
import ProjectDescription

let project = Project(
    name: "App",
    targets: [
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.App",
            sources: ["Sources/**/*.swift"]*
        ),
    ]
)
```

いくつか注意点があります。

- **ProjectDescription**: `PackageDescription`の代わりに`ProjectDescription`を使用します。.
- **Project:** `package`インスタンスをエクスポートする代わりに、`project`インスタンスをエクスポートします。
- **Xcodeの言語:** プロジェクト定義に使用するプリミティブはXcodeの言語を模倣しているため、スキーム、ターゲット、ビルドフェーズなどが用意されています。

次に、以下の内容で`Tuist.swift`ファイルを作成します。

```swift
import ProjectDescription

let tuist = Tuist()
```

`Tuist.swift`にはプロジェクトの設定が含まれており、そのパスはプロジェクトのルートを特定するための基準となります。Tuistプロジェクトの構造について詳しくは、<.localized_link href="/guides/features/projects/directory-structure">ディレクトリ構造</.localized_link>のドキュメントを参照してください。

## プロジェクトの編集 {#editing-the-project}

次のコマンドを使用して、 <.localized_link href="/guides/features/projects/editing">`tuist edit`</.localized_link> Xcodeでプロジェクトを編集できます。このコマンドにより、Xcodeプロジェクトが生成され、それを開いて作業を開始できます。

```bash
tuist edit
```

プロジェクトの規模に応じて、一度に移行するか、段階的に移行するかを検討してください。DSLとワークフローに慣れるために、小さなプロジェクトから始めることをお勧めします。常に最も依存されているターゲットから始め、トップレベルのターゲットまで順を追って移行することをお勧めします。
