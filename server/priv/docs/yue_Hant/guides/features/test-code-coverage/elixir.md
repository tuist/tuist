---
{
  "title": "Elixir 程式碼覆蓋率",
  "titleTemplate": ":title · 程式碼覆蓋率 · 功能 · 指南 · Tuist",
  "description": "使用 mix test --cover 上傳你 Elixir 專案嘅行覆蓋率，並按檔案、應用程式同提交嚟追蹤。"
}
---
# Elixir 程式碼覆蓋率 {#elixir-code-coverage}

程式碼覆蓋率會話你知你嘅測試執行咗邊啲程式碼行。Hex 套件會上傳每次 `mix test --cover` 執行嘅行覆蓋率，而 Tuist 會將同一個提交嘅執行結果合併為一個數值，包括整個專案、每個 OTP 應用程式同每個檔案。儀表板嘅 **程式碼覆蓋率** 頁面會顯示每次提交嘅覆蓋率，以及每個分支嘅趨勢。

> [!IMPORTANT]
> **要求**
>
> - 完成<.localized_link href="/guides/get-started/elixir-project">共用 Elixir 設定</.localized_link>，將 `mix test` 透過套件路由
> - tuist_ex 1.8.0 或更新版本

## 設定 {#setup}

### 執行測試並收集覆蓋率 {#run-your-tests}

傳入 `--cover`，就好似你喺冇 Tuist 嘅情況下對 `mix test` 所做嘅一樣：

```sh
mix test --cover
```

套件會將覆蓋率同執行嘅測試結果一齊上傳。當測試套件完成時，佢亦會執行 Mix 覆蓋率工具嘅功能，並使用相同嘅 `test_coverage` 選項進行設定：

- **摘要。** 佢會印出每個模組嘅覆蓋率同總計。`summary: false` 會將其關閉。
- **門檻。** 當總計低於門檻（預設為 90%，除非你自行設定）時，佢會以退出狀態 3 使執行失敗：

```elixir
def project do
  [
    test_coverage: [summary: [threshold: 80]]
  ]
end
```

同 Mix 一樣，門檻屬於摘要嘅一部分，所以 `summary: false` 會同時關閉兩者。若要印出摘要而唔使執行失敗，請設定 `threshold: 0`。喺 `test_coverage: [ignore_modules: [...]]` 中列出嘅模組會被排除喺摘要同上傳之外。

Tuist 會追蹤每次提交嘅覆蓋率，因此需要你嘅專案位於 Git 儲存庫中：喺儲存庫外嘅執行會上傳測試結果，但不會上傳覆蓋率。

覆蓋率依賴套件上傳嘅<.localized_link href="/guides/features/test-insights/elixir#git-history">Git 歷史</.localized_link>，這會將提交放置喺其所屬分支上。持續整合上嘅執行總係會上傳佢，而 `--cover` 執行會喺任何機器上都上傳佢。使用 `--cover` 時，套件仲會搵出 pull request 嘅分支來源：佢會抓取基礎分支，並根据需要加深淺複製。喺持續整合上，淺層簽出亦會被加深（唔包含檔案內容），直到達到 Tuist 已經有嘅提交，因此提交永遠唔會喺冇父提交嘅情況下被上傳。設定 `TUIST_GIT_UNSHALLOW_ENABLED=false` 以防止佢聯繫遠端。

### 覆蓋率路徑 {#coverage-paths}

預設情況下，Tuist 會測量儲存庫中你嘅測試所執行嘅每個檔案。當儲存庫仲包含其他專案時（例如 monorepo），請使用 `paths` 將覆蓋率同<.localized_link href="/guides/features/selective-testing/elixir#monorepos">基於覆蓋率嘅測試選擇</.localized_link>限制喺屬於你專案嘅檔案:

```elixir
def project do
  [
    tuist: [
      coverage: [paths: ["**", "../shared/**", "!lib/generated/**"]]
    ]
  ]
end
```

- **模式。** 相對於你 `mix.exs` 目錄嘅 Glob，所以 `**` 代表整個專案，而 `../shared/**` 會到達同級目錄。`*` 同 `?` 會停留喺同一個目錄內，而 `**` 會匹配任意數量嘅目錄。
- **排除。** 以 `!` 開頭嘅模式會排除佢匹配嘅檔案，並優先於其他模式。只有排除項嘅列表會保留所有其他內容。
- **路徑依賴。** 當 `paths` 包含至少一個唔係排除項嘅模式時，儲存庫內每個路徑依賴嘅 `lib` 同 `priv` 目錄都會自動為你加入。

`paths` 之外嘅檔案永遠唔會被儲存，所以佢哋唔會出現在任何數值、檔案列表或選擇讀取嘅每個測試記錄中。選擇會喺檢查追蹤檔案之前丟棄 `paths` 之外嘅已更改檔案，因此 Tuist 嘅預設追蹤檔案只會喺你嘅路徑內匹配（請參閱<.localized_link href="/guides/features/selective-testing/elixir#monorepos">Monorepos</.localized_link>）。當你省略 `paths` 時，唔會過濾任何內容。

