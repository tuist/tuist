---
{
  "title": "帳號與專案",
  "titleTemplate": ":title | Server | Guides | Tuist",
  "description": "瞭解如何在 Tuist 中建立和管理帳號與專案。"
}
---
# 帳號與專案 {#accounts-and-projects}

部分 Tuist 功能需要伺服器來提供資料持久化並與其他服務互動。要與伺服器互動，你需要一個帳號，並將本地專案連接到伺服器上的專案。

## 帳號 {#accounts}

要使用伺服器，你需要一個帳號。註冊時會連同你的第一個組織一起建立，讓你可以立即為專案找到歸屬。它的代號來自身分識別提供者（例如 GitHub）或你電子郵件地址的第一部分，同時也是你的使用者名稱。

組織擁有專案，並可讓你邀請其他成員共同協作。組織由一個 *代稱* 用於建構 URL。你可以建立更多組織，例如為公司建立一個，並在不再需要時於其 **設定** 中刪除。刪除組織會一併刪除其專案，但會保留你的登入方式和使用者名稱，因此你無法將該代號用於其他組織。

你可以透過 <.localized_link href="/cli/organization">`tuist organization`</.localized_link> 下的子指令來管理組織。要建立新組織，請執行：
```bash
tuist organization create {account-handle}
```

### 組織成員 {#organization-membership}

使用者可以透過邀請、自動單一登入註冊或 <.localized_link href="/guides/integrations/authentication/scim">跨網域身分識別管理佈建</.localized_link> 成為組織成員.

僅透過組織的身分識別提供者進行驗證並不會自動授予成員資格。組織的 <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">單一登入註冊政策</.localized_link> 決定了來自其信任網域的使用者是需要邀請還是可以自動加入。

管理員可以從儀表板或使用 <.localized_link href="/cli/organization/invite">`tuist organization invite`</.localized_link> 邀請成員。傳入 `--role admin` 或 `--role viewer` 可在受邀者接受時賦予其 `user` 以外的角色。邀請僅在發送者仍具備邀請該角色權限時有效。若其角色變更，另一位管理員可以從 **成員**. 移除成員會刪除其發出的邀請。

### 角色 {#roles}

每個組織成員都擁有以下三種角色之一：

| 角色 | 授予的權限 |
| --- | --- |
| **管理員** | 擁有使用者能執行的所有操作，加上管理組織的權限：成員與邀請、專案、計費、權杖、Webhook 和設定。 |
| **使用者** | 讀取並執行組織的工作：執行建置和測試、寫入快取、建立和刪除預覽，以及變更測試案例的狀態。 |
| **檢視者** | 可讀取組織的工作內容，且無法進行任何變更。儀表板、建置、測試執行、不穩定測試與隔離測試、預覽、套件以及 Runner 活動皆可讀取。但無法將互動式 Shell 或 VNC 工作階段附加至 Runner，因為這會在機器上執行指令。也無法下載該執行的工作階段封存檔，因為其日誌可能包含憑證。 |

邀請他人時選擇角色，之後可從 **成員** 頁面在儀表板中變更。以此方式設定的角色不會被後續的登入覆寫。

### 稽核日誌 {#audit-log}

**設定 > 稽核日誌** 列出誰變更了帳號的保險庫、Webhook、工作負載信任政策、映像檔和 Amp 工作區連線，由新到舊排列。可依事件或資源進行篩選。保險庫與機密的變更紀錄中，絕不會包含機密的實際值。接收過機密的工作則記錄於該保險庫專屬的<.localized_link href="/guides/features/remote-builds#secrets">活動日誌</.localized_link>中.

管理員可讀取稽核日誌。若要讓一般使用者也能讀取，請開啟 **檢視稽核日誌** 於 **成員 > 使用者權限**.

你也可以從終端機讀取：

```bash
tuist account audit-log {account-handle}
tuist account audit-log {account-handle} --resource-type vault_secret --action deleted
tuist account audit-log {account-handle} --json
```

若要從腳本收集資料，例如將其複製到你自己的日誌系統，請使用具備 `account:audit_log:read` 範圍及所有專案存取權限的<.localized_link href="/guides/server/authentication#account-tokens">帳號權杖</.localized_link>呼叫 `GET /api/accounts/{account_handle}/audit-log`。將回應中的 `next_cursor` 作為 `after` 參數傳入，即可讀取下一頁。

## 專案 {#projects}

你的專案需要透過遠端專案與你的帳號整合。繼續與 GitHub 的比較，這就像擁有一個本地和一個遠端儲存庫，你可以將變更推送到遠端。你可以使用 <.localized_link href="/cli/project">`tuist project`</.localized_link> 來建立和管理專案。

專案透過完整代稱來識別，該代稱是將組織代稱和專案代稱串接而成的結果。例如，如果你有一個代稱為 `tuist` 的組織，以及一個代稱為 `tuist` 的專案，完整代稱將是 `tuist/tuist`.

本地與遠端專案之間的綁定是透過設定檔完成的。如果你沒有任何設定檔，請在 `Tuist.swift` 建立它並新增以下內容：

```swift
let tuist = Tuist(fullHandle: "{account-handle}/{project-handle}") // e.g. tuist/tuist
```

> [!WARNING]
> **Tuist 專案專屬功能**
>
> 請注意，某些功能（如 <.localized_link href="/guides/features/cache/module-cache">模組快取</.localized_link>）需要由 Tuist 管理的專案。如果你未使用 Tuist 管理專案，將無法使用這些功能。


你的專案 URL 是透過使用完整代稱建構的。例如，公開的 Tuist 儀表板可透過以下位址存取： [tuist.dev/tuist/tuist](https://tuist.dev/tuist/tuist), 其中 `tuist/tuist` 是專案的完整識別碼。
