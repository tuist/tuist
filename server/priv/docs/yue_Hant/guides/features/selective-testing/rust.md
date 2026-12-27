---
{
  "title": "Rust",
  "titleTemplate": ":title · 選擇性測試 · 功能 · 指南 · Tuist",
  "description": "利用之前執行嘅每個測試程式碼覆蓋率，跳過你嘅改動影響唔到嘅 Cargo 測試。"
}
---
# Rust 嘅選擇性測試 {#selective-testing-for-rust}

`tuist cargo test` 可以跳過你嘅改動影響唔到嘅測試。佢會根據之前每次執行記錄嘅程式碼覆蓋率，向 Tuist 查詢自最近一次完整執行以嚟，你嘅改動可以影響邊啲測試，然後只係執行嗰啲測試。

## 要求 {#requirements}

- 已完成 <.localized_link href="/guides/get-started/rust-project">Rust 專案設定</.localized_link>
- <.localized_link href="/guides/features/test-code-coverage/rust">程式碼覆蓋率</.localized_link> 喺你嘅 CI 執行中開啟：執行所有測試嘅執行同時會記錄每個測試嘅覆蓋率，呢個亦都係每次執行揀選嘅依據
- 使用 Rust 標準測試框架 (libtest) 嘅測試，並採用其預設嘅擷取輸出
- 你嘅專案位於 Git 儲存庫中
- **足夠頻繁嘅完整測試執行。** 每次執行所有測試都會成為基準，而選擇性執行會同其 commit 歷史中最近嘅一次作比較。使用 Tuist CLI 4.221.0-rc.1 或更新版本時，你專案嘅 <.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link> 會決定邊啲 CI 執行係基準：預設情況下，係你預設分支上嘅每次執行。如果使用較舊版本，請自行設定，例如 [自行執行所有測試](#running-every-test-yourself) 所述。

## 設定 {#setup}

喺 workspace 根目錄嘅 `Cargo.toml` 中設定覆蓋率策略，位於 coverage 旁邊：

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

如果你改為喺 `tuist.toml` 中設定 Tuist，請喺該處加入 `[selective_testing]` 並設定 `strategy = "coverage"`。

然後如常執行你嘅測試：

```sh
tuist cargo test --workspace
```

本機執行會執行所有測試，同無使用 Tuist 時一樣。如果喺本機都進行選擇，請加入 `local = true`:

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
local = true
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) 會為單次執行開啟或關閉本機選擇，無論設定如何。

### CI 上嘅分支規則 {#branch-rules-on-ci}

喺 CI 上，你專案嘅 <.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link> 會決定每次執行係揀選定係執行所有測試，以及會否記錄每個測試執行咗啲咩，因此同樣嘅 `tuist cargo test` 可以喺每個分支運作。預設情況下，預設分支上嘅執行會執行所有測試，並喺需要更新證據時記錄每個測試嘅執行情況，而其他所有分支則進行揀選。請喺以下位置更改規則： **專案設定 → 測試選擇** 儀表板上嘅設定。<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link> 提供咗直接推送到預設分支嘅團隊、發布分支同合併佇列嘅範例。

