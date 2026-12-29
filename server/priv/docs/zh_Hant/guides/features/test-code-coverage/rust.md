---
{
  "title": "Rust 程式碼覆蓋率",
  "titleTemplate": ":title · 程式碼覆蓋率 · 功能 · 指南 · Tuist",
  "description": "上傳 Rust 專案 Cargo 測試的行覆蓋率，並按檔案、套件和提交進行追蹤。"
}
---
# Rust 程式碼覆蓋率 {#rust-code-coverage}

程式碼覆蓋率會顯示測試執行了程式碼的哪些行。Tuist 使用 LLVM 的來源基礎覆蓋率來測量每次 `cargo test` 執行的行覆蓋率，並將提交的執行結果合併為一個數值，涵蓋專案、每個套件和每個檔案。儀表板的 **程式碼覆蓋率** 頁面會顯示每次提交的結果以及每個分支的趨勢。

> [重要]
> **需求**
>
> - 請遵循 <.localized_link href="/guides/get-started/rust-project">Rust 專案設定</.localized_link>
> - Tuist 4.221.0-rc.1 或更新版本
> - Rust 工具鏈的 LLVM 工具 (`llvm-tools`)。Tuist 會將它們安裝在由 rustup 管理的工具鏈上。
> - 位於 Git 儲存庫中的專案

## 設定 {#setup}

### 開啟覆蓋率 {#turn-coverage-on}

將此新增至工作區根目錄的 `Cargo.toml`:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
```

如果你改為在 `tuist.toml` 中設定 Tuist，請在其中新增 `[test_insights.coverage]` 並設定 `upload = true`。

然後照常執行測試：

```sh
tuist cargo test --workspace
```

Tuist 會使用 `-C instrument-coverage` 建置儲存庫的 crate，執行測試，並將其覆蓋率與執行的測試結果一起上傳。測試的輸出和結束代碼不會改變。若要覆寫單次執行的設定，請設定 `TUIST_COVERAGE_UPLOAD=1` 或 `TUIST_COVERAGE_UPLOAD=0`.

覆蓋率依賴於 Tuist 在每次收集覆蓋率的執行時上傳的 Git 歷史記錄，這會將提交置於其所屬的分支上。在 Git 儲存庫之外執行會上传測試結果，但不包含覆蓋率。從提交的檢出而非分支執行時，沒有分支，也不會將其提交置於分支上；在 Tuist 無法識別的 CI 系統上，請使用 `TUIST_GIT_BRANCH` 命名分支，如<.localized_link href="/guides/features/test-insights/rust#continuous-integration">持續整合</.localized_link>所述。

### 覆蓋率路徑 {#coverage-paths}

預設情況下，Tuist 會測量儲存庫中測試執行的每個檔案。當儲存庫也包含其他專案時（例如 monorepo），請使用 `paths` 將覆蓋率和<.localized_link href="/guides/features/selective-testing/rust#monorepos">基於覆蓋率的測試選擇</.localized_link>限制為屬於你專案的檔案。:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
paths = ["**", "../shared/**", "!crates/generated/**"]
```

在 `tuist.toml` 中，將 `paths` 新增至 `[test_insights.coverage]`.

- **模式。** 相對於工作區根目錄（即根 `Cargo.toml` 所在目錄）的 Glob，如同<.localized_link href="/guides/features/selective-testing/rust#tracked-files">追蹤的檔案</.localized_link>一樣。因此 `**` 代表整個工作區，而 `../shared/**` 可到達同層目錄。`*` 和 `?` 限制在單一目錄內，而 `**` 可匹配任意數量的目錄。
- **排除項。** 以 `!` 開頭的模式會排除其匹配的檔案，並優先於其他模式。僅包含排除項的清單會保留其他所有內容。
- **路徑相依性。** 當 `paths` 至少包含一個非排除模式時，系統會自動為你新增工作區 crate 中位於儲存庫內且非工作區成員的每個 `path` 相依性的 `src` 目錄。工作區成員不會被新增：它們就是你的模式所描述的專案。

