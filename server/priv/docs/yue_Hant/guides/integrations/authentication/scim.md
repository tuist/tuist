---
{
  "title": "SCIM 佈建",
  "titleTemplate": ":title | 驗證 | 整合 | 指南 | Tuist",
  "description": "了解如何使用 Okta 或 Microsoft Entra ID 設定 SCIM 佈建。"
}
---
# SCIM 佈建 {#scim-provisioning}

Tuist 支援 SCIM 2.0 佈建，讓身份識別提供者可以自動建立、更新及取消佈建組織成員。

SCIM 可喺你組織設定嘅 **驗證** 分頁入面設定。SCIM token 係組織擁有嘅帳戶 token，範圍限於 SCIM 存取權，並且只喺產生時顯示一次。

> [!NOTE]
> SCIM 控制成員身份同生命週期。佢唔會取代<.localized_link href="/guides/integrations/authentication/sso">單一簽入</.localized_link>。如果已佈建嘅用戶都需要透過你嘅身份識別提供者登入，請另行設定 SSO。

已佈建嘅用戶已經係組織成員。當佢哋使用相同嘅電郵地址登入時，該成員身份可以建立信任以連結佢哋嘅提供者身份。<.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">已驗證嘅登入電郵網域</.localized_link>同<.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">註冊政策</.localized_link>會控制尚未佈建或加入組織嘅用戶。

## Okta {#okta}

Okta 為 Tuist 使用兩個獨立嘅應用程式：

- 一個 **OIDC Web 應用程式** 用嚟登入 Tuist。
- 一個 **SCIM 2.0 Test App (Header Auth)** 應用程式，用嚟將用戶同群組佈建到 Tuist。

如果用戶應該使用 Okta 登入，請先設定<.localized_link href="/guides/integrations/authentication/sso#okta">Okta SSO</.localized_link>，然後按照以下步驟設定 SCIM 佈建。

### 步驟 1：產生 Tuist SCIM 權杖 {#okta-step-1}

1. 喺 Tuist 入面，前往你機構嘅 **驗證** 設定分頁。
2. 喺 **SCIM 佈建** 區段，複製 **SCIM 端點 URL**. 佢應該以 `/scim/v2` 結尾.
3. 點擊 **產生權杖**.
4. 為 token 命名（例如，`Okta`).
5. 複製產生嘅權杖。Tuist 只會顯示權杖一次。

### 步驟 2：加入 Okta SCIM 應用程式 {#okta-step-2}

1. 喺你嘅 Okta 管理員儀表板，前往 **應用程式 > 應用程式 > 瀏覽應用程式目錄**.
2. 搜尋並加入 **SCIM 2.0 Test App (Header Auth)**.
3. 將佢命名為易於識別嘅名稱，例如 `Tuist SCIM`.
4. 完成 SCIM 測試應用程式嘅登入設定。Tuist 唔會使用呢個應用程式進行登入；登入由 SSO 指南中嘅 OIDC 應用程式處理。

### 步驟 3：設定 API 整合 {#okta-step-3}

1. 開啟 SCIM 應用程式嘅 **佈建** 分頁中消失。
2. 喺 **Settings > Integration**, 點擊 **Configure API Integration** 或 **編輯**.
3. 勾選 **啟用 API 整合**.
4. 貼上 Tuist **SCIM 端點 URL** 到 Okta 嘅 **Base URL** 欄位
5. 將 Tuist SCIM token 貼入 **API Token** 前綴需加上 `Bearer `。例如：`Bearer tuist_scim_...`。Okta 會將此欄位作為 `Authorization` header 傳送，而 Tuist 預期會收到 bearer token。
6. 啟用 **匯入群組** 如果你想 Okta 讀取 Tuist 嘅 SCIM 群組。
7. 點擊 **測試 API 憑證**. Okta 應該會回報整合已成功驗證。
8. 點擊 **儲存**.

