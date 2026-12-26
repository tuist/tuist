---
{
  "title": "Elixir 專案",
  "titleTemplate": ":title · 入門 · 指南 · Tuist",
  "description": "只需設定一次 Tuist，即可為 Elixir 依賴項提供快取、建構與測試洞察、不穩定測試偵測，以及可選嘅測試分片功能。"
}
---
# Elixir 專案 {#elixir-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/elixir-project
```

:::

只需設定一次 Tuist，之後繼續使用 `mix compile` 同 `mix test`。`tuist_ex` Hex 套件會快取支援嘅依賴項，並將建構同測試執行結果報告到你嘅 dashboard。

## 先決條件

- 使用 Mix 建構嘅 Elixir 專案，並基於 Elixir 1.18 或更新版本。
- Tuist 帳戶。

## 設定 Tuist {#set-up-tuist}

以用戶身份連接 `https://tuist.dev/mcp` 嘅 <.localized_link href="/guides/features/agentic-coding/mcp#configuration">Tuist MCP endpoint</.localized_link>。呼叫 `list_accounts` 並選擇具有 `can_create_projects: true` 權限嘅目標帳戶；如果需要新嘅團隊帳戶，請使用 agreed `handle` 呼叫 `create_organization`。呼叫 `list_projects` 以重用現有專案，或者使用 `account_handle` 呼叫 `create_project`, `project_handle` 同 `build_system: "mix"`，然後用 `get_project` 確認。建立帳戶/專案同 Mix 整合都唔需要 Tuist CLI。Dashboard 仍然係一個替代方案。

MCP 設定需要用戶驗證同建立專案嘅權限；唯讀嘅 workspace identity 或 build/CI token 並唔足夠。<.localized_link href="/guides/get-started#account-and-project">帳戶設定步驟</.localized_link>解釋咗用戶同意、無頭驗證同 workspace 信任。MCP 登入唔會為 Mix 進行驗證：請如下文所述，單獨提供授權嘅 workload identity 或 scoped `TUIST_TOKEN`。

將套件加入 `mix.exs` 嘅依賴項中:

<!-- @snippet: ../_tuist-ex-dependency -->

抓取並設定你嘅專案：

```bash
mix deps.get
mix tuist.setup --project account/project
```

設定會使用你嘅 project handle 更新 `mix.exs`、啟用依賴項快取，並安裝 compile 同 test aliases。佢會保留其他設定同標準測試準備（例如 Phoenix 嘅資料庫設定）。如果無法安全整合自訂 alias，佢會停止並唔會更改檔案。

提交更新後嘅 `mix.exs`，確保你嘅團隊同 CI 使用相同嘅設定。唔需要複製任何腳本或評估程式碼。如果提供咗授權嘅 `TUIST_TOKEN` 或支援嘅 OpenID Connect identity，可以跳過登入；compile 同 test 會自動驗證。如果喺互動使用中冇提供憑證，請執行 `mix tuist.login`，預設會開啟瀏覽器。請參閱<.localized_link href="/guides/install-hex-package#authenticate">驗證</.localized_link>了解電郵/密碼登入同 CI 憑證。

而家執行你平時用嘅指令：

```bash
mix compile
mix test
```

建構會出現喺 **Builds**, 測試執行會出現喺 **測試**, 依賴項快取活動會出現喺 **Mix cache**. 呢個係三者共用嘅設定。不穩定測試偵測會使用已報告嘅執行；重試同 CI 分片係可選嘅。

### 透過 MCP 驗證 {#verify}

使用 `account_handle` 同 `project_handle` 呼叫 `list_mix_builds`，然後使用返回嘅 `build_id` 呼叫 `get_mix_build`。為同一個帳戶/專案呼叫 `list_test_runs`，並為返回嘅 `test_run_id` 呼叫 `get_test_run`。將新嘅 ID、時間戳、commit 同 Mix 環境與此次執行配對。報告可能需要時間先可以讀取；請喺有限嘅等待時間內重試讀取，而唔係重新提交建構。無操作嘅 compile 可能唔會產生報告。

