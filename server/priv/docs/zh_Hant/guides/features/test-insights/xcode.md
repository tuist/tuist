---
{
  "title": "Xcode 測試洞察",
  "titleTemplate": ":title · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 測試洞察追蹤 Xcode 測試分析，以識別緩慢和不穩定的測試。"
}
---
# Xcode 測試洞察 {#xcode-test-insights}

Tuist 測試洞察提供 Xcode 測試分析，透過識別緩慢的測試或快速了解失敗的 CI 執行，來監控測試套件的健全狀況。隨著測試套件增長，越來越難以發現測試逐漸變慢或間歇性失敗等趨勢。Tuist 測試洞察提供你維持快速且可靠測試套件所需的可見度。

透過測試洞察，你可以解答以下問題：
- 我的測試變慢了嗎？哪些測試變慢了？
- 哪些測試不穩定且需要關注？
- 為什麼我的 CI 執行失敗了？

## 設定 {#setup}

若要開始追蹤測試，你可以利用 `tuist inspect test` 指令，將其新增至 scheme 的測試後置動作中：

![用於檢查測試的後置動作](/images/guides/features/build-insights/inspect-test-scheme-post-action.png)

如果你使用的是 [Mise](https://mise.jdx.dev/)，你的指令碼需要在後置動作環境中啟用 `tuist`：
```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
```

> [!TIP]
> **Mise 與專案路徑**
>
> 你的環境 `PATH` 環境變數不會被 scheme 後置動作繼承，因此你必須使用 Mise 的絕對路徑，
> 這取決於你安裝 Mise 的方式。此外，別忘了從專案中的 target 繼承建置設定，這樣你
> 才能從 $SRCROOT 指向的目錄執行 Mise。

只要你登入 Tuist 帳號，你的測試執行就會被追蹤。你可以在 Tuist 儀表板中存取測試洞察，並查看它們隨時間的變化：

![包含測試洞察的儀表板](/images/guides/features/build-insights/tests-dashboard.png)

除了整體趨勢外，你還可以深入查看每個單獨的測試，例如在 CI 上對失敗或緩慢的測試進行除錯時：

![測試詳細資訊](/images/guides/features/build-insights/test-detail.png)

## 生成的專案 {#generated-projects}

> [!NOTE]
> 自動生成的 schemes 會自動包含 `tuist inspect test` 後置動作。
>
> 如果你不想在自動生成的 schemes 中追蹤測試洞察，請使用 [testInsightsDisabled](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) 生成選項來停用此功能。

如果你使用帶有自訂 schemes 的生成專案，可以為測試洞察設定後置動作：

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
            buildAction: .buildAction(targets: ["MyApp"]),
            testAction: .testAction(
                targets: ["MyAppTests"],
                postActions: [
                    // Test insights: Track test duration and flakiness
                    .executionAction(
                        title: "Inspect Test",
                        scriptText: """
                        $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
                        """,
                        target: "MyAppTests"
                    )
                ]
            ),
            runAction: .runAction(configuration: "Debug")
        )
    ]
)
```

如果你沒有使用 Mise，你的指令碼可以簡化為：

```swift
testAction: .testAction(
    targets: ["MyAppTests"],
    postActions: [
        .executionAction(
            title: "Inspect Test",
            scriptText: "tuist inspect test"
        )
    ]
)
```

## 持續整合 {#continuous-integration}

若要在 CI 上追蹤測試洞察，你需要確保 CI 已<.localized_link href="/guides/server/authentication#continuous-integration">通過驗證</.localized_link>.

此外，你還需要執行以下其中一項：
- 在叫用 `xcodebuild` 動作時，使用 <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> 指令。
- 在 `xcodebuild` 叫用中新增 `-resultBundlePath`。

當 `xcodebuild` 在沒有 `-resultBundlePath` 的情況下測試你的專案時，不會生成所需的結果 bundle 檔案。`tuist inspect test` 後置動作需要這些檔案來分析你的測試。

### Git 歷史記錄 {#git-history}

在 CI 上，Tuist 還會上傳 checkout 的 commit 歷史記錄：commit SHA、其父項、commit 日期，以及執行所在的分支和其 pull request 的 base branch。不會上傳任何檔案內容、commit 訊息或作者。這能讓 Tuist 知道哪些 commit 進入了你的預設分支，例如 merge queue 測試的那些 commit。Tuist 會讀取 checkout 已有的歷史記錄，當 checkout 沒有 base branch 時，會向 remote 要求最新的 commit (`git ls-remote`)。在程式碼涵蓋範圍之外，它不會獲取歷史記錄。在包含程式碼涵蓋範圍時，會將淺層 checkout 轉為深層，但不包含檔案內容，以找出 pull request 的分支起點，並達到 Tuist 已有的 commit，因此永遠不會在沒有父項的情況下上傳 commit。

| 變數 | 效果 |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | 不讀取或上傳任何 Git 歷史紀錄。 |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | 僅讀取檢出內容，不聯絡遠端。 |
| `TUIST_GIT_BRANCH=<branch>` | 指定執行的分支名稱，優先於 CI 供應商與檢出時使用的分支。若 Tuist 無法識別該 CI 系統，且其檢出的是 commit 而非分支，請設定此選項，否則該次執行將沒有分支資訊。 |
