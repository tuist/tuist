---
{
  "title": "Elixir 程式碼覆蓋率",
  "titleTemplate": ":title · 程式碼覆蓋率 · 功能 · 指南 · Tuist",
  "description": "使用 mix test --cover 上傳 Elixir 專案的行覆蓋率，並按檔案、應用程式和提交進行追蹤。"
}
---
# Elixir 程式碼覆蓋率 {#elixir-code-coverage}

程式碼覆蓋率會顯示測試執行了哪些程式碼行。Hex 套件會上傳每次 `mix test --cover` 執行的行覆蓋率，Tuist 會將同一提交的執行結果合併為一個數據，涵蓋整個專案、每個 OTP 應用程式和每個檔案。儀表板的 **程式碼涵蓋率** 頁面會顯示每次提交的數據，以及每個分支的趨勢。

> [!IMPORTANT]
> **前置需求**
>
> - 完成<.localized_link href="/guides/get-started/elixir-project">共用 Elixir 設定</.localized_link>，該設定會將 `mix test` 路由至套件
> - tuist_ex 1.8.0 或更新版本

## 設定 {#setup}

### 執行包含覆蓋率的測試 {#run-your-tests}

傳入 `--cover`，就像在沒有 Tuist 的情況下執行 `mix test` 一樣：

```sh
mix test --cover
```

套件會將覆蓋率與執行的測試結果一起上傳。當測試套件完成時，它也會執行 Mix 覆蓋率工具的功能，並使用相同的 `test_coverage` 選項進行設定：

- **摘要。** 它會印出每個模組的覆蓋率和總計。`summary: false` 會將其關閉。
- **門檻值。** 當總計低於門檻值時，它會以退出狀態 3 使執行失敗，除非你設定了其他值，否則預設為 90%：

```elixir
def project do
  [
    test_coverage: [summary: [threshold: 80]]
  ]
end
```

與 Mix 一樣，門檻值屬於摘要的一部分，因此 `summary: false` 會同時關閉兩者。若要印出摘要但不使執行失敗，請設定 `threshold: 0`。列在 `test_coverage: [ignore_modules: [...]]` 中的模組將不會包含在摘要和上傳中。

Tuist 會追蹤每次提交的覆蓋率，因此需要將你的專案放在 Git 儲存庫中：在儲存庫外執行會上傳測試結果，但不會上傳覆蓋率。

覆蓋率依賴套件上傳的<.localized_link href="/guides/features/test-insights/elixir#git-history">Git 歷史記錄</.localized_link>，這會將提交置於其分支上。在持續整合上的執行總是會上傳它，而 `--cover` 執行則會在任何機器上傳它。使用 `--cover` 時，套件還會找出拉取請求的分支點：它會提取基礎分支，並根據需要深化淺層複製。在持續整合上，淺層簽出也會被深化，但不包含檔案內容，直到達到 Tuist 已擁有的提交為止，因此提交永遠不會在沒有其父提交的情況下上傳。設定 `TUIST_GIT_UNSHALLOW_ENABLED=false` 可防止其連線至遠端。

### 覆蓋率路徑 {#coverage-paths}

預設情況下，Tuist 會測量儲存庫中測試執行的每個檔案。當儲存庫也包含其他專案時（如 monorepo），請使用 `paths` 將覆蓋率和<.localized_link href="/guides/features/selective-testing/elixir#monorepos">基於覆蓋率的測試選擇</.localized_link>限制為屬於你專案的檔案:

```elixir
def project do
  [
    tuist: [
      coverage: [paths: ["**", "../shared/**", "!lib/generated/**"]]
    ]
  ]
end
```

- **模式。** 相對於 `mix.exs` 目錄的 Glob，因此 `**` 代表整個專案，而 `../shared/**` 可到達同層級目錄。`*` 和 `?` 限制在單一目錄內，而 `**` 可匹配任意數量的目錄。
- **排除項。** 以 `!` 開頭的模式會排除其匹配的檔案，並優先於其他模式。僅包含排除項的清單會保留所有其他內容。
- **路徑相依性。** 當 `paths` 至少包含一個非排除項的模式時，系統會自動為你新增儲存庫內每個路徑相依性的 `lib` 和 `priv` 目錄。

`paths` 之外的檔案永遠不會被儲存，因此它們不會出現在任何數據、檔案清單或選擇功能讀取的每筆測試記錄中。選擇功能在檢查已追蹤檔案之前，會先捨棄 `paths` 之外變更的檔案，因此 Tuist 的預設已追蹤檔案只會在你的路徑內匹配（請參閱<.localized_link href="/guides/features/selective-testing/elixir#monorepos">Monorepos</.localized_link>）。當你省略 `paths` 時，不會過濾任何內容。

