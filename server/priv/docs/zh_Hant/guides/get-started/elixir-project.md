---
{
  "title": "Elixir 專案",
  "titleTemplate": ":title · 入門指南 · 指南 · Tuist",
  "description": "只需設定一次 Tuist，即可為 Elixir 提供相依性快取、建置與測試洞察、不穩定測試偵測，以及可選的測試分片功能。"
}
---
# Elixir 專案 {#elixir-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/elixir-project
```

:::

只需設定一次 Tuist，即可繼續使用 `mix compile` 和 `mix test`。`tuist_ex` Hex 套件會快取支援的相依性，並將建置和測試執行結果回報至你的儀表板。

## 先決條件

- 使用 Mix 建置的 Elixir 專案，且 Elixir 版本為 1.18 或更新版本。
- Tuist 帳號。

## 設定 Tuist {#set-up-tuist}

以使用者身分連線至 `https://tuist.dev/mcp` 的 <.localized_link href="/guides/features/agentic-coding/mcp#configuration">Tuist MCP 端點</.localized_link>。呼叫 `list_accounts` 並選擇具有 `can_create_projects: true` 權限的目標帳號；若需要新的團隊帳號，請呼叫 `create_organization` 並傳入約定的 `handle`。呼叫 `list_projects` 以重複使用現有專案，或呼叫 `create_project` 並傳入 `account_handle`, `project_handle` 和 `build_system: "mix"`，然後使用 `get_project` 進行確認。建立帳號/專案或整合 Mix 皆不需要 Tuist CLI。儀表板仍是替代方案。

MCP 設定需要使用者驗證和建立專案的權限；唯讀工作區身分或建置/CI 憑證是不夠的。<.localized_link href="/guides/get-started#account-and-project">帳號設定步驟</.localized_link>說明了使用者同意、無頭驗證和工作區信任。MCP 登入不會驗證 Mix：請如以下所述，分別提供授權的工作負載身分或範圍限定的 `TUIST_TOKEN`。

將套件新增至 `mix.exs` 的相依性中:

<!-- @snippet: ../_tuist-ex-dependency -->

擷取並設定你的專案：

```bash
mix deps.get
mix tuist.setup --project account/project
```

設定會使用你的專案 handle 更新 `mix.exs`、啟用相依性快取，並安裝 compile 和 test 別名。它會保留其他設定和標準測試準備工作，例如 Phoenix 的資料庫設定。如果無法安全地整合自訂別名，它會停止而不變更檔案。

提交更新後的 `mix.exs`，讓你的團隊和 CI 使用相同的設定。無需複製指令碼或評估程式碼。若提供了授權的 `TUIST_TOKEN` 或支援的 OpenID Connect 身分，可略過登入；compile 和 test 會自動驗證。對於沒有提供憑證的互動式使用，請執行 `mix tuist.login`，預設會開啟瀏覽器。請參閱<.localized_link href="/guides/install-hex-package#authenticate">驗證</.localized_link>以了解電子郵件/密碼登入和 CI 憑證。

現在執行你慣用的指令：

```bash
mix compile
mix test
```

建置結果會顯示在 **建置**, ，測試執行結果會顯示在 **測試**, ，相依性快取活動會顯示在 **Mix 快取**. 這是這三者的共用設定。不穩定測試偵測會使用回報的執行結果；重試和 CI 分片為可選功能。

### 透過 MCP 驗證 {#verify}

使用 `account_handle` 和 `project_handle` 呼叫 `list_mix_builds`，然後使用傳回的 `build_id` 呼叫 `get_mix_build`。對相同的帳號/專案呼叫 `list_test_runs`，並對傳回的 `test_run_id` 呼叫 `get_test_run`。將新的 ID、時間戳記、提交和 Mix 環境與此次執行進行比對。回報可能需要一些時間才能讀取；請在有限等待時間內重試讀取，而不是重新提交建置。無操作的 compile 可能不會產生回報。

