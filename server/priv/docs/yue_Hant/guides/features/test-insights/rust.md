---
{
  "title": "Rust 測試洞察",
  "titleTemplate": ":title · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist 儀表板追蹤 Cargo 測試結果，包括 Rust 文件測試。"
}
---
# Rust 測試洞察 {#rust-test-insights}

Tuist 會匯報 `cargo test` 嘅個別測試結果，包括單元測試、整合測試同文件測試。唔需要額外嘅 Rust 依賴或測試執行器。

> [重要]
> **要求**
>
> - 請按照 <.localized_link href="/guides/get-started/rust-project">Rust 專案設定</.localized_link>.

## 匯報你嘅測試執行 {#report-your-test-runs}

```sh
tuist cargo test --workspace
```

設定好 mise Cargo wrapper 之後，你可以繼續輸入 `cargo test`。Cargo 依然會編譯同執行你嘅測試，使用返平時嘅參數、輸出同結束代碼。匯報失敗唔會改變你嘅測試結果。

你可以好似平時咁選擇套件或篩選測試：

```sh
tuist cargo test -p store
tuist cargo test authentication
```

## Tuist 追蹤嘅內容 {#what-is-tracked}

- 已完成測試套件中通過、失敗同被忽略嘅測試。
- 單元測試、整合測試同文件測試。
- 整個測試套件嘅時間，以及 Tuist 喺獨立進程執行測試時每個測試嘅時間
- 可用嘅分支、提交、CI 同 runner 元數據。

被篩選嘅測試同失敗後未有執行嘅測試，永遠唔會被匯報為通過。結果會顯示喺 **測試** 儀表板入面。

## 持續整合 {#continuous-integration}

Tuist 識別到 GitHub Actions、GitLab CI、Bitrise、CircleCI、Buildkite 同 Codemagic，並會將每次執行連結到對應嘅 CI 作業。喺其他 CI 系統中，當設定咗 `CI` 環境變數時，執行就會被視為 CI 執行。大部分 CI 系統都會設定呢個變數；如果冇設定，例如喺 Fly.io Machines，你需要自行設定。不穩定測試偵測只會比較 CI 執行。

如果作業 checkout 嘅係提交而唔係分支，Git 就冇分支名稱，因此佢嘅執行會冇分支。喺 Tuist 識別到嘅 CI 系統中，分支會由提供者提供。喺其他情況下，請使用 `TUIST_GIT_BRANCH` 嚟命名。:

```sh
CI=true TUIST_GIT_BRANCH=main tuist cargo test --workspace
```

## 套件、模組同測試案例 {#test-hierarchy}

Tuist 會按 Cargo 套件同 target 將結果分組。Rust 模組路徑會將 target 入面嘅個別測試分組：

| 儀表板標籤 | Rust 含義 | 例子 |
| --- | --- | --- |
| 模組 | Cargo 套件同 target | `store::api` |
| 測試套件 | Rust 模組路徑 | `api::authentication` |
| 測試案例 | 個別測試 | `rejects_invalid_token` |

文件測試會使用獨立嘅模組，例如 `store::doctest/store`。佢哋嘅名稱包含原始碼位置，所以移動例子可能會改變佢嘅身份。

## 文件測試同執行時間 {#cargo-test}

文件測試會連同你平時嘅測試指令一齊執行，包括 `compile_fail`, `should_panic` 同 `no_run` 例子。如果只想執行文件測試：

```sh
tuist cargo test --doc
```

Tuist 會為每個喺獨立進程中執行嘅測試計時，呢種情況適用於收集程式碼覆蓋率，或因隔離或選擇性測試而跳過測試嘅測試目標。至於其他地方，穩定版 libtest 只會回報整個測試套件嘅時間，而唔會回報個別測試嘅時間。無法取得嘅計時資料會從個別測試案例嘅時間歷史同時間分析中排除，但測試結果仍會計入穩定性同執行次數。

## 匯報限制 {#reporting-limits}

個別結果會從 Cargo/libtest 嘅預設輸出收集。使用 `--no-run` 嘅指令, `--list`、靜音或 Cargo-verbose 輸出、其他格式或未捕捉嘅測試輸出都會正常執行，但唔會進行個別測試匯報。自訂 harness、不完整嘅摘要、模糊嘅 target 歸屬同過大嘅報告都唔會上傳。

如果 workspace 套件有同名嘅整合 target，請用 `-p <package>` 選擇其中一個。匯報支援準確嘅 workspace 套件名稱；依賴套件、帶版本限定嘅選擇器同 glob 會正常執行但唔會被匯報。絕對文件測試路徑會被省略，以避免 checkout 路徑混入測試身份入面。

Tuist 會喺收集結果時串流輸出。呢個可能會影響自動顏色偵測。Cargo 結束後，若背景程序繼續保持輸出管道開啟，可能會導致報告被省略，但不會改變 Cargo 的退出狀態。

## 可靠性與選擇 {#reliability-and-selection}

使用 <.localized_link href="/guides/features/test-insights/flaky-tests/rust">不穩定測試偵測與隔離</.localized_link> 調查不穩定測試，並將其靜音或跳過。<.localized_link href="/guides/features/test-sharding/rust">測試分片</.localized_link> 會將整個 Cargo target 分配至 CI worker。開啟 <.localized_link href="/guides/features/test-code-coverage/rust">程式碼覆蓋率</.localized_link> 以追蹤測試執行的行覆蓋率。基於覆蓋率的測試選擇與單次構建分佈，不適用於純 Cargo 測試執行。

## 疑難排解 {#troubleshooting}

如果測試執行未顯示於儀表板，請啟用偵錯輸出以查看為何未發送其報告：

```sh
TUIST_DEBUG=1 tuist cargo test --workspace
```
