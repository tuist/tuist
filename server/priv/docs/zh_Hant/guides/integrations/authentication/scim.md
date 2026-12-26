---
{
  "title": "SCIM 佈建",
  "titleTemplate": ":title | 驗證 | 整合 | 指南 | Tuist",
  "description": "了解如何使用 Okta 或 Microsoft Entra ID 設定 SCIM 佈建。"
}
---
# SCIM 佈建 {#scim-provisioning}

Tuist 支援 SCIM 2.0 佈建，讓身分識別提供者可以自動建立、更新和取消佈建組織成員。

SCIM 可從組織設定中的 **驗證** 分頁進行設定。SCIM 權杖是組織擁有的帳戶權杖，範圍限於 SCIM 存取，且僅在產生時顯示一次。

> [!NOTE]
> SCIM 控制成員資格和生命週期。它不會取代<.localized_link href="/guides/integrations/authentication/sso">單一登入</.localized_link>。如果已佈建的使用者也應透過您的身分識別提供者登入，請另行設定 SSO。

已佈建的使用者已經是組織成員。當他們使用相同的電子郵件地址登入時，該成員資格可以建立信任以連結其提供者身分。<.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">已驗證的登入電子郵件網域</.localized_link>和<.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">註冊政策</.localized_link>控制尚未佈建或新增至組織的使用者。

## Okta {#okta}

Okta 為 Tuist 使用兩個獨立的應用程式：

- 一個 **OIDC Web 應用程式** 用於登入 Tuist。
- 一個 **SCIM 2.0 Test App (Header Auth)** 應用程式，用於將使用者和群組佈建至 Tuist。

如果使用者應使用 Okta 登入，請先設定<.localized_link href="/guides/integrations/authentication/sso#okta">Okta SSO</.localized_link>，然後按照以下步驟設定 SCIM 佈建。

### 步驟 1：產生 Tuist SCIM 權杖 {#okta-step-1}

1. 在 Tuist 中，前往你組織的 **驗證** 設定分頁。
2. 在 **SCIM 佈建** 區塊中，複製 **SCIM 端點 URL**. 其結尾應為 `/scim/v2`.
3. 點擊 **產生權杖**.
4. 為權杖命名（例如，`Okta`).
5. 複製產生的權杖。Tuist 只會顯示該權杖一次。

### 步驟 2：新增 Okta SCIM 應用程式 {#okta-step-2}

1. 在 Okta 管理員儀表板中，前往 **應用程式 > 應用程式 > 瀏覽應用程式目錄**.
2. 搜尋並新增 **SCIM 2.0 Test App (Header Auth)**.
3. 為其命名為易於識別的名稱，例如 `Tuist SCIM`.
4. 完成 SCIM 測試應用程式的登入設定。Tuist 不使用此應用程式進行登入；登入由 SSO 指南中的 OIDC 應用程式處理。

### 步驟 3：設定 API 整合 {#okta-step-3}

1. 開啟 SCIM 應用程式的 **佈建** 分頁。
2. 在 **設定 > 整合**, 點擊 **設定 API 整合** 或 **編輯**.
3. 勾選 **啟用 API 整合**.
4. 將 Tuist **SCIM 端點 URL** 貼到 Okta 的 **Base URL** 欄位。
5. 將 Tuist SCIM 權杖貼到 **API Token** 前綴加上 `Bearer `。例如 `Bearer tuist_scim_...`。Okta 會將此欄位作為 `Authorization` 標頭傳送，而 Tuist 預期會收到 bearer 權杖。
6. 啟用 **匯入群組** 如果您希望 Okta 讀取 Tuist 的 SCIM 群組。
7. 點擊 **測試 API 憑證**. Okta 應該會回報整合已成功驗證。
8. 點擊 **儲存**.

### 步驟 4：啟用佈建動作 {#okta-step-4}

1. 在 SCIM 應用程式的 **佈建** 標籤頁中，開啟 **設定 > 至應用程式**.
2. 點擊 **編輯**.
3. 啟用：
   - **建立使用者**
   - **更新使用者屬性**
   - **停用使用者**
4. 點擊 **儲存**.

### 步驟 5：指派使用者或群組 {#okta-step-5}

1. 開啟 SCIM 應用程式的 **指派** 分頁。
2. 指派應佈建至 Tuist 的使用者或群組。
3. 如果他們也需要透過 SSO 登入，請將相同的使用者或群組指派至 Okta OIDC 應用程式。
4. 檢查 Tuist 的 **成員** 分頁，以確認已指派的使用者出現在組織中。

若要測試取消佈建，請在 Okta 中取消指派或停用使用者，並驗證他們是否從 Tuist 組織的 **成員** 分頁。