回報機制為 fail-open：成功的 `mix test` 證明測試已通過，而非 Tuist 接受了其回報。若缺少回報，請使用 `TUIST_DEBUG=1` 並檢查所選專案和建置憑證，且不列印機密。確認故意失敗的拋棄式測試被回報為失敗，然後復原它並驗證較新的成功執行。過期或被拒絕的憑證需要續期或適當的權限，而不是退回至瀏覽器自動化。

建置詳細資訊會區分 `local_hits`, 、`remote_hits` 和 `misses`。已是最新的輸出或本機快照無法證明遠端傳輸；請遵循<.localized_link href="/guides/features/cache/elixir#see-your-cache-hits">快取驗證步驟</.localized_link>，且不要清除團隊的共用快取。MCP 足以進行這些回報讀取； [HTTP API](https://tuist.dev/api/docs) 是替代方案。

## 相依性快取

Tuist 會自動選取支援的 Hex 和 Git 相依性，無需相依性清單。快取未命中時會正常編譯並儲存結果；命中時則會還原。原生/自訂編譯和本機相依性仍由 Mix 處理。

編譯必須是可重現的：宣告額外的編譯時輸入，並排除具有未建模輸入或必要副作用的相依性。請參閱 <.localized_link href="/guides/features/cache/elixir">Elixir 快取</.localized_link>以了解支援的輸入、快取驗證和自訂。

## 建置洞察

建置時間、檔案之間的相依性圖，以及兩者隨時間的演變，能為你提供最佳化建置圖所需的資訊，並充分利用編譯環境中所有可用的核心。

設定好 `compile` 別名後，Tuist 會回報每次建置的詳細資訊：耗時、警告與錯誤、每個檔案的編譯時間，以及其相依檔案。開啟 **建置** 儀表板上的頁面，即可在下一次執行 `mix compile` 後查看。

## 測試洞察

Tuist 會記錄每次 `mix test` 執行中每個測試的結果和耗時，讓你能了解測試套件隨時間的演變、找出速度變慢的測試，並了解執行在 CI 中失敗的原因。你可以在以下位置找到它們： **測試** 儀表板上的功能，可深入查看至模組、`describe` 區塊及個別測試。

## 不穩定測試

不穩定測試在程式碼相同的情況下，會間歇性地通過或失敗。當測試在 CI 的同一個 commit 上既有失敗又有通過的紀錄時，Tuist 會將其標記為不穩定測試。你也可以讓套件重試失敗的測試，這樣就能在單次執行中偵測到它們：

```elixir
tuist: [project: "account/project", cache: true, test_retries: 2]
```

在重試時通過的測試會被回報為不穩定測試，且該次執行視為成功。 **不穩定測試** 頁面會列出這些測試。

## 測試分片

測試分片會將測試套件分散至多個 CI runner 上執行。Tuist 會根據先前執行中每個測試檔案的耗時來平衡各分片，並只編譯專案一次，再將該建置結果共用給所有 runner。只需一個指令即可規劃分片：

```bash
mix tuist.test.build --shard-max 4
```

接著，每個 runner 會在設定 `TUIST_SHARD_INDEX` 的情況下執行其分配到的分片，結果會以單一測試執行的形式呈現在儀表板上：

```bash
TUIST_SHARD_INDEX=0 mix test
```

## 讓團隊共同參與

連線至專案的人數越多，Insights 的效益就越顯著。請從儀表板的帳戶設定邀請團隊成員加入組織，並設定 <.localized_link href="/guides/integrations/authentication/sso">單一簽入</.localized_link> (Google、Okta、Microsoft)，讓新成員入職只需點擊一下，無需逐一執行 `mix tuist.login`.

在 CI 環境中，請勿使用個人帳號。GitHub Actions 和 CircleCI 可透過 OpenID Connect 進行驗證，Bitrise 則透過<.localized_link href="/guides/server/authentication#bitrise">信任政策</.localized_link>驗證；其他平台請設定具備權限範圍的 `TUIST_TOKEN`。請遵循<.localized_link href="/guides/install-hex-package#authenticate">CI 驗證步驟</.localized_link>。.
