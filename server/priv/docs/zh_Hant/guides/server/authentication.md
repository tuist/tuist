---
{
  "title": "身分驗證",
  "titleTemplate": ":title | Server | Guides | Tuist",
  "description": "瞭解如何從 CLI 向 Tuist 伺服器進行身分驗證。"
}
---
# 驗證 {#authentication}

若要與伺服器互動，CLI 需要使用 [Bearer 驗證](https://swagger.io/docs/specification/authentication/bearer-authentication/)。CLI 支援以使用者、帳號身分進行驗證，或使用 OIDC token。

## 以使用者身分 {#as-a-user}

在本機上使用 CLI 時，建議以使用者身分進行驗證。若要進行使用者驗證，請執行以下指令：

```bash
tuist auth login
```

此指令會引導你完成網頁版驗證流程。驗證完成後，CLI 會將長期有效的 refresh token 和短期有效的 access token 儲存在 `~/.config/tuist/credentials` 目錄下。該目錄中的每個檔案代表你進行驗證的網域，預設應為 `tuist.dev.json`。該目錄儲存的資訊屬於機密，因此 **請務必妥善保管**.

CLI 在向伺服器發送請求時會自動查詢憑證。如果 access token 已過期，CLI 會使用 refresh token 來取得新的 access token。

> [!NOTE]
> 如果你的組織使用單一登入，請在瀏覽器中選擇企業登入選項並輸入你的工作電子郵件地址。Tuist 可從你現有的組織成員資格或<.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">已驗證的登入電子郵件網域</.localized_link>找出提供者.

## OIDC token {#oidc-tokens}

對於支援 OpenID Connect (OIDC) 的 CI 環境，Tuist 可以自動進行驗證，無需管理長期有效的 secret。在支援的 CI 環境中執行時，CLI 會自動偵測 OIDC token 提供者，並將 CI 提供的 token 交換為 Tuist access token。

### 支援的提供者 {#supported-ci-providers}

Tuist 可識別以下 CI 提供者，並透過你的儲存庫連線將其 token 對應至專案：

- GitHub Actions
- CircleCI

[Amp](#amp-orbs) orb 會透過你連線至 Tuist 帳號的 Amp 工作區進行驗證， [Claude Code 工作階段](#claude-code-sessions) 透過你連線以在 Tuist Sandbox 上執行的 Claude Code 環境，以及 [Devin 工作階段](#devin-sessions) 透過在 Tuist Sandbox 上執行它們的 Devin 整合。

任何其他簽發 OpenID Connect token 的身分提供者，皆可透過 [工作負載身分信任政策](#workload-identity-trust-policies) 進行驗證，你只需為帳號中所有現有及未來的專案設定一次，例如 [Bitrise](#bitrise) 或 [Fly.io Machines](#flyio-machines).

### 設定 OIDC 驗證 {#setting-up-oidc-authentication}

針對 GitHub Actions 和 CircleCI：

1. **將你的儲存庫連線至 Tuist**: 請按照<.localized_link href="/guides/integrations/gitforge/github">GitHub 整合指南</.localized_link>將你的 GitHub 儲存庫連線至 Tuist 專案。

2. **授予身分 token**: 在 GitHub Actions 中，請為 job 授予 `permissions: id-token: write` 權限；在 CircleCI 中，請為專案啟用 OIDC。從 Tuist 4.218.0 開始，當 CLI 未登入且未設定 `TUIST_TOKEN` 時，它會偵測 CI 環境並在首次請求時交換身分權杖，因此不需要登入步驟。較早的版本需要先執行 `tuist auth login`，你仍然可以執行此命令來明確登入，並在交換被拒絕時提早失敗。

請參閱<.localized_link href="/guides/integrations/continuous-integration">持續整合指南</.localized_link>以取得特定提供者的設定範例。

### Amp orbs {#amp-orbs}

[Amp](https://ampcode.com) orb 可以簽發 OIDC token 來識別其 Amp 工作區。只需將工作區連線至你的 Tuist 帳號一次，該工作區中任何 orb 的 Tuist CLI 和 `tuist_ex` Mix 任務就會自動登入，無需儲存的 token 或登入步驟：

1. 找出 ID：在 orb 中執行的工作區執行緒中，執行 `echo $AMP_WORKSPACE_ID $AMP_PROJECT_ID`.
2. 在你的 Tuist 帳號中，開啟 **設定 → 整合**, 選取 **連線工作區** 在 Amp 卡片上，並貼上工作區 ID。若僅允許單一 Amp 專案的 orb，請同時貼上其專案 ID。你必須是帳戶管理員或擁有者。
3. 在工作區的 orb 中使用 Tuist。當未登入時，CLI 或 Mix 任務會偵測 orb，使用 `amp orb id-token --audience https://tuist.dev` 產生憑證，並將其交換為 Tuist 工作階段。`tuist auth login` 和 `mix tuist.login` 會明確執行相同的交換程序。

如同 [Amp 的 OIDC 指南](https://ampcode.com/manual/orbs/oidc)，Tuist 會驗證每個憑證上 Amp 的簽章，且僅在以下條件下接受：其 audience 為 `https://tuist.dev`、`token_use` 為 `exchanged`、`workspace_id` 符合已連線的工作區，且若連線僅限於特定專案，其 `project_id` 須符合該專案。其 `sub` 必須命名為相同的工作區，若為專案連線則須命名為相同的專案，如同這些宣告：`workspace:<workspace-id>:project:<project-id>:…`，這是 `amp orb id-token` 預設產生的值。

連線所允許的每個 orb 都會獲得該帳號擁有之所有現有和未來專案的 CI 存取權限，包括快取上傳。它還會獲得 `account:sandboxes:write` 範圍，因此可以建立<.localized_link href="/guides/features/sandboxes">sandbox</.localized_link>並在裡面執行命令，就像帳號的成員一樣，例如從 Linux orb 在 macOS sandbox 上進行建置。它還會獲得 `account:remote_builds:write` 範圍，因此可以使用 `tuist xcodebuild --remote` 或 `tuist gradle --remote` 啟動帳號專案的<.localized_link href="/guides/features/remote-builds">遠端建置</.localized_link>、追蹤並取消它們，但不能變更 runner profile、機密或 volume。請僅連線你信任其成員擁有該存取權限的工作區。請仔細檢查 ID：Tuist 無法確認你屬於你連線的工作區。如果工作區連線到多個 Tuist 帳號，orb 必須將 `TUIST_OIDC_ACCOUNT` 設定為要登入的帳號；在 Amp 專案的環境中設定它也可以將登入固定到你的帳號。工作區外部的執行緒沒有工作區身分，因此無法使用連線。從 Amp 卡片中中斷工作區連線以停止新的登入；已發出的工作階段會保持有效，直到一小時後過期。工作階段不需要重新整理權杖：當權杖即將過期時，orb 中的 CLI 會鑄造新的 Amp 權杖並再次交換，因此長時間執行的 orb 在工作區連線期間會保持登入狀態。

連線工作區前建立的 Amp 發行者信任政策，在設定 `TUIST_OIDC_ACCOUNT` 時仍會繼續運作.

### Claude Code 工作階段 {#claude-code-sessions}

自行託管環境中的每個 Claude Code 雲端工作階段都帶有 Anthropic 簽署的身分憑證 (`CLAUDE_CODE_SESSION_ACCESS_TOKEN`)。在你<.localized_link href="/guides/features/sandboxes/claude#claude-code">連線以在 Tuist 沙箱上執行</.localized_link>的環境中，Tuist 會將其作為 `TUIST_OIDC_TOKEN` 傳遞給工作階段，因此 Tuist CLI 和 `tuist_ex` Mix 任務會自動登入。

Tuist 會驗證 Anthropic 的簽名，並僅在權杖是工作階段權杖（`ccr:role` 為 `session_worker`）且其環境（在其 audience 中命名）已連線至 Tuist 帳號並啟用時，才接受該權杖。已連線環境的每個工作階段都會獲得該帳號擁有之所有現有和未來專案的 CI 存取權限，包括快取上傳，並且可以建立和使用帳號的 sandbox 以及啟動其遠端建置，就像帳號的成員一樣。因此，你的 Claude 組織允許使用該環境的任何人都可以發布到你的快取、啟動 sandbox（例如用於建置的 Mac），以及啟動遠端建置。工作階段的 Tuist 工作階段會在一小時後或其身分權杖到期時過期，以先到者為準；該權杖是工作階段啟動時使用的權杖，預設持續四小時，因此較長的工作階段會失去 Tuist 存取權限，直到其下一則訊息在新的 runner 上恢復為止。中斷連線或停用環境以停止新的登入。

### Devin 工作階段 {#devin-sessions}

每個 Devin 工作階段都有一個由 Devin 簽署的身分權杖。在 Tuist 於你的 <.localized_link href="/guides/features/sandboxes/devin">Devin 整合</.localized_link>之 `tuist-linux` 和 `tuist-macos` 前哨站上執行的工作階段中，Tuist CLI 和 Gradle 外掛程式會找到該工作階段的權杖，將其與 Devin 交換為以 Tuist 為對象的權杖，並自行登入，而不需要儲存的權杖或登入步驟。

Tuist 會驗證 Devin 的簽名，並僅在其 audience 為 `tuist`、其 Devin 組織是連線至 Tuist 帳號的組織，且 Tuist 為其工作階段執行 sandbox 時，才接受該權杖。該工作階段會獲得該帳號擁有之所有現有和未來專案的 CI 存取權限，包括快取上傳，但無法存取 sandbox 或遠端建置，因為你的 Devin 組織允許啟動工作階段的任何人都會存取它。中斷 Devin 連線以停止新的登入；已發出的工作階段會保持有效，直到一小時後過期。

### 工作負載身分信任政策 {#workload-identity-trust-policies}

信任政策允許來自其他身分提供者（例如部署平台、Kubernetes 叢集或自行管理的 CI 系統）的工作負載，在沒有長期有效 Tuist 祕密的情況下存取專案。提供者必須：

- 可透過公開位址的 HTTPS 存取。Tuist 不會追蹤重新導向，也不會連線到私人或內部網路位址，包括來自自行託管的 Tuist 伺服器。
- 發行使用非對稱金鑰簽署的 JWT，例如 `RS256` 或 `ES256`。未簽署的憑證和使用共用祕密簽署的憑證（如 `HS256` 及類似演算法）將被拒絕。
- 在固定的 HTTPS URL 上將其簽署金鑰發布為 JSON Web Key Set (JWKS)。回應必須最多為 64 KiB，且最多包含 20 個金鑰。
- 在每個憑證中包含過期時間 (`exp`)。

GitHub Actions 和 CircleCI 的發行者保留給上述基於儲存庫的流程使用，不能用於信任政策中。

> [!NOTE]
> 對於自行託管的部署，請在設定工作負載身分或將作業遷移至它們之前，套用資料庫遷移並升級每個提供服務的 Tuist 伺服器副本。然後將 CLI 或 Elixir 整合升級至支援 `TUIST_OIDC_TOKEN` 和 `TUIST_OIDC_ACCOUNT` 的版本。現有的 GitHub Actions 和 CircleCI 作業會繼續使用基於儲存庫的授權，且不需要帳號代號。在切換生產作業之前，請使用預期的工作負載驗證短期權杖交換和快取操作。若要停止新的交換，請移除該政策；已發行的 Tuist 存取權杖最多需要一小時才會過期。刪除政策不會立即撤銷這些權杖。

#### 建立政策 {#create-a-trust-policy}

在 Tuist 儀表板中，開啟你帳戶的 **設定** > **驗證** ，並找到 **工作負載身分** 區段。你必須是帳戶管理員（或個人帳戶的擁有者）。每個帳戶最多可以有 20 個政策。設定一次身分即可獲得帳戶範圍的 CI 存取權；無需選取專案。

使用旁邊的開關 **工作負載身分** 以開啟政策表單。當帳戶有已儲存的身分时，開關預設為開啟，並在儲存後保持開啟。對於沒有身分的帳戶，開關預設為關閉。此區段顯示在 **SCIM 佈建** 下方（適用於組織）。隱藏表單會保留你的草稿，且不會停用工作負載驗證：已儲存的身分卡片和設定文件連結仍會保持可見。每張卡片顯示身分的名稱、發行者與 JWKS URL、audience、確切的 JSON 宣告、帳戶範圍的範圍及建立時間。使用卡片上的動作來移除身分。

選擇 **自訂供應商** 以手動輸入下方欄位，或 **Fly.io Machines** 以根據你的組織代稱及數字格式的組織與應用程式 ID 自動產生這些欄位。Fly 範本會將產生的發行者、JWKS URL 和宣告保留在 **進階設定**. 下以便編輯。變更範本或輔助值會保留你手動編輯過的欄位。如果你的發行者、JWKS URL 或宣告覆蓋了範本，Tuist 會展開 **進階設定** 並顯示警告，以便你檢閱即將儲存的原則。切換回 **自訂供應商** 以在不使用 Fly 輔助工具的情況下繼續。範本僅會填入設定，不會改變 Tuist 驗證權杖的方式。

| 欄位 | 說明 |
| --- | --- |
| 名稱 | 用於識別原則的標籤，在帳戶內必須是唯一的。 |
| 發行者 URL | 權杖的 `iss` 宣告。必須完全相符，包含任何尾隨斜線。 |
| JWKS URL | 提供者簽章金鑰的 HTTPS URL。Tuist 會直接使用此 URL，且不會讀取提供者的 OpenID Connect 探索文件，因此請從提供者的文件或 `<issuer>/.well-known/openid-configuration` 複製 `jwks_uri`。. |
| 受眾 | 權杖必須為其發行的受眾，預設為 `tuist`。權杖的 `aud` 必須等於該值，或者當 `aud` 為清單時必須包含該值。請使用僅 Tuist 接受的值，以免為其他服務發行的權杖在此被重播。 |
| 聲明 | 包含 1 到 10 個權杖必須包含的宣告之 JSON 物件，例如 `{"sub": "system:serviceaccount:ci:builder"}`。JSON 輸入限制為 8 KiB。值必須是字串、帶正負號的 64 位元整數或布林值，且必須完全相符，包含其類型：`"123"` 不等於 `123`。不允許巢狀物件、清單以及時間或權杖宣告，例如 `iss`, `aud`, `exp`, `nbf`, 、`iat` 和 `jti`。 |

每項原則會授予 CI 存取 **該帳戶擁有之所有目前與未來專案的權限，**, 無需選取個別專案。你可以在建立第一個專案前設定身分。這不會授予帳戶管理權限或存取其他帳戶的權限。

任何能夠取得具有相符宣告之權杖的工作負載，都可以存取所有這些專案，因此請選擇提供者保證且無人可以重複使用的宣告。優先使用穩定的數字 ID，而非可能在刪除後重新命名或重新註冊的名稱。

> [!WARNING]
> 在共用身分提供者上，請將原則繫結至你的組織或租用戶 **以及** 預期的應用程式、專案或服務帳戶。僅使用 `main` 等分支名稱、`production` 等環境或通用角色並不足以構成身分界線：另一個租用戶可能會取得具有相同值的權杖。例如，GitLab.com 的原則必須包含預期專案的穩定 `project_id`，而不僅是 `ref`。相符的權杖會授予全帳戶的 CI 存取權，包含快取寫入，因此信任不相關工作負載的原則可能會導致快取中毒。

Tuist 僅在檢查發行者、受眾、到期日、生效時間 (允許最多 60 秒的時脈偏差) 以及每個宣告後，才會為自身 JWKS URL 包含簽署該權杖之金鑰的原則授予存取權。發行的每小時 CI 權杖是全帳戶有效的，而非專案 ID 的快照：它包含在發行後建立或轉入該帳戶的專案。專案授權仍需要目前的帳戶所有權，因此將專案轉出會移除其在該帳戶權杖下的存取權。

#### 驗證工作負載 {#authenticate-a-workload}

1. 向你的提供者要求具有原則受眾的身分權杖。
2. 將 `TUIST_OIDC_TOKEN` 設定為該權杖，並將 `TUIST_OIDC_ACCOUNT` 設定為擁有該專案之 Tuist 帳戶的代稱。每個信任原則交換都需要此帳戶。它僅用於選取查詢位置，本身不會授予任何權限。
3. 執行 Tuist。當沒有 `TUIST_TOKEN` 或有效的儲存憑證可用時，CLI 和 Elixir 整合會自動交換權杖。`tuist auth login` 和 `mix tuist.login` 會明確執行相同的交換。

產生的 Tuist 存取權杖僅具有 `ci` 範圍群組，並涵蓋所選帳戶擁有之所有目前與未來的專案。如果帳戶中有超過 20 項原則相符於同一權杖，或使用了超過兩個不同的 JWKS URL，則交換會失敗。

Tuist 不會重新整理這些工作階段。存取權杖會在一個小時後過期，且沒有重新整理權杖。提供者的身分權杖通常僅有幾分鐘的有效期限，因此保留舊的 `TUIST_OIDC_TOKEN` 並非續約策略：對於執行時間超過一小時的工作，請在 Tuist 工作階段過期前要求新的身分權杖並重新登入。移除原則會停止新的交換，但已發行的存取權杖在過期前仍保持有效。

Tuist 會在專用的大小限制快取中，將提供者的簽章金鑰快取最多 15 分鐘。項目可能會被較早逐出並重新取得。失敗的取得不會被快取。如果你的提供者輪換金鑰，應在簽署權杖前至少 15 分鐘將其新金鑰發布至 JWKS，因為在快取過期前，使用不在快取集合中的金鑰簽署的權杖會被拒絕。沒有金鑰 ID (`kid`) 的權杖僅在 JWKS 包含單一合格簽章金鑰時才會被接受。當 JWKS 中存在金鑰 ID 時，它必須是最多 256 位元組的字串。

> [!NOTE]
> `TUIST_OIDC_TOKEN` 是通用的權杖輸入，並非規避伺服器信任的方式。它的優先級高於 CI 供應商偵測，且伺服器仍只接受內建供應商和具有相符信任原則的身分。請勿將身分權杖放入 `TUIST_TOKEN`，因為它需要的是 Tuist 憑證。

如果交換失敗，請檢查發行者、受眾以及原則中的每個聲明是否與權杖完全相符，JWKS URL 是否提供簽署該權杖的金鑰，原則是否未被移除，以及 `TUIST_OIDC_ACCOUNT` 是否指定了擁有該專案的帳戶。為避免暴露哪些身分受信任，Tuist 對所有這些情況都會返回相同的錯誤。

### AI 代理平台 {#ai-agent-platforms}

此 **AI 代理平台 (Workload Authorization Grant)** 此範本會建立另一種政策。它信任代理平台 (如 Claude Managed Agents)，其代理會透過 MCP 伺服器交換 Workload Authorization Grants，以取得帳戶的唯讀存取權，而非用於 CI 存取。它需要一個發行者 URL 及平台簽署的至少一個宣告 (如 `tenant`)：Tuist 會探索發行者的金鑰，並要求發送至此執行個體的授權中，其 `aud_tenant` 需指定該帳戶。請參閱 [AI 代理平台上的代理](/en/docs/guides/features/agentic-coding/mcp#workload-authorization-grants).

### Bitrise {#bitrise}

Bitrise 建置透過信任政策進行驗證。Bitrise 身分權杖所命名的儲存庫來自 Bitrise 應用程式的設定，任何應用程式管理員都可以將其設定為任何儲存庫，因此 Tuist 不會針對 Bitrise 依儲存庫授予存取權。相反地，請信任你自己的 Bitrise 工作區或應用程式：

1. 在 Bitrise 的以下位置找到你的工作區 slug **工作區設定**, 或專案 URL 中的應用程式 slug。
2. 建立一個信任政策，發行者為 `https://token.builds.bitrise.io`，JWKS URL 為 `https://token.builds.bitrise.io/.well-known/jwks`，受眾為 `tuist`，並包含命名你的工作區或應用程式的宣告，例如 `{"workspace_slug": "<workspace-slug>"}`, `{"app_slug": "<app-slug>"}` 或 `{"sub": "app:<app-slug>:workflow:<workflow>"}`。Tuist 會拒絕未指定這些項目的 Bitrise 政策。
3. 在 Bitrise 工作流程中，新增 **取得 OIDC 身分權杖** 步驟，受眾設為 `tuist`，並將 `TUIST_OIDC_ACCOUNT` 設定為你的 Tuist 帳號代號。

> [!IMPORTANT]
> 截至 2026 年 12 月 31 日，我們已聯絡的少數帳戶所執行的 Bitrise 建置，在未設定 `TUIST_OIDC_ACCOUNT` 的情況下，仍可存取與其 Bitrise 應用程式名稱相對應的 GitHub 儲存庫所連接的專案。其他所有 Bitrise 建置皆需要信任政策，而自 2027 年 1 月 1 日起，這些帳戶的建置也將需要信任政策。

與其他信任政策一樣，相符的 Bitrise 建置可獲得該帳號中所有現有和未來專案的 CI 存取權，包括快取寫入。不要依賴 `repository_*`, `branch` 或 `workflow` 宣告，因為 Bitrise 使用者會選擇其值。如果應用程式建置來自 fork 的拉取請求，還請新增 `from_fork` 宣告，並使用你自己其中一個建置的權杖所攜帶的確切值，這樣其他人的程式碼建置就不會相符。設定 `TUIST_OIDC_ACCOUNT` 需要 Tuist 4.215.0 或更新版本、`tuist_ex` 或 Gradle 外掛程式；請為整個工作流程設定，例如在 `bitrise.yml` 的 `app: envs:` 下.

### Fly.io Machines {#flyio-machines}

[Fly.io 支援 OIDC 工作負載身分](https://docs.fly.io/reference/openid-connect/)。Machine 可從本機 `/.fly/api` Unix socket 要求短期且已簽署的身分權杖，無需 Fly API 權杖或長效型 Tuist 憑證。Fly 權杖識別的是組織與應用程式，而非原始碼儲存庫，因此請使用信任原則，而非連線 GitHub 儲存庫：

1. 從 Fly Machine 內部發行的身分權杖中取得發行者 (`iss`)、組織 ID (`org_id`) 和應用程式 ID (`app_id`)。發行者為 `https://oidc.fly.io/<organization-slug>`。請使用數字 ID，而非組織或應用程式名稱。
2. [建立信任原則](#create-a-trust-policy) 使用 **Fly.io Machines** 範本，並輸入組織 slug 和兩個數字 ID。它會填入下方的值，並將 ID 保留為字串。您也可以使用以下方式手動輸入： **自訂供應商**; 在聲明中保留 ID 周圍的引號。

   | 欄位 | 值 |
   | --- | --- |
   | 發行者 URL | `https://oidc.fly.io/<organization-slug>` |
   | JWKS URL | `https://oidc.fly.io/<organization-slug>/.well-known/jwks` |
   | 受眾 | `tuist` |
   | 聲明 | `{"org_id": "<organization-id>", "app_id": "<application-id>"}` |

3. 在 Machine 內部，將 `TUIST_OIDC_ACCOUNT` 設定為擁有該專案的 Tuist 帳戶 handle (而非 Fly 組織 slug)，要求受眾為 `tuist` 的權杖，並使用 `TUIST_OIDC_TOKEN` 將其傳遞給 `tuist auth login`:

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

在初始設定期間，您可以在匯出權杖後、取消設定前，僅在本機檢查身分欄位。這會解碼聲明以供設定使用；Tuist 會在驗證期間單獨驗證簽章：

```bash
python3 - <<'PY'
import base64, json, os
payload = os.environ["TUIST_OIDC_TOKEN"].split(".")[1]
claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
print(json.dumps({key: claims[key] for key in ("iss", "org_id", "app_id")}, indent=2))
PY
```

請勿印出或提交權杖本身。已授權 Fly 應用程式中的每個 Machine 都可以驗證 Tuist 帳戶中所有目前和未來的專案。為每個額外的應用程式建立獨立的原則。Fly 身分權杖會在約十分鐘後過期，因此在長時間執行的 Machine 上，請在一個小時的 Tuist 工作階段過期前，要求新的權杖並再次執行 `tuist auth login`。

### OIDC 權杖範圍 {#oidc-token-scopes}

OIDC 權杖會被授予 `ci` 範圍群組。對於 GitHub Actions 和 CircleCI，這提供對連線至儲存庫的所有專案的存取權限。對於已連線的 Amp 工作區、已連線的 Claude Code 環境、Devin 工作階段以及工作負載身分信任原則（包含 Bitrise 的政策），這提供對所選帳號擁有之所有現有和未來專案的存取權限，而不會授予專案建立、專案管理、runner 管理或帳號成員管理權限。請參閱 [範圍群組](#scope-groups) 以了解 `ci` 範圍包含的詳細資訊。

> [!TIP]
> **安全性優勢**
>
> OIDC 驗證比長效型權杖更安全，原因如下：
> - 無需輪換或管理秘密
> - 權杖為短期有效
> - 驗證與您的儲存庫身分或明確授權的工作負載身分綁定


## Gradle 外掛程式驗證 {#gradle-plugin-authentication}

Gradle 外掛程式使用 Tuist CLI 的驗證狀態，不會定義獨立的登入流程。使用 CLI 驗證一次後，外掛程式將重複使用這些憑證。在 CI 上，它也可以如以下所述，無需 CLI 即可使用 OIDC 進行驗證。

對於專案和伺服器設定，包括 `project` 和 `url`，請使用標準的 <.localized_link href="/references/tuist-toml">tuist.toml 參考</.localized_link>.

在本機使用時，請執行：

```bash
tuist auth login
```

在 CI 上，請使用以下任一方式：

- <.localized_link href="/guides/server/authentication#setting-up-oidc-authentication">OIDC 驗證</.localized_link> (建議在可用時使用)
- 透過 `TUIST_TOKEN` 進行<.localized_link href="/guides/server/authentication#continuous-integration">帳戶權杖驗證</.localized_link>

使用 OIDC 時，外掛程式不需要登入步驟，執行器上也不需要 Tuist CLI。在 GitHub Actions（具有 `permissions: id-token: write`）和 CircleCI 上，透過 [Bitrise 信任政策](#bitrise)，在 [Devin 工作階段](#devin-sessions)，或透過來自<.localized_link href="/guides/server/authentication#workload-identity-trust-policies">工作負載身分信任政策</.localized_link>的 `TUIST_OIDC_TOKEN` 和 `TUIST_OIDC_ACCOUNT`，當不存在 `TUIST_TOKEN` 或儲存的憑證時，外掛程式會自行交換身分權杖。它會將工作階段保留在建置的記憶體中，且永遠不會將其寫入憑證檔案。`TUIST_TOKEN` 優先於儲存的憑證，且兩者皆優先於 OIDC。

對於自行託管的 Tuist 伺服器，請在 `tuist.toml` 中定義伺服器 URL（例如 `url = "https://tuist.your-company.com"`），並執行標準登入流程。該 URL 會從外掛程式使用的同一個設定檔中解析。

設定好驗證後，即可正常執行 Gradle 快取指令與工作。

## 帳戶權杖 {#account-tokens}

對於不支援 OIDC 的 CI 環境，或當你需要對權限進行細粒度控制時，可以使用帳戶權杖。帳戶權杖可讓你精確指定該權杖能存取的範圍和專案。

### 建立帳戶權杖 {#creating-an-account-token}

建立帳戶權杖最簡單的方法是透過儀表板：

1. 在 Tuist 儀表板中開啟組織。
2. 前往 **設定** > **權杖**.
3. 選取 **產生權杖**.
4. 選擇名稱、選擇性的到期日、專案存取權限，以及該權杖所需的範圍。
5. 在關閉對話框前，請複製產生的權杖值。權杖值僅會顯示一次。

你也可以從 CLI 建立帳戶權杖，這對於腳本或自動化非常實用：

```bash
tuist account tokens create account-handle \
  --scopes account:cache:write project:cache:read project:cache:write \
  --name ci-cache-token \
  --expires 1y
```

> [!IMPORTANT]
> 將 `account-handle` 替換為擁有你想讓權杖存取的專案之帳戶識別碼。這可以是組織帳戶，不一定是你的個人帳戶。

該指令接受以下選項：

| 選項 | 說明 |
| --- | --- |
| `--scopes` | 必填。以空格分隔的範圍清單，用於授予權杖權限。 |
| `--name` | 必填。權杖的唯一識別碼（1-32 個字元，僅限英數字、連字號和底線）。 |
| `--expires` | 選填。權杖的到期時間。使用如 `30d`（天）、`6m`（月）或 `1y`（年）的格式。若未指定，權杖永遠不會過期。 |
| `--projects` | 將權杖限制為特定的專案識別碼。若未指定，權杖可存取所有專案。 |

### 可用範圍 {#available-scopes}

| 範圍 | 說明 |
| --- | --- |
| `account:audit_log:read` | 閱讀帳號的<.localized_link href="/guides/server/accounts-and-projects#audit-log">稽核紀錄</.localized_link>。此權杖需要所有專案的存取權限 |
| `account:cache:read` | 下載帳戶範圍的快取二進位檔案 |
| `account:cache:write` | 上傳帳戶範圍的快取二進位檔案 |
| `account:members:read` | 讀取帳戶成員 |
| `account:members:write` | 管理帳戶成員 |
| `account:pulse:write` | 使用權杖作為 DSN 金鑰，透過 Sentry SDK 將錯誤傳送至帳戶的 Pulse |
| `account:registry:read` | 從 Swift 套件登錄表讀取 |
| `account:registry:write` | 發布至 Swift 套件登錄表 |
| `account:remote_builds:write` | 啟動、追蹤並取消帳號專案的<.localized_link href="/guides/features/remote-builds">遠端建置</.localized_link>，而不管理 runner profile、機密或 volume |
| `account:runners:read` | 讀取 runner 作業、工作流程、設定檔和儲存區 |
| `account:runners:write` | 管理 runner 設定檔並刪除 runner 儲存區 |
| `account:sandboxes:write` | 建立沙箱並在其中執行指令，如同帳戶成員一般 |
| `account:secrets:read` | 列出帳戶的<.localized_link href="/guides/features/remote-builds#secrets">保險庫</.localized_link>、其機密、接收方及其日誌。絕不顯示其值 |
| `account:secrets:write` | 建立與刪除帳戶的保險庫、變更機密值、刪除機密，以及中斷保險庫連線。僅限已登入的使用者才能新增機密或連線保險庫 |
| `project:previews:read` | 下載預覽 |
| `project:previews:write` | 上傳預覽 |
| `project:admin:read` | 讀取專案及其設定 |
| `project:admin:write` | 建立、更新及刪除專案。建立專案需要具有所有專案存取權限的權杖 |
| `project:cache:read` | 下載已快取的二進位檔案 |
| `project:cache:write` | 上傳已快取的二進位檔，並清理遠端快取 |
| `project:bundles:read` | 檢視 Bundle |
| `project:bundles:write` | 上傳 Bundle |
| `project:tests:read` | 讀取測試結果 |
| `project:tests:write` | 上傳測試結果 |
| `project:builds:read` | 讀取建置分析 |
| `project:builds:write` | 上傳建置分析 |
| `project:runs:read` | 讀取指令執行，但不包含其工作階段封存檔 |
| `project:runs:write` | 建立及更新指令執行，並下載其工作階段封存檔 |

### 範圍群組 {#scope-groups}

範圍群組提供了一種便捷的方式，可透過單一識別碼授予多個相關範圍。當您使用範圍群組時，它會自動展開以包含其中的所有個別範圍。

`ci` 群組與 CI OIDC 驗證可讀寫遠端快取。自 2027 年 1 月 4 日起，它們將無法清理快取，因此請從 CI 管線中移除 `tuist clean --remote`：`tuist cache` 僅會上傳缺少的內容。若需主動清理，請使用專案權杖，或使用具備 `project:cache:write` 權限範圍的帳號權杖。

| 範圍群組 | 包含的範圍 |
| --- | --- |
| `ci` | `account:cache:write`, `project:cache:write`, `project:previews:write`, `project:bundles:write`, `project:tests:write`, `project:builds:write`, `project:runs:write` |
| `mcp` | `project:cache:read`, `project:previews:read`, `project:bundles:read`, `project:tests:read`, `project:builds:read`, `project:runs:read` |

### 持續整合 {#continuous-integration}

對於不支援 OIDC 的 CI 環境，請建立包含 `ci` 範圍群組的帳戶權杖，以驗證您的 CI 工作流程。在儀表板中，選取 **CI** 產生權杖時的預設選項。

您也可以從 CLI 建立相同的權杖：

```bash
tuist account tokens create account-handle --scopes ci --name ci
```

這會建立一個包含典型 CI 作業所需所有範圍的權杖（快取、預覽、Bundle、測試、建置和執行）。將產生的權杖作為機密儲存在您的 CI 環境中，並將其設定為 `TUIST_TOKEN` 環境變數。

### 管理帳戶權杖 {#managing-account-tokens}

開啟 **設定** > **權杖** 在帳戶儀表板中，以檢視帳戶權杖、檢查權杖的範圍與專案存取權限，並在輪替時撤銷權杖。

若要列出帳戶的所有權杖：

```bash
tuist account tokens list account-handle
```

若要依名稱撤銷權杖：

```bash
tuist account tokens revoke account-handle ci-cache-token
```

### 使用帳戶權杖 {#using-account-tokens}

帳戶權杖應定義為環境變數 `TUIST_TOKEN`:

```bash
export TUIST_TOKEN=your-account-token
```

> [!TIP]
> **何時使用帳戶權杖**
>
> 在以下情況使用帳戶權杖：
> - 在不支援 OIDC 的 CI 環境中進行驗證
> - 精細控制權杖可執行的作業
> - 可存取帳戶內多個專案的權杖
> - 會自動過期的限時權杖
