---
{
  "title": "Xcode 程式碼覆蓋率",
  "titleTemplate": ":title · 程式碼覆蓋率 · 功能 · 指南 · Tuist",
  "description": "將 Xcode 專案嘅程式碼覆蓋率上傳到 Tuist，並按檔案同提交記錄追蹤。"
}
---
# Xcode 程式碼覆蓋率 {#xcode-code-coverage}

程式碼覆蓋率會話你知測試執行咗邊啲程式碼行。Tuist 會上傳每次測試執行嘅行覆蓋率，並將同一個提交嘅多次執行合併成一個數值，涵蓋整個專案、每個 target 同每個檔案。Dashboard 嘅 **程式碼覆蓋率** 頁面會顯示每次提交嘅覆蓋率，以及每個分支嘅趨勢。

<!-- @snippet: ./_xcode-requirements -->

> [!TIP]
> 如果你用 Tuist 生成專案，請改為參考<.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">生成專案指南</.localized_link>：佢會計算來自 binary cache 嘅程式碼，並延續選擇性測試跳過嘅測試 target 嘅覆蓋率。

## 設定 {#setup}

### 收集覆蓋率 {#collect-coverage}

喺你嘅 `Tuist.swift` 入面開啟覆蓋率上傳。預設係關閉嘅：

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "my-account/my-project",
    testInsights: .testInsights(coverage: .coverage(upload: true)),
    project: .xcode()
)
```

環境變數 `TUIST_COVERAGE_UPLOAD`（`1` 或 `0`）嘅優先級高於該選項，例如可以用嚟關閉來自 fork 嘅 pull request 任務嘅上傳。

然後開啟 **程式碼覆蓋率** 喺你 scheme 嘅 test action 入面 (**Edit Scheme › Test › Options**), 或者喺執行時傳入 `-enableCodeCoverage YES`，然後透過 `tuist xcodebuild test` 執行測試:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -enableCodeCoverage YES
```

Tuist 會將執行收集到嘅覆蓋率同測試結果一齊上傳。

### 喺 CI 完成每個提交 {#complete-each-commit}

一個提交嘅覆蓋率通常來自多個任務：每個 scheme、每個 shard 或每個平台一個。Tuist 無法自動判斷最後一個任務何時報告，所以需要你自己通知佢。當某個提交嘅所有測試任務完成後，喺依賴晒佢哋嘅任務入面執行以下指令：

```sh
tuist coverage complete
```

以 GitHub Actions 為例：

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: macos-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: tuist coverage complete
```

預設情況下，如果 job 依賴嘅 job 失敗或被跳過，該 job 都會被跳過。`!cancelled()` 會照樣執行：失敗嘅測試仍然會匯報其覆蓋率。建議優先使用它而唔係 `always()`，因為後者會喺所有測試完成前就提交已取消工作流嘅 commit。喺其他 CI 供應商，請將 job 設定為無論測試 job 結果如何都繼續執行。

該指令會從 checkout 嘅 `HEAD` 讀取提交，即係你測試執行嗰個提交；傳入 `--commit <sha>` 可以指定另一個。喺提交完成之前，佢嘅覆蓋率會顯示為 **進行中** ，並且唔會計入所屬分支嘅趨勢。<.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#commit-status">生成專案指南</.localized_link> 有描述每個狀態。

完成測試所執行嘅 commit。喺 GitHub 嘅 `pull_request` 事件中，呢個係 `actions/checkout` checkout 嘅 merge commit，而唔係 pull request 嘅 head，所以除非你嘅測試 job 都 checkout 咗佢，否則唔好將 `github.event.pull_request.head.sha` 傳俾 `--commit`。

如果冇任何操作完成 commit，Tuist 會喺最後一次上傳後兩個小時將其完成。遲到嘅覆蓋率仍然計算。如果到時你近期所有 commit 都有嘅 scheme 缺失咗，該 commit 就會 **不完整**.

### 覆蓋率路徑 {#coverage-paths}

預設情況下，Tuist 會計算你測試執行到嘅 repo 入面每個檔案。當 repo 仲包含其他專案（例如 monorepo）時，請用 `paths` 將覆蓋率同<.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">基於覆蓋率嘅測試選擇</.localized_link>限制喺屬於你專案嘅檔案:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**", "!Sources/Generated/**"])
    ),
    project: .xcode()
)
```

- **模式。** 相對於 `Tuist.swift` 所在目錄嘅 Glob，所以 `**` 代表整個專案，而 `../Shared/**` 可以到達相鄰目錄。`*` 同 `?` 只限於單一目錄，而 `**` 可以匹配任意數量嘅目錄。
- **排除。** 以 `!` 開頭嘅模式會排除匹配嘅檔案，並且優先於其他模式。只有排除項嘅列表會保留所有其他內容。
- **本地 Swift packages。** 喺 Tuist 生成嘅專案中，當 `paths` 有至少一個唔係排除項嘅模式時，專案從 repo 內部構建嘅本地 Swift packages 目錄會自動加入：包括 `Tuist/Package.swift` 入面嘅 `.package(path:)` 依賴項，以及你專案嘅 `.local(path:)` packages。

`paths` 之外嘅檔案永遠唔會被儲存，所以佢哋唔會出現在任何數值、檔案列表或選擇功能讀取嘅逐測試記錄入面。選擇功能會喺檢查追蹤檔案之前，先丟棄 `paths` 之外嘅變更檔案，因此 Tuist 預設嘅追蹤檔案只喺你嘅路徑內匹配（請參閱<.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">Monorepos</.localized_link>）。當你省略 `paths` 時，唔會過濾任何內容。

更改 `paths` 唔會令提交變得不完整，亦唔會強制完整執行。你加入嘅檔案會從下一次計算佢哋嘅執行開始計入。

## 跳過嘅測試 {#skipped-tests}

當執行使用 `-skip-testing` 跳過測試時，佢計算嘅範圍會少於提交嘅測試覆蓋範圍，而且 Tuist 無法從早期執行延續呢啲測試。該提交嘅覆蓋率會被視為 **不完整**, ，除非該提交嘅另一次執行有跑過佢哋。為咗保持提交完整，請喺每個提交嘅至少一次執行入面跑晒所有測試。

被 quarantine 跳過嘅測試完全唔會計入覆蓋率，所以佢哋永遠唔會令提交變成 **不完整**.

## 效能影響 {#performance-impact}

收集覆蓋率會增加額外開銷，主要係喺測試完成之後，當 Xcode 寫入覆蓋率報告同 Tuist 匯出覆蓋率時。構建同執行測試嘅時間同冇開啟時差唔多。

## 查詢覆蓋率 {#querying}

`tuist coverage` 指令會讀取儀表板顯示嘅內容。如果冇指定 `--commit`，佢哋會讀取 `--branch` 或預設分支嘅最新完整 commit：

```sh
tuist coverage show                          # the project's coverage and its targets
tuist coverage files --commit <sha>          # files, least covered first
tuist coverage file Sources/Cart.swift --lines  # a file's functions, with per-line counts
tuist coverage targets                       # targets, least covered first, then those taken from the binary cache without coverage
tuist coverage commits --branch main         # a branch's commits with their status and change, newest first
tuist coverage runs --commit <sha>           # the test runs behind a commit, marked full, partial or discarded
tuist coverage branches                      # the branches with coverage
```

測試執行本身嘅覆蓋率會顯示喺 `tuist test show <test-run-id>`.

佢哋全部支援 `--json` 參數用嚟編寫 script。
