---
{
  "title": "安裝 Hex 套件",
  "titleTemplate": ":title · 指南 · Tuist",
  "description": "了解如何喺你嘅 Elixir 專案入面安裝同設定 Tuist 嘅 Hex 套件。"
}
---
# 安裝 Hex 套件 {#install-the-hex-package}

Tuist 提供咗一個 [Hex](https://hex.pm/packages/tuist_ex) 套件 `tuist_ex`，可以整合入你嘅 Elixir 專案，啟用 <.localized_link href="/guides/features/build-insights/elixir">建構洞察</.localized_link> 同 <.localized_link href="/guides/features/test-insights/elixir">測試洞察</.localized_link> 等功能。呢個指南會帶你逐步安裝同設定佢。

呢個套件需要 Elixir 1.18 或之後嘅版本。佢唔需要 Tuist 命令列介面。

## 1. 建立專案 {#create-the-project}

透過 MCP 建立或重用專案：`list_accounts` 會選擇已授權嘅帳戶，`create_organization` 會喺需要時建立團隊帳戶，而 `create_project` 配合 `account_handle`, `project_handle` 同 `build_system: "mix"` 就會建立專案。建立前請檢查 `list_projects`，並用 `get_project` 確認結果。跟住 <.localized_link href="/guides/get-started#account-and-project">帳戶同專案設定</.localized_link> 嘅指示進行 MCP 驗證同權限設定。唔需要 Tuist CLI。Dashboard 係另一個選擇。Handle `account/project` 會將你嘅 Mix 專案連接去嗰度。

## 2. 加入套件 {#add-the-package}

將 `tuist_ex` 加入你 `mix.exs` 嘅依賴入面:

<!-- @snippet: ./_tuist-ex-dependency -->

然後抓取佢：

```bash
mix deps.get
```

`runtime: false` 可以令 Tuist 唔會加入你嘅運行中應用程式。繼續睇 <.localized_link href="/guides/get-started/elixir-project#set-up-tuist">Elixir 入門</.localized_link> 嚟一齊設定快取、建構洞察同測試洞察。下面嘅章節會涵蓋驗證同設定嘅詳細資料。

## 3. 為你嘅團隊同持續整合進行驗證 {#authenticate}

每個隊友都要運行以下指令，先可以喺佢哋部機度使用 Tuist 功能：

```bash
mix tuist.login
```

如果已經提供咗授權嘅 `TUIST_TOKEN` 或者支援嘅 OpenID Connect 身份，就唔需要登入指令：compile 同 test 會自動驗證。Tuist MCP 連線唔會為本機 Mix 任務提供憑證。

佢會印出一個短登入碼，打開瀏覽器等你輸入，然後等你授權。如果唔想用瀏覽器登入，可以傳入你嘅憑證：

```bash
mix tuist.login --email person@example.com --password secret
```

當你使用自託管或本機 Tuist 伺服器時，喺 `mix.exs` 設定佢嘅 base URL，或者用 `--url` 傳入:

```bash
mix tuist.login --url http://localhost:8080
```

保持 hostname 拼寫一致。例如，儲存喺 `localhost` 嘅登入同儲存喺 `127.0.0.1` 嘅登入係分開嘅.

喺 GitHub Actions 同 CircleCI，以及設定咗<.localized_link href="/guides/server/authentication#bitrise">信任政策</.localized_link>同 `TUIST_OIDC_ACCOUNT` 嘅 Bitrise 上，持續整合唔需要登入步驟。當任務第一次發送報告時，會用供應商嘅 OpenID Connect token 換取 Tuist token。喺 GitHub Actions 同 CircleCI，請將你嘅<.localized_link href="/guides/integrations/gitforge/github">GitHub 儲存庫</.localized_link>連接到你嘅 Tuist 專案；而喺 GitHub Actions，請賦予 job `id-token: write` 權限：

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

對於任何其他 OpenID Connect 身份提供者，例如 Fly.io Machines，請喺 **Workload identities** 你帳戶 **設定 → 驗證** 頁面度設定 workload identity trust policy，呢個政策會授與 CI 存取該帳戶擁有嘅所有現有同未來專案嘅權限。將 `TUIST_OIDC_ACCOUNT` 設定為擁有該專案嘅 Tuist 帳戶，並透過 `TUIST_OIDC_TOKEN` 提供一個新簽發嘅身份 token，audience 要符合政策。當冇帳戶 token 或有效嘅已儲存登入時，整合會自動交換佢；`mix tuist.login` 喺 CI 之外亦接受佢。自動交換只會為同一伺服器、帳戶同提供嘅身份 token 重用未過期嘅 session。更改該身份會觸發新交換，而空白嘅提供身份會失敗而唔會重用之前嘅 session。Tuist session 喺冇 refresh token 嘅情況下持續一個鐘，所以對於運行時間較長嘅工作負載，請喺 session 過期前簽發新嘅身份 token 並再次運行 `mix tuist.login`。跟住 <.localized_link href="/guides/server/authentication#workload-identity-trust-policies">workload identity 設定</.localized_link> 同 <.localized_link href="/guides/server/authentication#flyio-machines">Fly.io 範例</.localized_link> 嘅指示做.

嚟自 fork 嘅 Pull request 唔會取得 OpenID Connect token，所以佢哋嘅運行唔會被報告，並且會如常通過或失敗。喺其他提供者度，將 `TUIST_TOKEN` 環境變數設定為帳戶 token。跟住 <.localized_link href="/guides/server/authentication#continuous-integration">持續整合驗證指南</.localized_link> 嚟建立一個。

## 4. 繼續使用 `mix test` 同 `mix compile` {#aliases}

<.localized_link href="/guides/get-started/elixir-project#set-up-tuist">共用設定</.localized_link> 會為你安裝 compile 同 test aliases。`mix test test/my_app_test.exs:12 --trace` 會以相同嘅輸出同 exit code 報告運行，而 compile 整合會涵蓋由 `mix test` 或 `mix phx.server` 觸發嘅建構。如果 compile 搵唔到嘢做，就唔會被報告。

當你直接呼叫任務名稱時，呢啲任務都一樣運作。Mix 會喺 `dev` 環境度啟動以呢種方式輸入嘅任務，所以任務要喺第二個 process 度為 test 環境重新開始。將任務加入偏好嘅環境以跳過呢個步驟：

```elixir
def cli do
  [preferred_envs: ["tuist.test": :test, "tuist.test.build": :test]]
end
```

## 設定參考 {#configuration-reference}

以下選項可以喺 `mix.exs` 嘅專案選項中嘅 `tuist` 下使用:

| 選項 | 類型 | 預設值 | 描述 |
| --- | --- | --- | --- |
| `project` | `String` | 無 (必填) | `account/project` 格式嘅專案識別碼。 |
| `url` | `String` | `"https://tuist.dev"` | Tuist 伺服器嘅基礎 URL。 |
| `cache` | `boolean` 或 keyword list | 停用 | 設定可啟用依賴項快取。請參閱 <.localized_link href="/guides/features/cache/elixir">Elixir 快取</.localized_link> 了解排除項目及額外輸入。 |
| `test_retries` | `integer` | `0` | 失敗測試嘅重試次數；請參閱 <.localized_link href="/guides/features/test-insights/flaky-tests/elixir#test-retries">測試重試</.localized_link>. |
| `tags` | `String` 列表 | `[]` | 附加到每次建構嘅標籤；請參閱 <.localized_link href="/guides/features/build-insights/elixir#custom-metadata">自訂元數據</.localized_link>. |
| `values` | map | `%{}` | 附加到每次建構嘅鍵值對資料。 |

環境變數優先於 `mix.exs`:

| 變數 | 描述 |
| --- | --- |
| `TUIST_PROJECT` | `account/project` 格式嘅專案識別碼。 |
| `TUIST_URL` | Tuist 伺服器嘅基礎 URL。 |
| `TUIST_TOKEN` | 用於驗證嘅 token，代替已儲存嘅登入資訊。 |
| `TUIST_OIDC_TOKEN` | 全新生成嘅 OpenID Connect 身份 token，用於換取 Tuist token。對於 GitHub Actions，其 audience 必須係 `tuist`；對於其他供應商，則必須符合帳戶嘅 workload identity。由 `mix tuist.login` 使用，或者喺冇帳戶 token 或有效嘅已儲存登入時作為後備方案。 |
| `TUIST_OIDC_ACCOUNT` | 擁有該專案嘅 Tuist 帳戶 handle。透過帳戶工作負載身份交換 token 時為必填。佢會喺現有工作負載身份中進行選擇，但本身並唔會授予存取權限。 |
| `TUIST_TEST_RETRIES` | 失敗測試嘅重試次數。 |
| `TUIST_TAGS` | 以逗號分隔並附加到建構嘅標籤。 |
| `TUIST_VALUES` | 以逗號分隔並附加到建構嘅 `key=value` 鍵值對。 |
| `TUIST_DEBUG` | 設為 `1` 以列印無法傳送報告嘅原因。 |

報告永遠唔會改變 `mix test` 或 `mix compile` 嘅 exit code。如果無法傳送報告，任務唔會顯示任何訊息，除非設定咗 `TUIST_DEBUG=1`。

## 後續步驟 {#next-steps}

安裝並設定套件後，你可以使用：

- <.localized_link href="/guides/features/cache/elixir">依賴項快取</.localized_link>，喺本機同跨 CI 建構中重用已編譯嘅依賴項。
- <.localized_link href="/guides/features/build-insights/elixir">建構洞察</.localized_link>，追蹤編譯時間、警告以及拖慢建構嘅因素。
- <.localized_link href="/guides/features/test-insights/elixir">測試洞察</.localized_link>，追蹤每個測試嘅測試效能。
- <.localized_link href="/guides/features/test-insights/flaky-tests/elixir">不穩定測試</.localized_link>，偵測並追蹤間歇性失敗嘅測試。
- <.localized_link href="/guides/features/test-sharding/elixir">測試分片</.localized_link>，將測試分配到持續整合 runner 上執行。
