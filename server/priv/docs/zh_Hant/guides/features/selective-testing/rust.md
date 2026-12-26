---
{
  "title": "Rust",
  "titleTemplate": ":title · 選擇性測試 · 功能 · 指南 · Tuist",
  "description": "利用先前執行的程式碼覆蓋率，跳過你的變更無法影響的 Cargo 測試。"
}
---
# Rust 的選擇性測試 {#selective-testing-for-rust}

`tuist cargo test` 可以跳過你的變更無法影響的測試。它會根據每個測試在先前執行中記錄的程式碼覆蓋率，向 Tuist 查詢自最近一次完整執行以來你的變更能影響哪些測試，並僅執行這些測試。

## 需求 {#requirements}

- <.localized_link href="/guides/get-started/rust-project">Rust 專案設定</.localized_link>
- <.localized_link href="/guides/features/test-code-coverage/rust">程式碼覆蓋率</.localized_link>為你的 CI 執行啟用：執行所有測試的執行也會記錄每個測試的覆蓋率，這也是每次執行選擇的依據
- 使用 Rust 標準測試框架 (libtest) 的測試，並採用其預設的擷取輸出
- 你的專案位於 Git 儲存庫中
- **足夠頻繁的完整測試執行** 執行所有測試會成為基準，而選擇性執行會與其 commit 歷史中最近的一次進行比較。使用 Tuist CLI 4.221.0-rc.1 或更新版本時，你專案的<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>會決定哪些 CI 執行屬於此類：預設情況下，預設分支上的每次執行都會如此。若使用較早版本，請自行設定，如同 [自行執行所有測試](#running-every-test-yourself) 所述。

## 設定 {#setup}

在工作區根目錄的 `Cargo.toml` 中設定覆蓋率策略，與 coverage 相鄰：

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

如果你改為在 `tuist.toml` 中設定 Tuist，請在其中新增 `[selective_testing]` 並設定 `strategy = "coverage"`。

然後照常執行你的測試：

```sh
tuist cargo test --workspace
```

本機執行會執行所有測試，就像沒有 Tuist 時一樣。若要在本機也進行選擇，請新增 `local = true`:

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
local = true
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) 會針對單次執行開啟或關閉本機選擇，無論設定為何。

### CI 上的分支規則 {#branch-rules-on-ci}

在 CI 上，你專案的<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>會決定每次執行是進行選擇還是執行所有測試，以及是否記錄每個測試的執行情況，因此相同的 `tuist cargo test` 可在每個分支上運作。預設情況下，預設分支上的執行會執行所有測試，並在需要更新證據時記錄每個測試的執行情況，而其他所有分支則進行選擇。請在以下位置變更規則： **專案設定 → 測試選擇** 儀表板上。<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>提供了直接推送到預設分支、發布分支和合併佇列的團隊範例。