不在 `paths` 內的檔案永遠不會被上傳或儲存，因此它們不會出現在任何數值、檔案清單或選擇性測試讀取的每筆測試記錄中。選擇性測試在檢查追蹤檔案之前，會先捨棄 `paths` 之外變更的檔案，因此 Tuist 的預設追蹤檔案僅在你的路徑內匹配（請參閱 <.localized_link href="/guides/features/selective-testing/rust#monorepos">Monorepos</.localized_link>）。當你省略 `paths` 時，不會過濾任何內容。

變更 `paths` 不會使提交變得不完整或強制進行完整執行。你新增的檔案會從下一次測量它們的執行開始計算。

### 分片執行 {#sharded-runs}

當你<.localized_link href="/guides/features/test-sharding/rust">將測試分片</.localized_link>時，每個開啟覆蓋率的執行分片都會報告其自身目標的覆蓋率，Tuist 會將執行的各個分片合併為一個數值。分片是刻意執行套件的一部分，因此不會使提交的覆蓋率變得不完整。

### 在 CI 上完成每個提交 {#complete-each-commit}

提交的覆蓋率通常來自多個作業：每個分片或每個功能集一個。Tuist 無法判斷最後一個作業何時完成報告，因此需要你告知它。一旦提交的所有測試作業完成，請在依賴這些作業的作業中執行以下指令：

```sh
tuist coverage complete
```

以 GitHub Actions 為例：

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

預設情況下，如果作業所依賴的其他作業失敗或被跳過，該作業也會被跳過。使用 `!cancelled()` 可以強制執行：即使測試失敗，仍會回報其覆蓋率。建議優先使用此條件而非 `always()`，因為後者會在已取消的工作流程的所有測試執行完畢前，就提前完成該提交的處理。在其他 CI 服務供應商中，請將此作業設定為無論測試作業結果為何皆執行。

該指令會從檢出的 `HEAD`（即測試執行的提交）讀取提交；傳遞 `--commit <sha>` 可指定其他提交。在提交完成之前，其覆蓋率顯示為 **進行中** 且不計入其所屬分支的趨勢中。

完成測試所執行的提交。在 GitHub 的 `pull_request` 事件中，這是指 `actions/checkout` 檢出的合併提交，而非拉取請求的標頭提交，因此除非你的測試作業也檢出該標頭提交，否則請勿將 `github.event.pull_request.head.sha` 傳遞給 `--commit`。

如果沒有任何操作完成提交，Tuist 會在最後一次上傳後兩小時自動完成它。稍後送達的覆蓋率資料仍會被計算。如果到時候缺少了你近期提交都具備的配置方案，該提交會 **不完整**.

## 運作方式 {#how-it-works}

### Tuist 測量的內容 {#what-tuist-measures}

- **套件。** 每個 Cargo 套件都是儀表板上的一個目標，具有其自身的覆蓋率。
- **僅限產品程式碼。** 整合測試、基準測試與範例（`tests/`, `benches/` 與 `examples/` 目錄，以及這類型的目標）皆為測試程式碼。Tuist 會儲存它們，但不會將其納入任何統計數據中。`#[cfg(test)]` 模組中的單元測試屬於其原始程式檔的一部分，因此其行數會與該檔案一併計算，如同 `cargo llvm-cov` 的做法.
- **函式** 每一行都歸屬於其上方最近開始的函式。泛型函式無論被實體化為多少種型別，都只計算一次。
- **文件測試** 會照常執行，但不會被測量。

將覆蓋範圍限定為測試（在 `[test_insights.coverage]` 下設定 `scope = "test"`，或設定 `TUIST_TEST_COVERAGE_SCOPE=test`）時，Tuist 還會記錄每個測試執行了哪些程式碼，以用於<.localized_link href="/guides/features/selective-testing/rust">基於覆蓋率的選擇性測試</.localized_link>。為了區分不同的測試，此類執行會在各自的處理程序中啟動測試二進位檔的每個測試，如同 `cargo test -- --exact <name>` 一樣，且測試在從你的套件啟動的程式（`CARGO_BIN_EXE_<name>`）中所執行的程式碼，均計入該測試。測試仍會平行執行，最多每個 CPU 執行一個，或依 `--test-threads` 參數而定。.

### 跳過的測試 {#skipped-tests}

