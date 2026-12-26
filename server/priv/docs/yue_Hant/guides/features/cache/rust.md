---
{
  "title": "Rust 嘅 Cargo 編譯快取",
  "titleTemplate": ":title · 快取 · 功能 · 指南 · Tuist",
  "description": "實驗性質嘅 Cargo 編譯快取，支援同機重用，已喺 Apple silicon Mac 上驗證。唔支援跨機重用。"
}
---
# Rust 嘅 Cargo 編譯快取 {#rust-cache}

Tuist 嘅實驗性質 Cargo 編譯快取會喺同機重用支援嘅產出，無論係喺 `cargo clean`、切換分支，或者喺另一個路徑 checkout 之後。呢個快取已喺 Apple silicon Mac 上驗證；唔支援跨機重用。快取功能內建喺 Tuist CLI 入面，唔使額外安裝快取執行檔或者 Cargo 插件。重用可以避免重新編譯，但輸入檢查同快取操作會增加額外開銷，所以請針對你嘅工作負載測量總編譯時間。

<!-- @snippet: ./_rust-experimental -->

## 啟用快取 {#enable-caching}

跟住 <.localized_link href="/guides/get-started/rust-project">Rust 專案設定</.localized_link> 嚟連接你嘅專案並進行驗證。然後透過 Tuist 執行編譯：

```sh
tuist cargo build --release
```

符合條件嘅編譯會自動使用快取。唔需要額外嘅快取設定或啟用旗標。Tuist 會利用你現有嘅專案同伺服器設定，自動探索你帳戶嘅快取端點並取得快取憑證。

如果你用 mise， <.localized_link href="/guides/get-started/rust-project#keep-typing-cargo">設定 Cargo wrapper</.localized_link> 嚟保持輸入一般嘅 `cargo` 指令。

## 運作原理 {#how-it-works}

喺 Cargo 啟動之前，Tuist 會還原你嘅 registry 同 git 依賴項嘅產出，呢啲產出係之前使用相同工具鏈、設定檔同配置嘅編譯所產生嘅，令 Cargo 認為佢哋係最新嘅。Cargo 繼續負責決定要重新編譯邊啲嘢。然後，對於 Cargo 仍然會執行嘅每個符合條件嘅編譯，Tuist 會：

1. 檢查本地快取有冇匹配嘅產出。
2. 如果本地快取未命中，會透過 Remote Execution API (REAPI) 查詢 Kura，下載任何缺失嘅內容，並喺還原前驗證產出。
3. 如果快取未命中，就會執行編譯器。編譯成功後，會將產出儲存喺本地，並喺獲得授權時透過 REAPI 上傳到 Kura。遠端快取項目只喺所有引用嘅內容都準備好之後先會發佈。

喺 CI 上，crate 喺 target 目錄嘅首次編譯會喺唔使用增量編譯嘅情況下執行，就好似 Cargo 1.99 同之後版本預設嘅做法咁：因為冇之前嘅 session 可以重用，CI 唔會修改佢編譯嘅內容，而且建立 session 會令該次編譯變慢，快取項目都會變大。Tuist 會記住 target 目錄入面嘅 crate，所以保留 target 目錄嘅 job 下次就會增量編譯。本地編譯會按照 Cargo 嘅要求進行增量編譯，所以全新編譯後嘅第一次修改依然會好快。兩種情況下快取項目都會共享。

同機嘅編譯會共享本地快取，包括其他 worktree 或 target 目錄入面嘅編譯。當另一個編譯已經喺度編譯同一個 crate 或者執行同一個 build script 時，Tuist 會等佢完成並還原佢嘅產出，而唔係重複做同樣嘅工作。如果該編譯超過 10 分鐘，Tuist 就會停止等待並自行編譯該 crate。

本地同 CI 編譯使用相同嘅遠端快取協議。讀寫權限來自 Tuist 伺服器發出嘅快取憑證同你帳戶嘅 <.localized_link href="/guides/features/cache#restrict-uploads-to-ci">快取上傳政策</.localized_link>。帳戶可以允許開發者下載，同時將上傳限制喺 CI 同帳戶 token。快取寫入者係受信任嘅代碼產生者：快取嘅編譯器產出係可執行代碼，所以只將寫入權限授予你信任嘅機器同 token。

如果遠端設定失敗，本地快取依然可用。無法使用、缺失或損壞嘅快取項目會退回至直接編譯。上傳失敗唔會導致編譯失敗，亦唔會丟棄其本地快取項目。

## 可以快取嘅內容 {#what-can-be-cached}

快取支援：

- Library crate，包括 workspace 同 path crate、有依賴項嘅 crate，以及有產生原始碼嘅 crate。Tuist 會根據編譯器讀取嘅原始碼嚟將佢哋作為 key。
- `cargo check` 同 `cargo clippy`，呢兩個指令只會將 library 編譯為 metadata。佢哋嘅項目同編譯嘅項目分開，所以 check 永遠唔會將 library 提供俾 `cargo build`。依賴項如果 `cargo clippy` 用一般編譯器編譯，例如 workspace 外面嘅 path crate，就會重用 `cargo check`.
- 喺 Apple silicon Mac 以及配備 glibc 嘅 x86_64 同 arm64 Linux 上，無法提前透過原始碼檢查嚟建立 key 嘅編譯，例如使用 procedural macros、內聯組合語言或原生 library 嘅 crate、procedural macros 本身，以及已連結嘅可執行檔。Tuist 會記錄每個編譯讀取嘅檔案、環境變數同唯讀指令，例如 `git describe`，並以此作為 key。喺 Linux 上，連結時讀取嘅系統連結器、C library 同啟動檔案都係 key 嘅一部分。
- 喺相同平台上，build-script 執行，包括佢哋執行嘅 C 編譯（macOS 上使用預設 Apple 編譯器，Linux 上使用任何動態連結嘅編譯器）。只有當佢讀取嘅檔案、環境同指令保持不變時，先會還原執行結果。
- 警告同其他診斷訊息，快取嘅 crate 會再次顯示呢啲訊息，包括 Clippy 嘅 lint。

