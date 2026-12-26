---
{
  "title": "Elixir 不穩定測試",
  "titleTemplate": ":title · 不穩定測試 · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "偵測並管理使用 Mix 建構嘅 Elixir 專案中嘅不穩定測試。"
}
---
# Elixir 不穩定測試 {#elixir-flaky-tests}

> [!IMPORTANT]
> **要求**
>
> - 完成<.localized_link href="/guides/get-started/elixir-project">共用 Elixir 設定</.localized_link>以報告你嘅測試執行

<!-- @snippet: ./_intro -->

![Phoenix 應用程式嘅不穩定測試](/images/guides/features/elixir/flaky-tests.png)

## 不穩定偵測嘅運作方式 {#how-it-works}

Tuist 透過兩種方式偵測不穩定測試：

### 測試重試 {#test-retries}

ExUnit 只會執行每個測試一次，因此間歇性失敗嘅測試睇落同完全壞咗嘅測試一樣。啟用重試後，Hex 套件會重新執行失敗嘅測試，最多達你設定嘅次數。如果測試喺重試時通過，就會被報告為不穩定，而且只要所有失敗嘅測試最終都通過，整個執行就會成功。

重試預設為關閉。喺 `mix.exs` 嘅現有 Tuist 選項中加入 `test_retries` 以啟用它：

```elixir
tuist: [project: "account/project", cache: true, test_retries: 2]
```

或者喺單次執行時，使用旗標或環境變數：

```bash
mix test --retries 2
TUIST_TEST_RETRIES=2 mix test
```

旗標優先於環境變數，而環境變數優先於 `mix.exs`.

只有失敗嘅測試會重新執行，方式同 `mix test --failed` 一樣，儀表板會顯示測試嘅每次嘗試及所需時間。如果 ExUnit 因為 `--max-failures` 而提早停止執行，就不會重試。如果失敗嘅測試全部逾時，亦不會重試，因為每次重試都會再次等待每個逾時。使用 `--warnings-as-errors` 時亦會跳過重試，因為 `mix test` 唔再強制執行，而且喺 umbrella 專案嘅根目錄執行時亦會跳過；請喺其中一個應用程式內部執行測試以進行重試。

![不穩定嘅 ExUnit 測試及其歷史記錄](/images/guides/features/elixir/flaky-test-case.png)

### 跨執行偵測 {#cross-run-detection}

即使冇測試重試，Tuist 都可以透過比較同一 commit 唔同 CI 執行嘅結果嚟偵測不穩定測試。如果一個測試喺某次 CI 執行中通過，但喺同一 commit 同 scheme 標籤（`--scheme`）嘅另一次執行中失敗，失敗嘅執行就會被標記為不穩定。

呢個功能特別有用於捕捉嗰啲失敗得唔夠一致而未被重試捕捉到，但仍然會導致間歇性 CI 失敗嘅不穩定測試。

<!-- @snippet: ./_managing -->

## 隔離不穩定測試 {#quarantining}

隔離可以防止不穩定測試喺你修復佢時阻擋 CI。喺儀表板嘅測試頁面中，將佢嘅狀態更改為 **靜音** 或 **跳過**, ，或者喺 **自動化** 下設定自動化，當測試變得不穩定時將其靜音或跳過，並在恢復後重新啟用。喺執行測試之前，`mix test` 會讀取專案中每個隔離嘅測試並套用佢哋：

- **靜音**: ：測試會執行並仍然報告其失敗，但如果唯一嘅失敗都係靜音測試，執行就會通過。重試仍然會重新執行失敗嘅靜音測試，所以不穩定嘅測試可以通過並被報告為不穩定。
- **跳過**: ：測試唔會執行。`mix test` 會喺執行開始前列出跳過嘅測試。

```text
Tuist: skipping 1 quarantined test:
  MyApp.CheckoutTest: create_order/2 times out
Tuist: 1 muted test run, and their failures do not fail the run.
```

