---
{
  "title": "Xcode 測試洞察",
  "titleTemplate": ":title · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "用 Tuist Test Insights 追蹤 Xcode 測試數據，搵出執行慢同不穩定嘅測試。"
}
---
# Xcode 測試洞察 {#xcode-test-insights}

Tuist Test Insights 提供 Xcode 測試數據，幫你監控測試套件嘅健康狀況，識別執行慢嘅測試或者快速了解 CI 執行失敗嘅原因。隨住測試套件擴大，你會越嚟越難察覺測試逐漸變慢或者間歇性失敗等趨勢。Tuist Test Insights 為你提供所需嘅透明度，確保測試套件保持快速同可靠。

透過 Test Insights，你可以解答以下問題：
- 我嘅測試係咪變慢咗？邊啲測試？
- 邊啲測試係不穩定測試，需要跟進？
- 點解我嘅 CI 執行會失敗？

## 設定 {#setup}

要開始追蹤測試，你可以利用 `tuist inspect test` 指令，將佢加入 scheme 嘅 test post-action：

![用於檢查測試嘅 Post-action](/images/guides/features/build-insights/inspect-test-scheme-post-action.png)

如果你用緊 [Mise](https://mise.jdx.dev/)，你嘅 script 將需要喺 post-action 環境中啟動 `tuist`：
```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
```

> [!TIP]
> **Mise 同專案路徑**
>
> 你環境中嘅 `PATH` 環境變數唔會被 scheme post action 繼承，因此你必須使用 Mise 嘅絕對路徑，
> 只要你登入 Tuist 帳戶，你嘅測試執行就會被追蹤。你可以喺 Tuist dashboard 存取測試洞察，並了解佢哋隨時間嘅變化：
> 包含測試洞察嘅 Dashboard

除咗整體趨勢，你仲可以深入查看每個獨立測試，例如喺 CI 上除錯失敗或執行慢嘅測試：

![測試詳情](/images/guides/features/build-insights/tests-dashboard.png)

生成嘅專案

![!NOTE](/images/guides/features/build-insights/test-detail.png)

## 生成專案 {#generated-projects}

> [如果你唔想喺自動生成嘅 schemes 中追蹤測試洞察，可以使用]
> 自動產生嘅 schemes 會自動包含 `tuist inspect test` post-action。
>
> generation 選項嚟停用。 [如果你使用帶有自訂 schemes 嘅生成專案，可以為測試洞察設定 post-actions：](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) 如果你冇用 Mise，你嘅 scripts 可以簡化為：

持續整合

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

如果你冇使用 Mise，你嘅腳本可以簡化為：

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

## 此外，你仲需要： {#continuous-integration}

要喺 CI 追蹤測試洞察，你需要確保你嘅 CI 已經<.localized_link href="/guides/server/authentication#continuous-integration">通過驗證</.localized_link>.

此外，你仲需要：
- 調用 `xcodebuild` 動作時，請使用 <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> 指令。
- 將 `-resultBundlePath` 加入你嘅 `xcodebuild` 調用中。

當 `xcodebuild` 喺冇 `-resultBundlePath` 嘅情況下測試你嘅專案時，唔會產生所需嘅 result bundle 檔案。`tuist inspect test` post-action 需要呢啲檔案嚟分析你嘅測試。

### 變數 {#git-history}

喺 CI 上，Tuist 仲會上傳 checkout 嘅 commit 歷史：commit SHA、佢哋嘅 parent、commit 日期，以及執行同其 pull request 嘅 base branch 所屬嘅分支。系統唔會上傳任何檔案內容、commit 訊息或作者。呢個機制讓 Tuist 知道邊啲 commit 合併咗去你嘅 default branch，例如 merge queue 測試過嘅嗰啲。Tuist 會讀取 checkout 現有嘅歷史，如果 checkout 冇 base branch，就會向 remote 請求最新嘅 commit (`git ls-remote`)。除咗 code coverage，佢唔會獲取歷史。進行 code coverage 時，shallow checkout 會被加深（唔包含檔案內容），以搵出 pull request 分叉嘅位置並取得 Tuist 已有嘅 commit，確保唔會喺缺少 parent 嘅情況下上傳任何 commit。

| 效果 | 效果 |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | 唔會讀取或上傳任何 Git 歷史記錄。 |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | 只會讀取 checkout，唔會連接遠端。 |
| `TUIST_GIT_BRANCH=<branch>` | 為執行指定分支名稱，優先於 CI 平台及 checkout 嘅設定。若 Tuist 未能識別嘅 CI 系統簽出 commit 而非分支，請設定此項，否則該執行將沒有分支名稱。 |
