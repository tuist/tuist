---
{
  "title": "Elixir 不穩定測試",
  "titleTemplate": ":title · 不穩定測試 · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "偵測並管理使用 Mix 建置的 Elixir 專案中的不穩定測試。"
}
---
# Elixir 不穩定測試 {#elixir-flaky-tests}

> [!IMPORTANT]
> **前提條件**
>
> - 完成<.localized_link href="/guides/get-started/elixir-project">共用 Elixir 設定</.localized_link>以回報你的測試執行

<!-- @snippet: ./_intro -->

![Phoenix 應用程式的不穩定測試](/images/guides/features/elixir/flaky-tests.png)

## 不穩定偵測的運作方式 {#how-it-works}

Tuist 透過兩種方式偵測不穩定測試：

### 測試重試 {#test-retries}

ExUnit 每個測試只執行一次，因此間歇性失敗的測試與損壞的測試看起來一模一樣。啟用重試後，Hex 套件會重新執行失敗的測試，最多達你設定的次數。在重試時通過的測試會被回報為不穩定，如果所有失敗的測試最終都通過，則該次執行視為成功。

預設情況下重試為關閉狀態。在 `mix.exs` 中現有的 Tuist 選項加入 `test_retries` 即可啟用：

```elixir
tuist: [project: "account/project", cache: true, test_retries: 2]
```

或是針對單次執行，使用旗標或環境變數：

```bash
mix test --retries 2
TUIST_TEST_RETRIES=2 mix test
```

旗標的優先級高於環境變數，而環境變數的優先級高於 `mix.exs`.

只有失敗的測試會重新執行，方式與 `mix test --failed` 相同，儀表板會顯示測試的每次嘗試及其耗時。因 `--max-failures` 而提早被 ExUnit 停止的執行不會重試。失敗測試全部超時的執行也不會重試，因為每次重試都會再次等待所有超時。使用 `--warnings-as-errors` 時也會跳過重試，因為 `mix test` 將不再強制執行此行為；在 umbrella 專案的根目錄下也會跳過；請在其中一個應用程式內部執行測試以進行重試。

![不穩定的 ExUnit 測試及其歷史記錄](/images/guides/features/elixir/flaky-test-case.png)

### 跨執行偵測 {#cross-run-detection}

即使沒有測試重試，Tuist 也能透過比較同一提交的不同 CI 執行結果來偵測不穩定測試。如果某個測試在一次 CI 執行中通過，但在同一提交和 scheme 標籤（`--scheme`）的另一次執行中失敗，則失敗的執行會被標記為不穩定。

這對於捕捉那些失敗不夠一致而無法被重試捕捉，但仍會導致 CI 間歇性失敗的不穩定測試特別有用。

<!-- @snippet: ./_managing -->

## 隔離不穩定測試 {#quarantining}

隔離可防止不穩定測試在你修復期間阻擋 CI。在儀表板的測試頁面中，將其狀態變更為 **靜默** 或 **跳過**, 或在以下位置設定自動化： **自動化** 當測試變得不穩定時將其靜默或跳過，並在恢復後重新啟用。在執行測試之前，`mix test` 會讀取專案中所有被隔離的測試並套用它們：

- **靜默**: 測試會執行並仍然回報其失敗，但如果唯一的失敗都是靜默測試，則該次執行視為通過。重試仍會重新執行失敗的靜默測試，因此不穩定的測試可能會通過並被回報為不穩定。
- **跳過**: 測試不會執行。`mix test` 會在執行開始前列出跳過的測試。

```text
Tuist: skipping 1 quarantined test:
  MyApp.CheckoutTest: create_order/2 times out
Tuist: 1 muted test run, and their failures do not fail the run.
```

當任何非靜默的測試失敗，或 ExUnit 因 `--max-failures` 而提早停止時，執行會照常失敗.

> [!WARNING]
> **限制**
>
> - 只有最新版本的 Hex 套件會套用隔離。較舊的版本會像其他測試一樣執行靜默和跳過的測試，因此靜默測試的失敗仍會導致執行失敗。在依賴此功能前，請先更新 `tuist_ex`。
> - 使用 `--warnings-as-errors` 時，或在 umbrella 專案的根目錄下，不會套用靜默測試。它們的失敗會導致執行失敗。請改為在 umbrella 的每個應用程式內部執行測試。
> - 跳過是根據 describe 區塊和名稱來匹配測試，而不是模組。另一個模組中具有相同 describe 區塊和名稱的測試也會被跳過。請參閱 [跳過如何選取測試](#how-skipping-selects-tests).
> - 當你使用 `--only` 選取跳過的測試時，它仍會執行, `--include`、`path:line`，或者當它不是用 `test` 宣告時，例如 StreamData 的 `property`.
> - 如果 `mix test` 無法讀取被隔離的測試，它會執行所有測試並計算所有失敗。
> - 讀取隔離測試需要憑證，即使是公開專案也是如此。若執行時沒有 `TUIST_TOKEN`、`mix tuist.login` 工作階段或持續整合身分權杖，則不會套用任何隔離。這包括來自 fork 的拉取請求，它們通常在不包含機密的情況下執行。
> - 使用 `--cover` 時，跳過的測試會被視為已移除：僅由該測試涵蓋的程式碼行會被回報為未涵蓋。
>
> `mix test` 會在摘要後列出因跳過而意外遺漏的測試，以及實際執行的已跳過測試。

### 跳過如何選取測試 {#how-skipping-selects-tests}

跳過的測試會透過 ExUnit 針對其完整名稱進行篩選來排除，例如 `--exclude "test:test create_order/2 times out"`。ExUnit 篩選器無法同時比對模組，因此：

- 另一個模組中具有相同 describe 區塊和名稱的測試也會被排除。`mix test` 會在執行後列出這些測試。
- 你使用 `--only` 選取的測試, `--include` 或 `path:line` 即使在跳過時也會執行，因為 ExUnit 會在排除篩選器之後套用包含篩選器。未使用 `test` 宣告的測試也是如此，例如 StreamData 的 `property`. `mix test` 會在執行後列出這些測試。

### 重新執行隔離測試 {#running-quarantined-tests-again}

傳入 `--no-quarantine` 以執行所有測試並計算所有失敗，例如用來檢查修正：

```bash
mix test --no-quarantine
```

將測試恢復為 **已啟用** 在其頁面上，以便將其納入後續執行。跳過的測試在重新執行前不會產生新結果。

如果 `mix test` 無法讀取隔離測試，它會印出警告並執行所有測試而不包含它們。在沒有憑證或未設定專案的情況下，它會直接執行所有測試而不顯示警告。

Hex 套件目前尚未對新測試進行壓力測試。

<!-- @snippet: ./_slack -->

## 查詢不穩定狀態 {#querying}

資料可透過 HTTP 取得。請參閱 [測試案例端點](https://tuist.dev/api/docs#tag/test-cases) API 參考文件中的完整路由、篩選器和回應欄位清單。若要將測試案例標記或取消標記為不穩定，請傳送包含 `is_flaky` 的 `PATCH /api/projects/{account_handle}/{project_handle}/tests/test-cases/{test_case_id}` 請求，或使用 `update_test_case` Model Context Protocol 工具。