### 指派角色 {#okta-assigning-roles}

Tuist 有三種 <.localized_link href="/guides/server/accounts-and-projects#roles">角色</.localized_link>: `admin`, `user` 與 `viewer`。Tuist 針對每個角色公開一個 SCIM 群組：`Tuist Admins`, `Tuist Users` 與 `Tuist Viewers`。請透過以下方式將 Okta 群組對應至這些群組： **群組推送**:

1. 為每個要指派的角色挑選或建立 Okta 群組，並在 SCIM 應用程式的 **指派** 分頁。
2. 請確保 **匯入群組** 已在 API 整合中啟用，然後開啟 SCIM 應用程式的 **匯入** 分頁並按一下 **立即匯入** ，讓 Okta 瞭解 Tuist 的群組。
3. 開啟 SCIM 應用程式的 **推送群組** 分頁並按一下 **推送群組 > 依名稱尋找群組**.
4. 選取 Okta 群組，選擇 **連結群組** 作為推送動作，並選取相符的 Tuist 群組。Tuist 不支援透過 SCIM 建立群組，因此請連結至現有群組，而非建立新群組。
5. 點擊 **儲存** 並針對其餘角色重複此操作。

將使用者新增至已連結的群組會賦予其該角色。將他們從群組中移除，會使其退回組織為單一登入成員預設註冊的角色，除非管理員在以下位置變更了該角色，否則預設為 `user`： **設定 > 驗證**. 不在任何已連結群組中的使用者也會獲得該角色。將使用者從群組中移除並不會將其從組織中移除；若需移除，請在 Okta 中取消指派或停用他們。

## Microsoft Entra ID {#microsoft-entra-id}

Entra ID 透過非圖庫企業應用程式為 Tuist 進行佈建。如果使用者也需要使用 Entra ID 登入，請先設定 <.localized_link href="/guides/integrations/authentication/sso#microsoft-entra-id">Microsoft Entra ID SSO</.localized_link>。

你為單一登入註冊的應用程式與用於佈建的企業應用程式可以是同一個。佈建是在企業應用程式項目上進行設定的。

### 步驟 1：產生 Tuist SCIM 權杖 {#entra-step-1}

1. 在 Tuist 中，前往你組織的 **驗證** 設定分頁。
2. 在 **SCIM 佈建** 區塊中，複製 **SCIM 端點 URL**. 其結尾應為 `/scim/v2`.
3. 點擊 **產生權杖**.
4. 為權杖命名（例如，`Entra ID`).
5. 複製產生的權杖。Tuist 只會顯示該權杖一次。

### 步驟 2：設定佈建 {#entra-step-2}

1. 在 Microsoft Entra 系統管理中心中，前往 **身分識別 > 應用程式 > 企業應用程式** 並開啟 Tuist 應用程式。
2. 開啟 **佈建** 並將 **佈建模式** 設為 **自動**.
3. 將 **租用戶 URL** 設為 Tuist SCIM 端點 URL。
4. 將 **秘密權杖** 設為 Tuist SCIM 權杖。請單獨輸入權杖，不要加上 `Bearer ` 前綴；Entra ID 會自行加上該協定。
5. 點擊 **測試連線**. Entra ID 應該會回報提供的憑證已獲授權。
6. 儲存設定。

### 步驟 3：設定比對屬性 {#entra-step-3}

1. 在 **對應**, 下，開啟 **佈建 Microsoft Entra ID 使用者**.
2. 確認 `userPrincipalName` 或 `mail` 對應至 SCIM 的 `userName` 屬性，並確認此屬性是用於 **比對優先順序 1**.
3. 如果存在 `externalId`，請將其從比對屬性中移除。

Tuist 透過 `userName` 來比對已佈建的使用者。它不會儲存 Entra ID 作為 `externalId` 傳送的目錄物件識別碼，因此對該屬性進行篩選無法找到現有成員，且佈建週期可能會出現無法預期的行為。

### 步驟 4：停用群組佈建 {#entra-step-4}

在 **對應**, 將 **佈建 Microsoft Entra ID 群組** 設為停用。

Tuist 的 SCIM 群組是每個組織角色對應的固定群組，而非你可以建立的目錄群組，因此嘗試佈建目錄群組會失敗。請改為按照下方說明指派角色。

### 步驟 5：指派使用者並開始佈建 {#entra-step-5}

1. 開啟應用程式的 **使用者和群組** 分頁，並指派應佈建至 Tuist 的使用者或群組。
2. 返回 **佈建** 並啟動它。
3. 檢查 Tuist 的 **成員** 分頁，以確認已指派的使用者出現在組織中。

