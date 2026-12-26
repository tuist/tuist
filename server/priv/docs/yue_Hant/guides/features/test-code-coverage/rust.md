---
{
  "title": "Rust 程式碼覆蓋率",
  "titleTemplate": ":title · 程式碼覆蓋率 · 功能 · 指南 · Tuist",
  "description": "上傳你 Rust 專案 Cargo 測試嘅行覆蓋率，並按檔案、套件同提交追蹤。"
}
---
# Rust 程式碼覆蓋率 {#rust-code-coverage}

程式碼覆蓋率會話你知測試執行咗邊啲程式碼行。Tuist 會用 LLVM 嘅原始碼覆蓋率功能，量度每次 `cargo test` 執行嘅行覆蓋率，並將同一次提交嘅執行結果合併成一個數值，涵蓋整個專案、每個套件同每個檔案。儀表板嘅 **程式碼覆蓋率** 頁面會顯示每次提交嘅覆蓋率，以及每個分支嘅趨勢。

> [!重要]
> **要求**
>
> - 請跟隨 <.localized_link href="/guides/get-started/rust-project">Rust 專案設定</.localized_link>
> - Tuist 4.221.0-rc.1 或以上版本
> - 你 Rust 工具鏈嘅 LLVM 工具（`llvm-tools`）。Tuist 會喺 rustup 管理嘅工具鏈上安裝佢哋。
> - 你嘅專案需要放喺 Git 儲存庫入面

## 設定 {#setup}

### 啟用覆蓋率 {#turn-coverage-on}

將以下內容加入 workspace 根目錄嘅 `Cargo.toml`:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
```

如果你改用 `tuist.toml` 設定 Tuist，請喺入面加入 `[test_insights.coverage]` 並設定 `upload = true`。

然後如常執行測試：

```sh
tuist cargo test --workspace
```

Tuist 會用 `-C instrument-coverage` 編譯儲存庫嘅 crates，執行測試，並將覆蓋率同測試結果一齊上傳。你測試嘅輸出同退出碼唔會改變。如果要覆蓋單次執行嘅設定，請設定 `TUIST_COVERAGE_UPLOAD=1` 或 `TUIST_COVERAGE_UPLOAD=0`.

覆蓋率依賴 Tuist 喺每次收集覆蓋率嘅執行時上傳嘅 Git 歷史記錄，從而將提交對應到其所屬分支。喺 Git 儲存庫外嘅執行會上傳測試結果，但唔會上傳覆蓋率。如果係 checkout 咗某個提交而唔係分支，就冇分支資訊，亦唔會將提交對應到分支；喺 Tuist 識別唔到嘅 CI 系統上，請用 `TUIST_GIT_BRANCH` 指定分支名稱，正如<.localized_link href="/guides/features/test-insights/rust#continuous-integration">持續整合</.localized_link>入面描述咁。

### 覆蓋率路徑 {#coverage-paths}

預設情況下，Tuist 會量度儲存庫入面測試執行到嘅每個檔案。當儲存庫仲包含其他專案（例如 monorepo）時，請用 `paths` 將覆蓋率同<.localized_link href="/guides/features/selective-testing/rust#monorepos">基於覆蓋率嘅測試選擇</.localized_link>限制喺屬於你專案嘅檔案。:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
paths = ["**", "../shared/**", "!crates/generated/**"]
```

喺 `tuist.toml` 入面，將 `paths` 加入 `[test_insights.coverage]`.

- **模式。** 相對於 workspace 根目錄（即根 `Cargo.toml` 所在目錄）嘅 Glob，同<.localized_link href="/guides/features/selective-testing/rust#tracked-files">追蹤檔案</.localized_link>嘅設定一樣。因此 `**` 代表成個 workspace，而 `../shared/**` 可達至相鄰目錄。`*` 同 `?` 只限於單一目錄內，而 `**` 可匹配任意數量嘅目錄。
- **排除項。** 以 `!` 開頭嘅模式會排除匹配嘅檔案，並優先於其他模式。如果列表只有排除項，則會保留其他所有檔案。
- **路徑依賴。** 當 `paths` 有至少一個唔係排除項嘅模式時，workspace crates 入面每個位於儲存庫內且唔係 workspace 成員嘅 `path` 依賴嘅 `src` 目錄都會自動加入。Workspace 成員唔會加入：因為佢哋就係你模式所描述嘅專案。