當任何非靜音嘅測試失敗，或者 ExUnit 因為 `--max-failures` 而提早停止時，執行會如常失敗.

> [!WARNING]
> **限制**
>
> - 只有較新版本嘅 Hex 套件會套用隔離。較舊版本會將靜音同跳過嘅測試當作普通測試執行，因此靜音測試嘅失敗仍然會導致執行失敗。喺依賴此功能之前，請更新 `tuist_ex`。
> - 靜音測試唔會喺使用 `--warnings-as-errors` 時套用，亦唔會喺 umbrella 專案嘅根目錄套用。佢哋嘅失敗會導致執行失敗。請改為喺 umbrella 嘅每個應用程式內部執行測試。
> - 跳過係透過 describe 區塊同名稱嚟配對測試，而唔係模組。另一個模組中具有相同 describe 區塊同名稱嘅測試亦會被跳過。請參閱 [跳過如何選擇測試](#how-skipping-selects-tests).
> - 當你使用 `--only` 選擇跳過嘅測試時，佢仍然會執行, 、`--include`、`path:line`，或者當佢唔係用 `test` 宣告時，例如 StreamData `property`.
> - 如果 `mix test` 無法讀取隔離嘅測試，佢會執行每個測試並計算每次失敗。
> - 讀取隔離測試需要憑證，即使係公開專案都一樣。如果執行時冇 `TUIST_TOKEN`、`mix tuist.login` 工作階段或持續整合身分權杖，就唔會套用隔離。呢個情況包括來自 fork 嘅 pull request，因為佢哋通常喺冇 secret 嘅情況下執行。
> - 使用 `--cover` 時，跳過嘅測試會被視為已移除：只有該測試覆蓋嘅程式碼行會被報告為未覆蓋。
>
> `mix test` 會喺摘要之後，列出因跳過而意外遺漏嘅測試，以及即使被標記跳過但仍然執行咗嘅測試。

### 跳過功能如何篩選測試 {#how-skipping-selects-tests}

跳過嘅測試會透過 ExUnit 針對其完整名稱嘅篩選條件被排除，例如 `--exclude "test:test create_order/2 times out"`。由於 ExUnit 篩選條件無法同時比對模組，因此：

- 另一個模組中具有相同 describe 區塊同名稱嘅測試都會被排除。`mix test` 會喺執行完成後列出呢啲測試。
- 你使用 `--only` 選取嘅測試, `--include` 或 `path:line` 即使被跳過都會執行，因為 ExUnit 會喺排除篩選條件之後套用包含篩選條件。唔係用 `test` 宣告嘅測試都一樣，例如 StreamData `property`. `mix test` 會喺執行完成後列出呢啲測試。

### 重新執行隔離測試 {#running-quarantined-tests-again}

傳入 `--no-quarantine` 以執行所有測試並計算所有失敗，例如用嚟檢查修復情況：

```bash
mix test --no-quarantine
```

將測試恢復為 **已啟用** 喺其頁面上，以便喺後續執行中包含佢。跳過嘅測試喺重新執行前唔會產生新結果。

如果 `mix test` 無法讀取隔離測試，佢會顯示警告並執行所有測試而唔包含佢哋。如果冇憑證或未設定專案，佢會直接執行所有測試而唔會顯示警告。

Hex 套件暫時仲未對新測試進行壓力測試。

<!-- @snippet: ./_slack -->

## 查詢不穩定狀態 {#querying}

資料可透過 HTTP 取得。請參閱 [測試案例端點](https://tuist.dev/api/docs#tag/test-cases) API 參考文件中嘅路由、篩選條件同回應欄位完整列表。要將測試案例標記或取消標記為不穩定，請傳送 `PATCH /api/projects/{account_handle}/{project_handle}/tests/test-cases/{test_case_id}` 並附上 `is_flaky`，或者使用 `update_test_case` Model Context Protocol 工具。
