---
{
  "title": "Claude",
  "titleTemplate": ":title · 沙箱 · 功能 · 指南 · Tuist",
  "description": "在 Tuist Sandboxes（支援 Linux 或 macOS）上執行 Claude Managed Agents 工作階段與 Claude Code 雲端工作階段（claude.ai、桌面版與行動版應用程式，以及 claude --cloud）。"
}
---
# Claude {#claude}

Anthropic 負責執行 Claude 的代理迴圈，而 *自行託管的環境* 決定 Claude 工具的執行位置。將其連接至 Tuist 後，其中的每個工作階段都會獲得專屬的 Tuist <.localized_link href="/guides/features/sandboxes">沙箱</.localized_link>（支援 Linux 或 macOS）。Tuist 會負責執行這些環境所需的 worker 和 runner，因此你無需託管任何基礎設施。

共有兩種環境類型，分別對應不同的 Claude 產品：

- **[Claude Managed Agents](#managed-agents)**: 透過 Claude API 或 Tuist 的 agent-sessions API 啟動的工作階段。你在 `env_…` 中建立環境 [Claude Console](https://platform.claude.com/environments)，且每個工作階段可選擇 Linux 或 macOS。
- **[Claude Code](#claude-code)**: 雲端工作階段，由開發人員從 claude.ai、Claude 桌面版與行動版應用程式，以及 `claude --cloud` 啟動。Claude Team 或 Enterprise 擁有者會在 claude.ai 的管理員設定中建立環境（`ccpool_…`），每個平台各一個，開發人員則透過選擇環境來決定使用 Linux 或 macOS。

這兩種環境皆由帳戶管理員透過 Tuist API 進行連接。請先使用 `tuist auth login` 進行驗證，然後：

```bash
export TUIST_TOKEN=$(tuist auth token)
```

## Claude Managed Agents {#managed-agents}

### 連接環境 {#managed-agents-connect}

從帳戶的 **設定 → 整合 → Claude**. 表單會要求輸入自行託管的環境，以及 Tuist 啟動工作階段時所用的憑證：

1. **建立環境。** 在 Claude Console 的 [環境](https://platform.claude.com/environments) 頁面中建立自行託管的環境，開啟該環境並點擊 **產生環境金鑰**. Anthropic 僅在 Console 中產生環境金鑰。
2. **選擇憑證** ，使用表單頂部的選擇器（見下文）。
3. **貼上環境 ID 和金鑰** ，並選擇環境沙箱的平台與規格。

Tuist 會在儲存任何內容前，先使用憑證擷取環境，因此若憑證、ID 或工作區錯誤，表單驗證將會失敗。系統會加密儲存金鑰，且不會再次顯示。一分鐘內，Tuist 就會開始為該環境的工作階段提供服務。請參閱 <.localized_link href="/guides/features/sandboxes#platforms">Linux 與 macOS</.localized_link> 了解相關規格。

#### 使用 API 金鑰 {#managed-agents-connect-api-key}

這是預設選項，也是試用沙箱最快速的方式。請貼上具備環境工作區中開發人員角色的 API 金鑰。整合功能會標記使用 API 金鑰的環境；在正式依賴此設定前，建議改用聯邦身分進行連接，確保 Tuist 不會保留長期有效的金鑰。

#### 使用聯邦身分 {#managed-agents-connect-federated}

Tuist 透過 Anthropic 的 [工作負載身分聯邦](https://platform.claude.com/docs/en/manage-claude/workload-identity-federation)，這樣你就永遠不需要提供 Anthropic API 金鑰。你需要在 Anthropic 組織中擁有管理員角色。

1. **信任 Tuist。** 表單會顯示你帳戶的發行者 URL 和主體前綴。在 Claude Console 中，開啟 [工作負載身分](https://platform.claude.com/settings/workload-identity-federation)，點擊 **連線工作負載**, 選擇 **自訂 OIDC**, 並輸入它們，範圍設為 `workspace:developer`。將精靈建立的服務帳戶新增至環境的工作區。
2. **輸入 ID。** 組織 ID 位於 **設定 → 組織** ，工作區 ID 位於 **設定 → 工作區**. 「連線工作負載」完成後會顯示服務帳戶和聯邦規則 ID，「工作負載身分」中的規則頁面也會再次顯示它們。這些都不是機密。如果 Anthropic 拒絕 Tuist 的憑證，Console 的 [驗證歷史記錄](https://platform.claude.com/settings/workload-identity-federation?tab=history) 會顯示原因。

#### 使用 API {#managed-agents-connect-api}

若要從自動化流程連線，請在 [Claude Console](https://platform.claude.com/environments)中建立自託管環境、產生其金鑰，並將兩者傳送至 Tuist：

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "anthropic_environment_id": "env_...",
    "environment_key": "<environment key>"
  }'
```

若要透過 Tuist 的 API 啟動工作階段，請同時傳送四個聯邦 ID（請參閱 [無需 API 金鑰即可連線](#managed-agents-federation)）或 `anthropic_api_key`。除非你傳遞 `"platform": "darwin"`，否則環境會在 Linux 上執行; `vcpus`, `memory_mb` 和 `workspace_gb` 會變更其沙箱的配置，而 `xcode_version` 則變更 [Xcode](#xcode) 其 macOS 沙箱的

### 啟動工作階段 {#managed-agents-sessions}

除非工作階段要求其他平台，否則每個工作階段都會在環境的平台上執行。

**使用 Claude API**, 使用環境 ID 照常建立工作階段，並將工作階段中繼資料中的 `tuist_platform` 設定為 `macos` 或 `linux`:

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

`repository_url` 以及選擇性的 `repository_ref`（分支或提交）會讓 Tuist 在代理程式的第一輪對話前，將公開儲存庫複製到沙箱中。

**使用 Tuist 的 agent-sessions API**, Tuist 會為你建立代理程式和工作階段，並複製連線至你 Tuist 帳戶的私人 GitHub 儲存庫：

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

當帳戶有多個環境時，請傳遞 `agent_environment_id`。你可以使用 `GET /agent-sessions/{id}/events` 追蹤工作階段、使用 `POST /agent-sessions/{id}/messages` 回覆，並使用 `POST /agent-sessions/{id}/archive` 結束它.

儲存庫在 Linux 上會檢出至 `/workspace`，在 macOS 上則檢出至 `/Users/runner/work`。工作階段的沙箱會在代理程式完成一輪對話後暫停，並在下一則訊息時恢復。

### 選擇工作階段的 Xcode {#managed-agents-xcode}

工作階段的 Mac 會在 Claude 執行任何工具前開機，因此 Claude 無法自行選擇 Xcode。建立工作階段的人員必須選擇它，選擇方式與選擇 macOS 相同。Tuist 會使用以下第一個設定的選項：

1. Tuist 的 agent-sessions API 中的 `xcode_version`，位於 `platform` 旁邊。如果 Tuist 不提供該版本，在建立工作階段時會被拒絕，並提供可選擇的版本清單。
2. 使用 Claude API 建立工作階段時，工作階段中繼資料中的 `tuist_xcode_version`：

   ```json
   "metadata": { "tuist_platform": "macos", "tuist_xcode_version": "26.1.1" }
   ```

3. 當工作階段在環境的平台上執行時，環境的 `xcode_version`。
4. 預設的 Xcode。

沒有指定平台的 Xcode 會要求使用 macOS。以下幾點須知：

- **工作階段會保留其 Xcode。** 其沙箱僅啟動一次，後續的訊息或變更的中繼資料不會改變它。若要使用其他 Xcode，請使用新的工作階段。
- **Tuist 會在第一個回合到達時檢查中繼資料。** 如果 `tuist_xcode_version` 指定了 Tuist 未提供的 Xcode，Tuist 會停止該回合而不啟動沙箱，並記錄可供選擇的版本。建立工作階段時，請使用 Tuist 的 agent-sessions API 來取得錯誤資訊。
- **在 macOS 環境中，Tuist 會等待而不是猜測。** 如果 Tuist 無法讀取新工作階段的中繼資料，它會暫緩該回合並重試，而不是啟動環境的 Xcode。

> [!WARNING]
> 任何能在擁有該環境的 Claude 工作區中建立工作階段的人，都可以在你的 Tuist 帳號上執行工作階段，並能透過工作階段中繼資料要求使用 macOS 及其 Xcode。請相應地限制對該工作區的存取權限。

### 無需 API 金鑰即可連線 {#managed-agents-federation}

儀表板會為你設定好這一切。透過 API，Tuist 的運作方式相同：每個帳號在 Tuist 都有自己的 OpenID Connect 發行者 `https://tuist.dev/oidc/accounts/<account id>`，並為每次呼叫 Anthropic 簽署一個短期有效的權杖，然後將其交換為持續幾分鐘的 Anthropic 存取權杖。信任你發行者的聯邦規則，絕不會接受 Tuist 為其他帳號簽署的權杖。

- 每個代理環境回應都包含 `federation_issuer_url` 和 `federation_subject` (`account:123:agent-environment:456`)。在主控台的自訂 OIDC 精靈中，請使用發行者 URL 以及該確切的 subject，以僅允許此環境；或使用 `account:123:*` 以允許該帳號的每個環境。儀表板的設定檢查使用 subject `account:123:setup`，這僅由前綴允許。請使用 scope `workspace:developer`.
- 將組織、工作區、服務帳號和規則 ID 作為 `anthropic_organization_id` 傳送, `anthropic_workspace_id`, `anthropic_service_account_id` 和 `anthropic_federation_rule_id`，在建立時或使用 `PATCH /agent-environments/{id}` 時設定。當環境同時具有這些 ID 和 API 金鑰時，Tuist 會使用聯邦。

> [!NOTE]
> Anthropic 會透過連接埠 443 上的 HTTPS 從公開的主機名稱取得發行者的金鑰。如果你的自架 Tuist 伺服器無法從網際網路存取，請選擇 **inline** 主控台中的 JWKS 來源，並貼上你的伺服器在 `<issuer>/jwks.json` 提供的金鑰組。每當 Tuist 的簽署金鑰變更時（即伺服器的 `TUIST_SECRET_KEY_TOKENS` 或未設定時的 `TUIST_SECRET_KEY_BASE` 變更時），請再次貼上。

## Claude Code {#claude-code}

Claude Code 雲端工作階段是開發人員從以下位置啟動的工作階段： [claude.ai/code](https://claude.ai/code)、Claude 桌面版與行動版應用程式，以及 `claude --cloud`。它們會根據環境來決定工作階段的執行位置，因此你需要為每個要提供的平台連線一個環境。

### 連線環境 {#claude-code-connect}

1. Claude 組織的擁有者會開啟 **允許自架環境** 在 [雲端環境](https://claude.ai/admin-settings/cloud-environments) 管理頁面。這需要 Team 或 Enterprise 方案；請參閱 Anthropic 的 [自架環境](https://code.claude.com/docs/en/self-hosted-environments) 指南。
2. 在同一頁面上，為每個平台建立一個自架環境，並使用開發人員會看到的名稱，例如 **Tuist Linux** 和 **Tuist macOS**. 複製每個環境的 `ccpool_…` ID 及其環境金鑰，該金鑰僅顯示一次。
3. 將每個環境連線到你的 Tuist 帳號，並將 `kind` 設定為 `claude_code` 及其平台：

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

   使用 `"platform": "linux"` 以及另一個環境的 ID 和金鑰重複此步驟。

一分鐘內，環境就會準備好接收工作階段。閒置的工作階段會將其沙箱保持執行 30 分鐘，然後暫停；工作階段的下一則訊息會恢復同一個沙箱。可以使用 `max_idle_seconds` 變更等待時間（最多 3600 秒）。

### 選擇 Linux 或 macOS {#claude-code-choose}

開發人員在啟動雲端工作階段時，會選擇環境及對應的平台：

- **claude.ai、桌面版與行動版應用程式：** 選擇 **Tuist Linux** 或 **Tuist macOS** 在新工作階段的環境選擇器中。
- **Claude Code CLI：** 在 `claude` 中執行 `/remote-env` 並依名稱選擇環境。接著 `claude --cloud "<task>"` 會在該環境上執行。若要為單一工作階段指定環境，請傳入其 ID：`claude --cloud "<task>" --environment ccpool_...`.
- **整個團隊或儲存庫：** 在 Claude Code 中設定預設環境的 ID [設定](https://code.claude.com/docs/en/settings)，例如在儲存庫的 `.claude/settings.json` 中:

  ```json
  { "remote": { "defaultEnvironmentId": "ccpool_..." } }
  ```

這些環境中的工作階段會照常使用貴組織的 Claude Code 用量，其沙箱也會計入您的 Tuist 帳戶。

### 選擇 Xcode {#xcode}

每個 macOS 環境會啟動一個 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>，除非您透過 `xcode_version` 指定，否則將使用預設值，例如 `"xcode_version": "26.1.1"`。若要提供多個版本，請為每個版本連線一個環境並據以命名，例如 **Tuist macOS · Xcode 26.1.1**. 開發人員隨後透過選擇環境來選擇 Xcode。

若要將環境移至另一個 Xcode，請更新它：

```bash
curl -X PATCH "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments/<id>" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "xcode_version": "27.0" }'
```

新工作階段會取得新的 Xcode，而已有沙箱的工作階段則保留其原有的 Xcode。設定為 `null` 會恢復為預設值。這同樣適用於 Managed Agents 環境，其工作階段也可以 [選擇自己的](#managed-agents-xcode).

### 更快的工作階段啟動與建置 {#claude-code-caching}

- **Tuist 快取：** 工作階段會取得 `TUIST_URL`，若您的帳戶在同一機架中有快取，還會取得 `TUIST_CACHE_ENDPOINT`。工作階段中的 Tuist CLI 和 `tuist_ex` Mix 任務會使用工作階段的身分權杖自動登入。請參閱驗證指南中的 <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code 工作階段</.localized_link>。
- **快取檢出：** 當您帳戶的 Tuist GitHub 應用程式可以讀取工作階段的儲存庫時，新工作階段會從您的 Tuist 執行器所使用的相同快取檢出啟動，因此它只會擷取缺少的提交，而不是進行複製。當工作階段結束時，它會傳回預設分支最新提交的物件，這能讓快取檢出保持最新，即使是不在 Tuist 上執行 CI 的儲存庫也是如此。只有 GitHub 回報的預設分支提交會更新它；工作階段自身的分支永遠不會。停用沙箱或解除安裝應用程式即可停止此功能。
- **macOS：** Mac 會與每個 VM 共用 Claude Code 建置工作階段所執行的內容，因此新工作階段不需要重新下載。

## 從任何 Claude Code 工作階段使用 Mac sidecar {#remote-mac}

在 Linux 上執行的 Claude Code 工作階段（例如 Anthropic 託管環境中的雲端工作階段），仍可透過作為 Mac sidecar 使用的 Tuist macOS 沙箱來建置與測試 Apple 平台程式碼，詳情請參閱<.localized_link href="/guides/features/sandboxes#coding-agents">供程式碼代理使用的 Mac sidecar</.localized_link>。不同於 **Tuist macOS** 環境，工作階段會保留其自身的環境。

在 **Tuist Linux** 環境中無需進行任何設定：Tuist CLI 和 Tuist MCP 伺服器已安裝完畢，並會使用工作階段的身分進行登入。

對於 Anthropic 託管環境中的雲端工作階段：

1. 讓 Tuist <.localized_link href="/guides/features/agentic-coding/mcp">MCP 伺服器</.localized_link>可供工作階段使用：在 claude.ai 中新增 `https://tuist.dev/mcp` 作為連線器並為工作階段啟用它，或者在儲存庫已提交的 `.mcp.json` 中宣告它.
2. 在環境的 [設定指令碼](https://code.claude.com/docs/en/cloud-environments#setup-scripts)，例如使用 `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist`.
3. 建立具有 `account:sandboxes:write` 範圍的<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>，並將其新增至環境的 [環境變數](https://code.claude.com/docs/en/cloud-environments#set-environment-variables) 為 `TUIST_TOKEN`。所有使用此環境的人都能讀取它，因此除非他們也需要使用你的快取，否則不要賦予其他範圍：Mac 上的指令僅能獲得權杖所具備的<.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">快取存取權限</.localized_link>，因此請新增 `ci`，以便 Mac 上的建置能讀寫你的快取。
4. 允許環境存取 Tuist。Anthropic 的預設 **受信任** 網路存取不包含 `tuist.dev`，因此請選擇 **自訂**, ，保留預設網域，並將 `tuist.dev` 新增至 **允許的網域**. CLI 會透過 `tuist.dev` 將工作階段的檔案上傳至 Mac，因此不需要其他網域。

Mac 已安裝 Tuist CLI，當透過 mise 固定版本時，會執行專案自身的版本；Tuist 4.218.0 及後續版本會在每個指令中自動登入帳戶的快取。

### 就緒的 Mac {#remote-mac-snapshots}

將 `[sandbox.macos]` 設定提交至儲存庫，以設定<.localized_link href="/guides/features/sandboxes#ready-macs">就緒的 Mac</.localized_link>，這適用於所有代理程式並具有優先權。或者， **Tuist Linux** 環境可以預先準備這些 Mac。使用 API 設定其 macOS 設定指令碼 (在 `PATCH /api/accounts/{account}/sandboxes/agent-environments/{id}` 上使用 `macos_setup_script`)，例如：

```bash
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App -destination 'platform=iOS Simulator,name=iPhone 17'
```

當 Claude 為連線至你其中一個 Tuist 專案的儲存庫建立 Mac 時，`create_sandbox` 會取得該儲存庫，而 Mac 會從該儲存庫的快照開機以啟動 Xcode：預設分支會複製到 `~/work/<name>`，指令碼已在該處執行，且建置產物已就緒。第一次執行 `tuist sandbox sync` 時，只會傳送與該提交不同的檔案，因此 Xcode 只會重新建置它們所變更的內容。儲存庫的第一台 Mac 和 Xcode 會在無狀態下開機，並在閒置的 Mac 上建置其快照，最多耗時一小時，供後續的 Mac 使用。變更指令碼、Xcode 或映像檔會重新建置它。快照會保留映像檔的模擬器，並捨棄指令碼建立的模擬器，且這些 Mac 中的每一台在執行時都會立即開始開機映像檔中最新的 Pro iPhone (Xcode 27.2 上的 iPhone 18 Pro)，因此在第一次建置結束時即可準備就緒；請在指令碼中也為該模擬器建置，以便工作階段對它的建置能重複使用快照的產物。

任務完成後，Claude 會刪除該 Mac。未被刪除的 Mac 在閒置時會暫停，暫停達 30 天後即被刪除。以此方式建立的 Mac 會與其他沙盒一樣計入你的 Tuist 帳戶。
