---
{
  "title": "Elixir 測試洞察",
  "titleTemplate": ":title · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 儀表板中追蹤你的 Elixir 專案測試，以監控測試效能。"
}
---
# Elixir 測試洞察 {#elixir-test-insights}

Tuist 的 Hex 套件會在每次測試執行後上傳你的 Elixir 專案測試結果，讓你直接在 Tuist 儀表板中了解測試效能與不穩定測試的情況。

> [!IMPORTANT]
> **必要條件**
>
> - 完成 <.localized_link href="/guides/get-started/elixir-project">Elixir 入門</.localized_link>

## 回報測試執行 {#report-your-test-runs}

共用設定會安裝測試整合。請繼續使用 `mix test`，並保持相同的參數、輸出與結束代碼：

```bash
mix test test/my_app_test.exs:12 --trace
```

Tuist 會在執行完成時進行回報；不需要額外的測試別名。

你可以在 Tuist 儀表板中存取測試洞察，並查看其隨時間的變化：

![Phoenix 應用程式的測試儀表板](/images/guides/features/elixir/tests-dashboard.png)

## 追蹤內容 {#what-is-tracked}

此套件會收集 ExUnit 的結果，包括：
- 個別測試的通過/失敗狀態與執行時間
- 每個測試所屬的模組與 `describe` 區塊
- 每次失敗的訊息與位置
- 跨執行的不穩定測試偵測
- 分支與提交，以及在持續整合環境中的提供者與執行
- 在持續整合環境中， [Git 歷史紀錄](#git-history) 的檢出

Doctest 會像其他測試一樣被回報。使用 `--cover` 時，執行的行覆蓋率也會被上傳：請參閱 <.localized_link href="/guides/features/test-code-coverage/elixir">Elixir 程式碼覆蓋率</.localized_link>.

> [!NOTE]
> 此套件透過新增一個 ExUnit 格式化程式來進行回報，該程式會與你已使用的格式化程式並列。如果你在命令列中傳遞 `--formatter`，Mix 會取代整個清單，導致執行不會被回報，且任務會發出警告。

### Git 歷史紀錄 {#git-history}

在持續整合環境中，此套件也會上傳檢出的提交歷史紀錄：提交 SHA、其父提交、提交日期，以及執行所在分支與拉取請求的基礎分支。不會上傳任何檔案內容、提交訊息或作者資訊。這能讓 Tuist 知道哪些提交已合併到你的預設分支，例如合併佇列所測試的提交。此套件會讀取檢出已有的歷史紀錄，當檢出沒有基礎分支時，會向遠端要求最新的提交 (`git ls-remote`)。在程式碼覆蓋率 (`--cover`) 之外，它不會擷取歷史紀錄。若有程式碼覆蓋率，會加深淺層檢出（不包含檔案內容），以找出拉取請求的分叉點，並在持續整合環境中取得 Tuist 已擁有的提交，確保提交永遠不會在沒有其父提交的情況下被上傳。

| 變數 | 效果 |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | 不讀取或上傳任何 Git 歷史紀錄。 |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | 僅讀取檢出內容，不聯絡遠端。 |
| `TUIST_GIT_BRANCH=<branch>` | 命名執行的分支，優先於 CI 提供者與檢出的分支。在 Tuist 無法識別且檢出提交而非分支的 CI 系統上設定此變數，否則其執行將沒有分支資訊。 |

## 疑難排解 {#troubleshooting}

回報絕不會改變測試結果：如果無法傳送報告，執行會如常結束，且不會印出任何內容。若要查看未傳送報告的原因，請設定 `TUIST_DEBUG=1`:

```bash
TUIST_DEBUG=1 mix test
```
