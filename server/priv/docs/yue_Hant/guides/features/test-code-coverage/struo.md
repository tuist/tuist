---
{
  "title": "Struo 代碼覆蓋率",
  "titleTemplate": ":title · 代碼覆蓋率 · 功能 · 指南 · Tuist",
  "description": "上傳你 Struo 測試目標嘅行覆蓋率，包括每個測試執行咗邊啲代碼，並按檔案、目標同提交嚟追蹤。"
}
---
# Struo 代碼覆蓋率 {#struo-code-coverage}

代碼覆蓋率會話你知測試執行咗邊啲代碼行。Struo 會獨立量度目標嘅每個測試，上傳佢執行嘅每個目標嘅覆蓋率，而 Tuist 會將同一提交嘅執行結果合併為一個數值，涵蓋整個專案、每個目標同每個檔案。儀表板嘅 **代碼覆蓋率** 頁面會顯示每次提交嘅結果，以及每個分支嘅趨勢。

> [重要]
> **要求**
>
> - 完成<.localized_link href="/guides/get-started/struo-project">Struo 入門</.localized_link>，喺 `infrastructure(...)` 呼叫中設定 Tuist 專案
> - Struo 4.4.0 或之後版本
> - 支援逐個測試覆蓋率嘅測試目標類型（請參閱 [支援嘅目標](#supported-targets))
> - 你嘅工作區位於設有 `origin` 遠端嘅 Git 儲存庫內，並由工作區根目錄執行 Struo，而該根目錄可以係儲存庫嘅子目錄。

## 設定 {#setup}

### 為目標啟用覆蓋率 {#turn-coverage-on}

喺 `struo.star` 入面，為你想要量度嘅測試目標設定 `coverage_per_test = True`，並喺 `coverage_sources` 列出計算覆蓋率嘅產品來源:

```python
cargo_workspace(
    name = "Crates",
    srcs = ["Cargo.toml", "Cargo.lock", "crates/*/Cargo.toml", "crates/*/src/**/*"],
    manifest = "Cargo.toml",
    lockfile = "Cargo.lock",
    coverage_per_test = True,
    coverage_sources = ["crates/*/src/**/*.rs"],
)
```

Cargo、SwiftPM、Xcode、Nx 同 Turborepo 等工作區類型會將選用設定轉發至佢哋生成嘅測試目標。Cargo 工作區只會將佢嘅測試二進制檔案編譯嘅 `coverage_sources` 轉發至每個生成嘅測試，因此一個清單就可以描述整個工作區。

`coverage_sources` 係量度目標覆蓋率嘅範圍：範圍外嘅檔案永遠唔會上傳，亦唔會令選擇性測試跳過測試。請將測試代碼排除喺外。

為咗避免將同一 repository 入面其他產品嘅檔案計入儲存嘅覆蓋率，請喺 `struo.star` 嘅 `coverage(paths = ...)` 呼叫中列出呢個 workspace 嘅檔案。模式相對於 workspace 根目錄，開頭加 `!` 表示排除。Tuist 會從 repository 根目錄開始為檔案命名，因此位於 `luft/` 嘅 workspace 會顯示 `luft/crates/core/src/lib.rs`。:

```python
coverage(paths = ["crates/**", "!crates/*/tests/fixtures/**"])
```

### 報告完整執行 {#report-a-full-run}

執行每個測試並報告其覆蓋率：

```sh
struo test --all --coverage-report
```

Struo 會喺獨立進程中執行被量度目標嘅每個測試，使用目標嘅原生收集器收集覆蓋率，並將每個目標嘅一次執行連同其覆蓋率同每個測試執行嘅代碼發佈至 Tuist。使用 `--all` 時，佢會標記該提交嘅覆蓋率為完整，就好似 `tuist coverage complete` 對其他建構系統所做嘅一樣，令該提交顯示喺 **代碼覆蓋率** 頁面。你嘅測試輸出同退出代碼唔會改變；報告問題只會印出警告，永遠唔會令執行失敗。

喺你預設分支嘅每次提交上執行。呢啲完整執行亦係 <.localized_link href="/guides/features/selective-testing/struo">基於覆蓋率嘅測試選擇</.localized_link> 所比較嘅基準。

## 支援嘅目標 {#supported-targets}

`coverage_per_test` 適用於 Go、pytest、RSpec、Minitest、Jest、Vitest、Rust libtest、JVM 同 Android 主機測試、ExUnit、CTest、Zig、Bazel、ShellSpec 同 Apple 主機測試套件。每種類型喺 [Struo 文件](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-code-coverage#coverage-assisted-selection) 中嘅參考會列出其收集器同先決條件。例如，Rust 測試需要工具鏈嘅 `llvm-tools` 元件，而喺 Linux 上則需要 `strace`.

## 運作原理 {#how-it-works}

### Tuist 儲存嘅內容 {#what-tuist-stores}

- **目標。** 每個 Struo 測試目標都係儀表板上嘅一個目標，有自己嘅覆蓋率。佢嘅執行方案係一個帶版本嘅範圍（`struo.coverage.v2.<digest>`），用於識別目標嘅收集器同設定，因此執行只會同以相同方式量度嘅執行進行比較。
- **行。** 每個檔案嘅可執行行以及每行執行嘅次數，連同量度提交時該檔案嘅 Git blob。
- **函數。** 對於基於 LLVM 嘅收集器（Rust），會記錄每個檔案嘅函數及其首行、調用次數同覆蓋行數。名稱會被反修飾，泛型函數無論被實例化為幾多種類型都只計算一次，就好似 `tuist cargo test` 一樣。即使冇測試調用過嘅函數亦會顯示，覆蓋率為 0%。
- **逐個測試嘅證據。** 每個測試執行咗邊啲檔案，<.localized_link href="/guides/features/selective-testing/struo">測試選擇</.localized_link> 會根據呢啲資料作出決定。對於 Rust，呢啲資料包括佢執行嘅測試檔案（`tests.rs`, `src/**/tests/`, `tests/`, `benches/`, `examples/`）。佢哋會作為測試代碼儲存，唔包含行數，並且唔會計入覆蓋率數值，就好似 `tuist cargo test` 嘅做法一樣。

大型報告會傳送至物件儲存：超過伺服器內聯閾值嘅覆蓋率或證據會被壓縮並上傳至 Tuist 簽署嘅 URL，執行會命名該上傳而唔係直接攜帶。

### Git 歷史 {#git-history}

每次報告執行都會上傳 Tuist 歷史視窗內的提交、簽出分支的標頭同埋提交的檔案。檔案會以 Git 從 Tuist 已知的提交所產生的原始差異，或是首次提交的完整樹狀結構形式上傳，因此每個提交只係佔用幾 KB。呢個步驟可以將提交放喺對應的分支上，並讓 Tuist 比較提交嚟進行選擇。

### 冇報告覆蓋率嘅情況 {#when-coverage-isnt-reported}

Struo 只會報告喺乾淨提交上測量成個目標嘅執行覆蓋率：

- **測試失敗。** 有失敗嘅執行唔會發佈覆蓋率。
- **未提交嘅變更。** 簽出時如果有對追蹤檔案嘅未提交變更，測量嘅就唔係該提交嘅程式碼，所以唔會報告任何內容。
- **部分執行。** 將範圍縮窄至部分測試嘅執行，不會為其所限定嘅 target 報告任何內容。
- **選擇性執行。** `--coverage-selection` 執行會報告其測試同決策，但唔會報告覆蓋率：Tuist 會將跳過嘅測試覆蓋率從基準延續落去。

被忽略嘅測試，或者會啟動 Struo 無法追蹤嘅進程嘅測試，並唔會有自身嘅覆蓋率。其所屬 target 嘅其他部分仍會照常報告，但僅由該測試執行嘅程式碼行唔會計入覆蓋範圍，而且 <.localized_link href="/guides/features/selective-testing/struo">選擇性測試</.localized_link> 永遠會執行該測試。Struo 會印出受此情況影響嘅測試數量。如果某個 target 冇任何測試可被量度，則不會報告任何內容。

## 查詢覆蓋率 {#querying}

儀表板嘅 **代碼覆蓋率** 頁面會顯示每個提交嘅數據、其目標同檔案，以及每個檔案包含嘅函數。相同嘅數據可以透過 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 伺服器</.localized_link> 提供俾 agents。.