變更 `paths` 不會使提交變得不完整，也不會強制執行完整執行。你新增的檔案會從下一次測量它們的執行開始計算。

### 分片執行 {#sharded-runs}

當你<.localized_link href="/guides/features/test-sharding/elixir">將測試分片</.localized_link>時，請使用 `--cover` 執行每個分片:

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix tuist.test --cover
```

在新的執行器上，使用分片指南<.localized_link href="/guides/features/test-sharding/elixir#test-phase">測試階段</.localized_link>中的 bootstrap 指令，這可防止 Mix 在分片下載其建置前編譯每個相依性，並在其中新增 `--cover`。

分片僅報告其自身的覆蓋率，且不會檢查門檻值，因為它只執行測試套件的一部分。Tuist 會將執行的各分片合併為一個數據。

每個分片會將覆蓋率計數器新增至其下載的建置中。若要改為只執行一次，請將 `--cover` 也傳遞給建置階段：

```sh
MIX_ENV=test mix tuist.test.build --shard-max 5 --cover
```

當你在管線執行之間保留建置目錄，並在不收集覆蓋率的執行中重複使用時，請將其關閉，這樣建置就不會包含計數器。

### 在 CI 上完成每次提交 {#complete-each-commit}

提交的覆蓋率通常來自多個作業：每個分片、每個資料庫版本或每個應用程式一個。Tuist 無法判斷最後一個作業何時完成報告，因此需要你告知它。一旦提交的所有測試作業完成後，請在依賴所有這些作業的作業中執行以下指令：

```sh
MIX_ENV=test mix tuist.coverage.complete
```

例如在 GitHub Actions 上：

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: ubuntu-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: MIX_ENV=test mix tuist.coverage.complete
```

預設情況下，若相依的作業失敗或被略過，該作業也會被略過。使用 `!cancelled()` 可強制執行：失敗的測試仍會上報其覆蓋率。建議優先使用它而非 `always()`，因為後者會在取消的工作流程中所有測試執行完畢前，就完成該提交。在其他 CI 平台上，請設定該作業無論測試作業結果為何皆需執行。

該工作會從 `GIT_COMMIT` 或簽出的 `HEAD` 讀取提交；傳遞 `--commit <sha>` 以指定其他提交。在提交完成之前，其覆蓋率會顯示為 **進行中** 且不會包含在其分支的趨勢中。

完成測試所執行的提交。在 GitHub 的 `pull_request` 事件中，這指的是 `actions/checkout` 檢出的合併提交，而非 pull request 的頭部提交，因此除非你的測試作業也檢出該提交，否則請勿將 `github.event.pull_request.head.sha` 傳遞給 `--commit`。

若沒有任何操作完成提交，Tuist 會在最後一次上傳兩小時後自動完成。稍後送達的覆蓋率仍會被計算。若到時你近期提交皆包含的某個配置已遺失，該提交將被 **不完整**.

## 運作方式 {#how-it-works}

### 原生行數計數器 {#native-line-counters}

Mix 的覆蓋率工具會在每次執行開始時，為 Erlang 的 `cover` 重新編譯每個模組，這在大型專案中會變得緩慢。此套件改為使用執行環境的原生行數計數器。它僅重新編譯自上次執行以來由編譯器寫入的模組，將執行環境切換至這些計數器，並在測試套件完成時讀取它們。Mix 的覆蓋率工具被排除在外，但其摘要和閾值會被保留。

此套件會在以下情況退回使用 Mix 的覆蓋率工具，並進行相同的上傳：

- Umbrella 專案的根目錄。請在各應用程式內執行測試以進行原生計數。
- 設定自身 `test_coverage: [tool: ...]` 的專案.
- 沒有 JIT 的執行環境，無法進行原生計數。

### Tuist 測量的內容 {#what-tuist-measures}

- **應用程式** 每個 OTP 應用程式都是儀表板上的一個目標，具有各自的覆蓋率。
- **僅限產品程式碼** 測試路徑下的檔案屬於測試程式碼。Tuist 會儲存它們，但不會將其計入任何數據中。
- **每個檔案的行數** 每行在每個檔案中僅計算一次，無論其屬於多少個模組。
- **函數** 每行屬於其上方最近開始的子句所屬的函數。編譯器或巨集產生的函數（如 `__info__/1` 或 `__schema__/1`）不會列出，但其行數仍會計入所屬檔案。
- **模板** 使用原生計數時，編譯成模組的模板（例如 LiveView 的 `.html.heex`）, `embed_templates` 或 `EEx.function_from_file`，會被視為獨立檔案進行測量，具有獨立的行數且沒有函數。Mix 的覆蓋率工具不測量模板，因此摘要和閾值會將其排除。

