---
{
  "title": "Rust 的 Cargo 建置快取",
  "titleTemplate": ":title · 快取 · 功能 · 指南 · Tuist",
  "description": "實驗性的 Cargo 編譯快取，支援同機重用，已於 Apple Silicon Mac 上驗證。不支援跨機重用。"
}
---
# Rust 的 Cargo 建置快取 {#rust-cache}

Tuist 的實驗性 Cargo 編譯快取可在同一台機器上重用支援的輸出，適用於 `cargo clean`、切換分支，或簽出到其他路徑。此功能已於 Apple Silicon Mac 上驗證；不支援跨機重用。此快取內建於 Tuist CLI 中，無需安裝獨立的快取執行檔或 Cargo 外掛程式。重用可避免編譯，但輸入檢查和快取操作會增加額外開銷，因此請針對你的工作負載測量總建置時間。

<!-- @snippet: ./_rust-experimental -->

## 啟用快取 {#enable-caching}

請依照 <.localized_link href="/guides/get-started/rust-project">Rust 專案設定</.localized_link> 來連線你的專案並進行驗證。然後透過 Tuist 執行建置：

```sh
tuist cargo build --release
```

符合條件的編譯會自動進行快取。無需額外的快取設定或啟用旗標。Tuist 會使用你現有的專案和伺服器設定，探索你帳戶的快取端點並取得快取憑證。

如果你使用 mise， <.localized_link href="/guides/get-started/rust-project#keep-typing-cargo">設定 Cargo 包裝程式</.localized_link> 以繼續輸入一般的 `cargo` 指令。

## 運作方式 {#how-it-works}

在 Cargo 啟動前，Tuist 會還原先前使用相同工具鏈、設定檔和設定所建置的登錄檔與 Git 相依性輸出，讓 Cargo 認為它們是最新的。Cargo 仍負責決定要重新建置哪些內容。接著，針對 Cargo 仍執行的每個符合條件的編譯，Tuist 會：

1. 檢查本機快取中是否有相符的輸出。
2. 若本機快取未命中，則透過遠端執行 API (REAPI) 查詢 Kura，下載任何遺失的內容，並在還原前驗證輸出。
3. 若快取未命中，則執行編譯器。編譯成功後，會將輸出儲存至本機，並在獲得授權時透過 REAPI 將其上傳至 Kura。遠端快取項目僅在其所有引用的內容都可用後才會發布。

在 CI 上，target 目錄中 crate 的首次編譯會在沒有增量編譯的情況下執行，這與 Cargo 1.99 及更新版本的預設行為相同：沒有先前的工作階段可重用，CI 不會編輯其編譯的內容，且建置工作階段會使該次編譯變慢並產生更大的快取項目。Tuist 會記住 target 目錄中的 crate，因此保留 target 目錄的工作在下次會進行增量編譯。本機建置會依照 Cargo 的要求進行增量編譯，因此全新建置後的首次編輯仍能保持快速。兩種情況下的快取項目都會共用。

同一台機器上的建置會共用本機快取，包括其他工作樹或 target 目錄中的建置。當另一個建置已在編譯相同的 crate 或執行相同的建置指令碼時，Tuist 會等待它並還原其輸出，而不是重複執行相同的工作。如果該建置超過 10 分鐘，Tuist 會停止等待並自行編譯該 crate。

本機和 CI 建置使用相同的遠端快取通訊協定。讀取和寫入權限來自 Tuist 伺服器發行的快取憑證以及你帳戶的 <.localized_link href="/guides/features/cache#restrict-uploads-to-ci">快取上傳政策</.localized_link>。帳戶可以允許開發人員下載，同時限制僅限 CI 和帳戶權杖上傳。快取寫入者必須是受信任的程式碼產生者：快取的編譯器輸出是可執行程式碼，因此請僅將寫入權限授予你信任的機器和權杖。

如果遠端設定失敗，本機快取仍可使用。無法使用、遺失或損毀的快取項目會退回至編譯。上傳失敗不會導致建置失敗，也不會捨棄其本機快取項目。

## 可快取的內容 {#what-can-be-cached}

此快取支援：

- 程式庫 crate，包括工作區和路徑 crate、具有相依性的 crate，以及具有產生來源的 crate。Tuist 會根據編譯器讀取的來源為它們建立鍵值。
- `cargo check` 和 `cargo clippy`，它們僅將程式庫編譯為中繼資料。它們的項目與建置的項目分開，因此 check 永遠不會將程式庫提供給 `cargo build`。若相依性 `cargo clippy` 使用一般編譯器編譯，例如工作區外的路徑 crate，則會重用 `cargo check`.
- 在 Apple Silicon Mac 以及搭載 glibc 的 x86_64 和 arm64 Linux 上，來源檢查無法預先建立鍵值的編譯，例如使用程序巨集、內嵌組合語言或原生程式庫的 crate、程序巨集本身，以及已連結的可執行檔。Tuist 會記錄每個編譯所讀取的檔案、環境變數和唯讀指令，例如 `git describe`，並以此作為鍵值。在 Linux 上，連結所讀取的系統連結器、C 程式庫和啟動檔案也是其鍵值的一部分。
- 在相同的平台上，建置指令碼的執行，包括它們執行的 C 編譯 (在 macOS 上使用預設的 Apple 編譯器，在 Linux 上使用任何動態連結的編譯器)。僅當其讀取的檔案、環境和指令保持不變時，才會還原執行。
- 警告和其他診斷資訊，快取的 crate 會再次顯示這些資訊，包括 Clippy 的 lint。