呢啲規則需要 Tuist CLI 4.221.0-rc.1 或更新版本。使用較舊版本時，CI 上嘅每次執行都會進行揀選，因此請自行執行所有測試，如 [自行執行所有測試](#running-every-test-yourself) 所述。

### 追蹤嘅檔案 {#tracked-files}

有啲檔案會影響測試但唔會顯示喺覆蓋率中，例如測試讀取嘅 fixture 同資源。請將佢哋列喺 `tracked_files` 中，作為相對於 workspace 根目錄嘅 glob：當中任何一個檔案有改動都會執行每個測試。以 `!` 開頭嘅模式會排除檔案，包括 Tuist 預設追蹤嘅檔案。

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
tracked_files = ["tests/fixtures/**", "!**/*.md"]
```

> [!NOTE]
> **預設設定喺任何位置配對，你嘅模式喺你嘅 workspace 中配對**
>
> - **Tuist 嘅預設設定** 喺儲存庫嘅任何深度配對：`Cargo.toml`, `Cargo.lock`、建置腳本 (`build.rs`)、Cargo 設定檔 (`.cargo/config`, `.cargo/config.toml`) 同 toolchain 鎖定檔 (`rust-toolchain`, `rust-toolchain.toml`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/Cargo.lock` 會配對你 workspace 嘅鎖定檔、其上任何目錄嘅鎖定檔，以及儲存庫中每個其他專案嘅鎖定檔。
> - **你嘅模式**, 包括排除項，均相對於你嘅 workspace 根目錄。如果 workspace 位於 `cli/`, `tests/fixtures/**` 會追蹤 `cli/tests/fixtures/**`，而 `!**/*.md` 只會停止追蹤 `cli/` 下嘅 Markdown 檔案。
>
> 因此，排除項無法阻止其他專案嘅檔案配對預設設定。請使用 [覆蓋率路徑](#monorepos) 嚟處理。

### Monorepo {#monorepos}

預設追蹤嘅檔案會喺任何深度配對，因此喺包含其他專案嘅儲存庫中，另一個專案嘅 `Cargo.lock` 或 `mise.toml` 有改動都會執行你嘅每個測試。請使用 <.localized_link href="/guides/features/test-code-coverage/rust#coverage-paths">覆蓋率路徑</.localized_link> 指定屬於你專案嘅檔案:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
paths = ["**", "../shared/**"]

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

同 `tracked_files` 一樣，呢啲模式相對於你嘅 workspace 根目錄。Tuist 會分兩步套用佢哋：

1. **首先處理路徑。** 會捨棄你嘅路徑之外嘅已改動檔案：佢哋唔會選擇任何測試，亦永遠唔會執行所有測試。
2. **然後處理剩餘檔案嘅追蹤檔案。** 追蹤檔案模式（包括 Tuist 嘅預設設定）會同剩餘嘅已改動檔案進行配對。

`paths` 唔會停用任何預設值；佢決定預設值會睇到邊啲檔案。對於 `cli/` 入面嘅 workspace，如果設定 `paths = ["**"]`，`server/mise.toml` 嘅改動會喺第一步被忽略，而 `cli/Cargo.lock` 嘅改動仍然會符合預設嘅 `**/Cargo.lock` 並執行所有測試。如果你想停止追蹤自己嘅某個檔案，可以加個 `!` pattern 落 [`tracked_files`](#tracked-files).

你 workspace 入面 repo 內 `path` 依賴嘅 `src` 目錄會自動加入你嘅 paths。如果測試執行嘅程式碼喺你嘅 paths 之外，當嗰段程式碼有改動時就唔會被選中，所以你要列出測試會執行嘅共用程式碼。如果冇設定 `paths`，成個 repo 都會計算在內。

### 自行執行所有測試 {#running-every-test-yourself}

> [!WARNING]
> **呢啲設定會覆蓋分支規則**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE` 同覆蓋率設定中嘅 `scope` 會優先於你專案嘅分支規則決定。請喺使用早於 4.221.0-rc.1 嘅 Tuist CLI（佢會忽略規則）時使用，或者刻意令某個 job 表現唔同。

對於應該執行所有測試嘅執行，例如預設分支嘅 CI job，請使用 `--no-selective-testing`（或 `TUIST_TEST_SELECTIVE_TESTING=0`).

#### 記錄每個測試所執行嘅內容 {#recording-what-each-test-executed}

Tuist 根據每個測試執行咗邊啲程式碼來進行揀選，只有將覆蓋率範圍限定為測試嘅執行先會記錄。如果無自訂範圍，分支規則會決定。使用較舊嘅 CLI 時，一旦設定覆蓋率策略，覆蓋率預設會限定為測試範圍，即使喺關閉選擇功能嘅執行都係咁。將範圍限定為執行，以僅報告該執行嘅覆蓋率：

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
scope = "run"
```

無論邊個 scope 都會喺獨立進程入面執行每個測試；run scope 只會停止記錄每個測試執行咗啲乜。`TUIST_TEST_COVERAGE` (`1`/`0`）可開啟或關閉覆蓋率，而 `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`）會為單次執行設定範圍，無論設定如何，令你嘅 CI 可以只喺預設分支上進行記錄：

| 執行嘅操作 | 指令 |
| --- | --- |
| 執行所有測試並記錄每個測試所執行嘅內容（預設分支） | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --no-selective-testing --workspace` |
| 執行所有測試並報告覆蓋率 | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --no-selective-testing --workspace` |
| 進行選擇、報告覆蓋率並記錄每個測試所執行嘅內容 | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --workspace` |
| 進行選擇並報告覆蓋率 | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --workspace` |
| 進行選擇，無覆蓋率 | `TUIST_TEST_COVERAGE=0 tuist cargo test --workspace` |

呢啲指令假設你嘅設定中已開啟覆蓋率（`upload = true`); `TUIST_TEST_COVERAGE=1` 會喺未開啟時為單次執行開啟覆蓋率。

進行選擇但唔記錄嘅執行會喺輸出中說明。佢唔會更新 Tuist 選擇嘅依據：通過嘅測試下次會根據相同記錄再次決定，而自上次記錄執行以嚟新增嘅測試則一定會執行。冇覆蓋率嘅執行喺測試失敗時亦唔會為日後嘅選擇留下任何痕跡。請喺預設分支上保留記錄執行：佢哋會更新記錄並捕捉選擇時遺漏嘅內容。

## 運作原理 {#how-it-works}

`tuist cargo test` 會透過自己嘅 test runner 執行你嘅測試二進制檔。開啟 coverage 或者選擇性測試跳過某個二進制檔嘅部分測試時，佢會喺獨立進程入面執行該二進制檔嘅每個測試，確保記錄嘅 coverage 只屬於該測試。執行之前，佢會詢問 Tuist 你嘅改動會影響邊啲測試，並印出佢嘅決定：

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 test binaries: store, store::integration
```

- Tuist 冇選中嘅測試會報告為已過濾，就好似 Cargo 報告被名稱過濾器排除嘅測試咁。無論被跳過嘅測試列表有幾長，都唔會放落 Cargo 嘅命令列。
- 新測試、上次失敗嘅測試、改動咗嘅測試檔案入面嘅測試，以及冇記錄 coverage 嘅測試，都會永遠執行。
- Doctests 永遠都會執行：佢哋唔會記錄 coverage，所以 Tuist 無法判斷佢哋依賴咩。
- 你嘅測試名稱過濾器、`--skip`, `--ignored` 同 `--include-ignored` 會最先套用，同 Cargo 一樣。Exit codes、輸出順序同 fail-fast 嘅行為同 `cargo test` 一樣.
- 選擇性測試會比較相同 target triple 嘅執行。標記咗 `TUIST_SCHEME` 嘅執行會比較相同標記嘅執行。
- 使用 <.localized_link href="/guides/features/test-sharding/rust">test sharding</.localized_link> 時，planning 命令 (`tuist cargo test --no-run --shard-*`) 只會選擇一次，並只規劃有選中內容嘅 test targets，每個 shard 都會跳過其餘部分。
- <.localized_link href="/guides/features/test-insights/flaky-tests/rust#quarantining">被隔離嘅測試</.localized_link> 會繼續好似之前咁被靜音或跳過。

有時 coverage 唔會套用：所有測試都會執行，執行結束後會有個 warning 解釋原因。呢個情況會喺冇最近嘅 baseline，或者影響任何測試嘅檔案（例如 `Cargo.toml`）有改動時發生, `Cargo.lock`、build script 或者你嘅其中一個 [追蹤緊嘅檔案](#tracked-files)，或者當 Tuist 冇 checkout 咗嘅 commit 檔案或者用嚟比較嘅 baseline（`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Coverage-based test selection not applied: tracked_file_changed (Cargo.lock). Every test ran.
```

你 checkout 入面未 commit 嘅改動都算係改動，如果佢哋導致所有測試都要執行，warning 會列出最多五個呢類檔案。如果改動咗嘅檔案冇被任何測試嘅 coverage 包含，亦冇被任何 pattern 追蹤，就唔會選擇任何測試。選擇性測試永遠唔會導致你嘅執行失敗：如果聯絡唔到 Tuist，所有測試都會執行，並附帶 warning。

測試執行嘅 **選擇性測試** 分頁喺 dashboard 顯示每個測試嘅決定同原因，以及改動咗嘅檔案。

> [!NOTE]
> **限制**
>
> - 選擇性測試只適用於 Tuist 可以讀取測試輸出嘅命令：quiet (`-q`)、verbose (`-v`)、替代格式 (`--format json`, `--message-format`)、未捕獲嘅輸出 (`--nocapture`, `--show-output`) 以及 test harness 除咗過濾器、`--skip` 之外嘅選項, `--exact`, `--ignored`, `--include-ignored`, `--test-threads` 同 `--color` 會執行所有測試。擁有自訂 test harness (`harness = false`) 嘅 target 永遠會完整執行。
> - 如果你喺 Cargo 設定檔 (`target.<triple>.runner`) 或者透過 `CARGO_TARGET_<TRIPLE>_RUNNER` 設定咗自己嘅 target runner，佢會取代 Tuist 嘅 runner，然後所有測試都會執行。
> - 當開啟 coverage 或者選擇性測試跳過同一二進制檔嘅部分測試時，每個測試都會喺獨立進程入面執行，就好似每個測試都用 `--exact` 一樣。如果某個測試依賴同一二進制檔嘅另一個測試喺進程入面留下嘅狀態（例如靜態計數器），佢嘅表現會好似單獨執行一樣。
> - Coverage 只會睇到測試執行嘅程式碼，包括佢從你嘅 package 啟動嘅程式，例如 `CARGO_BIN_EXE_<name>`。如果測試嘅實際輸入係 fixtures、資源、網絡或環境，即使冇任何被覆蓋嘅程式碼改動，佢都可能失敗，呢個就係點解喺你嘅 default branch 進行完整執行咁重要。

> [!TIP]
> **測試覆蓋率**
>
> 選擇性執行嘅 coverage 報告會省略佢跳過嘅測試。Tuist 嘅 <.localized_link href="/guides/features/test-code-coverage/rust">程式碼覆蓋率</.localized_link> 會改為從之前嘅執行繼承佢哋嘅 coverage，令該 commit 嘅數據保持完整。
