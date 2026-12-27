---
{
  "title": "安裝 Hex 套件",
  "titleTemplate": ":title · 指南 · Tuist",
  "description": "瞭解如何在 Elixir 專案中安裝與設定 Tuist 的 Hex 套件。"
}
---
# 安裝 Hex 套件 {#install-the-hex-package}

Tuist 提供 [Hex](https://hex.pm/packages/tuist_ex) 套件 `tuist_ex`，可與你的 Elixir 專案整合，啟用<.localized_link href="/guides/features/build-insights/elixir">建置洞察</.localized_link>與<.localized_link href="/guides/features/test-insights/elixir">測試洞察</.localized_link>等功能。本指南將帶你完成安裝與設定。

此套件需要 Elixir 1.18 或更新版本，且不需要 Tuist 命令列介面。

## 1. 建立專案 {#create-the-project}

透過 MCP 建立或重複使用專案：`list_accounts` 選取授權帳戶，`create_organization` 在需要時建立團隊帳戶，而 `create_project` 搭配 `account_handle`, `project_handle` 與 `build_system: "mix"` 即可建立專案。建立前請透過 `list_projects` 檢查，並使用 `get_project` 確認結果。請參閱<.localized_link href="/guides/get-started#account-and-project">帳戶與專案設定</.localized_link>以瞭解 MCP 驗證與權限。不需要 Tuist CLI，也可以使用儀表板作為替代方案。代稱 `account/project` 會將你的 Mix 專案連線至該專案。

## 2. 新增套件 {#add-the-package}

將 `tuist_ex` 新增至 `mix.exs` 的相依性中:

<!-- @snippet: ./_tuist-ex-dependency -->

接著擷取：

```bash
mix deps.get
```

`runtime: false` 可避免 Tuist 進入執行中的應用程式。請繼續參閱<.localized_link href="/guides/get-started/elixir-project#set-up-tuist">Elixir 入門</.localized_link>，共同設定快取、建置洞察與測試洞察。以下章節將說明驗證與設定詳細資訊。

## 3. 驗證團隊與持續整合 {#authenticate}

每位團隊成員請執行以下指令，以在其電腦上取得 Tuist 功能存取權：

```bash
mix tuist.login
```

若已提供授權的 `TUIST_TOKEN` 或支援的 OpenID Connect 身分，則無需登入指令：編譯與測試會自動驗證。Tuist MCP 連線不會將憑證提供給本機 Mix 工作。

它會印出簡短的登入代碼，並開啟瀏覽器讓你輸入，然後等待你授權。若要在沒有瀏覽器的情況下登入，請傳入你的憑證：

```bash
mix tuist.login --email person@example.com --password secret
```

使用自行託管或本機 Tuist 伺服器時，請在 `mix.exs` 中設定其基底 URL，或透過 `--url` 傳入:

```bash
mix tuist.login --url http://localhost:8080
```

請保持主機名稱拼寫一致。例如，為 `localhost` 儲存的登入資訊與為 `127.0.0.1` 儲存的登入資訊是分開的.

在 GitHub Actions 和 CircleCI 上，以及在設定了<.localized_link href="/guides/server/authentication#bitrise">信任政策</.localized_link>與 `TUIST_OIDC_ACCOUNT` 的 Bitrise 上，持續整合無需登入步驟。當任務首次傳送報告時，會將提供者的 OpenID Connect 權杖交換為 Tuist 權杖。在 GitHub Actions 和 CircleCI 上，請<.localized_link href="/guides/integrations/gitforge/github">將你的 GitHub 儲存庫連線至 Tuist 專案</.localized_link>，並在 GitHub Actions 中為作業授予 `id-token: write` 權限：

```yaml
jobs:
  test:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          elixir-version: '1.18'
          otp-version: '27'
      - run: mix deps.get
      - run: mix test
```

若使用其他 OpenID Connect 身分提供者（例如 Fly.io Machines），請在 **工作負載身分** 區段的 **設定 → 驗證** 頁面中設定工作負載身分信任政策，此政策可授予 CI 對該帳戶擁有之所有現有及未來專案的存取權。將 `TUIST_OIDC_ACCOUNT` 設定為擁有該專案的 Tuist 帳戶，並透過 `TUIST_OIDC_TOKEN` 提供具有政策受眾之新頒發的身分權杖。當沒有帳戶權杖或有效的已儲存登入資訊時，整合會自動交換此權杖；`mix tuist.login` 在 CI 之外也可接受此權杖。自動交換僅會在相同伺服器、帳戶及提供的身分權杖下重複使用未過期的工作階段。變更該身分會觸發新的交換，而空白的身分則會失敗，而不會重複使用先前的工作階段。Tuist 工作階段在沒有重新整理權杖的情況下持續一小時，因此對於執行時間較長的工作負載，請在工作階段過期前頒發新的身分權杖並再次執行 `mix tuist.login`。請參閱<.localized_link href="/guides/server/authentication#workload-identity-trust-policies">工作負載身分設定</.localized_link>與 <.localized_link href="/guides/server/authentication#flyio-machines">Fly.io 範例</.localized_link>.

來自 fork 的拉取請求不會取得 OpenID Connect 權杖，因此其執行不會被回報，且仍會照常通過或失敗。在其他提供者上，請將 `TUIST_TOKEN` 環境變數設定為帳戶權杖。請參閱<.localized_link href="/guides/server/authentication#continuous-integration">持續整合驗證指南</.localized_link>以建立權杖。

## 4. 繼續使用 `mix test` 與 `mix compile` {#aliases}

<.localized_link href="/guides/get-started/elixir-project#set-up-tuist">共用設定</.localized_link>會為你安裝編譯與測試別名。`mix test test/my_app_test.exs:12 --trace` 會以相同的輸出與結束代碼回報執行結果，而編譯整合會涵蓋由 `mix test` 或 `mix phx.server` 觸發的建置。若編譯發現沒有需要執行的工作，則不會被回報。

這些工作在你直接呼叫其名稱時也能運作。Mix 會在 `dev` 環境中啟動以該方式輸入的工作，因此工作必須在第二個處理程序中重新啟動以用於測試環境。將工作新增至慣用環境以略過此步驟：

```elixir
def cli do
  [preferred_envs: ["tuist.test": :test, "tuist.test.build": :test]]
end
```

## 設定參考 {#configuration-reference}

以下選項可在 `mix.exs` 的專案選項中的 `tuist` 下使用:

| 選項 | 類型 | 預設值 | 說明 |
| --- | --- | --- | --- |
| `project` | `String` | 無 (必要) | `account/project` 格式的專案識別碼。 |
| `url` | `String` | `"https://tuist.dev"` | Tuist 伺服器的基礎 URL。 |
| `cache` | `boolean` 或關鍵字清單 | 已停用 | 設定可啟用相依性快取。如需了解排除項目與額外輸入，請參閱<.localized_link href="/guides/features/cache/elixir">Elixir 快取</.localized_link>。 |
| `test_retries` | `integer` | `0` | 失敗測試的重試次數；請參閱<.localized_link href="/guides/features/test-insights/flaky-tests/elixir#test-retries">測試重試</.localized_link>. |
| `tags` | `String` 清單 | `[]` | 附加至每次建置的標籤；請參閱<.localized_link href="/guides/features/build-insights/elixir#custom-metadata">自訂中繼資料</.localized_link>. |
| `values` | 映射 | `%{}` | 附加至每次建置的鍵值資料。 |

環境變數優先於 `mix.exs`:

| 變數 | 說明 |
| --- | --- |
| `TUIST_PROJECT` | `account/project` 格式的專案識別碼。 |
| `TUIST_URL` | Tuist 伺服器的基礎 URL。 |
| `TUIST_TOKEN` | 用於驗證的權杖，替代儲存的登入憑證。 |
| `TUIST_OIDC_TOKEN` | 全新簽發的 OpenID Connect 身分權杖，用於交換 Tuist 權杖。在 GitHub Actions 中，其 audience 必須為 `tuist`；在其他提供者中，則必須符合帳戶的工作負載身分。由 `mix tuist.login` 使用，或在沒有帳戶權杖或有效的已儲存登入時作為備用方案。 |
| `TUIST_OIDC_ACCOUNT` | 擁有此專案的 Tuist 帳戶代稱。透過帳戶工作負載身分交換權杖時為必填。它用於在現有的工作負載身分中進行選擇，本身並不會授予存取權限。 |
| `TUIST_TEST_RETRIES` | 失敗測試的重試次數。 |
| `TUIST_TAGS` | 以逗號分隔的標籤，用於附加至建置。 |
| `TUIST_VALUES` | 以逗號分隔的 `key=value` 鍵值對，用於附加至建置。 |
| `TUIST_DEBUG` | 設為 `1` 以列印無法傳送報告的原因。 |

報告永遠不會變更 `mix test` 或 `mix compile` 的結束代碼。如果無法傳送報告，除非設定了 `TUIST_DEBUG=1`，否則該工作不會輸出任何訊息。

## 後續步驟 {#next-steps}

安裝並設定套件後，您可以使用：

- <.localized_link href="/guides/features/cache/elixir">相依性快取</.localized_link>，可在本機與 CI 建置中重複使用已編譯的相依性。
- <.localized_link href="/guides/features/build-insights/elixir">建置洞察</.localized_link>，可追蹤編譯時間、警告以及拖慢建置的因素。
- <.localized_link href="/guides/features/test-insights/elixir">測試洞察</.localized_link>，可追蹤每個測試的測試效能。
- <.localized_link href="/guides/features/test-insights/flaky-tests/elixir">不穩定測試</.localized_link>，可偵測並追蹤間歇性失敗的測試。
- <.localized_link href="/guides/features/test-sharding/elixir">測試分片</.localized_link>，可將測試分散至持續整合執行器。