### 步驟 4：啟用佈建動作 {#okta-step-4}

1. 喺 SCIM app 嘅 **佈建** 分頁，開啟 **Settings > To App**.
2. 點擊 **編輯**.
3. 啟用：
   - **建立使用者**
   - **更新使用者屬性**
   - **停用使用者**
4. 點擊 **儲存**.

### 步驟 5：指派使用者或群組 {#okta-step-5}

1. 開啟 SCIM 應用程式嘅 **指派** 分頁中消失。
2. 指派應該配置到 Tuist 嘅用戶或群組。
3. 如果佢哋亦需要透過 SSO 登入，請將相同嘅用戶或群組指派到 Okta OIDC 應用程式。
4. 檢查 Tuist 嘅 **成員** 分頁，確認已指派嘅用戶已出現在組織中。

若要測試取消配置，請喺 Okta 取消指派或停用用戶，並確認佢哋由 Tuist 組織嘅 **成員** 分頁中消失。

### 指派角色 {#okta-assigning-roles}

Tuist 有三種<.localized_link href="/guides/server/accounts-and-projects#roles">角色</.localized_link>: `admin`, `user` 同 `viewer`。Tuist 為每個角色公開一個 SCIM 群組：`Tuist Admins`, `Tuist Users` 同 `Tuist Viewers`。透過 **群組推送**:

1. 為你想要指派嘅每個角色選擇或建立一個 Okta 群組，並喺 SCIM 應用程式嘅 **指派** 分頁中消失。
2. 確保 **匯入群組** 喺 API 整合中已啟用，然後開啟 SCIM 應用程式嘅 **匯入** 分頁並點擊 **立即匯入** ，令 Okta 識別 Tuist 嘅群組。
3. 開啟 SCIM 應用程式嘅 **推送群組** 分頁並點擊 **推送群組 > 按名稱尋找群組**.
4. 選擇一個 Okta 群組，選擇 **連結群組** 作為推送動作，並選擇對應嘅 Tuist 群組。Tuist 唔支援透過 SCIM 建立群組，因此請連結至現有群組，而唔係建立新群組。
5. 點擊 **儲存** 並對剩餘嘅角色重複此步驟。

將用戶加入已連結嘅群組會賦予佢該角色。將佢哋由群組移除，會將佢哋恢復至組織為單一登入成員註冊嘅角色，即 `user`，除非管理員已喺 **設定 > 驗證**. 唔屬於任何已連結群組嘅用戶都會獲得該角色。將用戶由群組移除並唔會將佢哋由組織中移除；若要移除，請喺 Okta 取消指派或停用佢哋。

## Microsoft Entra ID {#microsoft-entra-id}

Entra ID 透過非圖庫企業應用程式為 Tuist 進行佈建。如果用戶亦需要透過 Entra ID 登入，請先設定<.localized_link href="/guides/integrations/authentication/sso#microsoft-entra-id">Microsoft Entra ID SSO</.localized_link>。

你為單一登入註冊的應用程式同用於佈建的企業應用程式可以是同一個。佈建係喺企業應用程式項目中設定。

### 步驟 1：產生 Tuist SCIM 權杖 {#entra-step-1}

1. 喺 Tuist 入面，前往你機構嘅 **驗證** 設定分頁。
2. 喺 **SCIM 佈建** 區段，複製 **SCIM 端點 URL**. 佢應該以 `/scim/v2` 結尾.
3. 點擊 **產生權杖**.
4. 為權杖命名（例如，`Entra ID`).
5. 複製產生嘅權杖。Tuist 只會顯示權杖一次。

### 步驟 2：設定佈建 {#entra-step-2}