以下內容仍會正常建置：

- 在沒有 glibc 的 Linux 發行版 (如 Alpine) 上的建置指令碼和記錄的編譯。
- 連線到網路、啟動 Tuist 無法觀察的程式 (在 Linux 上為靜態連結的程式)，或寫入其輸出目錄之外的建置指令碼。
- 自訂目標，以及不支援的編譯器參數或來源輸入。
- 程序巨集和建置指令碼的 Clippy 編譯，以及啟用 `cargo` lint 群組，會透過讀取工作區的每個資訊清單及其鎖定檔 `cargo metadata`.
- 發出非預期編譯器輸出的編譯。
- 使用動態載入器設定執行的編譯，例如 `LD_PRELOAD`，或使用 `LD_LIBRARY_PATH` Rust 工具鏈和目標目錄之外的目錄，例如從您的 shell 或 `build.build-dir` 目標目錄之外的目錄。

預先存在的全域編譯器包裝器會停用 Tuist 的編譯快取和編譯器觀察器。除了 Clippy 之外的自訂工作區包裝器也會略過快取。請參閱 <.localized_link href="/guides/features/build-insights/rust#other-compiler-tools">編譯器工具相容性</.localized_link>.

快取金鑰包含套件內容、編譯器和工具鏈、引數以及建置環境。Clippy 項目還取決於 Clippy 版本、 `CLIPPY_ARGS`, `CLIPPY_CONF_DIR`, `CLIPPY_DISABLE_DOCS_LINKS`、套件的 `Cargo.toml`，以及 `clippy.toml` 或 `.clippy.toml` Clippy 載入的內容。檢出目錄、目標目錄、Cargo 主目錄和工具鏈位置會以預留位置取代，因此在其他路徑的檢出會重複使用相同的項目。如果 crate 的輸出嵌入了其自身路徑，例如透過 `env!("CARGO_MANIFEST_DIR")`，則僅在該路徑下重複使用。憑證、Tuist 報告設定和辨識的 CI 執行中繼資料不會使項目失效。在建置期間讀取這些排除變數的 crate 不會被快取。

## 驗證重複使用 {#verify-reuse}

Cargo 已經會避免重新建置最新的輸出。若要測試 Tuist 的快取而非 Cargo 的現有輸出，請先建置一次、移除 Cargo 的輸出，然後重複相同的建置：

```sh
tuist cargo build --release
cargo clean
tuist cargo build --release
```

符合條件的程式庫可以在第二次建置時還原；不支援的 crate 仍會編譯。移除 Cargo 的輸出不會移除 Tuist 的獨立本機快取。這會檢查重複使用情況，不一定是遠端下載：本機快取命中不需要從 Kura 傳輸。輸入驗證和快取作業會增加額外負擔，因此避免編譯並不能保證小型 crate 的建置速度更快。

若要檢查快取命中是否正確，例如在 CI 中作為金絲雀測試，請將其中一個變數設定為 `sampled` （每 64 個 crate 中的 1 個，每次建置的相同 crate）或 `always`:

- `TUIST_CARGO_VERIFY` 會檢查快取命中的金鑰輸入是否仍是編譯器或建置指令碼所讀取的輸入。
- `TUIST_CARGO_VERIFY_RECOMPILE` 會重新編譯命中的項目，並將其輸出與快取的輸出進行比較。

經過檢查的 crate 會進行編譯而非還原，就像它未被快取一樣，因此其輸出始終是最新的，且驗證不會變更建置結果。驗證永遠不會儲存或取代已檢查 crate 的快取項目。如果其最新輸出與快取的輸出不同，依賴它的 crate 會未命中，並像未快取的建置一樣被快取。增量編譯不可重現，因此對於這些 `TUIST_CARGO_VERIFY_RECOMPILE` 僅比較中繼資料和相依性資訊。使用 `TUIST_DEBUG=1`時，每次檢查都會列印 `Tuist Cargo cache: verified` 行，且發現差異的檢查會被計入建置快取測量中的分歧。

## 檢查快取活動 {#inspect-cache-activity}

開啟 **Cargo 快取** 在您專案的儀表板中，以檢查命中率、記錄的傳輸量、延遲、輸送量和最近的建置。開啟建置的 **快取** 分頁，以查看個別任務決策和 CAS 輸出。

遺漏的測量不會計為零，快取命中也不一定代表遠端下載。請參閱 <.localized_link href="/guides/features/build-insights/rust#cache-measurements">Rust 快取測量</.localized_link> 以了解詳細資訊。

## 疑難排解 {#troubleshooting}

啟用偵錯輸出以檢查快取傳輸和報告失敗：

```sh
TUIST_DEBUG=1 tuist cargo build --release
```

偵錯輸出也會說明為何未儲存編譯或建置指令碼執行。如果沒有看到任何命中，請檢查是否有其他編譯器包裝器優先執行，以及編譯器、旗標和環境是否與填入快取的建置相符。對於遠端上傳，還需檢查驗證和帳戶的快取上傳政策。
