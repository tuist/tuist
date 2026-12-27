---
{
  "title": "Rust 建置洞察",
  "titleTemplate": ":title · 建置洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 中找出執行緩慢的 crate、比較建置效能，並檢查 Rust 編譯器的警告與錯誤。"
}
---
# Rust 建置洞察 {#rust-build-insights}

Build Insights 協助你找出拖慢 Cargo 建置的原因，並在影響整個團隊前攔截效能退化。你可以比較本機建置與 CI 的差異、查看建置時間的變化，並檢查每次建置中編譯的 crate。

> [!IMPORTANT]
> **前提條件**
>
> - 請依照 <.localized_link href="/guides/get-started/rust-project">Rust 專案設定</.localized_link> 指南來連線你的專案並進行驗證。

## 回報你的建置 {#report-your-builds}

透過 Tuist 執行你慣用的 Cargo 指令：

```sh
tuist cargo build --workspace
tuist cargo check --all-targets
tuist cargo +nightly build --features tracing
```

如果你使用 mise， <.localized_link href="/guides/get-started/rust-project#keep-typing-cargo">設定 Cargo 包裝器</.localized_link> 以繼續使用一般的 `cargo` 指令。你的參數、工具鏈選擇、輸出與結束代碼都保持不變。

## 找出拖慢建置的原因 {#explore-your-builds}

從儀表板的 **Builds → Build Runs** 中開啟建置。使用日期、環境和 Rust 版本篩選器來比較相似的建置。建置及其快取計數器也可透過 `tuist build cargo list` 和 `tuist build cargo show`, `GET /api/projects/{account_handle}/{project_handle}/cargo/builds`，以及 `list_cargo_builds` 和 `get_cargo_build` <.localized_link href="/guides/features/agentic-coding/mcp">MCP 工具</.localized_link>.

在 **概覽**, 中，使用 **編譯作業** 來找出執行緩慢的 crate。可依 **耗時** 或 **開始時間** (自 Cargo 指令啟動後經過的時間) 排序，或依 crate 名稱或根原始檔搜尋。

每一列代表一次 `rustc` crate 的呼叫，其中可能包含多個原始檔。 **Crate 根目錄** 標示其根原始檔；耗時是針對整個編譯器作業，而非僅限該檔案。同一個 crate 可能因不同的目標或設定檔而出現多次。編譯器訊息會分組在 **警告** 和 **錯誤**.

### 跨建置追蹤 crate {#crate-history}

當你的專案支援此功能時， **建置 → 套件** 顯示觀察到的套件及其編譯歷史。開啟套件以比較其在不同建置中記錄的時間和結果，然後追蹤編譯回到其 Cargo 建置。相同的清單也可透過 `/cargo/crates` 專案 API 和共用的 MCP build-entity 工具中，並搭配 `kind: cargo_crates`.

套件會根據其確切記錄的根路徑、名稱和類型進行分組。變更 checkout 路徑可能會分割歷史記錄；不會區分 profiles、features 和 target triples。這是觀察到的編譯器工作清單，而非工作區中的每個套件。已快取或最新的套件不會產生編譯樣本。

### 歸因建置報告 {#report-attribution}

驗證過的報告可識別個人憑證背後的個人。共用憑證不需要識別個人。可選擇設定 `TUIST_ACTOR_ID` 為報告機器上的穩定不透明識別碼；預設為關閉，並顯示為未驗證的宣告，絕不用於授權。較舊的伺服器可能會忽略此宣告。請勿在其中放置機密。

## 查看時間數據 {#timing-boundaries}

建置持續時間是整個 Cargo 命令所花費的時間。編譯器工作可以平行執行，因此它們的持續時間總和不會等於建置持續時間。

Cargo 僅編譯需要重新建置的套件。已是最新的套件不會出現在編譯器清單中。透過 Tuist 的編譯快取，還原的工作會顯示在快取測量中，而不是作為編譯器執行。

Tuist 不會單獨測量建置腳本或顯示建置時間軸。大型建置會顯示前 500 個編譯器工作，如果記錄了更多工作則會顯示通知。

## 查看快取測量數據 {#cache-measurements}

`tuist cargo` 包含在 Tuist CLI 中實作的實驗性編譯快取。請參閱 <.localized_link href="/guides/features/cache/rust">Rust 快取指南</.localized_link> 以了解設定、透過 Kura 進行遠端讀寫、支援的編譯以及疑難排解。

開啟 **Cargo 快取** 在專案側邊欄中，以追蹤跨建置的快取命中率以及記錄的傳輸、延遲和吞吐量測量。按日期或環境篩選，在每日趨勢和個別建置命中率之間切換，或開啟最近的建置以檢查其快取活動。沒有快取測量的建置會保持無法使用狀態，而不是計為零。

開啟建置的 **快取** 分頁以查看工作命中、工作未命中、命中率以及下載和上傳的位元組數。當建置報告快取資料時，會出現此分頁。

- **可快取工作** 顯示哪些編譯器和建置腳本工作重複使用了快取輸出。搜尋或篩選工作、檢查快取讀寫延遲，並展開列以查看其輸出。
- **CAS 輸出** 顯示產物下載和上傳，及其大小、持續時間和吞吐量。圖表計算已完成的傳輸；已存在的產物和失敗的嘗試會保留在表格中。

**命中** 表示重複使用了快取輸出。 **未命中** 表示工作改為進行了編譯。命中不會區分為本機和遠端；CAS 輸出會顯示記錄的產物操作。

如果詳細記錄遺失或不完整，頁面會顯示通知。摘要仍會涵蓋整個建置。估計避免的編譯器工作為 **而非節省的建置經過時間**.

<!-- @snippet: ../cache/_rust-experimental -->

增量編譯會正常建置。

### 執行測試的建置 {#builds-that-run-tests}

`tuist cargo test` 報告整個命令的持續時間，包括其測試。它也透過 <.localized_link href="/guides/features/test-insights/rust">Rust Test Insights</.localized_link>。個別測試結果顯示在 **測試**; ，命令持續時間顯示在建置洞察中。

## 其他編譯器工具 {#other-compiler-tools}

Tuist 會保留透過 `RUSTC_WRAPPER`, `CARGO_BUILD_RUSTC_WRAPPER`，或 Cargo 設定，並保留 `RUSTC_WORKSPACE_WRAPPER` 完整。已存在的全域包裝器會停用 Tuist 的快取與編譯器觀察器：Tuist 無法確認該包裝器是否確實執行了 rustc。自訂工作區包裝器也可能導致報告中記錄的編譯器作業數量減少。

Tuist 透過 rustup 尋找 Cargo。若使用自訂安裝，請將 `TUIST_CARGO_EXECUTABLE` 設定為其可執行檔路徑。直接透過工具鏈路徑呼叫 Cargo 會繞過 mise 的包裝器。Cargo 別名無法取代如 `build`.

若使用 Cargo 的 nightly `-C` 選項，請先切換至工作區目錄：Tuist 會轉送 `-C` 命令，但不會收集其建置耗時。

## 疑難排解 {#troubleshooting}

若建置未顯示在儀表板中，請啟用偵錯輸出以查看報告未傳送的原因：

```sh
TUIST_DEBUG=1 tuist cargo build --workspace
```

回報不會改變建置結果。
