---
{
  "title": "單一登入",
  "titleTemplate": ":title | 驗證 | 整合 | 指南 | Tuist",
  "description": "了解如何設定單一登入、驗證登入電子郵件網域，以及選擇使用者加入組織的方式。"
}
---
# 單一登入 {#single-sign-on}

Tuist 提供單一登入選項，為你的組織提供額外的帳戶安全保障。

單一登入可從 **驗證** 分頁進行設定。支援 Google Workspace、Okta、Microsoft Entra ID 和自訂 [OAuth 2.0](https://oauth.net/2/) 提供者。

Microsoft Entra ID 是一個 OpenID Connect 提供者，Tuist 會根據你的目錄識別碼為你進行設定。本指南中針對自訂提供者描述的所有內容，包括登入電子郵件網域驗證和註冊，同樣適用於它。

> [!NOTE]
> 單一登入控制成員的驗證方式，以及已驗證的使用者是否可以自動加入。<.localized_link href="/guides/integrations/authentication/scim">跨網域身分管理佈建</.localized_link>控制身分提供者是否可以建立、更新和取消佈建組織成員。對於 Okta，大多數組織會同時設定這兩者。

## 存取運作方式 {#how-access-works}

提供者身分、登入探索和組織註冊是各自獨立的關注點：

- **提供者發行者：** 驗證使用者的提供者組織或授權伺服器。Tuist 在查詢連結身分時，會結合提供者、發行者及穩定的提供者使用者識別碼。對於 Okta，發行者由 Okta 網域表示。對於 Microsoft Entra ID，它衍生自目錄 (租用戶) 識別碼。對於自訂提供者，它由提供者 URL 表示。
- **登入電子郵件網域：** Tuist 用來從一般登入頁面探索 Okta 或自訂提供者的電子郵件網域。一旦經過驗證，它還會確立哪些電子郵件地址可以被信任以進行新帳戶連結和自動註冊。
- **註冊政策：** 決定來自受信任網域的使用者是否需要邀請，或是可以自動加入。
- **佈建：** 獨立於登入流程建立和管理組織成員資格。

當組織儲存了與目前不同的發行者（包括重新啟用過去使用過的發行者）時，Tuist 會移除在該發行者下連結的身分，除非其電子郵件屬於組織的信任登入電子郵件網域。當身分被移除的成員下次透過該提供者登入時，Tuist 會要求他們登入其帳號並確認連結，除非組織的 SCIM 管理該帳號。僅使用過單一登入的成員必須先重設密碼。

提供者發行者與登入電子郵件網域通常不同。例如，公司可能使用 `example.com` 作為員工電子郵件，而其提供者發行者為 `https://login.vendor.example.net`。新的 Okta 和自訂提供者設定會分別儲存這些值。

### 驗證登入電子郵件網域 {#verify-a-login-email-domain}

Okta 和自訂提供者設定需要經過驗證的登入電子郵件網域，才能建立新的 Tuist 帳戶或透過電子郵件地址連結現有帳戶。在網域尚未驗證時，成員仍然可以<.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">連結其現有帳戶</.localized_link>。

1. 請輸入員工電子郵件網域，例如 `example.com`，於 **登入電子郵件網域**.
2. 儲存單一登入設定。
3. 將 Tuist 顯示的文字記錄新增至網域的 [網域名稱系統](https://www.cloudflare.com/learning/dns/dns-records/dns-txt-record/) 設定中。
4. 返回驗證設定並點擊 **驗證網域**.

已驗證的登入電子郵件網域只能屬於一個 Tuist 組織。變更網域會清除其驗證狀態，並需要發布新的文字記錄。在網域通過驗證之前，自動註冊將保持暫停狀態。

Tuist 每天會重新檢查文字記錄。停止解析的記錄不會立即清除驗證狀態：網域會保留 14 天，且驗證設定會顯示 **驗證即將過期** 並重新發布記錄。發布記錄並完成驗證即可清除此警告。如果 14 天後記錄仍然缺失，網域將恢復為未驗證狀態，且提供者探索、身分連結、自動註冊以及 SCIM 電子郵件變更將會停止，直到重新驗證為止。因其他任何原因導致查詢失敗，不會重置計時器，也不會自動清除驗證狀態。在引入每日重新檢查機制之前已驗證的網域，不會被重新檢查。

Google Workspace 登入與註冊不需要此獨立的 Tuist 驗證步驟，因為 Google 會在驗證身分中直接提供已驗證的 Workspace 網域。若你同時使用 <.localized_link href="/guides/integrations/authentication/scim">SCIM 佈建</.localized_link>，請驗證該網域：你的身分提供者僅能在已驗證的網域內變更成員的電子郵件地址。

### 選擇註冊政策 {#choose-an-enrollment-policy}

Tuist 支援兩種註冊政策：

- **僅限邀請：** 使用者需要組織邀請。對於 Okta 和自訂提供者，在提供者建立全新的 Tuist 帳號前，仍必須驗證登入電子郵件網域。擁有現有 Tuist 帳號的受邀使用者需先接受邀請，然後按照<.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">連結現有 Tuist 帳號</.localized_link>中的說明連結提供者身分。.
- **自動：** 驗證電子郵件符合受信任網域的使用者，無需邀請即可建立或連結帳號並加入組織。Google 設定使用 Workspace 網域。Okta 和自訂提供者需要驗證登入電子郵件網域。

Google 設定預設為自動註冊。新的 Okta 和自訂提供者設定預設為僅限邀請註冊。

移除成員會將組織的提供者身分與其 Tuist 帳號解除連結，但會保留該帳號。若啟用自動註冊，他們再次透過該提供者登入時會重新加入組織，因此請務必在您的身分提供者中一併移除該成員，以徹底終止其存取權限。

此 **強制單一登入** 設定與註冊無關。存取組織受保護的瀏覽器頁面需要透過其目前的提供者和發行者（或已驗證的 Google Workspace）驗證的登入階段。歷史連結身分或透過其他組織的提供者進行驗證是不夠的。一般的 Tuist 登入和其他帳號的存取仍然可用；強制執行不會授予組織成員資格。匿名公開儀表板和限時營運人員支援授權保留其獨立的存取規則。應用程式預覽頁面僅對組織成員強制執行，因此在組織外分享的預覽連結對於已經可以開啟預覽的訪客仍然有效。

強制執行適用於成員的登入階段到達組織的任何位置：

- **儀表板**: 組織的頁面，以及透過 <.localized_link href="/guides/features/agentic-coding/mcp#webmcp">WebMCP</.localized_link> 提供給瀏覽器代理程式的工具，需要透過組織的提供者登入的階段。
- **Tuist CLI、Tuist 應用程式、MCP 用戶端和 API 參考文件**: 登入這些工具會建立一個憑證，代表成員在所有組織中行事，因此需要透過強制單一登入的組織登入的階段。Tuist 會先將以其他方式登入的成員傳送至提供者，並拒絕使用電子郵件和密碼或 Apple 登入。每當這些用戶端之一更新其憑證時，Tuist 會再次檢查。透過組織的單一登入取得的憑證會持續更新，以前曾透過組織的提供者登入的成員以其他方式取得的憑證也是如此。任何其他憑證，例如成員在組織強制單一登入前使用密碼取得的憑證，會在強制執行下的首次更新後持續更新四周；之後用戶端會要求成員重新登入。在此期間透過提供者登入（在儀表板上或使用 `tuist auth login`）可使其持續更新。

屬於多個強制單一登入組織的成員無法登入 CLI、應用程式或 MCP 用戶端，因為一個登入階段只能透過一個組織登入。

### 選擇已註冊成員獲得的角色 {#choose-the-enrollment-role}

自動加入的成員會獲得在以下位置設定的<.localized_link href="/guides/server/accounts-and-projects#roles">角色</.localized_link> **已註冊成員的角色**, ，除非管理員變更，否則預設為 `user`。將其設定為 `viewer` 可讓目錄中的所有人登入，但不會授予所有人變更內容的權限。

此設定無法設為 `admin`，適用於透過 <.localized_link href="/guides/integrations/authentication/scim">SCIM</.localized_link> 佈建且未設定角色的成員，以及登入的成員，且永遠不會覆寫管理員手動設定的角色。

### 連結現有 Tuist 帳號 {#link-an-existing-account}

連結的提供者身分會登入整個 Tuist 帳號，包括該帳號所屬的所有其他組織。對於 Okta 和自訂提供者，Tuist 僅在其電子郵件地址位於已驗證的登入電子郵件網域上，或組織的 SCIM 佈建建立了該帳號時，才會自動連結現有帳號。

帳號不符合條件的成員需自行連結身分：

1. 使用帳號的慣用登入方式登入 Tuist。
2. 從身分提供者開啟 Tuist（例如其應用程式磁貼），或者如果組織強制單一登入，則開啟組織的其中一個專案。
3. 確認 Tuist 顯示的組織和身分提供者帳號，然後點擊 **連結帳號**.

在未登入狀態下開始單一登入的成員會被要求先登入，Tuist 隨後會返回確認畫面。連結不依賴網域驗證，因此成員可以在網域驗證前使用單一登入。

### 現有組織 {#existing-organizations}

所有 Okta 和自訂提供者組織皆使用已驗證網域模型。暫時相容性模式已移除。

如果您的登入電子郵件網域未驗證：

- 現有已連結的成員可以繼續登入，且現有的 SSO 強制執行仍適用於組織成員。
- 登入頁面僅透過現有的組織成員資格來探索您的提供者。
- 自動註冊已暫停，且提供者無法建立新的 Tuist 帳號，即使有邀請亦然。
- 未連結的成員需登入其現有的 Tuist 帳號並按照上述說明確認連結。由組織的 SCIM 佈建建立的帳號仍可在首次 SSO 登入時進行連結。
- 新註冊使用者不會僅因其電子郵件地址使用您的網域而被要求使用您的提供者。

現有啟用的註冊和強制執行設定會保留儲存狀態，且可以關閉。管理員可以在網域未驗證時編輯設定；啟用任一設定皆需要驗證。驗證後，當啟用該設定時，會恢復符合電子郵件地址的自動註冊。Google Workspace 的行為保持不變。

您的 **登入電子郵件網域** 可能已從您組織的成員處填入。確認該值，發布文字記錄，然後點擊 **驗證網域**. 保持記錄發布狀態以進行每日重新檢查。

## Google Workspace {#google}

Google Workspace 單一登入會根據 Workspace 網域驗證使用者。管理員可以允許相符的使用者自動加入，或要求必須透過邀請。

> [!NOTE]
> **必要條件**
>
> 您需要一個具有已驗證網域的 Google Workspace 組織。您還必須使用與正在設定的網域連結的電子郵件向 Google 進行驗證。

### 設定 {#google-setup}

1. 前往貴組織的 **驗證** 設定分頁。
2. 啟用單一登入。
3. 選擇 **Google** 作為提供者。
4. 輸入您的 Google Workspace 網域，例如 `example.com`.
5. 選擇性輸入你的 **登入電子郵件網域** 並<.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">驗證</.localized_link>，SCIM 佈建需要此驗證才能變更成員電子郵件。
6. 選擇 **自動註冊** 或僅限邀請註冊。Google 預設會啟用自動註冊。
7. 可選擇啟用 **強制單一登入** 在測試登入流程之後。
8. 點擊 **儲存變更**.

## Okta {#okta}

Okta 使用 [OpenID Connect](https://openid.net/developers/how-connect-works/) 來驗證成員。Okta 網域用於識別提供者發行者；而單獨驗證的登入電子郵件網域則用於控制探索、新帳號連結和註冊。

如果您還希望 Okta 自動建立、更新或取消佈建成員，請在單一登入運作後設定 <.localized_link href="/guides/integrations/authentication/scim#okta">Okta 跨網域身分管理系統佈建</.localized_link>。

### 步驟 1：建立 Okta 應用程式 {#okta-step-1}

1. 在您的 Okta 管理員儀表板中，前往 **應用程式 > 應用程式 > 建立應用程式整合**.
2. 選擇 **OpenID Connect** 和 **Web 應用程式**.
3. 設定應用程式名稱，例如 `Tuist`。可選擇上傳 [Tuist 標誌](https://tuist.dev/images/tuist_dashboard.png).
4. 設定 **登入重新導向 URI** 設定為驗證設定頁面上顯示的值，例如 `https://tuist.dev/users/auth/okta/callback`.
5. 在 **指派**, 選擇所需的存取控制並儲存。
6. 複製 **用戶端 ID** 和 **用戶端祕密** 應用程式的一般設定。請記下您的 **Okta 網域**, 例如 `your-company.okta.com`.
7. 或者，若要允許從 Okta 儀表板登入，請點擊 **編輯** 在一般設定中，將 **登入發起方** 改為 **Okta 或應用程式**, 勾選 **向使用者顯示應用程式圖示**, 並將 **啟動登入 URI** 至「驗證」設定頁面顯示的值。

### 步驟 2：設定 Tuist {#okta-step-2}

1. 前往貴組織的 **驗證** 設定分頁。
2. 啟用單一登入。
3. 選擇 **Okta** 作為提供者。
4. 輸入 **Okta 網域**, **用戶端 ID**, 和 **用戶端祕密**.
5. 在以下位置輸入員工電子郵件網域： **登入電子郵件網域**. 例如，`your-company.okta.com` 的 Okta 網域可能具有 `example.com` 的登入電子郵件網域.
6. 點擊 **儲存變更**.
7. 將 Tuist 顯示的文字記錄新增至登入電子郵件網域，然後點擊 **驗證網域**.
8. 選擇使用者是否需要邀請或可自動註冊，然後再次儲存設定。
9. 可選擇啟用 **強制單一登入** 在測試登入流程之後。

### 步驟 3：將使用者指派給 Okta 應用程式 {#okta-step-3}

指派應允許透過 Okta 應用程式進行驗證的使用者或群組。

指派可授予登入流程的存取權，但組織成員資格仍遵循註冊政策。如果相同的使用者是透過跨網域身分管理系統 (System for Cross-domain Identity Management) 佈建的，Tuist 會在使用者首次登入時，將 Okta 身分連結至 SCIM 建立的帳戶。如果成員的帳戶在 SCIM 新增前就已存在，則當其電子郵件地址位於已驗證的登入電子郵件網域中，或從其已登入的帳戶確認連結後，就會進行連結。

## Microsoft Entra ID {#microsoft-entra-id}

Microsoft Entra ID 透過 [OpenID Connect](https://openid.net/developers/how-connect-works/)進行驗證。Tuist 會根據您的目錄 (租用戶) 識別碼衍生授權、權杖和使用者資訊端點，因此您只需輸入該值及應用程式憑證。

如果您還希望 Entra ID 自動建立、更新或取消佈建成員，請在單一登入運作後，設定 <.localized_link href="/guides/integrations/authentication/scim#microsoft-entra-id">Microsoft Entra ID 跨網域身分管理系統佈建</.localized_link>。

### 步驟 1：註冊 Entra 應用程式 {#entra-step-1}

1. 在 [Microsoft Entra 系統管理中心](https://entra.microsoft.com)中，前往 **身分識別 > 應用程式 > 應用程式註冊 > 新註冊**.
2. 設定應用程式名稱，例如 `Tuist`.
3. 在 **重新導向 URI**, 下，選取 **Web** 平台，並輸入「驗證」設定頁面顯示的值，例如 `https://tuist.dev/users/auth/oauth2/callback`.
4. 註冊應用程式，然後複製 **目錄 (租用戶) ID** 和 **應用程式 (用戶端) ID** 從其概觀頁面。
5. 前往 **憑證與祕密 > 新用戶端祕密**, ，建立祕密，並複製其 **值**. Microsoft 只會顯示該值一次，且每個用戶端祕密都有到期日，因此請記錄需要輪換的時間。
6. 前往 **API 權限** ，並確認已授予委派的 Microsoft Graph 權限 `openid`、, `profile` 和 `email`。
7. 選擇性地，若要讓成員從「我的應用程式」入口網站啟動登入流程，請設定 **首頁 URL** 在 **品牌與屬性** 至「驗證」設定頁面顯示的值。

### 步驟 2：設定 Tuist {#entra-step-2}

1. 前往貴組織的 **驗證** 設定分頁。
2. 啟用單一登入。
3. 選擇 **Microsoft Entra ID** 作為提供者。
4. 輸入 **目錄 (租用戶) ID**, **用戶端 ID**, 和 **用戶端祕密**.
5. 在以下位置輸入員工電子郵件網域： **登入電子郵件網域**. 例如，使用者以 `first.last@example.com` 身分登入的目錄，其登入電子郵件網域為 `example.com`.
6. 點擊 **儲存變更**.
7. 將 Tuist 顯示的文字記錄新增至登入電子郵件網域，然後點擊 **驗證網域**.
8. 選擇使用者是否需要邀請或可自動註冊，然後再次儲存設定。
9. 可選擇啟用 **強制單一登入** 在測試登入流程之後。

### 步驟 3：將使用者指派給 Entra 應用程式 {#entra-step-3}

指派應獲授權進行驗證的使用者或群組。如果應用程式設定為需要指派，則只有被指派的使用者才能登入。

指派可授予登入流程的存取權，但組織成員資格仍遵循註冊政策。如果相同的使用者是透過跨網域身分管理系統 (SCIM) 佈建，Tuist 會在使用者首次登入時，將 Entra 身分連結至 SCIM 建立的帳戶。如果在 SCIM 新增帳戶前該成員的帳戶已存在，則當其電子郵件地址位於已驗證的登入電子郵件網域時，或在其從已登入的帳戶確認連結後，才會進行連結。

### 電子郵件宣告的要求 {#entra-email-claim}

Tuist 會從 Microsoft Graph 使用者資訊端點讀取已驗證使用者的設定檔，該端點僅在使用者擁有電子郵件地址時才會傳回。`mail` 屬性為空的目錄使用者無法登入，因為 Tuist 沒有地址可與登入電子郵件網域進行比對。

在推出單一登入之前，請確認您指派的使用者在目錄中已填入電子郵件地址。從內部部署 Active Directory 同步且沒有信箱的使用者，是此屬性遺失的最常見情況。

### 條件式存取與多重要素驗證 {#entra-conditional-access}

條件式存取政策、多重要素驗證及登入風險政策適用於 Tuist 應用程式的方式與任何其他 Entra 應用程式相同，因為它們會在授權要求期間進行評估。不需要額外的 Tuist 設定。

## 自訂 OAuth 2.0 提供者 {#custom-oauth-2-provider}

自訂 OAuth 2.0 提供者允許組織使用 Google Workspace 或 Okta 以外的身分識別服務。提供者的使用者資訊端點必須傳回穩定的使用者識別碼和電子郵件地址。

1. 在提供者中，建立 OAuth 2.0 Web 應用程式。
2. 設定 **登入重新導向 URI** 和選擇性的 **啟動登入 URI** 至 Tuist 驗證設定中顯示的值
3. 在 Tuist 中，啟用單一登入並選取 **OAuth2**.
4. 輸入提供者 URL、授權端點、權杖端點、使用者資訊端點、客戶端識別碼及客戶端密鑰。
5. 輸入並儲存 **登入電子郵件網域**. 這是員工電子郵件網域，而非提供者 URL。
6. 將 Tuist 顯示的文字記錄新增至登入電子郵件網域，然後點擊 **驗證網域**.
7. 選擇僅限邀請或自動註冊，並儲存設定。
8. 在選擇性啟用前測試登入 **強制單一登入**.

提供者 URL 將身分限定在發行的提供者。已驗證的登入電子郵件網域決定了 Tuist 在連結或註冊使用者時可能信任哪些電子郵件地址。

## 命令列設定 {#command-line-configuration}

命令列介面可以設定 Google Workspace 或 Okta，並選取註冊政策。例如：

```bash
tuist organization update sso example \
  --provider okta \
  --organization-id your-company.okta.com \
  --enrollment-policy invitation-only
```

Microsoft Entra ID 和自訂提供者是透過組織的驗證設定來設定，而非透過命令列。

`--organization-id` 值用於識別提供者組織。它不是登入電子郵件網域。在註冊新的 Okta 使用者之前，請先從組織的驗證設定中新增並驗證登入電子郵件網域。

## 疑難排解 {#troubleshooting}

### 現有成員可以登入，但新使用者無法登入 {#existing-members-can-sign-in-but-new-users-cannot}

對於 Okta 和自訂提供者設定，請確認登入電子郵件網域已驗證。然後邀請該使用者或啟用自動註冊。

### 單一登入要求先登入 {#single-sign-on-asks-you-to-log-in-first}

Tuist 帳號的電子郵件地址不在組織已驗證的登入電子郵件網域中，或該網域尚未驗證，因此 Tuist 不會自動連結提供者身分。請使用慣用的登入方式登入並確認連結，如<.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">連結現有 Tuist 帳號</.localized_link>中所述.
### Tuist 找不到電子郵件地址對應的組織 {#tuist-cannot-find-an-organization-for-an-email-address}

確認使用者輸入了預期的員工電子郵件地址，且其網域完全符合已驗證的登入電子郵件網域。現有成員也可以透過其目前的組織成員資格來識別。

### 網域驗證仍為待處理狀態 {#domain-verification-remains-pending}

確認文字記錄名稱和值完全符合 Tuist 中顯示的值。DNS 變更需要時間傳播，因此請在記錄公開可用後重試驗證。

### 變更提供者後無法登入 {#sign-in-stopped-after-changing-the-provider}

確認新的提供者設定、驗證登入電子郵件網域，並在啟用強制執行前測試登入流程。

儲存未啟用的 Okta 或自訂提供者（包含先前停用的提供者），會解除該提供者與電子郵件不在已驗證登入網域內之成員的連結。請在成員再次登入前驗證該網域，讓 Tuist 能自動將他們重新連結。
