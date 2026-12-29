---
{
  "title": "帳戶與專案",
  "titleTemplate": ":title | Server | Guides | Tuist",
  "description": "了解如何在 Tuist 建立和管理帳戶與專案。"
}
---
# 帳戶與專案 {#accounts-and-projects}

部分 Tuist 功能需要伺服器來提供資料持久化並能與其他服務互動。要與伺服器互動，你需要一個帳戶，並將本機專案連接到伺服器上的專案。

## 帳戶 {#accounts}

要使用伺服器，你需要一個帳戶。註冊時會連同你嘅首個組織一併建立，等你即刻有地方放置專案。Handle 會來自身分識別提供者（例如 GitHub）或者你電郵地址嘅首部分，同時亦係你嘅用戶名稱。

組織擁有專案，並可以邀請其他成員協作。組織會透過一個 *handle* 嚟識別，用於建構 URL。你可以建立更多組織，例如為公司建立一個，並喺佢嘅 **設定** 入面刪除首個組織。刪除組織會一併刪除其專案，但會保留你嘅登入同用戶名稱，所以你唔可以將該 handle 用於其他組織。

你可以透過 <.localized_link href="/cli/organization">`tuist organization`</.localized_link> 底下嘅子指令嚟管理組織。要建立新組織，請執行：
```bash
tuist organization create {account-handle}
```

### 組織成員 {#organization-membership}

用戶可以透過邀請、自動單一登入註冊，或者 <.localized_link href="/guides/integrations/authentication/scim">System for Cross-domain Identity Management 佈建</.localized_link> 成為組織成員.

透過組織嘅身份驗證提供者進行認證並唔會自動賦予成員資格。組織嘅 <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">單一登入註冊政策</.localized_link> 會決定來自其信任網域嘅用戶是否需要邀請，定係可以自動加入。

管理員可以從儀表板或透過 <.localized_link href="/cli/organization/invite">`tuist organization invite`</.localized_link> 邀請成員。傳入 `--role admin` 或 `--role viewer`，可讓受邀者接受邀請時獲派 `user` 以外的角色。邀請只在發送者仍有權限邀請該角色時有效。若其角色變更，另一位管理員可以從 **成員**. 移除成員會刪除其發出的邀請。

### 角色 {#roles}

每個組織成員都擁有三種角色之一：

| 角色 | 權限 |
| --- | --- |
| **管理員** | 用戶可以做嘅所有事情，加上管理組織：成員同邀請、專案、計費、代幣、webhook 同設定。 |
| **用戶** | 讀取並處理組織嘅工作：執行建置同測試、寫入快取、建立同刪除預覽，以及更改測試案例嘅狀態。 |
| **檢視者** | 讀取組織嘅工作，但唔會作出任何變更。儀表板、建置、測試執行、不穩定測試同隔離測試、預覽、套件以及 Runner 活動均可讀取。但唔可以將互動式 shell 或 VNC 工作階段連接至 Runner，因為咁樣會喺機器上執行指令。下載執行嘅工作階段封存亦唔允許，因為日誌可能包含憑證。 |

邀請他人時選擇角色，之後可以從 **成員** 嘅儀表板中更改。以呢種方式設定嘅角色唔會被之後嘅登入覆蓋。

### 審計日誌 {#audit-log}

**設定 > 審計日誌** 列出邊個修改咗帳戶嘅 vaults、webhooks、workload trust policies、images 同 Amp workspace connections，由最新開始排列。你可以按事件或資源嚟篩選。Vault 同 secret 嘅改動永遠唔會包含 secret 嘅實際值。收到 secret 嘅 jobs 會記錄喺 vaults 自己嘅 <.localized_link href="/guides/features/remote-builds#secrets">activity log</.localized_link> 入面。.

管理員可以查閱審計日誌。如果要俾其他使用者都可以查閱，請開啟 **檢視審計日誌** 喺 **成員 > 使用者權限**.

你亦可以喺 terminal 查閱：

```bash
tuist account audit-log {account-handle}
tuist account audit-log {account-handle} --resource-type vault_secret --action deleted
tuist account audit-log {account-handle} --json
```

要喺 script 收集日誌，例如複製去你自己嘅 logging system，請使用具備 `account:audit_log:read` scope 並可存取所有 projects 嘅 <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> 嚟呼叫 `GET /api/accounts/{account_handle}/audit-log`。將 response 嘅 `next_cursor` 作為 `after` 參數傳入，即可讀取下一頁。

## 專案 {#projects}

你嘅專案需要透過遠端專案同你嘅帳戶整合。繼續用 GitHub 嚟比較，就好似你有一個本機同遠端儲存庫，你可以將更改推送過去。你可以使用 <.localized_link href="/cli/project">`tuist project`</.localized_link> 嚟建立同管理專案。

專案由完整 handle 識別，呢個結果係將組織 handle 同專案 handle 連接而成。例如，如果你有一個 handle 為 `tuist` 嘅組織，同一個 handle 為 `tuist` 嘅專案，完整 handle 就會係 `tuist/tuist`.

本機同遠端專案之間嘅綁定係透過設定檔完成。如果你冇任何設定檔，請喺 `Tuist.swift` 建立一個並加入以下內容：

```swift
let tuist = Tuist(fullHandle: "{account-handle}/{project-handle}") // e.g. tuist/tuist
```

> [!WARNING]
> **僅限 Tuist 專案嘅功能**
>
> 請注意，部分功能例如 <.localized_link href="/guides/features/cache/module-cache">模組快取</.localized_link> 需要由 Tuist 管理嘅專案。如果你唔係使用 Tuist 嚟管理你嘅專案，就無法使用呢啲功能。


你嘅專案 URL 係使用完整 handle 建構而成。例如，公開嘅 Tuist 儀表板可以喺以下位置存取： [tuist.dev/tuist/tuist](https://tuist.dev/tuist/tuist)，其中 `tuist/tuist` 係專案嘅完整代號。
