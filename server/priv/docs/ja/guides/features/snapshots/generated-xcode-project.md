---
{
  "title": "生成されたXcodeプロジェクト",
  "titleTemplate": ":title · Snapshots · Features · Guides · Tuist",
  "description": "Tuistで生成されたプロジェクトのすべてのSwiftUIプレビューをスナップショット化し、Tuistで変更をレビューします。"
}
---
# 生成されたXcodeプロジェクトのスナップショット {#generated-xcode-project-snapshots}

> [!IMPORTANT]
> **要件**
>
> - アカウントでスナップショットが有効になっていること。現在は招待制となっています: [お問い合わせ](mailto:contact@tuist.dev) または [Discordコミュニティ](https://discord.gg/VDX5Tq8x99) からアクセスをリクエストしてください。
> - <.localized_link href="/guides/get-started/generated-xcode-project">Tuistに接続された</.localized_link>プロジェクト.
> - プレビューをレンダリングするためのiOS 17またはmacOS 14

その [tuist/snapshots](https://github.com/tuist/snapshots) ライブラリは、アプリ内のすべてのSwiftUIプレビューを画像としてレンダリングするため、スナップショットテストを手動で記述する必要がありません。`tuist test`は実行後に画像をアップロードし、Tuistがそれらを<.localized_link href="/guides/features/snapshots#how-it-works">ベースライン</.localized_link>と比較します。.

## セットアップ {#set-up}

パッケージを `Tuist/Package.swift` に追加します:

```swift
let package = Package(
    name: "App",
    dependencies: [
        .package(url: "https://github.com/tuist/snapshots", .upToNextMinor(from: "0.1.0")),
    ]
)
```

次に、アプリと `TuistSnapshotsTesting` に依存するユニットテストターゲットと、それを実行するスキームを追加します。スキームはスナップショットセットの名前を付けます:

```swift
import ProjectDescription

let project = Project(
    name: "App",
    targets: [
        // Your app target, named "App".
        .target(
            name: "AppSnapshotTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.app-snapshot-tests",
            deploymentTargets: .iOS("17.0"),
            sources: ["Tests/AppSnapshotTests/**"],
            dependencies: [
                .target(name: "App"),
                .external(name: "TuistSnapshotsTesting"),
            ]
        ),
    ],
    schemes: [
        .scheme(
            name: "AppSnapshots",
            buildAction: .buildAction(targets: [.target("App")]),
            testAction: .targets([.testableTarget(target: "AppSnapshotTests")])
        ),
    ]
)
```

ターゲットにテストクラスを追加します。各プレビューは独自のテストになります:

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

パッケージを取得するために `tuist install` を実行します。

## 実行 {#run}

スキームを `tuist test` で実行します。異なるデバイスでは異なるサイズの画像がレンダリングされるため、常に同じシミュレーターで実行してください:

```bash
tuist test AppSnapshots --device "iPhone 17"
```

CIでは、テストがレンダリングした画像は実行後にアップロードされ、画像が変更されており、かつ誰も変更を承認していない場合にコマンドが失敗します。ローカル実行では、未コミットの変更がアップロードされてしまうため、何もアップロードされません。

> [!TIP]
> <.localized_link href="/guides/features/selective-testing">選択的テスト</.localized_link>を使用すると、スナップショットテストターゲットは、その画像が合格または承認された後にのみスキップされるため、誰も変更をレビューしていないターゲットを再実行でスキップすることはできません。実行がターゲットをスキップする場合、レンダリングされなかった画像は削除されたのではなく、スキップされたものとしてカウントされます。

<!-- @snippet: ./_previews-library -->