以下情況依然會正常編譯：

- 冇 glibc 嘅 Linux 發行版（例如 Alpine）上嘅 build script 同記錄嘅編譯。
- 會連接網絡、啟動 Tuist 無法觀察嘅程式（喺 Linux 上係靜態連結嘅程式），或者寫入輸出目錄以外嘅 build script。
- 自訂 target，以及唔支援嘅編譯器參數或原始碼輸入。
- procedural macros 同 build scripts 嘅 Clippy 編譯，以及啟用 `cargo` lint 群組，會讀取 workspace 嘅每個 manifest 同佢嘅 lockfile，透過 `cargo metadata`.
- 產生預期外編譯器輸出嘅編譯。
- 使用動態載入器設定執行嘅編譯，例如 `LD_PRELOAD`，或者使用 `LD_LIBRARY_PATH` Rust 工具鏈同 target 目錄以外嘅目錄，例如從你嘅 shell 或者 `build.build-dir` 喺 target 目錄以外。

預先存在嘅全域編譯器 wrapper 會停用 Tuist 嘅編譯快取同編譯器觀察器。除 Clippy 外嘅自訂 workspace wrapper 亦會繞過快取。請參閱 <.localized_link href="/guides/features/build-insights/rust#other-compiler-tools">編譯器工具相容性</.localized_link>.

快取鍵包括套件內容、編譯器同工具鏈、引數同建置環境。Clippy 項目亦取決於 Clippy 版本、 `CLIPPY_ARGS`, `CLIPPY_CONF_DIR`, `CLIPPY_DISABLE_DOCS_LINKS`，套件嘅 `Cargo.toml`，同 `clippy.toml` 或 `.clippy.toml` Clippy 載入嘅內容。checkout、target 目錄、Cargo home 同工具鏈位置會替換為佔位符，因此喺另一個路徑嘅 checkout 會重用相同嘅項目。如果 crate 嘅輸出嵌入咗自己嘅路徑，例如透過 `env!("CARGO_MANIFEST_DIR")`，就只可以喺該路徑重用。憑證、Tuist 報告設定同已識別嘅 CI 執行元數據唔會令項目失效。喺編譯期間讀取呢啲排除變數嘅 crate 唔會被快取。

## 驗證重用 {#verify-reuse}

Cargo 已經會避免重新建置最新嘅輸出。為咗測試 Tuist 嘅快取而唔係 Cargo 現有嘅輸出，請建置一次、移除 Cargo 嘅輸出，然後重複相同嘅建置：

```sh
tuist cargo build --release
cargo clean
tuist cargo build --release
```

符合條件嘅函式庫可以喺第二次建置時還原；不支援嘅 crate 仍會編譯。移除 Cargo 嘅輸出唔會移除 Tuist 獨立嘅本機快取。呢個係檢查重用，唔一定係遠端下載：本機快取命中唔需要從 Kura 傳輸。輸入驗證同快取操作會增加開銷，因此避免編譯並唔保證細小 crate 嘅建置會更快。

要檢查快取命中是否正確，例如喺 CI 中作為金絲雀測試，請將其中一個變數設定為 `sampled` （每 64 個 crate 中嘅 1 個，每次建置都係相同嘅 crate）或者 `always`:

- `TUIST_CARGO_VERIFY` 會檢查快取命中所依據嘅輸入，仲係咪編譯器或建置腳本讀取嘅嗰啲。
- `TUIST_CARGO_VERIFY_RECOMPILE` 會重新編譯命中嘅項目，並將其輸出同快取嘅輸出進行比較。

經過檢查嘅 crate 會進行編譯而唔係還原，就好似冇快取咁，因此佢嘅輸出永遠係最新嘅，驗證亦唔會改變建置結果。驗證永遠唔會儲存或替換已檢查 crate 嘅快取項目。如果佢嘅最新輸出同快取嘅輸出唔同，依賴佢嘅 crate 就會快取未命中，並好似未快取嘅建置咁被快取。增量編譯唔係可重現嘅，因此對於呢啲 `TUIST_CARGO_VERIFY_RECOMPILE` ，只會比較元數據同依賴資訊。使用 `TUIST_DEBUG=1`時，每次檢查都會列印一行 `Tuist Cargo cache: verified` ，而發現差異嘅檢查會被計為建置快取測量中嘅分歧。

## 檢查快取活動 {#inspect-cache-activity}

開啟 **Cargo Cache** 喺你嘅專案儀表板中，以檢查命中率、記錄嘅傳輸、延遲、吞吐量同最近嘅建置。開啟建置嘅 **Cache** 分頁，查看個別任務決策同 CAS 輸出。

缺失嘅測量唔會計為零，快取命中亦唔一定代表遠端下載。請參閱 <.localized_link href="/guides/features/build-insights/rust#cache-measurements">Rust 快取測量</.localized_link> 以了解詳情。

## 疑難排解 {#troubleshooting}

啟用偵錯輸出以檢查快取傳輸同報告失敗：

```sh
TUIST_DEBUG=1 tuist cargo build --release
```

偵錯輸出亦會解釋點解編譯或建置腳本執行未被儲存。如果你睇唔到任何命中，請檢查係咪有另一個編譯器 wrapper 優先執行，並確保編譯器、旗標同環境同填充快取嘅建置相符。對於遠端上傳，亦要檢查認證同帳戶嘅快取上傳政策。
