---
{
  "title": "認證",
  "titleTemplate": ":title | Server | Guides | Tuist",
  "description": "了解如何從 CLI 向 Tuist server 進行認證。"
}
---
# 驗證 {#authentication}

要與 server 互動，CLI 需要使用 [Bearer 認證](https://swagger.io/docs/specification/authentication/bearer-authentication/)。CLI 支援以使用者、帳戶身分或使用 OIDC token 進行認證。

## 以使用者身分 {#as-a-user}

在本機使用 CLI 時，建議以使用者身分進行認證。要以使用者身分認證，需要執行以下指令：

```bash
tuist auth login
```

該指令會引導你完成網頁版認證流程。認證完成後，CLI 會將長效 refresh token 同短效 access token 儲存喺 `~/.config/tuist/credentials` 目錄下。目錄入面嘅每個檔案代表你認證嘅網域，預設應該係 `tuist.dev.json`。儲存在該目錄嘅資料屬於敏感資訊，所以 **請務必妥善保管**.

CLI 在向 server 發送請求時會自動查找憑證。如果 access token 已過期，CLI 會使用 refresh token 來獲取新嘅 access token。

> [!NOTE]
> 如果你嘅機構使用單一登入，請喺瀏覽器中選擇企業登入選項並輸入你嘅工作電郵地址。Tuist 可以透過你現有嘅機構成員身分或<.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">已驗證嘅登入電郵網域</.localized_link>識別提供者.

## OIDC tokens {#oidc-tokens}

對於支援 OpenID Connect (OIDC) 嘅 CI 環境，Tuist 可以自動進行認證，無需你管理長效 secret。喺支援嘅 CI 環境中運行時，CLI 會自動偵測 OIDC token 提供者，並將 CI 提供嘅 token 交換為 Tuist access token。

### 支援嘅提供者 {#supported-ci-providers}

Tuist 識別以下 CI 提供者，並透過你嘅 repository 連線將佢哋嘅 token 對應到專案：

- GitHub Actions
- CircleCI

[Amp](#amp-orbs) orb 透過你連結至 Tuist 帳戶嘅 Amp 工作區進行驗證， [Claude Code sessions](#claude-code-sessions) 透過你連結以喺 Tuist Sandboxes 上運行嘅 Claude Code 環境，以及 [Devin 工作階段](#devin-sessions) 透過喺 Tuist Sandboxes 上運行佢哋嘅 Devin 整合。

任何其他簽發 OpenID Connect token 嘅身份提供者，都可以透過 [workload identity trust policy](#workload-identity-trust-policies) 進行認證，你只需為帳戶中所有現有同未來嘅專案設定一次，例如 [Bitrise](#bitrise) 或 [Fly.io Machines](#flyio-machines).

### 設定 OIDC 認證 {#setting-up-oidc-authentication}

針對 GitHub Actions 同 CircleCI：

1. **將你嘅 repository 連線到 Tuist**: 請按照<.localized_link href="/guides/integrations/gitforge/github">GitHub 整合指南</.localized_link>將你嘅 GitHub repository 連線到你嘅 Tuist 專案。

2. **授予 identity token**: 喺 GitHub Actions，為 job 設定 `permissions: id-token: write`；喺 CircleCI，為專案啟用 OIDC。由 Tuist 4.218.0 開始，當 CLI 未登入且未設定 `TUIST_TOKEN` 時，佢會偵測到 CI 環境並喺第一個請求交換身份權杖，因此唔需要登入步驟。較舊版本需要先行 `tuist auth login`，你亦可以繼續執行佢嚟明確登入，並喺交換被拒絕時及早發現錯誤。

請參閱<.localized_link href="/guides/integrations/continuous-integration">持續整合指南</.localized_link>以獲取特定提供者嘅設定範例。

### Amp orbs {#amp-orbs}

[Amp](https://ampcode.com) orbs 可以簽發識別其 Amp workspace 嘅 OIDC token。只需將 workspace 連線到你嘅 Tuist 帳戶一次，該 workspace 中任何 orb 嘅 Tuist CLI 同 `tuist_ex` Mix tasks 就會自動登入，無需儲存 token 或登入步驟：

1. 查找 ID：喺 orb 中運行嘅 workspace thread 中，執行 `echo $AMP_WORKSPACE_ID $AMP_PROJECT_ID`.
2. 喺你嘅 Tuist 帳戶中，開啟 **設定 → 整合**, 選擇 **連接工作區** 喺 Amp 卡片上，然後貼上工作區 ID。如果只允許一個 Amp 項目嘅 orb，亦要貼上佢嘅項目 ID。你需要係帳戶管理員或擁有者。
3. 喺工作區嘅 orb 中使用 Tuist。當未登入時，CLI 或 Mix task 會偵測到 orb，使用 `amp orb id-token --audience https://tuist.dev` 鑄造 token，並將其交換為 Tuist session。`tuist auth login` 同 `mix tuist.login` 會明確執行相同嘅交換。

如同 [Amp 嘅 OIDC 指南](https://ampcode.com/manual/orbs/oidc)入面嘅信任設定，Tuist 會驗證每個 token 上 Amp 嘅簽名，並且只有當其 audience 係 `https://tuist.dev`、`token_use` 係 `exchanged`、`workspace_id` 符合已連接嘅工作區，以及對於限制喺項目嘅連接，其 `project_id` 符合該項目時，先會接受。佢嘅 `sub` 必須命名相同嘅工作區，而對於項目連接則係相同嘅項目，如同呢啲 claims：`workspace:<workspace-id>:project:<project-id>:…`，呢個係 `amp orb id-token` 預設鑄造嘅。

每個獲連接接納嘅 orb 都會取得帳戶擁有嘅所有現有及未來專案嘅 CI 存取權限，包括快取上傳。佢亦會獲得 `account:sandboxes:write` 範圍，因此可以建立<.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>並喺入面執行指令，就好似帳戶成員咁，例如從 Linux orb 喺 macOS 沙盒上進行建置。佢亦會獲得 `account:remote_builds:write` 範圍，因此可以使用 `tuist xcodebuild --remote` 或 `tuist gradle --remote` 啟動帳戶專案嘅<.localized_link href="/guides/features/remote-builds">遠端建置</.localized_link>、追蹤同取消佢哋，但不能更改執行器設定檔、密碼或磁碟區。請只連結你信任其成員具有該存取權限嘅工作區。請仔細檢查 ID：Tuist 無法確認你屬於你連結嘅工作區。如果工作區連結咗多個 Tuist 帳戶，orb 必須將 `TUIST_OIDC_ACCOUNT` 設定為要登入嘅帳戶；喺 Amp 專案環境中設定佢亦可以將登入固定喺你嘅帳戶。工作區外嘅執行緒沒有工作區身份，因此無法使用連接。從 Amp 卡片中斷連結工作區以停止新登入；已發出嘅工作階段會保持有效，直到一小時後過期。工作階段唔需要重新整理權杖：當權杖即將過期時，orb 中嘅 CLI 會鑄造新嘅 Amp 權杖並再次交換，因此長時間運行嘅 orb 喺工作區連接期間會保持登入狀態。

你喺連接工作區之前建立嘅 Amp 發行者信任政策，喺你設定 `TUIST_OIDC_ACCOUNT` 時繼續運作.

### Claude Code sessions {#claude-code-sessions}

每個喺 self-hosted 環境中嘅 Claude Code cloud session 都攜帶一個由 Anthropic 簽署嘅身份 token (`CLAUDE_CODE_SESSION_ACCESS_TOKEN`)。喺你 <.localized_link href="/guides/features/sandboxes/claude#claude-code">連接以喺 Tuist Sandboxes 上運行</.localized_link> 嘅環境中，Tuist 會將其作為 `TUIST_OIDC_TOKEN` 傳遞畀 session，因此 Tuist CLI 同 `tuist_ex` Mix tasks 會自動登入。

Tuist 會驗證 Anthropic 嘅簽名，並僅喺權杖係工作階段權杖（`ccr:role` 為 `session_worker`）且其喺受眾中命名嘅環境已連結至 Tuist 帳戶並啟用時，先會接受該權杖。已連結環境嘅每個工作階段都會取得帳戶擁有嘅所有現有及未來專案嘅 CI 存取權限，包括快取上傳，並可以建立同使用帳戶嘅沙盒以及啟動其遠端建置，就好似帳戶成員咁。因此，你嘅 Claude 組織允許使用該環境嘅任何人都可以發佈到你嘅快取、啟動沙盒（例如用於建置嘅 Mac），以及啟動遠端建置。工作階段嘅 Tuist 存取權會喺一小時後或其身份權杖失效時終止，以先到者為準；該權杖為工作階段啟動時所使用，預設有效期為四個小時，因此較長嘅工作階段會失去 Tuist 存取權限，直到下一則訊息喺新執行器上恢復為止。中斷連結或停用環境以停止新登入。

### Devin 工作階段 {#devin-sessions}

每個 Devin 工作階段都有一個由 Devin 簽署嘅身份權杖。喺你嘅 <.localized_link href="/guides/features/sandboxes/devin">Devin 整合</.localized_link> 嘅 `tuist-linux` 同 `tuist-macos` 前哨站中由 Tuist 運行嘅工作階段中，Tuist CLI 同 Gradle 外掛程式會找到該工作階段嘅權杖，將其同 Devin 交換為針對 Tuist 嘅權杖，並自行登入，無需儲存權杖或登入步驟。

Tuist 會驗證 Devin 嘅簽名，並僅喺其受眾為 `tuist`、其 Devin 組織為連結至 Tuist 帳戶嘅組織，且 Tuist 為其工作階段運行沙盒時，先會接受該權杖。該工作階段會取得帳戶擁有嘅所有現有及未來專案嘅 CI 存取權限，包括快取上傳，但無法存取沙盒或遠端建置，因為你嘅 Devin 組織允許啟動工作階段嘅任何人都會存取佢。中斷連結 Devin 以停止新登入；已發出嘅工作階段會保持有效，直到一小時後過期。

### Workload identity 信任政策 {#workload-identity-trust-policies}

信任政策允許來自另一個身份提供者（例如部署平台、Kubernetes cluster 或自行管理嘅 CI 系統）嘅 workloads 存取項目，而唔需要長期有效嘅 Tuist secret。提供者必須：

- 喺公共地址透過 HTTPS 可達。Tuist 唔會跟隨重定向，亦唔會連接到私有或內部網絡地址，包括來自 self-hosted Tuist 伺服器。
- 簽發使用非對稱密鑰簽署嘅 JWT，例如 `RS256` 或 `ES256`。未簽署嘅 token 同使用共享 secret（`HS256` 及類似）簽署嘅 token 會被拒絕。
- 喺固定嘅 HTTPS URL 上將其簽名金鑰發佈為 JSON Web Key Set (JWKS)。回應必須最多 64 KiB 並包含最多 20 個金鑰。
- 喺每個 token 中包含過期時間 (`exp`)。

GitHub Actions 同 CircleCI 嘅發行者保留俾上述基於 repository 嘅流程使用，唔可以用喺信任政策入面。

> [!NOTE]
> 對於自託管部署，請喺設定 workload identity 或將 job 遷移過去之前，套用資料庫遷移並升級每個提供服務嘅 Tuist server replica。然後將 CLI 或 Elixir 整合升級至支援 `TUIST_OIDC_TOKEN` 同 `TUIST_OIDC_ACCOUNT` 嘅版本。現有嘅 GitHub Actions 同 CircleCI job 會繼續使用基於 repository 嘅授權，唔需要帳戶 handle。喺切換生產環境 job 之前，請驗證短期權杖交換同預期 workload 嘅快取操作。要停止新嘅交換，請移除政策；請預留最多一小時俾已發出嘅 Tuist 存取權杖過期。刪除政策唔會立即撤銷嗰啲權杖。

#### 建立政策 {#create-a-trust-policy}

喺 Tuist dashboard 中，開啟你帳戶嘅 **設定** > **驗證** 並搵到 **Workload identities** 部分。你必須係帳戶管理員（或個人帳戶嘅擁有者）。每個帳戶最多可以有 20 個政策。設定一次 identity 即可獲得帳戶範圍嘅 CI 存取權限；唔需要選擇項目。

使用旁邊嘅開關 **Workload identities** 以開啟政策表單。當帳戶有已儲存嘅 identities 時，開關預設為開啟，並喺儲存後保持開啟。對於冇 identities 嘅帳戶，佢預設為關閉。該部分出現喺 **SCIM provisioning** 下方（對於組織）。隱藏表單會保留你嘅草稿，並且唔會停用 workload 驗證：已儲存嘅 identity 卡片同設定文件連結會保持可見。每張卡片顯示 identity 嘅名稱、發行者同 JWKS URLs、audience、準確嘅 JSON claims、帳戶範圍嘅 scope 同建立時間。使用卡片上嘅操作移除 identity。

選擇 **自訂供應商** 以輸入以下欄位，或 **Fly.io Machines** 以根據你嘅組織 slug 同數值組織及應用程式 ID 嚟自動產生。Fly 範本會保持產生嘅發行者、JWKS URL 同 claims 喺 **進階設定**. 入面可以編輯。更改範本或輔助值會保留你手動編輯過嘅欄位。如果你嘅發行者、JWKS URL 或 claims 覆蓋咗範本，Tuist 會展開 **進階設定** 並顯示警告，等你可以檢視即將儲存嘅政策。切換返 **自訂供應商** 以喺唔使用 Fly 輔助工具嘅情況下繼續。範本只會填充設定，唔會改變 Tuist 驗證 token 嘅方式。

| 欄位 | 說明 |
| --- | --- |
| 名稱 | 用於識別政策嘅標籤，喺帳戶內必須係唯一。 |
| 發行者 URL | Token 嘅 `iss` claim。必須完全相符，包括任何尾隨斜線。 |
| JWKS URL | 提供者簽名密鑰嘅 HTTPS URL。Tuist 會直接使用呢個 URL，唔會讀取提供者嘅 OpenID Connect 探索文件，所以請從提供者嘅文件或者 `<issuer>/.well-known/openid-configuration` 複製 `jwks_uri`. |
| 接收者 | Token 必須為其簽發嘅受眾，預設為 `tuist`。Token 嘅 `aud` 必須等於佢，或者當 `aud` 係列表時包含佢。使用只有 Tuist 接受嘅值，令為其他服務簽發嘅 token 唔可以喺呢度重放。 |
| 宣告 | 包含 1 到 10 個 token 必須包含嘅 claims 嘅 JSON 物件，例如 `{"sub": "system:serviceaccount:ci:builder"}`。JSON 輸入限制為 8 KiB。值必須係字串、有號 64 位整數或布林值，並且必須完全相符，包括佢哋嘅類型：`"123"` 唔匹配 `123`。唔允許巢狀物件、列表以及時間或 token claims（例如 `iss`, `aud`, `exp`, `nbf`, 、`iat` 同 `jti`。 |

每項政策都會授予 CI 權限存取 **帳戶擁有嘅所有現有同未來專案**, ，而唔係選擇個別專案。你可以喺建立第一個專案之前設定身份。呢個唔會授予帳戶管理權限或存取另一個帳戶嘅權限。

任何可以獲取具有相符 claims 嘅 token 嘅工作負載都可以存取所有呢啲專案，所以請選擇提供者保證且無人可以重用嘅 claims。優先使用穩定嘅數值 ID，而唔係可以重新命名或喺刪除後重新註冊嘅名稱。

> [!WARNING]
> 喺共享身份提供者上，將政策綁定到你嘅組織或租戶 **同** 預期中嘅應用程式、專案或服務帳戶。例如 `main` 嘅分支名稱、例如 `production` 嘅環境，或者單獨嘅通用角色唔係身份邊界：另一個租戶可能會獲取具有相同值嘅 token。例如，GitLab.com 政策必須包含目標專案嘅穩定 `project_id`，而不僅係 `ref`。相符嘅 token 會授予帳戶範圍嘅 CI 權限，包括快取寫入，因此信任不相關工作負載嘅政策可能會允許快取中毒。

Tuist 只會為自身 JWKS URL 持有簽名 token 密鑰嘅政策授予權限，並會檢查發行者、受眾、過期時間、生效時間（允許最多 60 秒嘅時鐘偏差）以及每個 claim。簽發嘅一小時 CI token 係帳戶範圍嘅，唔係專案 ID 嘅快照：佢包括喺簽發後建立或轉入帳戶嘅專案。專案授權仍然需要當前嘅帳戶所有權，因此將專案轉出會移除佢喺該帳戶 token 下嘅權限。

#### 驗證工作負載 {#authenticate-a-workload}

1. 向你嘅提供者請求具有政策受眾嘅身份 token。
2. 將 `TUIST_OIDC_TOKEN` 設定為該 token，並將 `TUIST_OIDC_ACCOUNT` 設定為擁有該專案嘅 Tuist 帳戶嘅 handle。每次信任政策交換都需要帳戶。佢只係選擇去邊度搵，本身唔授予任何權限。
3. 執行 Tuist。當冇 `TUIST_TOKEN` 或有效嘅儲存憑證時，CLI 同 Elixir 整合會自動交換 token。`tuist auth login` 同 `mix tuist.login` 會明確執行相同嘅交換。

產生嘅 Tuist 存取 token 只有 `ci` 範圍群組，並涵蓋所選帳戶擁有嘅所有現有同未來專案。如果帳戶中有超過 20 項政策匹配同一個 token，或者佢哋使用超過兩個唔同嘅 JWKS URL，交換就會失敗。

Tuist 唔會刷新呢啲工作階段。存取 token 會喺一小時後過期，並且冇刷新 token。提供者身份 token 通常只有幾分鐘嘅有效期，所以保留舊嘅 `TUIST_OIDC_TOKEN` 唔係續期策略：對於執行超過一小時嘅作業，請喺 Tuist 工作階段過期前請求新嘅身份 token 並重新登入。移除政策會停止新嘅交換，但已經簽發嘅存取 token 會保持有效直到過期。

Tuist 會喺專用嘅大小限制快取中，將提供者嘅簽名密鑰快取最多 15 分鐘。條目可能會提早被逐出並重新獲取。失敗嘅獲取唔會被快取。如果你嘅提供者輪換密鑰，佢應該喺使用新密鑰簽名 token 前至少 15 分鐘喺其 JWKS 中發佈新密鑰，因為用唔喺快取集合中嘅密鑰簽名嘅 token 會被拒絕，直到快取過期。冇密鑰 ID (`kid`) 嘅 token 只有喺 JWKS 包含單一合格簽名密鑰時先會被接受。當 JWKS 中存在密鑰 ID 時，佢必須係最多 256 位元組嘅字串。

> [!NOTE]
> `TUIST_OIDC_TOKEN` 係通用 token 輸入，唔係用嚟繞過伺服器信任嘅方法。佢會優先於 CI 供應商偵測，而伺服器依然只會接受內建供應商同符合信任政策嘅身份。唔好將身份 token 放入 `TUIST_TOKEN`，因為佢預期嘅係 Tuist 憑證。

如果交換失敗，請檢查發行者、接收者，以及政策中嘅每個宣告是否完全符合 token，JWKS URL 是否提供咗簽署 token 嘅密鑰，政策係咪未被移除，同埋 `TUIST_OIDC_ACCOUNT` 係咪命名咗擁有該專案嘅帳戶。為咗避免暴露邊啲身份受信任，Tuist 會對所有呢啲情況返回相同嘅錯誤。

### AI 代理平台 {#ai-agent-platforms}

此 **AI 代理平台（Workload Authorization Grant）** 此模板會建立另一種政策。它信任代理平台（例如 Claude Managed Agents），其代理透過 MCP 伺服器以 Workload Authorization Grants 換取帳戶的唯讀存取權，而非 CI 存取權。它需要一個發行者 URL 及至少一個由平台簽署的 claim（例如 `tenant`）：Tuist 會探索發行者的金鑰，並要求發送至此實例的授權，且其 `aud_tenant` 必須指定該帳戶。請參閱 [AI 代理平台上嘅代理](/en/docs/guides/features/agentic-coding/mcp#workload-authorization-grants).

### Bitrise {#bitrise}

Bitrise 構建透過信任政策進行驗證。Bitrise 身份權杖所指嘅 repository 嚟自 Bitrise app 嘅設定，任何 app 管理員都可以將佢設定為任何 repository，所以 Tuist 唔會為 Bitrise 按 repository 授予存取權限。相反，請信任你自己嘅 Bitrise workspace 或 app：

1. 喺 Bitrise 嘅以下位置搵你嘅 workspace slug： **Workspace 設定**, 或者喺專案 URL 入面搵你嘅 app slug。
2. 建立一個信任政策，發行者為 `https://token.builds.bitrise.io`，JWKS URL 為 `https://token.builds.bitrise.io/.well-known/jwks`，audience 為 `tuist`，並包含命名你嘅 workspace 或 app 嘅 claims，例如 `{"workspace_slug": "<workspace-slug>"}`, `{"app_slug": "<app-slug>"}`，或 `{"sub": "app:<app-slug>:workflow:<workflow>"}`。如果 Bitrise 政策冇指定呢兩項其中一項，Tuist 就會拒絕。
3. 喺 Bitrise workflow 入面，加入 **Get OIDC Identity Token** 步驟，audience 設為 `tuist`，並將 `TUIST_OIDC_ACCOUNT` 設為你嘅 Tuist 帳戶 handle。

> [!重要]
> 直至 2027 年 1 月 10 日，我哋聯絡過嘅少數帳戶喺未設定 `TUIST_OIDC_ACCOUNT` 嘅情況下，其 Bitrise 建置仍然可以存取與佢哋 Bitrise 應用程式名稱對應嘅 GitHub 儲存庫所連接嘅專案。其他所有 Bitrise 建置都需要信任政策，而由 2027 年 1 月 11 日起，佢哋嘅建置亦同樣需要。

同其他信任政策一樣，匹配嘅 Bitrise 構建會獲得帳戶內所有現有同未來專案嘅 CI 存取權限，包括快取寫入。唔好依賴 `repository_*`, `branch` 或 `workflow` claims，因為 Bitrise 用戶可以自己選擇佢哋嘅值。如果 app 會構建嚟自 fork 嘅 pull request，請同時加入 `from_fork` claim，並使用你自己其中一個構建嘅權杖所攜帶嘅準確值，咁其他人代碼嘅構建就唔會匹配。設定 `TUIST_OIDC_ACCOUNT` 需要 Tuist 4.215.0 或之後版本、`tuist_ex` 或 Gradle plugin；請為成個 workflow 設定，例如喺 `bitrise.yml` 嘅 `app: envs:` 之下.

### Fly.io Machines {#flyio-machines}

[Fly.io 支援 OIDC 工作負載身份](https://docs.fly.io/reference/openid-connect/). Machine 可以從其本地 `/.fly/api` Unix socket 請求短期、已簽署嘅身份 token，而唔需要 Fly API token 或長期 Tuist 秘密。Fly token 識別嘅係組織同應用程式，而唔係原始碼儲存庫，所以請使用信任政策，而唔係連接 GitHub 儲存庫：

1. 從你嘅 Fly Machine 內部發出嘅身份 token 取得發行者 (`iss`)、組織 ID (`org_id`) 同應用程式 ID (`app_id`)。發行者係 `https://oidc.fly.io/<organization-slug>`。請使用數字 ID，而唔係組織或應用程式名稱。
2. [建立信任政策](#create-a-trust-policy) 使用 **Fly.io Machines** 範本，並輸入組織 slug 同兩個數字 ID。佢會填入下方嘅值並將 ID 保留為字串。你亦可以使用以下方法手動輸入 **自訂供應商**; 並喺宣告中保留 ID 周圍嘅引號。

   | 欄位 | 值 |
   | --- | --- |
   | 發行者 URL | `https://oidc.fly.io/<organization-slug>` |
   | JWKS URL | `https://oidc.fly.io/<organization-slug>/.well-known/jwks` |
   | 接收者 | `tuist` |
   | 宣告 | `{"org_id": "<organization-id>", "app_id": "<application-id>"}` |

3. 喺 Machine 內部，將 `TUIST_OIDC_ACCOUNT` 設定為擁有該專案嘅 Tuist 帳戶 handle（唔係 Fly 組織 slug），請求接收者為 `tuist` 嘅 token，並使用 `TUIST_OIDC_TOKEN` 將其傳遞俾 `tuist auth login`:

```bash
set -euo pipefail
export TUIST_OIDC_ACCOUNT="my-tuist-account"

TUIST_OIDC_TOKEN="$(curl --fail --silent --show-error \
  --unix-socket /.fly/api \
  -X POST http://localhost/v1/tokens/oidc \
  -H 'Content-Type: application/json' \
  --data '{"aud":"tuist"}')"
export TUIST_OIDC_TOKEN

tuist auth login
unset TUIST_OIDC_TOKEN
```

對於初始設定，你可以喺匯出 token 之後同取消設定之前，僅喺本地檢查身份欄位。呢個會解碼宣告以進行設定；Tuist 會喺驗證期間獨立驗證簽名：

```bash
python3 - <<'PY'
import base64, json, os
payload = os.environ["TUIST_OIDC_TOKEN"].split(".")[1]
claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
print(json.dumps({key: claims[key] for key in ("iss", "org_id", "app_id")}, indent=2))
PY
```

唔好印出或提交 token 本身。授權 Fly 應用程式中嘅每個 Machine 都可以驗證 Tuist 帳戶中所有現有同未來嘅專案。為每個額外嘅應用程式建立獨立嘅政策。Fly 身份 token 大約十分鐘後過期，所以喺長時間運行嘅 Machine 上，請請求新嘅 token 並喺一小時嘅 Tuist 工作階段過期前再次運行 `tuist auth login`。

### OIDC token 範圍 {#oidc-token-scopes}

OIDC 權杖會獲授予 `ci` 範圍群組。對於 GitHub Actions 同 CircleCI，這會提供對連結至儲存庫嘅所有專案嘅存取權限。對於已連結嘅 Amp 工作區、已連結嘅 Claude Code 環境、Devin 工作階段同工作負載身份信任政策（包括 Bitrise 嘅政策），這會提供對所選帳戶擁有嘅所有現有及未來專案嘅存取權限，而不會授予專案建立、專案管理、執行器管理或帳戶成員管理權限。請參閱 [範圍群組](#scope-groups) 以了解 `ci` 範圍包含嘅詳細資訊。

> [!TIP]
> **安全性優勢**
>
> OIDC 驗證比長期 token 更安全，因為：
> - 無需輪換或管理秘密
> - Token 係短期嘅
> - 驗證綁定到你嘅儲存庫身份或明確授權嘅工作負載身份


## Gradle 外掛程式驗證 {#gradle-plugin-authentication}

Gradle 外掛程式使用 Tuist CLI 驗證狀態，並且唔會定義獨立嘅登入流程。使用 CLI 驗證一次，外掛程式就會重用呢啲憑證。喺 CI 上，佢亦可以喺冇 CLI 嘅情況下使用 OIDC 驗證，如下所述。

對於專案同伺服器設定，包括 `project` 同 `url`，請使用標準嘅 <.localized_link href="/references/tuist-toml">tuist.toml 參考</.localized_link>.

對於本地使用，請運行：

```bash
tuist auth login
```

對於 CI，請使用以下其中一種：

- <.localized_link href="/guides/server/authentication#setting-up-oidc-authentication">OIDC 驗證</.localized_link>（可用時建議使用）
- 透過 `TUIST_TOKEN` 進行<.localized_link href="/guides/server/authentication#continuous-integration">帳戶 token 驗證</.localized_link>

使用 OIDC 時，plugin 唔需要登入步驟，runner 上亦唔需要 Tuist CLI。喺 GitHub Actions（設有 `permissions: id-token: write`）同 CircleCI 上，配合 [Bitrise 信任政策](#bitrise)，喺一個 [Devin 工作階段](#devin-sessions)，或者配合嚟自 <.localized_link href="/guides/server/authentication#workload-identity-trust-policies">workload identity 信任政策</.localized_link> 嘅 `TUIST_OIDC_TOKEN` 同 `TUIST_OIDC_ACCOUNT`，當既冇 `TUIST_TOKEN` 亦冇儲存嘅憑證時，plugin 會自行交換身份權杖。佢會將 session 保留喺構建嘅記憶體中，並永遠唔會寫入憑證檔案。`TUIST_TOKEN` 優先於儲存嘅憑證，而兩者都優先於 OIDC。

對於自架 Tuist 伺服器，請喺 `tuist.toml` 入面定義伺服器 URL（例如 `url = "https://tuist.your-company.com"`），然後執行標準登入流程。URL 會從外掛程式使用嘅同一個設定檔案解析。

設定好認證之後，就可以如常執行你嘅 Gradle 快取指令同工作。

## 帳戶權杖 {#account-tokens}

對於唔支援 OIDC 嘅 CI 環境，或者當你需要對權限進行精細控制時，可以使用帳戶權杖。帳戶權杖允許你準確指定權杖可以存取邊啲範圍同專案。

### 建立帳戶權杖 {#creating-an-account-token}

建立帳戶權杖最簡單嘅方法係透過 Dashboard：

1. 喺 Tuist Dashboard 開啟組織。
2. 前往 **設定** > **Token**.
3. 選擇 **產生權杖**.
4. 選擇名稱、可選嘅到期日、專案存取權限，以及權杖需要嘅範圍。
5. 喺關閉對話框之前，請複製產生嘅權杖值。權杖值只會顯示一次。

你亦可以從 CLI 建立帳戶權杖，呢個方法對編寫腳本或自動化非常有用：

```bash
tuist account tokens create account-handle \
  --scopes account:cache:write project:cache:read project:cache:write \
  --name ci-cache-token \
  --expires 1y
```

> [!重要]
> 將 `account-handle` 替換為擁有你想讓權杖存取嘅專案嘅帳戶 handle。呢個可以係組織帳戶，唔一定係你嘅個人帳戶。

指令接受以下選項：

| 選項 | 說明 |
| --- | --- |
| `--scopes` | 必填。以空格分隔嘅範圍清單，用於授予權杖。 |
| `--name` | 必填。權杖嘅唯一識別碼（1-32 個字元，僅限英數字、連字號同底線）。 |
| `--expires` | 選填。權杖嘅到期時間。使用類似 `30d`（日）、`6m`（月）或 `1y`（年）嘅格式。如果未指定，權杖永遠唔會過期。 |
| `--projects` | 將權杖限制為特定專案 handle。如果未指定，權杖可以存取所有專案。 |

### 可用範圍 {#available-scopes}

| 範圍 | 說明 |
| --- | --- |
| `account:audit_log:read` | 查閱帳戶嘅<.localized_link href="/guides/server/accounts-and-projects#audit-log">審計日誌</.localized_link>。Token 需要所有專案的存取權限。 |
| `account:cache:read` | 下載帳戶範圍嘅快取二進位檔 |
| `account:cache:write` | 上傳帳戶範圍嘅快取二進位檔 |
| `account:members:read` | 讀取帳戶成員 |
| `account:members:write` | 管理帳戶成員 |
| `account:pulse:write` | 使用權杖作為 DSN 金鑰，透過 Sentry SDK 將錯誤傳送至帳戶嘅 Pulse |
| `account:registry:read` | 從 Swift 套件 Registry 讀取 |
| `account:registry:write` | 發佈至 Swift 套件 Registry |
| `account:remote_builds:write` | 啟動、追蹤同取消帳戶專案嘅<.localized_link href="/guides/features/remote-builds">遠端建置</.localized_link>，而無需管理執行器設定檔、密碼或磁碟區 |
| `account:runners:read` | 讀取 Runner 作業、工作流程、設定檔同磁碟區 |
| `account:runners:write` | 管理 Runner 設定檔同刪除 Runner 磁碟區 |
| `account:sandboxes:write` | 建立沙盒並喺其中執行指令，猶如帳戶成員咁 |
| `account:secrets:read` | 列出帳戶嘅<.localized_link href="/guides/features/remote-builds#secrets">金庫</.localized_link>、入面嘅機密、接收方同埋日誌。絕不顯示數值 |
| `account:secrets:write` | 建立同刪除帳戶嘅金庫、更改機密數值、刪除機密，同埋解除金庫連接。只有已登入嘅用戶先可以新增機密或連接金庫 |
| `project:previews:read` | 下載預覽 |
| `project:previews:write` | 上傳預覽 |
| `project:admin:read` | 讀取專案及其設定 |
| `project:admin:write` | 建立、更新同刪除專案。建立專案需要擁有所有專案存取權限嘅 token |
| `project:cache:read` | 下載快取二進位檔 |
| `project:cache:write` | 上載已快取嘅二進位檔，並清理遠端快取 |
| `project:bundles:read` | 檢視 bundle |
| `project:bundles:write` | 上傳 bundle |
| `project:tests:read` | 讀取測試結果 |
| `project:tests:write` | 上傳測試結果 |
| `project:builds:read` | 讀取建置分析 |
| `project:builds:write` | 上傳建置分析 |
| `project:runs:read` | 讀取指令執行，不包括其工作階段封存 |
| `project:runs:write` | 建立及更新指令執行，並下載其工作階段封存 |

### 範圍群組 {#scope-groups}

範圍群組提供咗一個方便嘅方法，用單一識別碼授予多個相關範圍。當使用範圍群組時，佢會自動展開以包含所包含嘅所有個別範圍。

`ci` 群組同 CI OIDC 驗證可以讀寫遠端快取。由 2027 年 1 月 4 日起，佢哋將無法清理快取，所以請從 CI 管道中移除 `tuist clean --remote`：`tuist cache` 只會上載缺失嘅內容。如需主動清理，請使用專案 token，或帶有 `project:cache:write` 權限範圍建立嘅帳戶 token。

| 範圍群組 | 包含嘅範圍 |
| --- | --- |
| `ci` | `account:cache:write`, `project:cache:write`, `project:previews:write`, `project:bundles:write`, `project:tests:write`, `project:builds:write`, `project:runs:write` |
| `mcp` | `project:cache:read`, `project:previews:read`, `project:bundles:read`, `project:tests:read`, `project:builds:read`, `project:runs:read` |

### 持續整合 {#continuous-integration}

對於唔支援 OIDC 嘅 CI 環境，請建立帶有 `ci` 範圍群組嘅帳戶 token，以驗證你嘅 CI 工作流程。喺儀表板中，請選擇 **CI** 產生 token 時嘅預設值。

你亦可以從 CLI 建立相同嘅 token：

```bash
tuist account tokens create account-handle --scopes ci --name ci
```

這會建立一個包含典型 CI 操作所需所有範圍嘅 token（快取、預覽、bundle、測試、建置同執行）。將產生嘅 token 作為 secret 儲存喺你嘅 CI 環境中，並將其設定為 `TUIST_TOKEN` 環境變數。

### 管理帳戶 token {#managing-account-tokens}

開啟 **設定** > **Token** 喺帳戶儀表板中檢視帳戶 token、檢查 token 嘅範圍同專案存取權限，以及喺輪換時撤銷 token。

列出帳戶嘅所有 token：

```bash
tuist account tokens list account-handle
```

按名稱撤銷 token：

```bash
tuist account tokens revoke account-handle ci-cache-token
```

### 使用帳戶 token {#using-account-tokens}

帳戶 token 應被定義為環境變數 `TUIST_TOKEN`:

```bash
export TUIST_TOKEN=your-account-token
```

> [!TIP]
> **何時使用帳戶 token**
>
> 喺以下情況使用帳戶 token：
> - 喺唔支援 OIDC 嘅 CI 環境中進行驗證
> - 精細控制 token 可以執行嘅操作
> - 可以存取帳戶內多個專案嘅 token
> - 自動過期嘅限時 token
