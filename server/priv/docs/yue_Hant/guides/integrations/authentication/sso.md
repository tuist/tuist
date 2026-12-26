---
{
  "title": "單一登入",
  "titleTemplate": ":title | 驗證 | 整合 | 指南 | Tuist",
  "description": "了解如何設定單一登入、驗證登入電郵網域，以及選擇用戶加入你組織嘅方式。"
}
---
# 單一登入 {#single-sign-on}

Tuist 提供單一登入作為登入選項，為你嘅組織提供額外嘅帳戶保安。

單一登入喺 **驗證** 分頁設定。支援 Google Workspace、Okta、Microsoft Entra ID 同自訂 [OAuth 2.0](https://oauth.net/2/) 供應商。

Microsoft Entra ID 係 OpenID Connect 供應商，Tuist 會根據你嘅目錄識別碼為你設定。本指南針對自訂供應商描述嘅所有內容，包括登入電郵網域驗證同登記，同樣適用於它。

> [!NOTE]
> 單一登入控制成員如何驗證身份，以及已驗證用戶是否可以自動加入。<.localized_link href="/guides/integrations/authentication/scim">跨域身份管理系統配置</.localized_link>控制身份供應商是否可以建立、更新同取消配置組織成員。對於 Okta，大多數組織會同時配置兩者。

## 存取運作方式 {#how-access-works}

供應商身份、登入探索同組織登記係獨立嘅關注點：

- **供應商發行者：** 驗證用戶身份嘅供應商組織或授權伺服器。Tuist 喺查找關聯身份時，會結合供應商、發行者同穩定嘅供應商用戶識別碼。對於 Okta，發行者由 Okta 網域表示。對於 Microsoft Entra ID，它由目錄（租戶）識別碼衍生。對於自訂供應商，它由供應商 URL 表示。
- **登入電郵網域：** Tuist 用於從一般登入頁面發現 Okta 或自訂供應商嘅電郵網域。一旦驗證，它亦會確立哪些電郵地址可以被信任以進行新帳戶關聯同自動登記。
- **登記政策：** 決定來自受信任網域嘅用戶是否需要邀請，或者可以自動加入。
- **配置：** 獨立於登入流程建立同管理組織成員身份。

當組織儲存嘅發行者同目前儲存嘅唔同，包括重新啟用之前用過嘅發行者時，Tuist 會移除喺該發行者下連結嘅身份，除非佢哋嘅電郵地址屬於組織信任嘅登入電郵域名。當身份被移除嘅成員下次透過該提供者登入時，Tuist 會要求佢哋登入帳戶並確認連結，除非該帳戶由組織嘅 SCIM 管理。只曾透過單一登入登入嘅成員，需要先重設密碼。

供應商發行者同登入電郵網域通常唔同。例如，公司可能使用 `example.com` 作為員工電郵，而其供應商發行者係 `https://login.vendor.example.net`。新嘅 Okta 同自訂供應商配置會分別儲存呢啲值。

### 驗證登入電郵網域 {#verify-a-login-email-domain}

Okta 同自訂供應商配置喺建立新 Tuist 帳戶或透過電郵地址關聯現有帳戶之前，需要驗證登入電郵網域。喺網域未驗證時，成員仍然可以<.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">關聯佢哋嘅現有帳戶</.localized_link>。

1. 輸入員工電郵域名，例如 `example.com`，喺 **登入電郵網域**.
2. 儲存單一登入設定。
3. 將 Tuist 顯示嘅文字記錄加入網域嘅 [域名系統](https://www.cloudflare.com/learning/dns/dns-records/dns-txt-record/) 配置。
4. 返回驗證設定並點擊 **驗證網域**.

已驗證嘅登入電郵網域只能屬於一個 Tuist 組織。更改網域會清除其驗證，並需要發佈新嘅文字記錄。自動登記會保持暫停，直到網域被驗證。

Tuist 每日重新檢查文字記錄。停止解析嘅記錄唔會立即清除驗證：網域會保留 14 日，而驗證設定會顯示 **驗證即將過期** ...連同記錄一齊重新發佈。發佈記錄並完成驗證即可清除警告。如果 14 日後記錄仍然缺失，該網域會恢復為未驗證狀態，供應商探索、身分連結、自動登記同 SCIM 電郵變更都會暫停，直到再次通過驗證。因任何其他原因導致查詢失敗，唔會重設計時器，亦唔會自動清除驗證狀態。喺引入每日重新檢查機制前已驗證嘅網域，唔會再被重新檢查。

Google Workspace 登入同登記唔需要呢個獨立嘅 Tuist 驗證步驟，因為 Google 會喺驗證身分中提供已驗證嘅 Workspace 網域。如果你同時使用<.localized_link href="/guides/integrations/authentication/scim">SCIM 佈建</.localized_link>，請驗證該網域：你嘅身分供應商只能喺你已驗證嘅網域內更改成員嘅電郵地址。

### 選擇登記政策 {#choose-an-enrollment-policy}

Tuist 支援兩種登記政策：

- **僅限邀請：** 用戶需要組織邀請。對於 Okta 同自訂提供者，登入電郵域名必須先經過驗證，提供者先可以建立全新嘅 Tuist 帳號。擁有現有 Tuist 帳號嘅受邀用戶需要先接受邀請，然後按照<.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">連結現有 Tuist 帳號</.localized_link>入面嘅說明連結提供者身份。.
- **自動：** 已驗證電郵符合受信任域名嘅用戶，可以建立或連結帳號並加入組織，無需邀請。Google 設定使用 Workspace 域名。Okta 同自訂提供者需要已驗證嘅登入電郵域名。

Google 設定預設為自動登記。新嘅 Okta 同自訂提供者設定預設為僅限邀請登記。

移除成員會將組織的身份提供者身份從其 Tuist 帳號解除連結，並保留該帳號。若啟用自動加入，再次透過身份提供者登入會令其重新加入，因此請同時在你的身份提供者中移除該成員，以終止其存取權限。

「 **強制單一登入** 」設定獨立於登記。存取組織受保護嘅瀏覽器頁面需要透過其目前嘅提供者同發行者（或已驗證嘅 Google Workspace）驗證嘅工作階段。歷史連結身份或透過其他組織提供者嘅驗證並不足夠。正常登入 Tuist 同存取其他帳號仍然可用；強制執行唔會授予組織成員資格。匿名公開儀表板同限時營運者支援授權保留其獨立嘅存取規則。App 預覽頁面僅對組織成員套用強制執行，因此喺組織外分享嘅預覽連結對已經可以開啟預覽嘅訪客仍然有效。

強制執行適用於成員工作階段到達組織嘅任何地方：

- **儀表板**: 組織嘅頁面，以及透過<.localized_link href="/guides/features/agentic-coding/mcp#webmcp">WebMCP</.localized_link>提供畀瀏覽器代理嘅工具，需要透過組織提供者登入嘅工作階段。
- **Tuist CLI、Tuist app、MCP 客戶端同 API 參考**: 登入呢啲工具會建立一個憑證，代表成員喺每個組織中行事，因此需要透過強制單一登入嘅組織登入嘅工作階段。Tuist 會先將以其他方式登入嘅成員傳送到提供者，並拒絕使用電郵和密碼或 Apple 登入。每次呢啲客戶端更新憑證時，Tuist 都會再次檢查。透過組織單一登入取得嘅憑證會持續更新，以前透過組織提供者登入嘅成員以其他方式取得嘅憑證亦會如此。任何其他憑證，例如成員喺組織強制單一登入前使用密碼取得嘅憑證，會喺強制執行下首次更新後持續更新四個星期；之後客戶端會要求成員重新登入。喺該段時間內透過提供者登入（喺儀表板或使用 `tuist auth login`）可保持其更新。

隸屬多個強制單一登入組織嘅成員無法登入 CLI、app 或 MCP 客戶端，因為一個工作階段只能透過一個組織登入。

### 選擇已登記成員獲得嘅角色 {#choose-the-enrollment-role}

自動加入嘅成員會獲得喺 <.localized_link href="/guides/server/accounts-and-projects#roles">role</.localized_link> 下設定嘅 **已登記成員角色**, 預設為 `user`，除非管理員更改。將其設定為 `viewer` 會開放目錄內所有人登入，但唔會賦予所有人修改嘅權限。

呢個設定唔可以設為 `admin`，適用於透過<.localized_link href="/guides/integrations/authentication/scim">SCIM</.localized_link>配置但無角色嘅成員以及登入嘅成員，並且永遠唔會覆寫管理員手動設定嘅角色。

### 連結現有 Tuist 帳號 {#link-an-existing-account}

已連結嘅提供者身份會登入整個 Tuist 帳號，包括該帳號所屬嘅所有其他組織。對於 Okta 同自訂提供者，Tuist 僅喺電郵地址位於已驗證嘅登入電郵域名上，或者組織嘅 SCIM 配置建立咗該帳號時，先會自動連結現有帳號。

帳號唔符合資格嘅成員需要自行連結身份：

1. 使用帳號嘅一般登入方式登入 Tuist。
2. 從身份提供者開啟 Tuist（例如其應用程式磚），或者如果組織強制單一登入，則開啟組織嘅其中一個專案。
3. 確認 Tuist 顯示嘅組織同身份提供者帳號，然後點擊 **連結帳號**.

喺登出狀態下開始單一登入嘅成員會被要求先登入，之後 Tuist 會返回確認畫面。連結唔依賴域名驗證，因此成員可以喺域名驗證前使用單一登入。

### 現有組織 {#existing-organizations}

所有 Okta 同自訂提供者組織都使用已驗證域名模型。臨時相容模式已被移除。

如果你嘅登入電郵域名未經驗證：

- 現有已連結嘅成員可以繼續登入，現有嘅 SSO 強制執行仍然適用於組織成員。
- 登入頁面僅透過現有組織成員資格嚟發現你嘅提供者。
- 自動登記已暫停，提供者無法建立新嘅 Tuist 帳號，即使有邀請亦唔可以。
- 未連結嘅成員登入其現有 Tuist 帳號並按照上述說明確認連結。由組織嘅 SCIM 配置建立嘅帳號仍然可以喺首次 SSO 登入時連結。
- 新註冊用戶唔會僅因為其電郵地址使用你嘅域名而被要求使用你嘅提供者。

現有已啟用嘅登記同強制執行設定會繼續保留並可以關閉。管理員可以喺域名未經驗證時編輯配置；啟用任何一個設定都需要驗證。驗證會喺啟用該設定時恢復符合電郵地址嘅自動登記。Google Workspace 行為保持不變。

你嘅 **登入電郵網域** 可能已經從你組織嘅成員填入。確認該值，發佈文字記錄，然後點擊 **驗證網域**. 保持記錄已發佈以便每日重新檢查。

## Google Workspace {#google}

Google Workspace 單點登入會根據 Workspace 網域驗證用戶。管理員可以允許符合條件的用戶自動加入，或者要求必須邀請。

> [!NOTE]
> **先決條件**
>
> 你需要一個已驗證網域的 Google Workspace 機構。你亦必須使用與正在設定的網域綁定的電郵地址向 Google 進行驗證。

### 設定 {#google-setup}

1. 前往你組織的 **驗證** 設定分頁。
2. 啟用單一登入。
3. 選取 **Google** 作為提供者。
4. 輸入你的 Google Workspace 網域，例如 `example.com`.
5. 可選擇輸入你嘅 **登入電郵網域** 同埋 <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">驗證該網域</.localized_link>，SCIM 配置需要此步驟先可以更改成員電郵。
6. 選擇 **自動加入** 或僅限邀請加入。Google 預設會啟用自動加入。
7. 可選擇啟用 **強制單一登入** 測試登入流程後。
8. 點擊 **儲存變更**.

## Okta {#okta}

Okta 使用 [OpenID Connect](https://openid.net/developers/how-connect-works/) 來驗證成員。Okta 網域用於識別提供者發行者；另外經過驗證的登入電郵網域則用於控制探索、新帳戶連結及加入程序。

如果你亦希望 Okta 自動建立、更新或取消佈建成員，請在單點登入運作正常後，設定 <.localized_link href="/guides/integrations/authentication/scim#okta">Okta 跨網域身分管理系統佈建</.localized_link>。

### 步驟 1：建立 Okta 應用程式 {#okta-step-1}

1. 在你的 Okta 管理員儀表板中，前往 **應用程式 > 應用程式 > 建立應用程式整合**.
2. 選取 **OpenID Connect** 及 **網頁應用程式**.
3. 設定應用程式名稱，例如 `Tuist`。可選擇上傳 [Tuist 標誌](https://tuist.dev/images/tuist_dashboard.png).
4. 設定 **登入重新導向 URI** 為驗證設定頁面顯示的值，例如 `https://tuist.dev/users/auth/okta/callback`.
5. 喺 **指派**, 選擇所需嘅存取控制並儲存。
6. 複製 **用戶端 ID** 及 **用戶端密碼** 嘅一般設定。記低你嘅 **Okta 網域**, 例如 `your-company.okta.com`.
7. 可選地，若要允許從 Okta 儀表板登入，請點擊 **編輯** 喺 General Settings，將 **Login initiated by** 改為 **Either Okta or App**, 勾選 **向使用者顯示應用程式圖示**, 並將 **啟動登入 URI** 至「驗證」設定頁面顯示的值。

### 步驟 2：設定 Tuist {#okta-step-2}

1. 前往你組織的 **驗證** 設定分頁。
2. 啟用單一登入。
3. 選取 **Okta** 作為提供者。
4. 輸入 **Okta 網域**, **用戶端 ID**, 及 **用戶端密碼**.
5. 在以下位置輸入員工電郵網域 **登入電郵網域**. 例如，Okta 網域 `your-company.okta.com` 嘅登入電郵網域可能係 `example.com`.
6. 點擊 **儲存變更**.
7. 將 Tuist 顯示嘅文字記錄加入登入電郵網域，然後點擊 **驗證網域**.
8. 選擇用戶是否需要邀請或可自動註冊，然後再次儲存設定。
9. 可選擇啟用 **強制單一登入** 測試登入流程後。

### 步驟 3：將使用者指派至 Okta 應用程式 {#okta-step-3}

指派應該允許透過 Okta 應用程式進行驗證嘅使用者或群組。

指派會授予登入流程嘅存取權，但組織成員資格仍然遵循登記政策。如果相同嘅使用者係透過 System for Cross-domain Identity Management 佈建，Tuist 會喺使用者首次登入時，將 Okta 身份連結至 SCIM 建立嘅帳戶。如果成員嘅帳戶喺 SCIM 新增之前已經存在，當佢哋嘅電郵地址喺已驗證嘅登入電郵網域上，或者佢哋從已登入嘅帳戶確認連結後，就會被連結。

## Microsoft Entra ID {#microsoft-entra-id}

Microsoft Entra ID 透過 [OpenID Connect](https://openid.net/developers/how-connect-works/)。Tuist 會根據你嘅目錄（租戶）識別碼，推導出授權、權杖同使用者資訊端點，所以你只需輸入該值同埋應用程式憑證。

如果你亦都希望 Entra ID 自動建立、更新或取消佈建成員，請喺單一登入運作後，設定 <.localized_link href="/guides/integrations/authentication/scim#microsoft-entra-id">Microsoft Entra ID System for Cross-domain Identity Management 佈建</.localized_link>。

### 步驟 1：註冊 Entra 應用程式 {#entra-step-1}

1. 喺 [Microsoft Entra 系統管理中心](https://entra.microsoft.com)，前往 **身分識別 > 應用程式 > 應用程式註冊 > 新增註冊**.
2. 設定應用程式名稱，例如 `Tuist`.
3. 喺 **重新導向 URI**, ，選擇 **Web** 平台，然後輸入驗證設定頁面顯示嘅值，例如 `https://tuist.dev/users/auth/oauth2/callback`.
4. 註冊應用程式，然後複製 **目錄 (租戶) ID** 同 **應用程式（用戶端）ID** 自其概觀頁面。
5. 前往 **憑證與祕密 > 新用戶端祕密**, ，建立祕密，然後複製其 **值**. Microsoft 只會顯示該值一次，而且每個用戶端祕密都有到期日，所以請記錄低幾時需要更換。
6. 前往 **API 權限** 並確認已授予委派嘅 Microsoft Graph 權限 `openid`, `profile` 同 `email`。
7. 可選擇嘅話，如果要讓成員從「我的應用程式」入口網站啟動登入流程，請設定 **首頁 URL** 喺 **品牌與屬性** 至「驗證」設定頁面顯示的值。

### 步驟 2：設定 Tuist {#entra-step-2}

1. 前往你組織的 **驗證** 設定分頁。
2. 啟用單一登入。
3. 選取 **Microsoft Entra ID** 作為提供者。
4. 輸入 **目錄 (租戶) ID**, **用戶端 ID**, 及 **用戶端密碼**.
5. 在以下位置輸入員工電郵網域 **登入電郵網域**. 例如，如果目錄中的用戶以 `first.last@example.com` 登入，其登入電郵網域即為 `example.com`.
6. 點擊 **儲存變更**.
7. 將 Tuist 顯示嘅文字記錄加入登入電郵網域，然後點擊 **驗證網域**.
8. 選擇用戶是否需要邀請或可自動註冊，然後再次儲存設定。
9. 可選擇啟用 **強制單一登入** 測試登入流程後。

### 步驟 3：將用戶指派至 Entra 應用程式 {#entra-step-3}

指派應獲授權驗證的用戶或群組。如果應用程式設定為需要指派，則只有獲指派的用戶才能登入。

指派可授予登入流程的存取權，但組織成員資格仍遵循註冊政策。如果相同用戶是透過跨網域身份管理系統 (SCIM) 佈建，Tuist 會在用戶首次登入時，將 Entra 身份連結至 SCIM 建立的帳戶。如果在 SCIM 新增帳戶前該成員的帳戶已存在，則當其電郵地址位於已驗證的登入電郵網域，或從已登入帳戶確認連結後，才會進行連結。

### 電郵宣告的要求 {#entra-email-claim}

Tuist 會從 Microsoft Graph 用戶資訊端點讀取已驗證用戶的個人資料，該端點僅在用戶有可用電郵地址時才會返回電郵地址。如果目錄用戶的 `mail` 屬性為空，則無法登入，因為 Tuist 沒有地址可與登入電郵網域配對。

在推出單一登入前，請確認你指派的成員在目錄中已填寫電郵地址。從內部部署 Active Directory 同步且沒有信箱的用戶，是此屬性遺失最常見的情況。

### 條件式存取與多重要素驗證 {#entra-conditional-access}

條件式存取政策、多重要素驗證及登入風險政策適用於 Tuist 應用程式的方式，與適用於任何其他 Entra 應用程式的方式相同，因為它們會在授權要求期間進行評估。無需額外的 Tuist 設定。

## 自訂 OAuth 2.0 提供者 {#custom-oauth-2-provider}

自訂 OAuth 2.0 提供者允許組織使用 Google Workspace 或 Okta 以外的身份服務。提供者的用戶資訊端點必須返回穩定的用戶識別碼及電郵地址。

1. 在提供者中，建立 OAuth 2.0 網頁應用程式。
2. 設定 **登入重新導向 URI** 及選擇性 **啟動登入 URI** 至 Tuist 驗證設定入面顯示嘅值。
3. 喺 Tuist 入面，啟用單一登入並選擇 **OAuth2**.
4. 輸入供應商 URL、授權端點、權杖端點、用戶資訊端點、客戶端識別碼同客戶端密鑰。
5. 輸入並儲存 **登入電郵網域**. 呢個係員工電郵網域，唔係供應商 URL。
6. 將 Tuist 顯示嘅文字記錄加入登入電郵網域，然後點擊 **驗證網域**.
7. 選擇僅限邀請或自動註冊，然後儲存設定。
8. 測試登入，然後視乎需要啟用 **強制單一登入**.

供應商 URL 將身份限定喺發出嘅供應商。已驗證嘅登入電郵網域決定 Tuist 喺連結或註冊用戶時可以信任邊啲電郵地址。

## 指令列設定 {#command-line-configuration}

指令列介面可以設定 Google Workspace 或 Okta，並選擇註冊政策。例如：

```bash
tuist organization update sso example \
  --provider okta \
  --organization-id your-company.okta.com \
  --enrollment-policy invitation-only
```

Microsoft Entra ID 同自訂供應商係透過機構嘅驗證設定嚟設定，而唔係指令列。

`--organization-id` 值識別供應商機構。佢唔係登入電郵網域。喺註冊新 Okta 用戶之前，請從機構嘅驗證設定加入並驗證登入電郵網域。

## 疑難排解 {#troubleshooting}

### 現有成員可以登入，但新用戶唔可以 {#existing-members-can-sign-in-but-new-users-cannot}

對於 Okta 同自訂供應商設定，請確認登入電郵網域已驗證。然後邀請該用戶或啟用自動註冊。

### 單一登入要求你先登入 {#single-sign-on-asks-you-to-log-in-first}

你嘅 Tuist 帳戶電郵地址唔喺機構已驗證嘅登入電郵網域內，或者該網域仲未驗證，所以 Tuist 唔會自動連結供應商身份。請用你平時嘅登入方式登入並確認連結，詳情請參閱 <.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">連結現有 Tuist 帳戶</.localized_link>.
### Tuist 搵唔到電郵地址對應嘅機構 {#tuist-cannot-find-an-organization-for-an-email-address}

請確認用戶輸入咗預期中嘅員工電郵地址，並且其網域完全符合已驗證嘅登入電郵網域。現有成員亦可透過佢哋目前嘅機構成員身份被發現。

### 網域驗證仍然待定 {#domain-verification-remains-pending}

請確認文字記錄名稱同值完全符合 Tuist 中顯示嘅值。DNS 變更需要時間傳播，所以請喺記錄公開可用後重試驗證。

### 更改供應商後登入停止 {#sign-in-stopped-after-changing-the-provider}

請確認新供應商設定、驗證登入電郵網域，並喺啟用強制執行前測試登入流程。

儲存未啟用嘅 Okta 或自訂供應商（包括你之前停用嘅），會將電郵唔喺你已驗證登入網域內嘅成員解除連結。請喺佢哋再次登入前驗證該網域，等 Tuist 可以自動重新連結佢哋。