報告機制係 fail-open：成功嘅 `mix test` 證明測試已通過，而唔係 Tuist 接受咗佢哋嘅報告。如果缺少報告，請使用 `TUIST_DEBUG=1` 並檢查所選專案同建構憑證，而唔好印出機密。確認刻意失敗嘅一次性測試被報告為失敗，然後還原佢並驗證更新嘅成功執行。過期或被拒絕嘅憑證需要更新或適當嘅權限，而唔係退回到瀏覽器自動化。

建構詳細資訊會區分 `local_hits`, `remote_hits` 同 `misses`。已經係最新嘅輸出或本機快照並唔能證明有遠端傳輸；請遵循<.localized_link href="/guides/features/cache/elixir#see-your-cache-hits">快取驗證步驟</.localized_link>，而唔好清除團隊嘅共享快取。MCP 足以應付呢啲報告讀取； [HTTP API](https://tuist.dev/api/docs) 係另一個選擇。

## 依賴項快取

Tuist 會自動選擇支援嘅 Hex 同 Git 依賴項，唔需要依賴項清單。快取未命中時會正常編譯並儲存結果；快取命中時會還原結果。原生/自訂編譯同本機依賴項仍然由 Mix 處理。

編譯必須係可重現嘅：宣告額外嘅編譯時輸入，並排除具有未建模輸入或必要副作用嘅依賴項。請參閱 <.localized_link href="/guides/features/cache/elixir">Elixir 快取</.localized_link>了解支援嘅輸入、快取驗證同自訂。

## 建構洞察

建構時間、檔案之間嘅依賴項圖譜，以及兩者隨時間嘅演變，為你提供所需嘅資訊，助你優化建構圖譜，並充分利用編譯環境中所有可用嘅核心。

設定好 `compile` alias 後，Tuist 會報告每次建構：所需時間、警告同錯誤、每個檔案嘅編譯時間，以及佢依賴嘅檔案。開啟 **Builds** 頁面，喺下一次 `mix compile` 後嘅 dashboard 中查看。

## 測試洞察

Tuist 會記錄每次 `mix test` 執行中每個測試嘅結果同持續時間，令你睇到測試套件隨時間嘅演變、搵出執行緩慢或變慢嘅測試，並了解點解執行喺 CI 中失敗。你可以喺以下位置搵到佢哋 **測試** 喺儀表板入面，可以細分到模組、`describe` block，甚至個別測試。

## 不穩定測試

不穩定測試喺同一個程式碼下會時而通過時而失敗。當 Tuist 發現某個測試喺 CI 嘅同一個 commit 入面既失敗又通過時，就會將佢標記為不穩定測試。你亦都可以設定 package 重試失敗嘅測試，咁樣喺一次執行入面就可以偵測到佢哋：

```elixir
tuist: [project: "account/project", cache: true, test_retries: 2]
```

重試後通過嘅測試會被標記為不穩定測試，而該次執行會視為成功。 **不穩定測試** 頁面會列出呢啲測試。

## 測試分片

測試分片會將你嘅測試套件分配到唔同嘅 CI runner。Tuist 會根據每個測試檔案喺之前執行所需嘅時間嚟平衡各個分片，並且只編譯專案一次，然後將該 build 分享俾每個 runner。一個指令就可以規劃分片：

```bash
mix tuist.test.build --shard-max 4
```

然後每個 runner 會喺設定咗 `TUIST_SHARD_INDEX` 嘅情況下執行佢負責嘅分片，結果會以一次測試執行嘅形式顯示喺儀表板：

```bash
TUIST_SHARD_INDEX=0 mix test
```

## 帶動團隊

Insights 會隨住連接專案嘅人數增加而發揮更大效用。喺儀表板嘅帳戶設定邀請隊友加入機構，並設定 <.localized_link href="/guides/integrations/authentication/sso">Single Sign-On</.localized_link>（Google、Okta、Microsoft），令 onboarding 只需一鍵完成，而唔使每個人各自執行 `mix tuist.login`.

喺 CI 環境中，請勿使用個人帳號登入。GitHub Actions 同 CircleCI 可以透過 OpenID Connect 進行驗證，而 Bitrise 則透過<.localized_link href="/guides/server/authentication#bitrise">信任政策</.localized_link>驗證；其他供應商請設定具備權限範圍的 `TUIST_TOKEN`。請遵循<.localized_link href="/guides/install-hex-package#authenticate">CI 驗證步驟</.localized_link>。.