被<.localized_link href="/guides/features/selective-testing/rust">基於覆蓋率的測試選擇</.localized_link>跳過的測試會被延續：Tuist 會從先前決定跳過它們的執行中填入其覆蓋的範圍，確保該提交的數據保持完整。

當執行本身的參數排除了某些測試時，例如測試名稱篩選器、`--skip`, `--ignored`, `-p`, `--exclude`, `--lib` 或 `--test`，該提交的覆蓋率為 **不完整**, 除非該提交還有另一個未排除任何內容的執行也完成了。在每個測試二進位檔執行前就中斷 `cargo test` 的失敗也會產生相同效果。請新增 `--no-fail-fast` 以繼續執行剩餘的二進位檔。

有些測試是刻意被排除的，不會導致提交變得不完整：

- **被<.localized_link href="/guides/features/test-insights/flaky-tests/rust">隔離</.localized_link>跳過的測試。** 它們會被排除，就好像被移除了一樣，因此只有它們覆蓋的行數會被視為未覆蓋。
- **其他分片的目標**, 當你將測試分片時。
- **忽略的測試** (`#[ignore]`），預設不會執行。

### 未提交的變更 {#uncommitted-changes}

從具有未提交變更的追蹤檔案的檢出中執行的執行，測量的程式碼不屬於該提交，因此其覆蓋率不計入該提交。該執行會發出警告並列出變更的檔案。只要 Git 未追蹤，你的 CI 作業寫入原始碼旁邊的檔案（例如建置輸出或覆蓋率報告）就不會視為變更。當只有這類執行測量了某個提交時，其覆蓋率為 **不完整**, 且 `tuist coverage complete` 會說明原因。

### 完整與不完整的提交 {#commit-status}

儀表板上的每個提交都有一個狀態：

| 狀態 | 意義 |
| --- | --- |
| 進行中 | 執行已回報覆蓋率，但 `tuist coverage complete` 尚未針對該提交執行，且其最後一次上傳是在兩小時內。 |
| 完整 | 該提交執行的每個測試都已執行，或是被刻意排除。 |
| 不完整 | 部分覆蓋率無法確定，因此該數據為下限。 |
| 未測量 | 沒有執行回報該提交的覆蓋率。 |

分支的趨勢僅包含完整的提交。

## 效能影響 {#performance-impact}

插樁程式碼執行速度會稍慢，且為每個測試啟動處理程序也會為每個測試增加一點開銷。Tuist 僅對儲存庫的 crate 進行插樁：相依性的建置與一般建置完全相同，並持續來自快取。Tuist 會在目標目錄中保留你自己 crate 的兩種變體，因此在有無覆蓋率的執行之間切換不會重新建置它們，除非其程式碼有所變更。

## 限制 {#limitations}

- **自訂 `rustc-wrapper` 與特定目標的 `rustflags`.** 當你的專案設定自己的 `rustc-wrapper` 時，Tuist 會改為將 `-C instrument-coverage` 新增至 Cargo 的 `build.rustflags`。Cargo 設定檔中的 `target.<triple>.rustflags` 項目會取代這些設定，因此請自行在該處新增此旗標。若測試未寫入任何覆蓋率，該次執行會予以說明。
- **已設定的目標執行器** Tuist 會透過自身的執行器來啟動測試二進位檔。Cargo 設定檔中的 `target.<triple>.runner` 會取代它：該次執行的覆蓋率仍會上傳，但 Tuist 無法分辨哪個測試二進位檔執行了哪些測試。透過 `CARGO_TARGET_<TRIPLE>_RUNNER` 環境變數設定的執行器會保留每個測試二進位檔的覆蓋率，但不會保留每個測試的覆蓋率，因此這類執行不會為選擇性測試記錄任何資料。
- **來自 Fork 的 Pull Request 無覆蓋率** 覆蓋率僅由通過 Tuist 驗證的執行上傳，而 CI 通常不會向來自 Fork 的 Pull Request 提供機密與身分權杖。

## 查詢覆蓋率 {#querying}

儀表板的 **程式碼覆蓋率** 頁面會顯示每個提交的數據、其套件與檔案，以及每個檔案包含的函式。代理程式也可透過 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 伺服器</.localized_link> 取得相同的資料。.
