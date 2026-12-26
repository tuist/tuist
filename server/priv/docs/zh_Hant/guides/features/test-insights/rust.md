---
{
  "title": "Rust 測試洞察",
  "titleTemplate": ":title · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 儀表板中追蹤 Cargo 測試結果，包括 Rust doctest。"
}
---
# Rust 測試洞察 {#rust-test-insights}

Tuist 會回報 `cargo test` 的個別測試結果，包括單元測試、整合測試和 doctest。無需 Rust 相依性或額外的測試執行器。

> [!IMPORTANT]
> **需求**
>
> - 請遵循 <.localized_link href="/guides/get-started/rust-project">Rust 專案設定</.localized_link>.

## 回報測試執行 {#report-your-test-runs}

```sh
tuist cargo test --workspace
```

設定好 mise Cargo 封裝程式後，你可以繼續輸入 `cargo test`。Cargo 仍會編譯並執行測試，保留原本的引數、輸出和結束代碼。回報失敗不會改變測試結果。

你可以像往常一樣選取套件或篩選測試：

```sh
tuist cargo test -p store
tuist cargo test authentication
```

## Tuist 追蹤的內容 {#what-is-tracked}

- 已完成測試套件中通過、失敗和忽略的測試。
- 單元測試、整合測試和 doctest。
- 整個測試套件的執行時間，以及 Tuist 在獨立處理程序中執行測試時，每個測試的耗時。
- 可用的分支、提交、CI 和執行器中繼資料。

經過篩選的測試以及在失敗後未執行的測試，永遠不會被回報為通過。結果會顯示在 **測試** 儀表板中。

## 持續整合 {#continuous-integration}

Tuist 可識別 GitHub Actions、GitLab CI、Bitrise、CircleCI、Buildkite 和 Codemagic，並將每次執行連結至其 CI 作業。在任何其他 CI 系統上，當設定 `CI` 環境變數時，執行即視為 CI 執行。大多數 CI 系統會自動設定；若未自動設定（例如在 Fly.io Machines 上），請自行設定。不穩定測試偵測僅比較 CI 執行。

簽出提交而非分支的作業會讓 Git 沒有分支可命名，因此其執行沒有分支。在 Tuist 可識別的 CI 系統上，分支來自提供者。在其他情況下，請使用 `TUIST_GIT_BRANCH` 命名:

```sh
CI=true TUIST_GIT_BRANCH=main tuist cargo test --workspace
```

## 套件、模組和測試案例 {#test-hierarchy}

Tuist 會依 Cargo 套件和目標將結果分組。Rust 模組路徑會將目標內的個別測試分組：

| 儀表板標籤 | Rust 意義 | 範例 |
| --- | --- | --- |
| 模組 | Cargo 套件和目標 | `store::api` |
| 測試套件 | Rust 模組路徑 | `api::authentication` |
| 測試案例 | 個別測試 | `rejects_invalid_token` |

Doctest 使用獨立的模組，例如 `store::doctest/store`。其名稱包含原始碼位置，因此移動範例可能會改變其身分。

## Doctest 與執行時間 {#cargo-test}

Doctest 會與一般的測試命令一起執行，包括 `compile_fail`, 、`should_panic` 和 `no_run` 範例。若僅執行 doctest：

```sh
tuist cargo test --doc
```

Tuist 會記錄其在獨立處理程序中執行的每個測試的耗時，這適用於收集程式碼覆蓋率，或因隔離或選擇性測試而跳過部分測試的測試目標。在其他情況下，stable libtest 僅回報整個測試套件的執行時間，而不回報個別測試的耗時。無法取得的耗時資料會從個別案例的耗時歷史紀錄與耗時分析中排除，但測試結果仍會納入穩定性與執行次數的統計中。

## 回報限制 {#reporting-limits}

個別結果是從 Cargo/libtest 的預設輸出中收集。使用 `--no-run` 的命令, 、`--list`、靜音或 Cargo 詳細輸出、替代格式或未捕獲的測試輸出會正常執行，但不會進行個別測試回報。自訂測試框架、不完整的摘要、模糊的目標歸屬以及過大的報告不會被上傳。

如果工作區套件具有同名的整合目標，請使用 `-p <package>` 選取其中一個。回報支援精確的工作區套件名稱；相依性套件、版本限定選取器和萬用字元會正常執行但不會被回報。絕對 doctest 路徑會被省略，以確保簽出路徑不會出現在測試身分中。

Tuist 在收集結果時會串流輸出。這可能會影響自動顏色偵測。在 Cargo 結束後仍保持輸出管道開啟的背景處理程序，可能會導致報告被省略，但不會改變 Cargo 的結束狀態。

## 可靠性與選取 {#reliability-and-selection}

使用 <.localized_link href="/guides/features/test-insights/flaky-tests/rust">不穩定測試偵測與隔離</.localized_link> 來調查不穩定測試，並將其靜音或跳過。<.localized_link href="/guides/features/test-sharding/rust">測試分片</.localized_link> 會將整個 Cargo 目標分散至 CI 工作節點。開啟 <.localized_link href="/guides/features/test-code-coverage/rust">程式碼涵蓋率</.localized_link> 以追蹤測試執行的行涵蓋率。基於涵蓋率的測試選取與單次建置分散不適用於純 Cargo 測試執行。

## 疑難排解 {#troubleshooting}

如果測試執行未出現在儀表板中，請啟用偵錯輸出以查看其報告未傳送的原因：

```sh
TUIST_DEBUG=1 tuist cargo test --workspace
```
