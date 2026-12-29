---
{
  "title": "生成されたXcodeプロジェクト",
  "titleTemplate": ":title · ビルドインサイト · 機能 · ガイド · Tuist",
  "description": "Tuistダッシュボードで、Tuistによって生成されたXcodeプロジェクトのビルド分析を追跡します。"
}
---
# 生成されたXcodeプロジェクト {#generated-xcode-project-build-insights}

> [!NOTE]
> 自動生成されたスキームには自動的に `tuist inspect build` ポストアクションが含まれています。
>
> 生成されたスキームでビルドインサイトの追跡を無効にするには、 [buildInsightsDisabled](https://projectdescription.tuist.dev/documentation/projectdescription/tuist).

を使用してください。カスタムスキームで生成されたプロジェクトを使用している場合、ポストアクションは手動で追加する必要があります。 [Mise](https://mise.jdx.dev/):

```swift
let project = Project(
    name: "MyProject",
    targets: [
        // Your targets
    ],
    schemes: [
        .scheme(
            name: "MyApp",
            shared: true,
            buildAction: .buildAction(
                targets: ["MyApp"],
                postActions: [
                    .executionAction(
                        title: "Inspect Build",
                        scriptText: """
                        $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
                        """,
                        target: "MyApp"
                    )
                ],
                runPostActionsOnFailure: true
            ),
            runAction: .runAction(configuration: "Debug")
        )
    ]
)
```

を使用していない場合、 `tuist` がスキームの環境で利用可能であることを確認する必要があります。Xcodeのポストアクションはシェルの `PATH`環境を継承しないためです。 [Homebrew](https://brew.sh/) のインストール:

```swift
buildAction: .buildAction(
    targets: ["MyApp"],
    postActions: [
        .executionAction(
            title: "Inspect Build",
            scriptText: """
            export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
            tuist inspect build
            """,
            target: "MyApp"
        )
    ],
    runPostActionsOnFailure: true
)
```

<!-- @snippet: ./_xcode-ci -->

<!-- @snippet: ./_xcode-network-trusted -->

<!-- @snippet: ./_xcode-machine-metrics -->

<!-- @snippet: ./_xcode-actor-claim -->

<!-- @snippet: ./_xcode-custom-metadata -->
