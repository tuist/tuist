---
{
  "title": "Claude",
  "titleTemplate": ":title · Sandboxes · 功能 · 指南 · Tuist",
  "description": "喺 Tuist Sandboxes (Linux 或 macOS) 上運行 Claude Managed Agents sessions 同 Claude Code cloud sessions (claude.ai、桌面同流動應用程式，以及 claude --cloud)。"
}
---
# Claude {#claude}

Anthropic 運行 Claude 嘅 agent loop，而 *自託管環境* 決定 Claude 嘅工具喺邊度運行。將佢連接至 Tuist，入面嘅每個 session 都會獲得自己嘅 Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> (Linux 或 macOS)。Tuist 會運行呢啲環境需要嘅 workers 同 runners，所以你唔需要託管任何嘢。

有兩種環境，每種 Claude 產品各一種：

- **[Claude Managed Agents](#managed-agents)**: 你透過 Claude API 或 Tuist 嘅 agent-sessions API 啟動嘅 session。你會建立環境（`env_…`）喺 [Claude Console](https://platform.claude.com/environments)，而每個 session 都可以選擇 Linux 或 macOS。
- **[Claude Code](#claude-code)**: cloud sessions 由開發者從 claude.ai、Claude 桌面同流動應用程式，以及 `claude --cloud` 啟動。Claude Team 或 Enterprise Owner 喺 claude.ai 管理員設定入面建立環境 (`ccpool_…`)，每個平台一個，開發者透過選擇環境嚟選擇 Linux 或 macOS。

兩者都由帳戶管理員透過 Tuist API 連接。使用 `tuist auth login` 進行身份驗證，然後：

```bash
export TUIST_TOKEN=$(tuist auth token)
```

## Claude Managed Agents {#managed-agents}

### 連接環境 {#managed-agents-connect}

從你帳戶嘅 **設定 → 整合 → Claude**. 表格會要求輸入 self-hosted environment 同 Tuist 啟動 session 所用嘅憑證：

1. **建立環境。** 喺 Claude Console 嘅 [Environments](https://platform.claude.com/environments) 頁面建立 self-hosted environment，打開佢並點擊 **Generate environment key**. Anthropic 只會喺 Console 產生環境金鑰。
2. **選擇憑證** 使用表格頂部嘅選擇器 (見下文)。
3. **貼上環境 ID 同金鑰** 並選擇環境 sandboxes 嘅平台同規格。

Tuist 喺儲存任何嘢之前會使用憑證抓取環境，所以錯誤嘅憑證、ID 或 workspace 會喺表格中失敗。佢會加密儲存金鑰並永遠唔會再次顯示。喺一分鐘內，Tuist 就會開始為環境嘅 sessions 提供服務。請參閱 <.localized_link href="/guides/features/sandboxes#platforms">Linux 同 macOS</.localized_link> 了解規格。

#### 使用 API key {#managed-agents-connect-api-key}

呢個係預設選項，亦係試用 sandboxes 最快嘅方法。貼上喺環境 workspace 中具有 developer role 嘅 API key。整合會標記使用 API key 嘅環境；喺你依賴佢之前，請改為使用 federated identity 連接，咁 Tuist 就唔會持有長期有效嘅金鑰。

#### 使用 federated identity {#managed-agents-connect-federated}

Tuist 使用 Anthropic 嘅 [Workload Identity Federation](https://platform.claude.com/docs/en/manage-claude/workload-identity-federation)，令你永遠無需提供 Anthropic API 金鑰。你需要喺 Anthropic 組織中擁有管理員角色。

1. **信任 Tuist。** 表單會顯示你帳戶嘅發行者 URL 同主體前綴。喺 Claude Console 入面，開啟 [工作負載身份](https://platform.claude.com/settings/workload-identity-federation)，點擊 **連接工作負載**, 選擇 **自訂 OIDC**, 並輸入呢啲資料，範圍設為 `workspace:developer`。將精靈建立嘅服務帳戶加入環境嘅工作區。
2. **輸入 ID。** 組織 ID 位於 **設定 → 組織** ，而工作區 ID 位於 **設定 → 工作區**. 連接工作負載完成後會顯示服務帳戶與聯邦規則 ID，而 Workload identity 中嘅規則頁面亦會再次顯示。呢啲都唔係機密。如果 Anthropic 拒絕 Tuist 嘅 token，Console 嘅 [驗證歷史](https://platform.claude.com/settings/workload-identity-federation?tab=history) 會顯示原因。

#### 使用 API {#managed-agents-connect-api}

要從自動化程序連接，請喺 [Claude Console](https://platform.claude.com/environments)入面建立自託管環境、產生其金鑰，並將兩者傳送至 Tuist：

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "anthropic_environment_id": "env_...",
    "environment_key": "<environment key>"
  }'
```

要透過 Tuist 嘅 API 啟動 session，亦請傳送四個聯邦 ID（請參閱 [無需 API key 即可連接](#managed-agents-federation)）或 `anthropic_api_key`。除非你傳遞 `"platform": "darwin"`，否則環境會喺 Linux 上執行。; `vcpus`, `memory_mb` 同 `workspace_gb` 會改變其 sandbox 嘅規格，而 `xcode_version` 則改變其 [Xcode](#xcode) macOS sandbox 嘅版本。

### 啟動 session {#managed-agents-sessions}

每個 session 都會喺環境嘅平台上執行，除非 session 要求使用其他平台。

**使用 Claude API**, 如常使用環境 ID 建立 session，並將 session metadata 中嘅 `tuist_platform` 設定為 `macos` 或 `linux`:

```bash
curl https://api.anthropic.com/v1/sessions \
  -H "x-api-key: $ANTHROPIC_API_KEY" \
  -H "anthropic-version: 2023-06-01" \
  -H "anthropic-beta: managed-agents-2026-04-01" \
  -H "content-type: application/json" \
  -d '{
    "agent": "agent_...",
    "environment_id": "env_...",
    "metadata": {
      "tuist_platform": "macos",
      "repository_url": "https://github.com/my-org/my-app"
    }
  }'
```

`repository_url` 以及可選嘅 `repository_ref`（分支或 commit）會讓 Tuist 喺 agent 第一個回合前，將公開 repository 複製入 sandbox。

**使用 Tuist 嘅 agent-sessions API**, Tuist 會為你建立 agent 同 session，並複製連接到你 Tuist 帳戶嘅私人 GitHub repository：

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-sessions" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "prompt": "Fix the failing snapshot tests",
    "platform": "darwin",
    "repository_url": "https://github.com/my-org/my-app",
    "repository_ref": "main"
  }'
```

當帳戶有多於一個環境時，請傳遞 `agent_environment_id`。你可以使用 `GET /agent-sessions/{id}/events` 追蹤 session，用 `POST /agent-sessions/{id}/messages` 回覆，並用 `POST /agent-sessions/{id}/archive` 結束.

Repository 會喺 Linux 嘅 `/workspace` 同 macOS 嘅 `/Users/runner/work` 簽出。Session 嘅 sandbox 會喺 agent 完成一個回合後暫停，並喺下一則訊息時恢復。

### 選擇 session 嘅 Xcode {#managed-agents-xcode}

Session 嘅 Mac 會喺 Claude 執行任何工具前啟動，所以 Claude 無法自行選擇 Xcode。建立 session 嘅人需要選擇 Xcode，方式同選擇 macOS 一樣。Tuist 會使用以下第一個設定嘅選項：

1. Tuist 嘅 agent-sessions API 中 `platform` 旁邊嘅 `xcode_version`。如果你建立 session 時選擇 Tuist 冇提供嘅版本，系統會拒絕並顯示可選擇嘅版本列表。
2. 使用 Claude API 建立 session 時，喺 session 嘅 metadata 入面加入 `tuist_xcode_version`：

   ```json
   "metadata": { "tuist_platform": "macos", "tuist_xcode_version": "26.1.1" }
   ```

3. 當 session 喺環境嘅平台上運行時，使用環境嘅 `xcode_version`。
4. 預設嘅 Xcode。

冇指定平台嘅 Xcode 會要求使用 macOS。有幾點需要注意：

- **Session 會保留佢嘅 Xcode。** 佢嘅 sandbox 只會啟動一次，之後嘅訊息或 metadata 更改都唔會改變佢。如果要使用另一個 Xcode，請開一個新嘅 session。
- **Tuist 會喺第一個 turn 到達時檢查 metadata。** 如果 `tuist_xcode_version` 指定咗 Tuist 冇提供嘅 Xcode 版本，Tuist 會喺唔啟動 sandbox 嘅情況下停止該 turn，並記錄你可以選擇嘅版本。建立 session 時，請使用 Tuist 嘅 agent-sessions API 嚟獲取錯誤訊息。
- **喺 macOS 環境中，Tuist 會選擇等待而唔會作猜測。** 如果 Tuist 讀唔到新 session 嘅 metadata，佢會暫停該 turn 並重試，而唔會直接啟動環境嘅 Xcode。

> [!WARNING]
> 任何可以喺擁有該環境嘅 Claude workspace 入面建立 session 嘅人，都可以喺你嘅 Tuist 帳戶上運行 session，並且可以透過 session metadata 要求使用 macOS 及其 Xcode。請相應限制該 workspace 嘅存取權限。

### 無需 API key 即可連接 {#managed-agents-federation}

Dashboard 會為你設定好。透過 API，Tuist 嘅運作方式一樣：每個帳戶喺 Tuist 都有自己嘅 OpenID Connect issuer，即 `https://tuist.dev/oidc/accounts/<account id>`，並會為每次呼叫 Anthropic 簽署一個短期 token，然後換取一個有效期為幾分鐘嘅 Anthropic access token。信任你嘅 issuer 嘅 federation rule 永遠唔會接受 Tuist 為其他帳戶簽署嘅 token。

- 每個 agent environment 嘅回應都會包含 `federation_issuer_url` 同 `federation_subject` (`account:123:agent-environment:456`)。喺 Console 嘅 Custom OIDC 精靈中，使用 issuer URL 同埋該準確嘅 subject（只允許此環境），或者使用 `account:123:*`（允許該帳戶嘅所有環境）。Dashboard 嘅設定檢查會使用 `account:123:setup` 呢個 subject，只有前綴先會允許。請使用 scope `workspace:developer`.
- 將 organization、workspace、service account 同 rule ID 作為 `anthropic_organization_id` 傳送, `anthropic_workspace_id`, `anthropic_service_account_id` 同 `anthropic_federation_rule_id`，可以喺建立時或者使用 `PATCH /agent-environments/{id}` 傳送。當環境同時擁有呢啲 ID 同 API key 時，Tuist 會使用 federation。

> [!NOTE]
> Anthropic 會透過公開 hostname 嘅 443 端口 HTTPS 獲取 issuer 嘅 keys。如果你嘅 self-hosted Tuist server 無法從互聯網存取，請選擇 **inline** Console 入面嘅 JWKS source，並貼上你嘅 server 喺 `<issuer>/jwks.json` 提供嘅 key set。每當 Tuist 嘅 signing key 更改時（即 server 嘅 `TUIST_SECRET_KEY_TOKENS` 或未設定時嘅 `TUIST_SECRET_KEY_BASE` 更改時），請重新貼上。

## Claude Code {#claude-code}

Claude Code cloud sessions 係開發人員由 [claude.ai/code](https://claude.ai/code)、Claude 桌面同流動應用程式，以及 `claude --cloud` 啟動嘅。佢哋會根據環境嚟決定 session 嘅運行位置，因此你需要為每個想提供嘅平台連接一個環境。

### 連接環境 {#claude-code-connect}

1. Claude organization Owner 會開啟 **允許 self-hosted 環境** 喺 [Cloud 環境](https://claude.ai/admin-settings/cloud-environments) 管理頁面。這需要 Team 或 Enterprise 計劃；請參閱 Anthropic 嘅 [self-hosted 環境](https://code.claude.com/docs/en/self-hosted-environments) 指南。
2. 喺同一頁面，為每個平台建立一個 self-hosted 環境，並使用開發人員會見到嘅名稱，例如 **Tuist Linux** 同 **Tuist macOS**. 複製每個環境嘅 `ccpool_…` ID 同佢嘅環境 key，呢個 key 只會顯示一次。
3. 將每個環境連接到你嘅 Tuist 帳戶，將 `kind` 設定為 `claude_code` 並指定其平台：

   ```bash
   curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
     -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
     -d '{
       "kind": "claude_code",
       "platform": "darwin",
       "name": "Tuist macOS",
       "anthropic_environment_id": "ccpool_...",
       "environment_key": "<environment key>"
     }'
   ```

   用 `"platform": "linux"` 同另一個環境嘅 ID 同 key 重複呢個步驟。

一分鐘內，環境就會準備好接收 session。閒置嘅 session 會保持 sandbox 運行 30 分鐘，然後暫停佢；session 嘅下一條訊息會恢復同一個 sandbox。你可以用 `max_idle_seconds`（最多 3600）更改等待時間。

### 選擇 Linux 或 macOS {#claude-code-choose}

開發者喺開始 cloud session 時會選擇環境，同時亦都揀選咗平台：

- **claude.ai、桌面同流動應用程式：** 選擇 **Tuist Linux** 或 **Tuist macOS** 喺新 session 嘅環境選擇器入面。
- **Claude Code CLI：** 喺 `claude` 入面運行 `/remote-env` 並按名稱選擇環境。之後 `claude --cloud "<task>"` 就會喺上面運行。如果要為單一 session 揀選，請傳入佢嘅 ID：`claude --cloud "<task>" --environment ccpool_...`.
- **整個團隊或 repository：** 喺 Claude Code 設定預設環境嘅 ID [設定](https://code.claude.com/docs/en/settings)，例如喺 repository 嘅 `.claude/settings.json` 入面:

  ```json
  { "remote": { "defaultEnvironmentId": "ccpool_..." } }
  ```

呢啲環境入面嘅 session 會如常使用你機構嘅 Claude Code 用量，而佢哋嘅 sandbox 亦會計入你嘅 Tuist 帳戶。

### 選擇 Xcode {#xcode}

每個 macOS 環境都會啟動一個 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>，除非你用 `xcode_version` 連接，例如 `"xcode_version": "26.1.1"`，否則就會使用預設值。如果要提供多個，請為每個連接一個環境並以其命名，例如 **Tuist macOS · Xcode 26.1.1**. 開發者然後透過選擇環境嚟揀選 Xcode。

要將環境移至另一個 Xcode，請更新佢：

```bash
curl -X PATCH "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments/<id>" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "xcode_version": "27.0" }'
```

新 session 會獲取新嘅 Xcode，而已經有 sandbox 嘅 session 則會保留佢哋嘅。`null` 會恢復為預設值。Managed Agents 環境都適用同樣規則，佢哋嘅 session 亦可以 [選擇自己嘅](#managed-agents-xcode).

### 更快嘅 session 啟動同 build {#claude-code-caching}

- **Tuist cache：** session 會獲取 `TUIST_URL`，如果帳戶喺同一個 rack 有 cache，仲會獲取 `TUIST_CACHE_ENDPOINT`。Tuist CLI 同 session 入面嘅 `tuist_ex` Mix tasks 會使用 session 嘅身份 token 自動登入。請參閱認證指南入面嘅 <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code sessions</.localized_link>。
- **快取 checkout：** 當你帳戶嘅 Tuist GitHub app 可以讀取 session 嘅 repository 時，新 session 會從 Tuist runner 使用嘅同一個快取 checkout 啟動，所以佢只會 fetch 缺少嘅 commit 而唔係 clone。當 session 結束時，佢會返還預設分支最新 commit 嘅 objects，即使係冇喺 Tuist 運行 CI 嘅 repository，都可以保持快取 checkout 係最新。只有 GitHub 報告嘅預設分支 commit 先會更新佢；session 自己嘅分支就唔會。停用 sandbox 或解除安裝 app 就可以停止呢個功能。
- **macOS：** Mac 會同每個 VM 共用 Claude Code build session 運行嘅內容，所以新 session 唔使重新下載。

## 從任何 Claude Code 工作階段使用 Mac sidecar {#remote-mac}

喺 Linux 上運行嘅 Claude Code 工作階段，例如 Anthropic 託管環境中嘅雲端工作階段，仍然可以喺用作 Mac sidecar 嘅 Tuist macOS sandbox 上建構同測試 Apple 平台程式碼，詳情請參閱<.localized_link href="/guides/features/sandboxes#coding-agents">編碼代理嘅 Mac sidecar</.localized_link>。唔同一個 **Tuist macOS** 環境唔同，session 會保留佢自己嘅環境。

喺 **Tuist Linux** 環境入面唔使設定任何嘢：Tuist CLI 同 Tuist MCP server 已經安裝好，並會使用 session 嘅身份登入。

對於 Anthropic 託管環境入面嘅 cloud session：

1. 讓 Tuist <.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link> 可供 session 使用：喺 claude.ai 加入 `https://tuist.dev/mcp` 作為 connector 並為 session 啟用它，或者喺 repository 已提交嘅 `.mcp.json` 入面聲明佢。.
2. 喺環境嘅 [設定腳本](https://code.claude.com/docs/en/cloud-environments#setup-scripts)，例如用 `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist`.
3. 建立一個帶有 `account:sandboxes:write` 權限嘅<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>，並將佢加入環境嘅 [環境變數](https://code.claude.com/docs/en/cloud-environments#set-environment-variables) 做 `TUIST_TOKEN`。所有使用呢個環境嘅人都可以讀取佢，所以除非佢哋都需要用你嘅快取，否則唔好畀其他權限：Mac 嘅指令只有喺權杖允許嘅範圍內先有<.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">快取存取權</.localized_link>，所以如果要喺 Mac 上建置並讀寫你嘅快取，就加埋 `ci`。
4. 容許環境存取 Tuist。Anthropic 預設嘅 **Trusted** 網絡存取不包括 `tuist.dev`，所以請揀 **Custom**, ，保留預設網域，並將 `tuist.dev` 加入 **Allowed domains**. CLI 會透過 `tuist.dev` 將工作階段嘅檔案上傳到 Mac，所以唔需要其他網域。

Mac 已經有 Tuist CLI，如果透過 mise 固定咗版本，佢就會執行專案自己嘅版本；Tuist 4.218.0 或以上版本會喺每個指令中自動登入你帳戶嘅快取。

### 就緒 Mac {#remote-mac-snapshots}

將 `[sandbox.macos]` 設定提交到儲存庫，用於<.localized_link href="/guides/features/sandboxes#ready-macs">就緒 Mac</.localized_link>，佢哋適用於所有 agent 並具有最高優先權。或者，一個 **Tuist Linux** 環境可以預先準備呢啲 Mac。透過 API 設定佢嘅 macOS 設定腳本（`PATCH /api/accounts/{account}/sandboxes/agent-environments/{id}` 上嘅 `macos_setup_script`），例如：

```bash
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App -destination 'platform=iOS Simulator,name=iPhone 17'
```

當 Claude 為連接到你其中一個 Tuist 專案嘅儲存庫建立 Mac 時，`create_sandbox` 會取得該儲存庫，而 Mac 會從該儲存庫嘅快照啟動其 Xcode：預設分支會被 clone 到 `~/work/<name>`，腳本已經喺嗰度運行，建置產物亦已就位。第一次 `tuist sandbox sync` 只會傳送與該 commit 唔同嘅檔案，所以 Xcode 只會重新建置佢哋更改嘅部分。儲存庫嘅第一部 Mac 同 Xcode 會以裸機啟動，並喺一部閒置嘅 Mac 上建置快照，最多耗時一小時，為之後嘅 Mac 做準備。更改腳本、Xcode 或映像檔會重新建置佢。快照會保留映像檔嘅模擬器，並丟棄腳本建立嘅模擬器，而且呢啲 Mac 一啟動就會即刻啟動映像檔入面最新嘅 Pro iPhone（Xcode 27.2 上嘅 iPhone 18 Pro），咁樣喺第一次建置結束時佢就準備好；喺腳本入面都為該模擬器建置，咁樣工作階段對佢嘅建置就可以重用快照嘅結果。

任務完成後，Claude 會刪除 Mac。遺留嘅 Mac 閒置時會暫停，暫停 30 日後就會被刪除。以呢種方式建立嘅 Mac 會同其他沙盒一樣，計入你嘅 Tuist 帳戶。