1. 喺 Microsoft Entra 系統管理中心，前往 **身分識別 > 應用程式 > 企業應用程式** 並開啟 Tuist 應用程式。
2. 開啟 **佈建** 並將 **佈建模式** 設為 **自動**.
3. 將 **租用戶 URL** 設為 Tuist SCIM 端點 URL。
4. 將 **秘密權杖** 設為 Tuist SCIM 權杖。請單獨輸入權杖，唔好加 `Bearer ` 前綴；Entra ID 會自動加上協定。
5. 點擊 **測試連線**. Entra ID 應該會報告所提供嘅憑證已獲授權。
6. 儲存設定。

### 步驟 3：設定比對屬性 {#entra-step-3}

1. 喺 **對應**, 下，開啟 **佈建 Microsoft Entra ID 用戶**.
2. 確認 `userPrincipalName` 或 `mail` 對應至 SCIM `userName` 屬性，並確認此屬性是用於 **配對優先順序 1**.
3. 如果存在 `externalId`，請從配對屬性中移除它。

Tuist 透過 `userName` 配對已佈建嘅用戶。系統不會儲存 Entra ID 作為 `externalId` 傳送嘅目錄物件識別碼，因此對該屬性進行篩選無法找到現有成員，而且佈建週期可能會出現無法預測嘅行為。

### 步驟 4：停用群組佈建 {#entra-step-4}

喺 **對應**, 將 **佈建 Microsoft Entra ID 群組** 設為停用。

Tuist 嘅 SCIM 群組係每個組織角色對應嘅固定群組，而非你可以建立嘅目錄群組，因此嘗試佈建目錄群組會失敗。請改為按照以下說明指派角色。

### 步驟 5：指派用戶並開始佈建 {#entra-step-5}

1. 開啟應用程式嘅 **用戶和群組** 分頁，並指派要佈建到 Tuist 嘅用戶或群組。
2. 返回 **佈建** 並啟動。
3. 檢查 Tuist 嘅 **成員** 分頁，確認已指派嘅用戶已出現在組織中。

Entra ID 會按其排程進行佈建，通常每 40 分鐘一次，因此成員不會立即出現。請使用 **隨選佈建** 立即測試單一用戶。

若要測試取消佈建，請在 Entra ID 中取消指派或停用用戶，並確認佢哋從 Tuist 組織嘅 **成員** 分頁中消失。

如果你稍後變更佈建範圍，例如從 **Sync all users and groups** 設為 **Sync only assigned users and groups**, 點擊 **重新啟動佈建** 。Entra ID 只有在重新啟動後先會套用新範圍，包括取消佈建不再屬於該範圍嘅用戶。

### 指派角色 {#entra-assigning-administrators}

Tuist 有三種<.localized_link href="/guides/server/accounts-and-projects#roles">角色</.localized_link>: `admin`, `user` 和 `viewer`。若要從 Entra ID 設定：

1. 在 **應用程式註冊**, 中開啟 Tuist 應用程式，並為每個要指派嘅 Tuist 角色新增應用程式角色。設定 **允許的成員類型** 設為 **用戶/群組** 及 **值** 設為 `admin`, `user` 或 `viewer`.
2. 喺企業應用程式嘅 **用戶和群組** 分頁中，為每個用戶或群組分配其中一個應用程式角色。一個用戶可以擁有多個應用程式角色。Tuist 會套用權限最高嘅角色，即 `admin` 高於 `user`，而 `user` 高於 `viewer`，因此如果用戶屬於映射咗唔同角色嘅群組，就會獲得當中最高嘅角色。
3. 喺 **Provisioning > Mappings**, 打開 **Advanced Options** 下拉式選單並選擇 **Edit target User attributes**. 新增名為 `roles` 嘅屬性，並將 **Type** 設為 `String`，並 **Multi-Value** 勾選。
4. 喺 **Provisioning > Mappings > Provision Microsoft Entra ID Users**, 點擊 **Add New Mapping**. 將 **Mapping type** 設為 **Expression**, **Expression** 設為 `AssertiveAppRoleAssignmentsComplex([appRoleAssignments])`，並將 **Target attribute** 設為你新增嘅 `roles` 屬性。
5. 將佈建範圍保持設為 **Sync only assigned users and groups**. `AssertiveAppRoleAssignmentsComplex` 唔兼容 **Sync all users and groups**.