Entra ID 會依照自己的排程進行佈建，通常為每 40 分鐘一次，因此成員不會立即出現。請使用 **依需求佈建** 來立即測試單一使用者。

若要測試取消佈建，請在 Entra ID 中取消指派或停用使用者，並確認他們從 Tuist 組織的 **成員** 分頁。

如果你稍後變更佈建範圍，例如從 **同步所有使用者和群組** 設為 **僅同步已指派的使用者和群組**, 點擊 **重新啟動佈建** 。Entra ID 只有在重新啟動後才會套用新範圍，包括取消佈建不再屬於該範圍的使用者。

### 指派角色 {#entra-assigning-administrators}

Tuist 有三種 <.localized_link href="/guides/server/accounts-and-projects#roles">角色</.localized_link>: `admin`, `user` 和 `viewer`。若要從 Entra ID 設定：

1. 在 **應用程式註冊**, 中開啟 Tuist 應用程式，並為每個要指派的 Tuist 角色新增應用程式角色。將 **允許的成員類型** 設為 **使用者/群組** 及 **值** 設為 `admin`, `user` 或 `viewer`.
2. 在企業應用程式的 **使用者和群組** 分頁中，為每個使用者或群組指派其中一個應用程式角色。一個使用者可以擁有多個應用程式角色。Tuist 會套用權限最高的角色，其中 `admin` 權限高於 `user`，而 `user` 權限高於 `viewer`，因此屬於映射到不同角色之群組的使用者，將獲得其中最高的權限。
3. 在 **佈建 > 對應**, 開啟 **進階選項** 下拉式選單並選取 **編輯目標使用者屬性**. 新增名為 `roles` 的屬性，將 **類型** 設為 `String`，並 **多值** 勾選。
4. 在 **佈建 > 對應 > 佈建 Microsoft Entra ID 使用者**, 點擊 **新增對應**. 將 **對應類型** 設為 **運算式**, **運算式** 設為 `AssertiveAppRoleAssignmentsComplex([appRoleAssignments])`，並將 **目標屬性** 設為你新增的 `roles` 屬性。
5. 將佈建範圍保持設定為 **僅同步已指派的使用者和群組**. `AssertiveAppRoleAssignmentsComplex` 不相容於 **同步所有使用者和群組**.

`AssertiveAppRoleAssignmentsComplex` 會傳送使用者擁有的每個應用程式角色，並且也會傳送移除動作，因此在 Entra ID 中移除角色會將使用者降級為其仍擁有的最高權限角色。將 `SingleAppRoleAssignment([appRoleAssignments])` 對應至 `roles[primary eq "True"].value` 也可行，但它只會傳送一個角色，且當使用者擁有多個角色時，Entra ID 不保證會選取哪一個。

在 Entra ID 中變更使用者的應用程式角色，會在下一個佈建週期更新其 Tuist 角色。未佈建應用程式角色，或值不是 `admin`, `user` 或 `viewer`，將獲得組織讓單一登入成員註冊時的角色，預設為 `user`，除非管理員在下方變更了它 **設定 > 驗證**.

## 生命週期行為 {#lifecycle-behavior}

當你的身分識別提供者將使用者指派給佈建應用程式時，若 Tuist 尚未記錄該電子郵件，Tuist 會建立該使用者並將其加入組織。若該電子郵件已屬於組織外的現有 Tuist 使用者，Tuist 僅在組織能證明該使用者隸屬於該組織時，才會加入該使用者並寄送電子郵件通知：該電子郵件位於組織的<.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">已驗證的登入電子郵件網域</.localized_link>內（在自行託管的執行個體中，為 Okta 或自訂提供者所儲存的登入電子郵件網域），或該使用者已透過組織的單一登入進行登入。由你的 SCIM 整合所建立，且你的組織仍自行管理的使用者（如下所述），也會被重新加入。否則 Tuist 會以 `409` 拒絕該請求，藉此防止身分識別提供者僅憑電子郵件地址就將人員拉入組織，並強制其使用單一登入。請改從組織的成員頁面邀請這些使用者；他們接受邀請後，你的身分識別提供者便會像管理其他成員一樣管理他們，且在移除後需要新的邀請才能將其重新加入。若要為已擁有 Tuist 帳號的人員啟用佈建功能，請在指派前先驗證登入電子郵件網域，以免首次佈建週期對他們全部失敗。Tuist 也會以 `409` 拒絕由其他組織的 SCIM 整合所建立的帳號，防止身分識別提供者接管由其他組織管理的帳號。