`paths` 之外嘅檔案永遠唔會上傳或儲存，所以佢哋唔會出現在任何數值、檔案列表或選擇功能讀取嘅單個測試記錄入面。選擇功能喺檢查追蹤檔案前，會先排除 `paths` 之外嘅已更改檔案，所以 Tuist 預設嘅追蹤檔案只會匹配你 paths 入面嘅內容（請參閱 <.localized_link href="/guides/features/selective-testing/rust#monorepos">Monorepos</.localized_link>）。如果你唔設定 `paths`，就唔會有任何過濾。

更改 `paths` 唔會令提交變得不完整，亦唔會強制完整執行。你新增嘅檔案會由下次量度佢哋嘅執行開始計算。

### 分片執行 {#sharded-runs}

當你<.localized_link href="/guides/features/test-sharding/rust">將測試分片</.localized_link>時，每個啟用覆蓋率嘅分片都會報告其目標嘅覆蓋率，Tuist 會將一次執行嘅所有分片合併成一個數值。分片係特意執行套件嘅一部分，所以唔會令提交嘅覆蓋率變得不完整。

### 喺 CI 完成每個提交 {#complete-each-commit}

提交嘅覆蓋率通常來自多個 job：每個分片或每個功能集一個。Tuist 無法自動判斷最後一個 job 何時報告完成，所以需要你自己通知。當提交嘅所有測試 job 完成後，請喺依賴佢哋所有 job 嘅 job 入面執行以下指令：

```sh
tuist coverage complete
```

例如喺 GitHub Actions：

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: ubuntu-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: tuist coverage complete
```

預設情況下，如果工作依賴嘅任務失敗或者被跳過，該工作就會被跳過。`!cancelled()` 依然會強制執行：失敗嘅測試仍會回報覆蓋率。建議優先使用前者而非 `always()`，因為後者同樣會喺所有測試執行前完成已取消工作流程嘅提交。喺其他 CI 平台上，請將工作設定為無論測試工作結果如何都會執行。

該指令會從 checkout 嘅 `HEAD` 讀取提交，即你測試執行嘅提交；傳入 `--commit <sha>` 可以指定另一個提交。喺提交完成之前，其覆蓋率會顯示為 **進行中** 並唔會計入所屬分支嘅趨勢。

完成測試所執行嘅 commit。喺 GitHub 嘅 `pull_request` 事件入面，呢個係 `actions/checkout` 檢出嘅 merge commit，而唔係 pull request 嘅 head，所以除非你嘅測試 job 都有檢出佢，否則唔好將 `github.event.pull_request.head.sha` 傳俾 `--commit`。

如果冇任何操作完成 commit，Tuist 會喺最後一次上傳兩小時後自動完成佢。遲到嘅覆蓋率數據依然有效。如果到時你近期所有 commit 都有嘅 scheme 缺失咗，該 commit 就會 **不完整**.

## 運作原理 {#how-it-works}

### Tuist 量度嘅內容 {#what-tuist-measures}

- **套件。** 每個 Cargo 套件都係儀表板上嘅一個目標，有自己獨立嘅覆蓋率。
- **僅限產品程式碼。** 整合測試、基準測試同範例（`tests/`, `benches/` 同 `examples/` 目錄，以及呢類目標）都係測試程式碼。Tuist 會儲存佢哋，但唔會計入任何數據。`#[cfg(test)]` 模組入面嘅單元測試係源檔案嘅一部分，所以佢哋嘅行數會同源檔案一齊計算，就好似 `cargo llvm-cov` 咁.
- **函式** 每一行都屬於佢上方最近開始嘅函式。泛型函式無論被實作成幾多種類型，都只計算一次。
- **文件測試** 會如常執行，但唔會被測量。

當覆蓋率範圍設定為測試（在 `[test_insights.coverage]` 下設定 `scope = "test"`，或設定 `TUIST_TEST_COVERAGE_SCOPE=test`）時，Tuist 亦會記錄每個測試執行了哪些程式碼，用於<.localized_link href="/guides/features/selective-testing/rust">基於覆蓋率的測試選擇</.localized_link>。為區分各個測試，這類執行會將測試執行檔中的每個測試放在各自的進程中啟動，如同 `cargo test -- --exact <name>` 一樣，並且測試從套件啟動的程式（`CARGO_BIN_EXE_<name>`）中所執行的程式碼，亦會計入該測試。測試仍然會並行執行，最多每個 CPU 執行一個，或依 `--test-threads` 設定.

### 已略過嘅測試 {#skipped-tests}

<.localized_link href="/guides/features/selective-testing/rust">基於覆蓋率嘅測試選擇</.localized_link>略過嘅測試會被延續：Tuist 會根據之前決定略過佢哋嘅執行所覆蓋嘅內容嚟填補，確保該提交嘅數據保持完整。