因此，Tuist 的數據與 Mix 自身的覆蓋率報告有幾點不同：它排除了測試程式碼，並按檔案而非模組計算行數。原生計數還會觀察應用程式啟動時執行的程式碼，並排除編譯器證明永遠不會執行的行，而 Mix 的工具會將這些行報告為從未覆蓋。

### 跳過的測試 {#skipped-tests}

Tuist 無法延續執行所跳過測試的覆蓋率：套件記錄的是整個執行所執行的內容，而非每個測試執行的內容。因此，當執行本身的參數跳過測試時，例如使用 `--only`, `--exclude`, `--failed`, `--stale`, `--name-pattern`, `--max-failures`、測試檔案或程式碼行，該提交的覆蓋率為 **不完整**, 除非相同變體且未遺漏任何內容的執行也一併完成。兩次各自遺漏部分測試的執行，例如 `--exclude slow` 和 `--only slow`，即使合計執行了所有測試，仍會使該提交被視為不完整。

測試輔助工具的排除項目

- **測試輔助工具的排除項目。** 預設被 `ExUnit.start(exclude: [...])` 排除的測試，代表你的專案選擇在預設情況下執行哪些測試，因此 Tuist 不會將其視為遺漏。請在其他作業中使用 `--include` 或 `--only` 來執行這些測試，以將其覆蓋率計入該提交。
- **在程式碼中跳過的測試** 使用 `@tag :skip`.
- **被<.localized_link href="/guides/features/test-insights/flaky-tests/elixir#quarantining">隔離</.localized_link>跳過的測試。** 完整與不完整的提交

### 儀表板上的每個提交都有一個狀態： {#commit-status}

狀態

| 意義 | 進行中 |
| --- | --- |
| 進行中 | 執行已上報覆蓋率，但 `mix tuist.coverage.complete` 尚未針對該提交執行，且最後一次上傳距今不到兩小時。 |
| 該提交執行的所有測試皆已執行，或已故意跳過。 | 該提交的所有測試皆已執行，或是被刻意排除。 |
| 不完整 | 部分涵蓋率無法確定，因此該數值為下限。 |
| 未測量 | 沒有任何執行回報該提交的涵蓋率。 |

分支的趨勢僅包含完整的提交。例如，在以下情況下提交會被視為不完整：

- 變體的每次執行都透過其專屬參數排除了部分測試。
- 變體的每次執行都遺漏了部分分片。
- 變體的涵蓋率僅來自包含未提交變更之檢出環境的 CI 執行。

變體是你透過 `--scheme` 傳入的標籤，例如資料庫版本。沒有標籤的執行視為單一變體。提交的數值會合併每次執行的結果，但 Tuist 會獨立檢查每個變體的完整性，因此每個變體都需要一次毫無遺漏的執行。

## 效能影響 {#performance-impact}

收集涵蓋率會增加額外開銷，因此使用 `--cover` 的執行會比不使用的執行耗時更長。首次執行會使用行計數器重新編譯你的模組；後續執行僅重新編譯變更的部分，因此成本大幅降低。在大型專案中，原生計數也比 Mix 的涵蓋率工具快得多。

## 限制 {#limitations}

- **無 HTML 報告。** 原生計數不會將報告寫入 `test_coverage: [output: ...]` 目錄，且在設定該目錄時執行會發出警告。儀表板的檔案頁面會改為顯示已涵蓋的行。
- **重試不會增加涵蓋率。** 使用<.localized_link href="/guides/features/test-insights/flaky-tests/elixir#test-retries">測試重試</.localized_link>時，涵蓋率以首次嘗試為準。該嘗試已執行過失敗的測試，因此唯一遺漏的行僅限於不穩定測試在重試時才涵蓋，但在首次嘗試中未涵蓋的部分。
- **來自分叉的 Pull Request 不會產生涵蓋率。** 涵蓋率僅由通過 Tuist 驗證的執行上傳，而 CI 通常會對來自分叉的 Pull Request 隱藏秘密和身分憑證，因此這些執行不會回報涵蓋率。合併後，提交會在你自己的分支上使用憑證執行，並照常回報涵蓋率。

## 查詢涵蓋率 {#querying}

儀表板的 **程式碼涵蓋率** 頁面顯示每次提交的數值、其應用程式與檔案，以及每次執行所涵蓋的行。相同的資料也可透過<.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 伺服器</.localized_link>供代理使用。.
