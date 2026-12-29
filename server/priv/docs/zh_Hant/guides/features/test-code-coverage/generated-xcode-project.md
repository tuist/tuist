---
{
  "title": "生成的 Xcode 專案",
  "titleTemplate": ":title · 程式碼覆蓋率 · 功能 · 指南 · Tuist",
  "description": "測量 Tuist 生成的 Xcode 專案的程式碼覆蓋率，按檔案和提交進行統計，包括二進位快取和選擇性測試所跳過的程式碼。"
}
---
# 生成的 Xcode 專案 {#generated-xcode-project-code-coverage}

程式碼覆蓋率能告訴你測試執行了哪些程式碼行。Tuist 會上傳每次 `tuist test` 執行的行覆蓋率，並將同一次提交的執行結果合併為一個數值，涵蓋整個專案、每個 target 和每個檔案。儀表板的 **程式碼覆蓋率** 頁面會顯示每次提交的覆蓋率，以及每個分支的趨勢。

<!-- @snippet: ./_xcode-requirements -->

即使 Tuist 跳過部分工作，數值依然準確。從<.localized_link href="/guides/features/cache/module-cache">二進位快取</.localized_link>載入的 target 會帶有覆蓋率計數器進行建置，因此其程式碼的測量方式與從原始碼建置的程式碼相同。當<.localized_link href="/guides/features/selective-testing/generated-xcode-project">選擇性測試</.localized_link>跳過某個測試 target 時，該 target 會保留先前執行時的覆蓋率，透過 [目標層級的覆蓋率](#target-level-coverage) Tuist 在每次執行時記錄的。

## 設定 {#setup}

### 開啟覆蓋率 {#turn-coverage-on}

在 `Tuist.swift` 的生成選項中開啟覆蓋率，並開啟預設為關閉狀態的覆蓋率上傳功能：

```swift
import ProjectDescription

let tuist = Tuist(
    testInsights: .testInsights(coverage: .coverage(upload: true)),
    project: .tuist(
        generationOptions: .options(
            coverage: .coverage(enabled: true)
        )
    )
)
```

開啟生成選項後：

- Tuist 生成的每個 scheme 的 test action 都會收集覆蓋率，你定義的未設定 `coverage` 的 scheme 的 test action 也是如此。設定了 `.options(coverage: false)` 或 `.options(coverage: true)` 的 scheme 會保持其設定值。Test plan 自行決定覆蓋率：對於 Tuist 生成的 test plan，請將 `coverage: true` 傳遞給 `.testPlans(_:coverage:)`.
- 你專案本身的 target 會在 Debug 設定中，帶著覆蓋率計數器從二進位快取讀取並寫入快取。請參閱 [運作原理](#instrumented-binaries).

`TUIST_COVERAGE_ENABLED` 和 `TUIST_COVERAGE_UPLOAD` 環境變數（`1` 或 `0`）的優先級高於 `enabled` 和 `upload`。請為整個環境（例如 CI 工作流程）設定這些變數，而不是為單一指令設定，以確保寫入快取和讀取快取的指令保持一致。

> [!IMPORTANT] 確保所有地方的值保持一致
> 生成選項會改變專案 target 的快取鍵以及測試 target 的選擇性測試雜湊值。在共用快取的每台機器上使用相同的值，且不要從環境中推導該值（例如從 `Environment.isCI`）。關閉覆蓋率的執行不會重複使用開啟覆蓋率執行時的二進位檔或選擇性測試結果。

### 排除 scheme {#leave-schemes-out}

某些測試套件不屬於你的覆蓋率範圍。例如，從另一個程序驅動你的 App 或 CLI 的驗收或端到端測試，會執行覆蓋率無法看到的程式碼，收集覆蓋率只會讓它們變慢。在其 scheme 的 test action 中關閉覆蓋率：

```swift
.scheme(
    name: "AcceptanceTests",
    testAction: .targets(
        ["AcceptanceTests"],
        options: .options(coverage: false)
    )
)
```

無論 `Tuist.swift` 選項或 `TUIST_COVERAGE_ENABLED` 如何設定，該 scheme 都會保持關閉覆蓋率，且其執行結果不計入提交的覆蓋率。覆蓋率是按 scheme 收集的，因此若要排除某個測試 target，請將其移至專屬的 scheme 中。

### 執行測試 {#run-your-tests}

像往常一樣使用 `tuist test` 執行測試：

```sh
tuist test
```

Tuist 會將執行收集的覆蓋率及其測試結果一併上傳。這包括<.localized_link href="/guides/features/test-sharding/generated-xcode-project">分片執行</.localized_link>以及使用 `--without-building` 測試在其他工作中建置的產品的執行。若要避免將執行的覆蓋率上傳至 Tuist（例如在執行來自 fork 的 pull request 的工作中），請設定 `TUIST_COVERAGE_UPLOAD=0`.

### 在 CI 上完成每次提交 {#complete-each-commit}

提交的覆蓋率通常來自多個工作：每個 scheme、每個分片或每個平台一個。Tuist 無法判斷最後一個工作何時回報，因此需要你告知它。當提交的所有測試工作完成後，在依賴這些工作的任務中執行以下指令：

```sh
tuist coverage complete
```

例如，在 GitHub Actions 中：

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

預設情況下，當任務所依賴的任務失敗或被跳過時，該任務也會被跳過。`!cancelled()` 仍會執行該任務：失敗的測試仍會回報其覆蓋率。建議優先使用它而非 `always()`，後者會在所有測試執行完畢前就完成已取消工作流的提交。在其他 CI 服務上，請將任務設定為無論測試任務結果為何皆執行。

該指令會從 checkout 的 `HEAD` 讀取提交，也就是你的測試所執行的提交；傳遞 `--commit <sha>` 可指定其他提交。在提交完成之前，其覆蓋率顯示為 **進行中** 且不計入該分支的趨勢。

完成測試所執行的提交。在 GitHub 的 `pull_request` 事件中，這是指 `actions/checkout` 檢出的合併提交，而非 pull request 的 head，因此除非你的測試作業也檢出該 head，否則請勿將 `github.event.pull_request.head.sha` 傳遞給 `--commit`。

如果沒有任何操作完成提交，Tuist 會在最後一次上傳兩小時後自動完成它。稍後送達的覆蓋率資料仍會被計算。如果到那時缺少了你近期提交都包含的 scheme，該提交將被 **不完整**.

### 覆蓋率路徑 {#coverage-paths}

在包含其他專案的儲存庫中，使用 `.coverage(upload: true, paths: ["**", "../Shared/**"])` 將覆蓋率和基於覆蓋率的測試選擇限制在屬於你專案的檔案，這些 glob 相對於 `Tuist.swift` 所在的目錄。當至少有一個模式不是排除模式時，你的專案從儲存庫內部建置的本機 Swift 套件會自動加入。<.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">Xcode 指南</.localized_link>中說明了這些模式。

### 在預設分支上執行完整測試套件 {#full-runs}

> [!IMPORTANT] 設定完整執行
> 選擇性測試只有在有先前的執行來承接被跳過的 target 時，才能保持提交的覆蓋率完整。請在預設分支上排程執行所有測試，且不啟用選擇性測試：
>
> ```sh
> tuist test --no-selective-testing
> ```
>
> 理想情況下每次合併後執行一次。對於變更較少的儲存庫，每天或每週執行一次可能就足夠了。記錄的覆蓋率會在 31 天後過期，因此執行頻率需高於此期限。

承接的覆蓋率依賴於完整執行。它們會在每個 target 記錄的覆蓋率過期前進行更新，並為 Tuist 提供選擇性執行未建置的檔案的最新狀態。在兩次完整執行之間，儲存庫的變更越多，選擇性執行就越常發現自上次變更以來的檔案，且其提交的覆蓋率就越 **不完整**.

## Target 層級覆蓋率 {#target-level-coverage}

單次執行的覆蓋率反映的是整個執行期間所執行的內容，而非每個測試目標所執行的內容。當選擇性測試跳過某個目標時，Tuist 需要知道該目標在先前執行中執行了什麼，以便將其覆蓋率延續下去。

因此，在每次執行時，Tuist 也會記錄每個測試目標執行了哪些檔案和行數。它從 Xcode 為每個測試行程寫入的覆蓋率中讀取這些資訊，因此無需進行任何連結或設定。此功能在 macOS 和模擬器上記錄，但不支援實體裝置。tvOS、watchOS 和 visionOS 模擬器需要 Tuist 4.221.0-rc.4 或更新版本。UI 測試不會記錄其所驅動應用程式的任何資訊，因為該應用程式的程式碼在其自身的行程中執行。

## 運作原理 {#how-it-works}

### 插樁二進位檔 {#instrumented-binaries}

來自二進位快取的目標是預先建置的二進位檔，測試執行只有在二進位檔建置時包含覆蓋率計數器的情況下，才能測量其程式碼。啟用覆蓋率後，二進位快取會保留專案本身目標的插樁變體，每個指令都會讀取並預熱該變體：

- **Debug 設定** 使用插樁變體：`tuist cache` 會預熱它，而 `tuist generate` 和 `tuist test` 會讀取它。
- **Release 設定** 一律使用未插樁的變體，因此你交付的軟體永遠不會包含覆蓋率計數器。
- **外部套件** 一律使用未插樁的變體。Tuist 僅測量你儲存庫中的程式碼。

請在與測試作業相同的環境中啟用覆蓋率來預熱快取，確保 `tuist test` 能找到插樁二進位檔。當執行收集覆蓋率，但從快取中取得的目標是未插樁的二進位檔時，Tuist 會發出警告，且其程式碼不會被測量。<.localized_link href="/guides/features/cache/module-cache#code-coverage">模組快取</.localized_link>文件詳細說明了這些變體。

### 跨機器的路徑 {#paths-across-machines}

插樁二進位檔會記錄相對於其建置所在檢出目錄的來源路徑，因此在 CI 上預熱的二進位檔可以在任何開發人員的機器上正確測量檔案。

<.localized_link href="/guides/features/cache/xcode-cache">Xcode 快取</.localized_link>透過前綴映射以相同的方式運作。Tuist 預設會在收集覆蓋率的建置中關閉此功能，因為 Xcode 本身的覆蓋率報告無法解析映射的路徑。在 Xcode 27 及更新版本中，啟用 `enableCaching` 時，設定 `prefixMapping: true` 可保持開啟狀態，讓覆蓋率建置也能跨檢出目錄共用編譯結果：

```swift
.options(coverage: .coverage(enabled: true, prefixMapping: true))
```

Tuist 的上傳會解析映射的路徑，但 Xcode 的覆蓋率報告和 `xccov` 可能會遺漏這些檔案。請參閱<.localized_link href="/guides/features/cache/xcode-cache#coverage-with-prefix-mapping">啟用前綴映射的覆蓋率</.localized_link>.

### 跳過的測試 {#skipped-tests}

當先前的成功執行已使用相同的雜湊值測試過某個測試目標時，選擇性測試會跳過該目標。雜湊值涵蓋目標的原始碼、測試及其所有相依性，因此相同的雜湊值代表對相同程式碼執行相同的測試。Tuist 會重複使用 [目標層級的覆蓋率](#target-level-coverage) 先前執行為該目標記錄的資料。如果未記錄任何資料（例如當時未啟用覆蓋率，或該執行已超過 31 天），則沒有資料可以延續，且該提交會被標記為 **不完整**.

選擇性執行也不會建置所有檔案。對於未編譯的檔案，只要檔案自上次變更後未發生改變，Tuist 就會從最接近的先前完整執行中取得程式碼行資料。這就是為什麼 [完整執行](#full-runs) 在預設分支上至關重要。

你使用 `--skip-test-targets` 或 `-skip-testing` 手動跳過的測試不會被延續：如果執行遺漏了這些測試，該提交會被標記為 **不完整**, ，除非在該提交的另一次執行中測試了它們。被隔離機制跳過的測試完全不屬於覆蓋率的一部分：Tuist 既不會延續它們，也不會將提交標記為 **不完整** 。

### 完整與不完整的提交 {#commit-status}

儀表板上的每個提交都有一個狀態：

| 狀態 | 意義 |
| --- | --- |
| 進行中 | 執行已回報覆蓋率，但 `tuist coverage complete` 尚未針對該提交執行，且其最後一次上傳是在兩小時內。 |
| 完整 | 該提交方案中的每個測試都已執行或已延續。 |
| 不完整 | 部分覆蓋率無法確定，因此該數值為下限。 |
| 未測量 | 沒有任何執行回報此提交的覆蓋率。 |

分支的趨勢僅包含完整的提交。提交在以下情況視為不完整：

- 選擇性測試跳過了無法延續的 target：先前的執行未記錄其覆蓋率、選擇性執行未建置的檔案自上次完整執行後已變更，或是該提交變更了影響所有 target 的檔案，例如 `Package.resolved`, `Project.swift` 或 `.xcconfig`.
- 某次執行使用 `--skip-test-targets` 或 `-skip-testing` 跳過了測試，且在該提交中沒有其他執行執行這些測試。
- 某次執行直接從二進位快取中取得 targets 作為純二進位檔。
- scheme 的每次執行都使用 `-only-testing` 縮小了範圍.
- scheme 的覆蓋率僅來自包含未提交變更之檢出環境的 CI 執行。

## 效能影響 {#performance-impact}

收集覆蓋率會增加額外開銷，主要發生在測試完成後，此時 Xcode 會寫入覆蓋率報告，而 Tuist 會匯出覆蓋率。建置和執行測試的時間與未啟用時差不多。插樁建置也會佔用更多磁碟空間，包括 DerivedData 和 Debug 二進位快取。Release 建置和封存則不受影響。

## 限制 {#limitations}

### 收集覆蓋率之 scheme 的 Release 建置 {#release-builds}

當 scheme 的測試動作收集覆蓋率時，Xcode 也會對 `xcodebuild build` 為該 scheme 從原始碼編譯的 targets 進行插樁，適用於任何設定檔，包括 Release。`xcodebuild archive` 會忽略此設定，因此封存永遠不會被插樁。請分發封存，或從設定為 `.options(coverage: false)` 的 scheme 建置 Release 產品.

### 其他覆蓋率工具 {#other-coverage-tools}

`-enableCodeCoverage YES` 僅決定執行是否收集覆蓋率，與 Xcode 中的行為相同。它不會讓 Tuist 從快取中讀取插樁二進位檔，因此請改用 `Tuist.swift` 選項或 `TUIST_COVERAGE_ENABLED`。

若要將資料提供給其他覆蓋率工具，請讓 `tuist test` 將每次執行的覆蓋率寫入為 LCOV。這與 Tuist 上傳的覆蓋率相同，包含相對於儲存庫的路徑以及二進位快取中的程式碼：

```sh
tuist test --coverage-output-path coverage
```

每次執行會寫入 `coverage/<result bundle name>.lcov`。使用 `lcov -a` 合併分片執行的檔案。此選項需要開啟覆蓋率上傳功能。

Xcode 自身的覆蓋率報告以及讀取該報告的工具，僅包含 Xcode 在該次執行中建置的 targets，永遠不會包含來自二進位快取的程式碼。Tuist 的上傳則會測量兩者。如果你需要 Xcode 報告中某個 target 的覆蓋率，請產生該 target 從原始碼建置的專案：`tuist generate MyTarget` 會將 `MyTarget` 保留為原始碼，其餘則從快取取得。

## 查詢覆蓋率 {#querying}

`tuist coverage` 指令會讀取儀表板顯示的內容。若未指定 `--commit`，它們會讀取 `--branch` 或預設分支的最新完整提交：

```sh
tuist coverage show                          # the project's coverage and its targets
tuist coverage files --commit <sha>          # files, least covered first
tuist coverage file Sources/Cart.swift --lines  # a file's functions, with per-line counts
tuist coverage targets                       # targets, least covered first, then those taken from the binary cache without coverage
tuist coverage commits --branch main         # a branch's commits with their status and change, newest first
tuist coverage runs --commit <sha>           # the test runs behind a commit, marked full, partial or discarded
tuist coverage branches                      # the branches with coverage
```

測試執行自身的覆蓋率顯示在 `tuist test show <test-run-id>`.

所有指令都接受 `--json` 參數以便於編寫腳本。相同的資料也可透過 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 伺服器</.localized_link> 提供給代理程式使用.