無論你使用哪個單一登入提供者，你的身分識別提供者只能在目前與新的電子郵件都位於你的<.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">已驗證的登入電子郵件網域</.localized_link>內時，才能變更使用者的電子郵件 (`userName`)，因此請在身分識別提供者變更電子郵件前先進行驗證。在自架執行個體上，Okta 或自訂提供者儲存的登入電子郵件網域會被視為已驗證。驗證網域需要設定單一登入，因此僅使用 SCIM 的組織無法變更電子郵件。一個組織只能驗證一個網域，因此你的身分識別提供者無法將使用者移至其他網域，或變更工作區中其他網域的電子郵件。

你的組織也必須繼續自行管理該帳戶。這表示 Tuist 是透過你的 SCIM 整合建立該帳戶，且自此之後，使用者尚未設定密碼、使用組織單一登入以外的提供者登入、認領代理人註冊，或加入其他組織。如果使用者已登入，但其單一登入連結隨後被移除（例如從成員頁面將其移除），只有當其電子郵件位於你的已驗證登入電子郵件網域內，且（若使用 Google）在他們再次登入後，才會再次被視為由組織管理。一旦使用者透過其他方式登入並認領了該帳戶，即使該登入方式隨後被取消連結，帳戶仍歸其所有。Tuist 會以 `400` 和 `mutability` SCIM 錯誤類型拒絕不符合這些條件的變更。當使用者註冊了驗證器應用程式時，Tuist 也會以相同方式拒絕變更，以防新電子郵件被用來繞過驗證器應用程式：也就是使用者先關閉驗證器、你的身分識別提供者送出變更，然後使用者再重新設定驗證器。Tuist 仍會套用同一請求中傳送的停用操作，但不會套用任何角色變更。Tuist 也拒絕在其他組織已驗證的登入網域中建立使用者，或將使用者重新命名至該網域，以及在 tuist.dev（Tuist 自己的網域）上執行這些操作。重新命名會清除使用者已證明其控制舊位址的記錄。

當你的已驗證登入電子郵件網域之外的位址擁有者，透過重設密碼、使用組織單一登入以外的提供者登入，或證明該位址以連線代理，認領了你的 SCIM 整合所建立的帳號時，他們在你組織中的成員資格即告終止，因為他們從未同意加入。如果他們是組織的唯一成員，則成員資格會保留。接著，你的身分提供者針對該使用者會收到 `404`，若嘗試再次建立則會收到 `409`。請從成員頁面邀請他們以重新加入，或在佈建前驗證登入電子郵件網域，這樣認領帳號就不會影響成員資格。在自行託管的執行個體上，Okta 或自訂提供者儲存的登入電子郵件網域會被視為已驗證。

當你的身分識別提供者取消指派或停用該使用者時，Tuist 會移除其組織角色，同時保留使用者紀錄及其擁有的所有工作。自動加入功能不會將已取消佈建的使用者重新加回，即使你的組織稍後啟用它也一樣；只有當你的身分識別提供者重新佈建該使用者、發出邀請，或由管理員新增時才會加回。當你的組織自動加入單一登入使用者時，Tuist 也會從其帳戶取消連結你的單一登入，這與從成員頁面移除成員的效果相同，以避免自動加入功能將他們留在組織中。在他們再次透過你的單一登入登入之前，你的身分識別提供者只能在以下情況將他們重新加回：其電子郵件位於你已驗證的登入電子郵件網域中，且你的組織仍如上述般獨立管理該帳戶；或者，對於由你的 SCIM 整合建立的使用者，其電子郵件位於你的 Google Workspace 網域中，且尚未透過其他方式認領該帳戶。取消佈建不會在全域停用該使用者，因為同一個 Tuist 使用者可以屬於其他組織。

Tuist 公開三個合成 SCIM 群組：`Tuist Admins`, `Tuist Users` 和 `Tuist Viewers`。將成員加入群組會設定其組織角色。將成員從符合其目前角色的群組中移除，會將其移回註冊角色，而成員資格本身僅在使用者被取消指派或停用時才會結束。身分識別提供者也可以透過使用者上的 SCIM `roles` 屬性來設定角色，值為 `admin`, `user` 或 `viewer`。傳送多個值的身分識別提供者會取得其中權限最高的值，其中 `admin` 高於 `user`，且 `user` 高於 `viewer`.

## 支援的 SCIM 功能 {#supported-scim-features}

Tuist 支援身分識別提供者進行生命週期管理所需的 SCIM 2.0 端點：

- `POST`, `GET`, `PUT`, `/Users` 的 `PATCH` 和 `DELETE`.
- `/Groups` 的 `GET` 和 `PATCH`.
- `/ServiceProviderConfig` 的 SCIM 探索端點, `/ResourceTypes` 和 `/Schemas`.