更改 `paths` 唔會令提交變得不完整或強制完整執行。你加入嘅檔案會從下一個測量佢哋嘅執行開始計算。

### 分片執行 {#sharded-runs}

當你<.localized_link href="/guides/features/test-sharding/elixir">將測試分片</.localized_link>時，請使用 `--cover` 執行每個分片:

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix tuist.test --cover
```

喺全新嘅 runner 上，使用分片指南嘅<.localized_link href="/guides/features/test-sharding/elixir#test-phase">測試階段</.localized_link>中嘅 bootstrap 命令，這可以防止 Mix 喺分片下載其構建之前編譯每個依賴項，並向其加入 `--cover`。

分片只會報告佢自己嘅覆蓋率，並且唔會檢查門檻，因為佢只執行套件嘅一部分。Tuist 會將執行嘅各分片合併為一個數值。

每個分片都會將覆蓋率計數器加入佢下載嘅構建中。若要改為只執行一次，請將 `--cover` 傳入構建階段：

```sh
MIX_ENV=test mix tuist.test.build --shard-max 5 --cover
```

當你喺 pipeline 執行之間保留構建目錄，並喺唔收集覆蓋率嘅執行中重用佢時，請將其關閉，令該構建保持冇計數器。

### 喺 CI 上完成每次提交 {#complete-each-commit}

提交嘅覆蓋率通常來自多個 job：每個分片、每個數據庫版本或每個應用程式一個。Tuist 無法知道最後一個 job 何時完成報告，所以你需要話佢知。一旦提交嘅所有測試 job 完成，請喺依賴佢哋所有 job 嘅 job 中執行此命令：

```sh
MIX_ENV=test mix tuist.coverage.complete
```

例如喺 GitHub Actions 上：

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

預設情況下，如果所依賴嘅 job 失敗或被跳過，該 job 都會被跳過。`!cancelled()` 會照樣執行：即使測試失敗，仍會回報覆蓋率。建議優先使用此設定而唔係 `always()`，因為後者會喺所有測試完成前，就完成已取消 workflow 嘅 commit。對於其他 CI 平台，請設定 job 無論測試 job 結果如何都會執行。

任務會從 `GIT_COMMIT` 或簽出嘅 `HEAD` 讀取提交；傳入 `--commit <sha>` 以指定另一個。喺提交完成之前，佢嘅覆蓋率會顯示為 **進行中** 並唔會計入其所屬分支嘅趨勢中。

完成你執行測試嗰個 commit。喺 GitHub 嘅 `pull_request` 事件中，呢個係 `actions/checkout` 執行 checkout 嘅 merge commit，而唔係 pull request 嘅 head，所以除非你嘅測試 job 都有執行 checkout，否則唔好將 `github.event.pull_request.head.sha` 傳俾 `--commit`。

如果冇任何指令完成一個 commit，Tuist 會喺最後一次上傳兩小時後自動完成佢。之後收到嘅覆蓋率數據仍然會計算在內。如果到時你最近所有 commit 都有嘅 scheme 缺失咗，呢個 commit 就會 **不完整**.

## 運作原理 {#how-it-works}

### 原生行數計數器 {#native-line-counters}

Mix 嘅覆蓋率工具喺每次執行開始時，都會為 Erlang 嘅 `cover` 重新編譯每個模組，喺大型專案入面會變得慢。呢個套件改用執行環境嘅原生行數計數器嚟計數。佢只會重新編譯自上次執行以嚟編譯器寫入嘅模組，將執行環境切換到呢啲計數器，並喺測試套件完成時讀取佢哋。Mix 嘅覆蓋率工具會被略過，但佢嘅摘要同閾值會保留。

套件會喺以下情況回退到 Mix 嘅覆蓋率工具，並使用相同嘅上傳方式：

- umbrella 專案嘅根目錄。喺每個應用程式入面執行測試以進行原生計數。
- 設定咗自己嘅 `test_coverage: [tool: ...]` 嘅專案.
- 冇 JIT 嘅執行環境，無法進行原生計數。

### Tuist 量度嘅內容 {#what-tuist-measures}

- **應用程式。** 每個 OTP 應用程式都係儀表板上嘅一個目標，有自己嘅覆蓋率。
- **僅限產品代碼。** 測試路徑下嘅檔案係測試代碼。Tuist 會儲存佢哋，但會將佢哋排除喺所有數值之外。
- **每個檔案嘅行數。** 一行喺每個檔案中只計算一次，無論佢屬於幾多個模組。
- **函數。** 每一行都屬於佢上方最近開始嘅子句所屬嘅函數。編譯器或宏生成嘅函數（例如 `__info__/1` 或 `__schema__/1`）唔會列出，但佢哋嘅行數仍然會計入所屬檔案。
- **範本。** 使用原生計數時，編譯成模組嘅範本（例如 LiveView 嘅 `.html.heex`）, `embed_templates` 或 `EEx.function_from_file`，會作為獨立檔案進行量度，有自己嘅行數而冇函數。Mix 嘅覆蓋率工具唔會量度範本，所以摘要同閾值會將佢哋排除。

因此，Tuist 嘅數值同 Mix 自己嘅覆蓋率報告有幾處唔同：佢哋會排除測試代碼，並按檔案而非按模組計算行數。原生計數仲會睇到應用程式啟動時運行嘅代碼，並排除編譯器證明永遠唔會運行嘅行，而 Mix 嘅工具會將呢啲行報告為從未覆蓋。

### 跳過嘅測試 {#skipped-tests}

Tuist 無法延續某次執行所跳過測試嘅覆蓋率：套件記錄嘅係成個執行所執行嘅內容，而唔係每個測試執行嘅內容。因此，當執行本身嘅參數跳過咗測試（例如使用 `--only`）, `--exclude`, `--failed`, `--stale`, `--name-pattern`, `--max-failures`，或者指定測試檔案或行數時，該 commit 嘅覆蓋率為 **不完整**, 除非同樣變體但冇跳過任何內容嘅執行都有運行。兩次各自跳過測試嘅執行（例如 `--exclude slow` 同 `--only slow`），即使佢哋加埋運行咗所有測試，仍然會令該 commit 變得不完整。

有啲測試係故意被跳過嘅，唔會令 commit 變得不完整：

- **你測試輔助程式嘅排除項。** `ExUnit.start(exclude: [...])` 預設跳過嘅測試係你專案選擇預設運行嘅套件內容，所以 Tuist 唔會將佢哋計為缺失。喺另一個 job 入面使用 `--include` 或 `--only` 運行佢哋，以將佢哋嘅覆蓋率加入 commit。
- **喺代碼中跳過嘅測試** 使用 `@tag :skip`.
- **<.localized_link href="/guides/features/test-insights/flaky-tests/elixir#quarantining">隔離</.localized_link> 跳過嘅測試。** 佢哋會被排除，就好似被移除咗一樣，所以只有佢哋覆蓋嘅行數會被計為未覆蓋。

### 完整同不完整嘅 commit {#commit-status}

儀表板上嘅每個 commit 都有一個狀態：

| 狀態 | 意義 |
| --- | --- |
| 進行中 | 測試執行已經匯報咗覆蓋率，但 `mix tuist.coverage.complete` 仲未喺呢個 commit 上執行，而且最後一次上傳係兩小時內。 |
| 完整 | 該 commit 嘅執行中嘅每個測試都已運行，或者係故意被跳過。 |
| 不完整 | 部分覆蓋率無法確定，因此該數值只係下限。 |
| 未測量 | 沒有任何執行回報該提交嘅覆蓋率。 |

分支嘅趨勢只包括完整嘅提交。提交喺以下情況會被視為不完整，例如：

- 變體嘅每次執行都因其自身參數而略過部分測試。
- 變體嘅每次執行都缺少咗部分分片。
- 變體嘅覆蓋率僅來自包含未提交變更嘅 checkout 嘅 CI 執行。

變體係你用 `--scheme` 傳入嘅標籤，例如數據庫版本。冇標籤嘅執行視為同一個變體。提交嘅數值會合併每次執行，但 Tuist 會獨立檢查每個變體嘅完整性，因此每個變體都需要一次冇任何遺漏嘅執行。

## 效能影響 {#performance-impact}

收集覆蓋率會增加額外開銷，因此使用 `--cover` 嘅執行會比冇使用嘅執行需時更長。首次執行會連同行計數器重新編譯你嘅模組；後續執行只會重新編譯有變更嘅部分，因此開銷大幅減少。喺大型專案中，原生計數亦比 Mix 嘅覆蓋率工具快得多。

## 限制 {#limitations}

- **無 HTML 報告。** 原生計數唔會將報告寫入 `test_coverage: [output: ...]` 目錄，如果設定咗該目錄，執行時會發出警告。儀表板嘅檔案頁面會改為顯示已覆蓋嘅行。
- **重試唔會增加覆蓋率。** 使用<.localized_link href="/guides/features/test-insights/flaky-tests/elixir#test-retries">測試重試</.localized_link>時，覆蓋率以首次嘗試為準。該嘗試已經執行咗失敗嘅測試，因此唯一缺失嘅行係不穩定測試喺重試時達到但首次嘗試未達到嘅行。
- **來自 fork 嘅 Pull Request 無覆蓋率。** 覆蓋率僅由向 Tuist 驗證嘅執行上傳，而 CI 通常會隱藏來自 fork 嘅 Pull Request 嘅機密同身份令牌，因此呢啲執行唔會回報覆蓋率。合併後，提交會喺你嘅分支上使用憑證執行，並如常回報其覆蓋率。

## 查詢覆蓋率 {#querying}

儀表板嘅 **程式碼覆蓋率** 頁面顯示每個提交嘅數值、其應用程式同檔案，以及每次執行覆蓋嘅行數。相同嘅數據亦可透過<.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 伺服器</.localized_link>供代理使用。.