`AssertiveAppRoleAssignmentsComplex` 會傳送用戶擁有嘅所有應用程式角色，同時亦會傳送移除動作，因此喺 Entra ID 中移除某個角色，會將用戶降級至佢仍然擁有嘅最高權限角色。`SingleAppRoleAssignment([appRoleAssignments])` 映射到 `roles[primary eq "True"].value` 亦可行，但它只會傳送一個角色，而且當用戶擁有多個角色時，Entra ID 無法保證會選擇邊一個。

喺 Entra ID 中更改用戶嘅應用程式角色，會喺下一個佈建週期更新佢哋嘅 Tuist 角色。如果用戶喺佈建時冇分配應用程式角色，或者分配咗 `admin` 以外嘅值, `user` 或 `viewer`，就會獲得組織為單一登入成員註冊時所設定嘅角色，預設為 `user`，除非管理員喺 **設定 > 驗證**.

## 生命週期行為 {#lifecycle-behavior}

當你嘅身份識別供應商將用戶分配至佈建應用程式時，如果 Tuist 仲未知曉該電郵，佢會建立該用戶，然後將佢加入組織。如果該電郵已經屬於組織外嘅現有 Tuist 用戶，只有當組織能夠證明該用戶屬於佢時，Tuist 先會將該用戶加入並發電郵通知：即係該電郵屬於組織嘅<.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">已驗證嘅登入電郵網域</.localized_link>（喺自託管實例上，係 Okta 或自訂供應商儲存嘅登入電郵網域），或者該用戶已經透過組織嘅單一登入登入。由你嘅 SCIM 整合建立，且你嘅組織仍然自行管理嘅用戶（如下所述），亦會被重新加返。否則，Tuist 會以 `409` 拒絕請求，咁樣身份識別供應商就唔能夠單憑知道用戶嘅電郵，就將佢拉入組織並強制套用其單一登入要求。相反，請從組織嘅成員頁面邀請呢啲用戶；佢哋接受邀請後，你嘅身份識別供應商就會好似管理其他成員咁管理佢哋，並且喺移除佢哋之後需要新邀請先可以將佢哋加返。要為已經有 Tuist 帳戶嘅人推出佈建，請喺分配佢哋之前驗證登入電郵網域，以免首個佈建週期對佢哋逐一失敗。Tuist 亦會以 `409` 拒絕由另一個組織嘅 SCIM 整合所建立嘅帳戶，防止身份識別供應商接管另一個組織管理嘅帳戶。

你嘅身份供應商只能夠喺現有同新電郵都屬於你嘅<.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">已驗證嘅登入電郵網域</.localized_link>時，先可以更改用戶嘅電郵 (`userName`)，無論你使用邊個單點登入供應商都一樣，所以請喺身份供應商更改電郵前完成驗證。喺自託管實例上，Okta 或自訂供應商儲存嘅登入電郵網域會視為已驗證。驗證網域需要設定單點登入，所以只使用 SCIM 嘅組織無法更改電郵。每個組織只能驗證一個網域，因此你嘅身份供應商唔可以將用戶移至其他網域，或者更改工作區其他網域中嘅電郵。