這些規則需要 Tuist CLI 4.221.0-rc.1 或更新版本。若使用較早版本，CI 上的每次執行都會進行選擇，因此請自行執行所有測試，如同 [自行執行所有測試](#running-every-test-yourself) 所述。

### 追蹤的檔案 {#tracked-files}

某些檔案會影響測試但不會顯示在覆蓋率中，例如測試讀取的 fixture 和資源。將它們列在 `tracked_files` 中，作為相對於工作區根目錄的 glob 模式：對其中一個檔案的變更會執行所有測試。以 `!` 開頭的模式會排除檔案，包括 Tuist 預設追蹤的檔案。

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
tracked_files = ["tests/fixtures/**", "!**/*.md"]
```

> [!NOTE]
> **預設值在任何位置相符，你的模式在工作區內相符**
>
> - **Tuist 的預設值** 在儲存庫的任何深度相符：`Cargo.toml`, `Cargo.lock`、建置腳本 (`build.rs`)、Cargo 設定檔 (`.cargo/config`, `.cargo/config.toml`) 與工具鏈固定檔 (`rust-toolchain`, `rust-toolchain.toml`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/Cargo.lock` 會相符你的工作區、其上方任何目錄以及儲存庫中所有其他專案的 lockfile。
> - **你的模式**, （包含排除項）相對於你的工作區根目錄。若工作區位於 `cli/`, `tests/fixtures/**` 會追蹤 `cli/tests/fixtures/**`，而 `!**/*.md` 則僅停止追蹤 `cli/` 下的 Markdown 檔案。
>
> 因此，排除項無法阻止其他專案的檔案符合預設值。請使用 [覆蓋率路徑](#monorepos) 來處理。

### 單一儲存庫 {#monorepos}

預設追蹤的檔案在任何深度都會相符，因此在包含其他專案的儲存庫中，其他專案的 `Cargo.lock` 或 `mise.toml` 變更會執行你的所有測試。請使用 <.localized_link href="/guides/features/test-code-coverage/rust#coverage-paths">覆蓋率路徑</.localized_link> 指定屬於你專案的檔案。:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
paths = ["**", "../shared/**"]

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

與 `tracked_files` 一樣，這些模式相對於你的工作區根目錄。Tuist 會分兩個步驟套用它們：

1. **首先是路徑。** 位於指定路徑之外的變更檔案會被捨棄：它們不會選取任何測試，也絕不會執行所有測試。
2. **接著處理剩餘的追蹤檔案。** 追蹤檔案模式（包含 Tuist 的預設值）會與剩餘的變更檔案進行比對。

`paths` 不會關閉任何預設值；它決定預設值能看到哪些檔案。對於位於 `cli/` 且設定 `paths = ["**"]` 的工作區，對 `server/mise.toml` 的變更會在第一步被忽略，而對 `cli/Cargo.lock` 的變更仍會符合預設的 `**/Cargo.lock` 並執行所有測試。若要停止追蹤你自己的某個檔案，請新增 `!` 模式到 [`tracked_files`](#tracked-files).

儲存庫內工作區 `path` 相依性的 `src` 目錄會自動加入你的 paths 中。如果測試執行的程式碼不在你的 paths 內，當該程式碼變更時就不會被選中，因此請列出你的測試所執行的共用程式碼。如果沒有 `paths`，整個儲存庫都會被計算在內。

### 自行執行所有測試 {#running-every-test-yourself}

> [!WARNING]
> **這些設定會覆寫分支規則**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE` 和覆蓋率設定中的 `scope` 會優先於專案分支規則的決定。請在早於 4.221.0-rc.1 的 Tuist CLI 中使用它們，因為該版本會忽略規則，或者用於刻意讓某個作業表現不同。

使用 `--no-selective-testing` (或 `TUIST_TEST_SELECTIVE_TESTING=0` 關閉應執行所有測試的執行選擇，例如預設分支的 CI 作業).

#### 記錄各測試的執行內容 {#recording-what-each-test-executed}

Tuist 根據每個測試執行的程式碼進行選擇，這只有在覆蓋率範圍限定為測試記錄時才會執行。若沒有自訂範圍，分支規則會進行選擇。使用較早的 CLI 時，設定覆蓋率策略後，預設會將覆蓋率範圍限定為測試，即使在關閉選擇的執行中也是如此。將範圍限定為執行，以僅報告該執行的覆蓋率：

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
scope = "run"
```

Either 作用域會在各自的處理程序中執行每個測試；run 作用域則僅停止記錄每個測試的執行內容。`TUIST_TEST_COVERAGE` (`1`/`0`) 用於開啟或關閉覆蓋率，而 `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) 會為單次執行設定其範圍，不受設定檔限制，讓你的 CI 僅在預設分支上進行記錄：

| 執行動作 | 指令 |
| --- | --- |
| 執行所有測試並記錄各測試的執行內容（預設分支） | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --no-selective-testing --workspace` |
| 執行所有測試並報告覆蓋率 | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --no-selective-testing --workspace` |
| 進行選擇、報告覆蓋率並記錄各測試的執行內容 | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --workspace` |
| 進行選擇並報告覆蓋率 | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --workspace` |
| 進行選擇，不計算覆蓋率 | `TUIST_TEST_COVERAGE=0 tuist cargo test --workspace` |

這些指令假設你的設定檔中已開啟覆蓋率（`upload = true`); `TUIST_TEST_COVERAGE=1` 會在未開啟時為單次執行啟用它。

進行選擇但不記錄的執行會在其輸出中予以說明。它不會更新 Tuist 的選擇依據：其通過的測試在下次仍會根據相同的記錄來決定，而自上次記錄執行以來新增的測試則一律會執行。未啟用覆蓋率的執行在測試失敗時，也不會為後續的選擇留下任何痕跡。請在預設分支上保留記錄執行：它們會更新記錄，並捕捉選擇性測試所遺漏的內容。

## 運作原理 {#how-it-works}

`tuist cargo test` 會透過其專屬的測試執行器來執行你的測試二進位檔。啟用涵蓋範圍時，或當選擇性測試跳過某個二進位檔的部分測試時，它會在各自的處理程序中執行該二進位檔的每個測試，因此記錄的涵蓋範圍僅屬於該單一測試。在執行前，它會向 Tuist 查詢你的變更可能影響哪些測試，並列印其決定結果：

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 test binaries: store, store::integration
```

- Tuist 未選中的測試會回報為已過濾，方式如同 Cargo 回報名稱過濾器排除的測試。無論跳過的測試清單有多長，都不會傳入 Cargo 的指令列中。
- 新測試、上次失敗的測試、已變更測試檔案中的測試，以及沒有記錄覆蓋率的測試，一律都會執行。
- 文件測試一律會執行：它們不會記錄覆蓋率，因此 Tuist 無法判斷它們相依的內容。
- 你的測試名稱過濾器、`--skip`, `--ignored` 和 `--include-ignored` 會優先套用，如同在 Cargo 中一樣。結束代碼、輸出順序和 fail-fast 的行為與 `cargo test` 相同.
- 選擇性測試會與相同目標三元組的執行進行比較。標記為 `TUIST_SCHEME` 的執行會與具有相同標記的執行進行比較。
- 使用<.localized_link href="/guides/features/test-sharding/rust">測試分片</.localized_link>時，規劃指令 (`tuist cargo test --no-run --shard-*`) 只會選擇一次，並僅規劃有選中項目的測試目標，每個分片都會跳過其餘項目。
- <.localized_link href="/guides/features/test-insights/flaky-tests/rust#quarantining">隔離的測試</.localized_link>會繼續保持靜默或跳過，如同以往。

有時不會套用涵蓋範圍：所有測試都會執行，並在執行結束時顯示警告說明原因。這發生在沒有近期基準線，或是影響任何測試的檔案發生變更時，例如 `Cargo.toml`, `Cargo.lock`、建置指令稿或你的其中一個 [已追蹤檔案](#tracked-files)，或是當 Tuist 沒有檢出提交的檔案或用於比較的基準線時 (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Coverage-based test selection not applied: tracked_file_changed (Cargo.lock). Every test ran.
```

檢出目錄中未提交的變更也被視為變更，當這些變更導致所有測試都執行時，警告會列出最多五個這類變更。如果變更的檔案未被任何測試的涵蓋範圍包含，且沒有模式追蹤它，則不會選擇任何測試。選擇性測試永遠不會導致執行失敗：如果無法連線到 Tuist，所有測試都會執行，並附上警告。

測試執行的 **選擇性測試** 分頁會顯示每個測試的決定及其原因，以及變更的檔案。

> [!NOTE]
> **限制**
>
> - 選擇性測試僅適用於 Tuist 可以讀取其測試輸出的指令：安靜模式 (`-q`)、詳細模式 (`-v`)、替代格式 (`--format json`, `--message-format`)、未擷取的輸出 (`--nocapture`, `--show-output`) 以及測試工具中除了過濾器、`--skip`, `--exact`, `--ignored`, `--include-ignored`, `--test-threads` 和 `--color` 之外的選項，都會執行所有測試。具有自訂測試工具 (`harness = false`) 的目標一律會完整執行。
> - 如果你在 Cargo 設定檔 (`target.<triple>.runner`) 中或透過 `CARGO_TARGET_<TRIPLE>_RUNNER` 設定了自己的目標執行器，它會取代 Tuist 的執行器，並執行所有測試。
> - 當啟用涵蓋範圍或選擇性測試跳過其二進位檔的部分測試時，每個測試都會在各自的處理程序中執行，就像對每個測試使用 `--exact` 一樣。如果某個測試依賴同一二進位檔的其他測試在其處理程序中留下的狀態（例如靜態計數器），其表現會如同單獨執行。
> - 覆蓋率只能看到測試執行的程式碼，包括它從你的套件啟動的程式，例如 `CARGO_BIN_EXE_<name>`。如果測試的實際輸入是固定資料、資源、網路或環境，即使沒有任何被覆蓋的程式碼變更，測試也可能失敗，這就是為什麼在預設分支上執行完整測試很重要。

> [!TIP]
> **測試覆蓋率**
>
> 選擇性執行的覆蓋率報告會省略它跳過的測試。Tuist 的<.localized_link href="/guides/features/test-code-coverage/rust">程式碼覆蓋率</.localized_link>會改為從先前的執行繼承它們的覆蓋率，因此該提交的數值會保持完整。
