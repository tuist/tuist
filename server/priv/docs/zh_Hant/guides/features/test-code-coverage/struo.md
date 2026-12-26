---
{
  "title": "Struo 程式碼涵蓋率",
  "titleTemplate": ":title · 程式碼涵蓋率 · 功能 · 指南 · Tuist",
  "description": "上傳 Struo 測試目標的逐行涵蓋率，包含每個測試執行的程式碼，並可依照檔案、目標和提交來追蹤。"
}
---
# Struo 程式碼涵蓋率 {#struo-code-coverage}

程式碼涵蓋率會告訴你測試執行了哪些程式碼行。Struo 會獨立測量目標的每個測試，上傳其執行的每個目標的涵蓋率，而 Tuist 則會將同一提交的執行結果彙整為一個數值，涵蓋整個專案、每個目標及每個檔案。儀表板的 **程式碼涵蓋率** 頁面會顯示每次提交的涵蓋率，以及每個分支的趨勢。

> [!IMPORTANT]
> **需求**
>
> - 完成<.localized_link href="/guides/get-started/struo-project">開始使用 Struo</.localized_link>，並在 `infrastructure(...)` 呼叫中設定 Tuist 專案
> - Struo 4.4.0 或更新版本
> - 支援單一測試涵蓋率的測試目標類型（請參閱 [支援的目標](#supported-targets))
> - 你的工作區位於具有 `origin` 遠端的 Git 儲存庫中，且 Struo 從工作區根目錄執行，該根目錄可以是儲存庫的子目錄

## 設定 {#setup}

### 為目標啟用涵蓋率 {#turn-coverage-on}

在 `struo.star` 中，針對要衡量的測試目標設定 `coverage_per_test = True`，並在 `coverage_sources` 中列出要計算覆蓋率的產品來源:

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

Cargo、SwiftPM、Xcode、Nx 和 Turborepo 等工作區類型會將此選用設定傳遞給它們產生的測試目標。Cargo 工作區只會將其二進位檔編譯的 `coverage_sources` 傳遞給每個產生的測試，因此一個清單即可描述整個工作區。

`coverage_sources` 是衡量目標涵蓋率的基準範圍：範圍外的檔案永遠不會被上傳，也無法讓選擇性測試跳過測試。請將測試程式碼排除在外。

為了避免將同一儲存庫中其他產品的檔案計入儲存的覆蓋率中，請在 `struo.star` 的 `coverage(paths = ...)` 呼叫中列出此工作區的檔案。路徑模式相對於工作區根目錄，開頭的 `!` 表示排除。Tuist 以儲存庫根目錄為基準命名檔案，因此位於 `luft/` 的工作區會回報 `luft/crates/core/src/lib.rs`:

```python
coverage(paths = ["crates/**", "!crates/*/tests/fixtures/**"])
```

### 回報完整執行 {#report-a-full-run}

執行每個測試並回報其涵蓋率：

```sh
struo test --all --coverage-report
```

Struo 會在獨立程序中執行被測量目標的每個測試，使用目標的原生收集器收集涵蓋率，並將每個目標的一次執行結果及其涵蓋率和每個測試執行的程式碼發布至 Tuist。加上 `--all` 後，它會標記該提交的涵蓋率已完整，如同 `tuist coverage complete` 對其他建置系統的作用，讓該提交顯示在 **程式碼涵蓋率** 頁面。你的測試輸出和結束代碼不會改變；回報問題只會印出警告，絕不會導致執行失敗。

在預設分支的每次提交上執行。這些完整執行也是<.localized_link href="/guides/features/selective-testing/struo">基於涵蓋率的測試選擇</.localized_link>比較的基準。

## 支援的目標 {#supported-targets}

`coverage_per_test` 可用於 Go、pytest、RSpec、Minitest、Jest、Vitest、Rust libtest、JVM 和 Android 主機測試、ExUnit、CTest、Zig、Bazel、ShellSpec 以及 Apple 主機測試套件。每種類型在 [Struo 文件](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-code-coverage#coverage-assisted-selection) 中列出了其收集器和先決條件。例如，Rust 測試需要工具鏈的 `llvm-tools` 元件，在 Linux 上還需要 `strace`.

## 運作方式 {#how-it-works}

### Tuist 儲存的內容 {#what-tuist-stores}

- **目標。** 每個 Struo 測試目標在儀表板上都是一個獨立目標，擁有自己的涵蓋率。其執行的 scheme 是一個帶版本的範圍 (`struo.coverage.v2.<digest>`)，用於識別目標的收集器和設定，因此執行結果只會與採用相同方式測量的結果進行比較。
- **程式碼行。** 每個檔案的可執行程式碼行及其執行次數，以及測量提交時該檔案的 Git blob。
- **函式。** 對於基於 LLVM 的收集器（如 Rust），會記錄每個檔案的函式及其首行、呼叫次數和涵蓋的程式碼行。名稱會被還原，且泛型函式無論被實例化為多少種類型都只計算一次，如同 `tuist cargo test` 的行為。沒有任何測試呼叫的函式仍會顯示，涵蓋率為 0%。
- **單一測試證據。** 每個測試執行了哪些檔案，<.localized_link href="/guides/features/selective-testing/struo">測試選擇</.localized_link>會據此決定。對於 Rust，這包含其執行的測試檔案（`tests.rs`, `src/**/tests/`, `tests/`, `benches/`, `examples/`）。它們會作為測試程式碼儲存，不包含程式碼行，且不計入涵蓋率數值，如同 `tuist cargo test` 的做法。

大型報告會傳送至物件儲存：超過伺服器內嵌閾值的涵蓋率或證據會被壓縮上傳至 Tuist 簽署的 URL，執行結果會命名該上傳而非直接攜帶資料。

### Git 歷史紀錄 {#git-history}

每次回報執行都會上傳 Tuist 歷史視窗內的提交、檢出分支的標頭以及提交的檔案。檔案會以 Tuist 已知提交的 Git 原始差異形式，或作為首次提交的完整樹狀結構上傳，因此每個提交僅耗費幾 KB。這能將提交置於其所屬分支，並讓 Tuist 比較提交以進行選擇。

### 未回報覆蓋率的情況 {#when-coverage-isnt-reported}

Struo 僅會回報在乾淨提交上測量完整目標的執行所產生的覆蓋率：

- **失敗的測試。** 包含失敗的執行不會發布覆蓋率。
- **未提交的變更。** 若檢出時對追蹤的檔案有未提交的變更，所測量的程式碼便不屬於該提交，因此不會回報任何覆蓋率。
- **部分執行。** 縮減至部分測試的執行，不會回報其對應目標的任何資訊。
- **選擇性執行。** 使用 `--coverage-selection` 的執行會回報其測試與決策，但不會回報覆蓋率：Tuist 會將跳過測試的覆蓋率從基準值向前延續。

遭到忽略或啟動了 Struo 無法追蹤之處理程序的測試，本身不具備覆蓋率。其目標的其餘部分仍會回報，但僅由該測試執行的程式碼行不會計入已覆蓋，且<.localized_link href="/guides/features/selective-testing/struo">選擇性測試</.localized_link>永遠會執行它。Struo 會印出符合此情況的測試數量。如果目標中沒有任何可測量的測試，則不會回報任何資訊。

## 查詢覆蓋率 {#querying}

儀表板的 **程式碼涵蓋率** 頁面會顯示每個提交的數值、其目標與檔案，以及各檔案包含的函式。相同的資料也可透過 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 伺服器</.localized_link> 提供給代理程式使用。.
