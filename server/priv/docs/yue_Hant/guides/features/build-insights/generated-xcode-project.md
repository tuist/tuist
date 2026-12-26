---
{
  "title": "自動產生嘅 Xcode 專案",
  "titleTemplate": ":title · 建構洞察 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist 儀表板追蹤 Tuist 自動產生嘅 Xcode 專案嘅建構洞察。"
}
---
# 自動產生嘅 Xcode 專案 {#generated-xcode-project-build-insights}

> [!NOTE]
> 自動產生嘅 schemes 會自動包含 `tuist inspect build` post-action。
>
> 如果你唔想喺自動產生嘅 schemes 追蹤建構洞察，可以用 [buildInsightsDisabled](https://projectdescription.tuist.dev/documentation/projectdescription/tuist).

如果你用緊自動產生嘅專案同自訂 schemes，你需要自己加入 post-action。對於 [Mise](https://mise.jdx.dev/):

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

如果你冇用 Mise，你需要確保 `tuist` 喺 scheme 嘅環境入面可用，因為 Xcode post-actions 唔會繼承你 shell 嘅 `PATH`。對於 [Homebrew](https://brew.sh/) 安裝：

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
