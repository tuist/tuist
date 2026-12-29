---
{
  "title": "Xcode 程式碼覆蓋率",
  "titleTemplate": ":title · 程式碼覆蓋率 · 功能 · 指南 · Tuist",
  "description": "將 Xcode 專案的程式碼覆蓋率上傳至 Tuist，並按檔案和提交進行追蹤。"
}
---
# Xcode 程式碼覆蓋率 {#xcode-code-coverage}

程式碼覆蓋率會顯示你的測試執行了哪些程式碼行。Tuist 會上傳每次測試執行的行覆蓋率，並將同一提交的多次執行結果合併為一個數值，涵蓋整個專案、每個 target 以及每個檔案。儀表板的 **程式碼覆蓋率** 頁面會顯示每次提交的覆蓋率，以及每個分支的趨勢。

<!-- @snippet: ./_xcode-requirements -->

> [!TIP]
> 如果你使用 Tuist 產生專案，請改為參考<.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">產生的專案指南</.localized_link>：它會測量來自二進位快取的程式碼，並延續選擇性測試所跳過的測試目標覆蓋率。

## 設定 {#setup}

### 收集覆蓋率 {#collect-coverage}

在 `Tuist.swift` 中開啟覆蓋率上傳功能。預設為關閉：

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "my-account/my-project",
    testInsights: .testInsights(coverage: .coverage(upload: true)),
    project: .xcode()
)
```

`TUIST_COVERAGE_UPLOAD` 環境變數（`1` 或 `0`）的優先級高於該選項，例如可用於關閉來自 fork 的拉取請求執行工作中的上傳功能。

接著開啟 **程式碼覆蓋率** 於 scheme 的測試動作中 (**Edit Scheme › Test › Options**), 或在執行時傳入 `-enableCodeCoverage YES`，並透過 `tuist xcodebuild test` 執行測試:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -enableCodeCoverage YES
```

Tuist 會將執行收集的覆蓋率及其測試結果一併上傳。

### 在 CI 上完成每個提交 {#complete-each-commit}

提交的覆蓋率通常來自多個工作：每個 scheme、分片或平台各一個。Tuist 無法自動判斷最後一個工作何時回報，因此需要你手動通知。當提交的每個測試工作完成後，在依賴這些工作的任務中執行以下指令：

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

預設情況下，若相依的任務失敗或被跳過，該任務也會被跳過。`!cancelled()` 仍會執行該任務：失敗的測試仍會回報其覆蓋率。建議優先採用此方式而非 `always()`，後者會在工作流程被取消且所有測試執行完畢前就完成提交。在其他 CI 服務上，請將任務設定為無論測試任務結果為何皆執行。

該指令會從 checkout 的 `HEAD` 讀取提交，也就是你的測試所執行的提交；傳入 `--commit <sha>` 可指定其他提交。在提交完成之前，其覆蓋率會顯示為 **進行中** ，且不會納入該分支的趨勢中。<.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#commit-status">產生的專案指南</.localized_link>說明了每種狀態。

完成測試所執行的提交。在 GitHub 的 `pull_request` 事件中，這是指 `actions/checkout` 檢出的合併提交，而非 pull request 的 head，因此除非你的測試作業也檢出該提交，否則請勿將 `github.event.pull_request.head.sha` 傳遞給 `--commit`。

如果沒有任何操作完成提交，Tuist 會在最後一次上傳後兩小時完成該提交。稍後送達的覆蓋率資料仍會被計入。如果到那時，你最近的提交都包含的 scheme 遺失了，該提交會 **不完整**.

### 覆蓋率路徑 {#coverage-paths}

預設情況下，Tuist 會測量儲存庫中測試所執行的每個檔案。當儲存庫包含其他專案時（例如 monorepo），請使用 `paths` 將覆蓋率和<.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">基於覆蓋率的測試選擇</.localized_link>限制在屬於你專案的檔案內:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**", "!Sources/Generated/**"])
    ),
    project: .xcode()
)
```

- **模式。** 相對於 `Tuist.swift` 所在目錄的 Glob，因此 `**` 代表整個專案，而 `../Shared/**` 可到達同層目錄。`*` 和 `?` 僅限於單一目錄內，而 `**` 可匹配任意數量的目錄。
- **排除項。** 以 `!` 開頭的模式會排除其匹配的檔案，且優先於其他模式。僅包含排除項的清單會保留所有其他內容。
- **本機 Swift 套件。** 在 Tuist 產生的專案中，當 `paths` 至少包含一個非排除項的模式時，系統會自動為你新增專案從儲存庫內部建置的本機 Swift 套件目錄：`Tuist/Package.swift` 中的 `.package(path:)` 相依性，以及你專案的 `.local(path:)` 套件。

`paths` 之外的檔案永遠不會被儲存，因此它們不會出現在任何數值、檔案清單或選擇性測試所讀取的每筆測試記錄中。選擇性測試在檢查追蹤檔案之前，會先捨棄 `paths` 之外變更的檔案，因此 Tuist 預設追蹤的檔案僅在你的路徑內匹配（請參閱 <.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">Monorepos</.localized_link>）。當你省略 `paths` 時，不會過濾任何內容。

變更 `paths` 不會使提交變得不完整，也不會強制執行完整執行。你新增的檔案會從下次測量它們的執行開始計算。

## 跳過的測試 {#skipped-tests}

當執行使用 `-skip-testing` 跳過測試時，其測量範圍小於提交測試的覆蓋範圍，且 Tuist 無法從先前的執行延續這些測試。提交的覆蓋率為 **不完整**, ，除非該提交的其他執行有執行這些測試。若要使提交保持完整，請在每個提交的至少一次執行中執行所有測試。

隔離所跳過的測試完全不屬於覆蓋率的一部分，因此它們永遠不會使提交 **不完整**.

## 效能影響 {#performance-impact}

收集覆蓋率會增加額外開銷，主要是在測試完成後，當 Xcode 寫入其覆蓋率報告且 Tuist 匯出覆蓋率時。建置和執行測試所需的時間與未啟用時差不多。

## 查詢覆蓋率 {#querying}

`tuist coverage` 指令會讀取儀表板顯示的內容。若未指定 `--commit`，則會讀取 `--branch` 或預設分支的最新完整提交：

```sh
tuist coverage show                          # the project's coverage and its targets
tuist coverage files --commit <sha>          # files, least covered first
tuist coverage file Sources/Cart.swift --lines  # a file's functions, with per-line counts
tuist coverage targets                       # targets, least covered first, then those taken from the binary cache without coverage
tuist coverage commits --branch main         # a branch's commits with their status and change, newest first
tuist coverage runs --commit <sha>           # the test runs behind a commit, marked full, partial or discarded
tuist coverage branches                      # the branches with coverage
```

測試執行本身的覆蓋率會顯示於 `tuist test show <test-run-id>`.

這些指令皆支援 `--json` 參數，方便用於腳本處理。