當執行本身嘅引數略過咗測試，例如測試名稱過濾器、`--skip`, `--ignored`, `-p`, `--exclude`, `--lib` 或 `--test`，該提交嘅覆蓋率就係 **不完整**, 除非該提交有另一個冇略過任何內容嘅執行都跑過。如果 `cargo test` 喺每個測試二元檔執行完之前就失敗停止，都會有同樣嘅效果。加入 `--no-fail-fast` 可以繼續執行剩餘嘅二元檔。

有啲測試係特意略過嘅，唔會令提交變得不完整：

- **<.localized_link href="/guides/features/test-insights/flaky-tests/rust">隔離</.localized_link>略過嘅測試。** 佢哋會被當作已移除咁略過，所以只有佢哋覆蓋嘅行數會被視為未覆蓋。
- **其他分片嘅目標**, 當你將測試分片時。
- **已忽略嘅測試** (`#[ignore]`），預設唔會執行。

### 未提交嘅更改 {#uncommitted-changes}

如果從一個追蹤檔案有未提交更改嘅檢出中執行，測量到嘅程式碼唔屬於該提交，所以佢嘅覆蓋率唔會計入提交。執行會發出警告並列出更改咗嘅檔案。你嘅 CI 作業寫入源碼旁邊嘅檔案，例如建置輸出或覆蓋率報告，只要 Git 冇追蹤佢哋，就唔會視為更改。當只有呢類執行測量咗某個提交，佢嘅覆蓋率就係 **不完整**, 而 `tuist coverage complete` 會說明原因。

### 完整同不完整嘅提交 {#commit-status}

儀表板上嘅每個提交都有一個狀態：

| 狀態 | 含義 |
| --- | --- |
| 進行中 | 執行已經上報咗覆蓋率，但 `tuist coverage complete` 仲未喺該 commit 執行，而且最後一次上傳距今唔夠兩小時。 |
| 完整 | 提交執行中嘅每個測試都已執行，或者係特意略過。 |
| 不完整 | 有啲覆蓋率無法確定，所以數值只係下限。 |
| 未測量 | 冇執行回報該提交嘅覆蓋率。 |

分支嘅趨勢只包括完整嘅提交。

## 效能影響 {#performance-impact}

已插樑嘅程式碼運行會慢少少，而且每個測試啟動獨立程序會增加少少開銷。Tuist 只會插樑你儲存庫嘅 crate：相依套件嘅建置同平時一樣，並繼續從快取取得。Tuist 會將你自己 crate 嘅兩個變體保留喺目標目錄，所以喺有冇覆蓋率嘅執行之間切換唔會重新建置佢哋，除非佢哋嘅程式碼有更改。

## 限制 {#limitations}

- **自訂 `rustc-wrapper` 及特定目標嘅 `rustflags`.** 當你嘅專案設定咗自己嘅 `rustc-wrapper` 時，Tuist 會改為將 `-C instrument-coverage` 加入 Cargo 嘅 `build.rustflags`。Cargo 設定檔入面嘅 `target.<triple>.rustflags` 設定會覆蓋呢個值，所以你需要自行喺嗰度加入呢個 flag。如果某次執行嘅測試無寫入任何覆蓋率資料，系統會如實顯示。
- **已設定嘅目標執行器** Tuist 會透過自己嘅執行器嚟啟動測試二進位檔。Cargo 設定檔入面嘅 `target.<triple>.runner` 會取代佢：執行嘅覆蓋率仍然會上傳，但 Tuist 無法分辨邊個測試二進位檔執行咗啲乜。透過 `CARGO_TARGET_<TRIPLE>_RUNNER` 環境變數設定嘅執行器會保留每個測試二進位檔嘅覆蓋率，但唔會保留每個測試嘅覆蓋率，因此呢類執行喺選擇性測試中唔會記錄任何資料。
- **來自 Fork 嘅 Pull Request 不會產生覆蓋率資料** 覆蓋率只會由通過 Tuist 驗證嘅執行上傳，而 CI 通常不會向來自 Fork 嘅 Pull Request 提供 secrets 同 identity tokens。

## 查詢覆蓋率 {#querying}

Dashboard 嘅 **程式碼覆蓋率** 頁面會顯示每個 commit 嘅數據、所屬嘅 packages 同 files，以及每個 file 包含嘅 functions。Agents 可以透過 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol server</.localized_link> 取得相同嘅資料。.