你嘅組織亦必須繼續自行管理該帳戶。即係話 Tuist 係透過你嘅 SCIM 整合建立該帳戶，而且自嗰時起，用戶未曾設定密碼、使用你組織單點登入以外嘅供應商登入、認領代理註冊，或者加入其他組織。如果用戶曾經登入，而其後單點登入連結被移除（例如喺成員頁面將佢移除），只有當佢哋嘅電郵屬於你已驗證嘅登入電郵網域，同埋（如果係 Google）再次登入後，先會重新視為受管理狀態。一旦用戶透過其他方式認領咗帳戶，即使其後取消連結該登入方式，帳戶仍然屬於佢。如果更改唔符合呢啲條件，Tuist 會以 `400` 同 `mutability` SCIM 錯誤類型拒絕。當用戶登記咗驗證器應用程式時，Tuist 亦會以同樣方式拒絕，防止利用新電郵繞過應用程式驗證：即係用戶關閉應用程式、你嘅身份供應商發送更改，然後用戶再重新設定應用程式。Tuist 仍然會套用同一請求中發送嘅停用操作，但唔會套用任何角色更改。Tuist 亦拒絕喺其他組織已驗證嘅登入網域，或者喺 tuist.dev（Tuist 自己嘅網域）中建立或重新命名用戶。重新命名會清除用戶證明控制舊地址嘅記錄。

當屬於你已驗證登入電郵網域以外地址嘅擁有者，透過重設密碼、使用你組織單一登入以外嘅供應商登入，或者證明該地址以連接 agent，從而認領咗由你嘅 SCIM 整合建立嘅帳戶時，佢哋喺你組織嘅成員資格就會終止，因為佢哋從未同意過加入。但如果佢係組織唯一嘅成員，成員資格就會保留。之後，你嘅身份供應商查詢該用戶時會收到 `404`，如果嘗試重新建立該用戶則會收到 `409`。你可以從成員頁面邀請佢哋重新加入，或者喺配置前先驗證登入電郵網域，咁樣認領帳戶就不會影響成員資格。喺自行託管嘅實例上，Okta 或自訂供應商儲存嘅登入電郵網域會被視為已驗證。

當你嘅身份供應商取消分配或停用用戶時，Tuist 會移除佢嘅機構角色，同時保留用戶記錄同佢擁有嘅所有工作。自動註冊唔會將已取消配置嘅用戶加返，即使你嘅機構之後開啟咗呢個功能都唔會；只有當你嘅身份供應商重新配置佢、發出邀請，或者管理員手動新增時先會加返。當你嘅機構自動註冊單點登入用戶時，Tuist 亦會將你嘅單點登入同佢哋嘅帳戶解除連結，就好似喺成員頁面移除成員咁，以免自動註冊將佢哋留在機構入面。喺佢哋再次透過你嘅單點登入之前，你嘅身份供應商只可以喺以下情況將佢哋加返：佢哋嘅電郵喺你已驗證嘅登入電郵網域入面、你嘅機構仍然如上所述獨立管理該帳戶，或者對於由你嘅 SCIM 整合建立嘅用戶，佢哋嘅電郵喺你嘅 Google Workspace 網域入面且未有透過其他方式認領帳戶。取消配置唔會喺全域停用該用戶，因為同一個 Tuist 用戶可以屬於其他機構。

Tuist 公開三個合成 SCIM 群組：`Tuist Admins`, `Tuist Users` 同 `Tuist Viewers`。將成員加入群組會設定佢嘅組織角色。將成員從符合佢當前角色嘅群組中移除，會將佢退回到註冊角色，而成員資格本身只會在用戶被取消分配或停用時先會結束。身分識別供應商亦可以透過用戶嘅 SCIM `roles` 屬性設定角色，值為 `admin`, `user` 或 `viewer`。如果身分識別供應商傳送多個值，系統會採用其中權限最高嘅，即 `admin` 高於 `user`，而 `user` 高於 `viewer`.

## 支援的 SCIM 功能 {#supported-scim-features}

Tuist 支援身分識別供應商進行生命週期管理所需的 SCIM 2.0 端點：

- `POST`, `GET`, `PUT`, `PATCH` 同 `/Users` 的 `DELETE`.
- `/Groups` 的 `GET` 同 `PATCH`.
- `/ServiceProviderConfig` 的 SCIM 探索端點, `/ResourceTypes` 同 `/Schemas`.
