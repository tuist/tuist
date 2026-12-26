---
{
  "title": "Rust 建置洞察",
  "titleTemplate": ":title · 建置洞察 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist 搵出慢嘅 crate、比較建置效能，並檢查 Rust 編譯器嘅警告同錯誤。"
}
---
# Rust 建置洞察 {#rust-build-insights}

Build Insights 幫你搵出拖慢 Cargo 建置嘅原因，並喺影響成個團隊前捕捉到效能倒退。你可以比較本機建置同 CI，睇下建置時間點樣變化，同埋檢查每次建置編譯咗嘅 crate。

> [!IMPORTANT]
> **要求**
>
> - 跟住 <.localized_link href="/guides/get-started/rust-project">Rust 專案設定</.localized_link> 嚟連接你嘅專案並進行驗證。

## 回報你嘅建置 {#report-your-builds}

透過 Tuist 執行你平時用嘅 Cargo 指令：

```sh
tuist cargo build --workspace
tuist cargo check --all-targets
tuist cargo +nightly build --features tracing
```

如果你用 mise， <.localized_link href="/guides/get-started/rust-project#keep-typing-cargo">設定 Cargo wrapper</.localized_link> 嚟繼續用一般嘅 `cargo` 指令。你嘅參數、工具鏈選擇、輸出同退出代碼都會保持不變。

## 搵出拖慢建置嘅原因 {#explore-your-builds}

由 **Builds → Build Runs** 喺 Dashboard 開啟。使用日期、環境同 Rust 版本篩選器嚟比較相似嘅建置。建置同佢哋嘅快取計數器都可以透過 `tuist build cargo list` 同 `tuist build cargo show`, `GET /api/projects/{account_handle}/{project_handle}/cargo/builds`，以及 `list_cargo_builds` 同 `get_cargo_build` <.localized_link href="/guides/features/agentic-coding/mcp">MCP 工具</.localized_link>.

喺 **Overview**, 使用 **Compiler jobs** 嚟搵出慢嘅 crate。排序方式： **Duration** 或 **Started after** （自 Cargo 指令開始後嘅時間），或按 crate 名稱或根原始檔案搜尋。

每列代表一個 `rustc` crate 嘅調用，入面可以包含多個原始檔案。 **Crate root** 識別佢嘅根原始檔案；持續時間係針對成個編譯作業，而唔係單一檔案。一個 crate 可以因為唔同嘅 target 或設定而出現多次。編譯器訊息會分組喺 **Warnings** 同 **Errors**.

### 跨建置追蹤 crate {#crate-history}

當你嘅專案可用時， **建置 → Crates** 顯示觀察到的 crates 及其編譯歷史。開啟 crate 以比較其跨建置的記錄時間與結果，然後追溯編譯至其 Cargo 建置。相同的清單亦可透過 `/cargo/crates` 在專案 API 和共享的 MCP build-entity 工具中提供，並配合 `kind: cargo_crates`.

Crates 會按其確切的記錄根路徑、名稱和類型進行分組。變更 checkout 路徑可能會分割歷史記錄；不會區分 profiles、features 和 target triples。這是觀察到的編譯器作業清單，而非工作區中的每個 crate。已快取或最新的 crates 不會產生編譯樣本。

### 標記建置報告 {#report-attribution}

經過驗證的報告會識別個人憑證背後的個人。共享憑證無需識別個人。可選擇設定 `TUIST_ACTOR_ID` 為報告機器上的穩定不透明識別碼；預設為關閉，並顯示為未經驗證的宣告，絕不用於授權。較舊的伺服器可能會忽略此宣告。請勿將機密放入其中。

## 查看時間 {#timing-boundaries}

建置時間是整個 Cargo 指令所花費的時間。編譯器作業可以平行執行，因此它們的時間總和不會等於建置時間。

Cargo 只會編譯需要重新建置的 crates。已經是最新的 crates 不會出現在編譯器清單中。透過 Tuist 的編譯快取，還原的作業會出現在快取測量中，而不是作為編譯器執行。

Tuist 不會單獨測量建置腳本或顯示建置時間軸。大型建置會顯示前 500 個編譯器作業，如果記錄了更多作業則會顯示通知。

## 查看快取測量 {#cache-measurements}

`tuist cargo` 包含在 Tuist CLI 中實作的實驗性編譯快取。請參閱 <.localized_link href="/guides/features/cache/rust">Rust 快取指南</.localized_link> 了解設定、透過 Kura 進行遠端讀寫、支援的編譯以及疑難排解。

開啟 **Cargo 快取** 在專案側邊欄中，以追蹤跨建置的快取命中率以及記錄的傳輸、延遲和吞吐量測量。按日期或環境篩選，在每日趨勢和單次建置命中率之間切換，或開啟最近的建置以檢查其快取活動。沒有快取測量的建置會保持為無法使用，而不是計為零。

開啟建置的 **快取** 分頁以查看作業命中、作業未命中、命中率，以及下載和上傳的位元組數。當建置報告快取資料時，就會出現此分頁。

- **可快取作業** 顯示哪些編譯器和建置腳本作業重複使用了快取輸出。搜尋或篩選作業，檢查快取讀寫延遲，並展開列以查看其輸出。
- **CAS 輸出** 顯示產物下載和上傳，及其大小、時間和吞吐量。圖表計算已完成的傳輸；已存在的產物和失敗的嘗試則保留在表格中。

**命中** 表示重複使用了快取輸出。 **未命中** 表示作業改為進行了編譯。命中不會分為本機和遠端；CAS 輸出會顯示記錄的產物作業。

如果詳細記錄遺失或不完整，頁面會顯示通知。摘要仍會涵蓋整個建置。估計避免的編譯器工作量為 **而非節省的實際建置時間**.

<!-- @snippet: ../cache/_rust-experimental -->

增量編譯會正常建置。

### 執行測試的建置 {#builds-that-run-tests}

`tuist cargo test` 會報告整個指令的時間，包括其測試。它還會透過 <.localized_link href="/guides/features/test-insights/rust">Rust 測試洞察</.localized_link>報告個別測試結果，包括 doctests。個別測試結果會顯示在 **測試**; 下，指令時間則顯示在建置洞察中。

## 其他編譯器工具 {#other-compiler-tools}

Tuist 會保留透過 `RUSTC_WRAPPER`, `CARGO_BUILD_RUSTC_WRAPPER`，或 Cargo 設定，並保持 `RUSTC_WORKSPACE_WRAPPER` 原樣。預先存在的全域 wrapper 會停用 Tuist 的快取同編譯器觀察器：Tuist 無法確定該 wrapper 是否真正執行咗 rustc。自訂 workspace wrapper 同樣會令報告中的編譯器工作數量減少。

Tuist 透過 rustup 尋找 Cargo。如果你使用自訂安裝，請將 `TUIST_CARGO_EXECUTABLE` 設定為其可執行檔路徑。透過直接 toolchain 路徑呼叫 Cargo 會繞過 mise 的 wrapper。Cargo alias 無法取代內建指令，例如 `build`.

如果你使用 Cargo 的 nightly `-C` 選項，請先切換到 workspace：Tuist 會轉發 `-C` 指令，但不會收集其構建時間。

## 疑難排解 {#troubleshooting}

如果構建未有顯示喺儀表板，請啟用 debug 輸出查看點解未發送報告：

```sh
TUIST_DEBUG=1 tuist cargo build --workspace
```

報告唔會改變你嘅構建結果。
