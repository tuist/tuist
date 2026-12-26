---
{
  "title": "Origin",
  "titleTemplate": ":title | Git 代管平台 | 整合 | 指南 | Tuist",
  "description": "將原生 Cursor Origin 儲存庫連線至 Tuist 拉取請求報告。"
}
---
# Origin 整合 {#origin}

Tuist 可在原生 [Cursor Origin](https://cursor.com/docs/api/origin) 儲存庫的拉取請求上發布建置、測試、預覽和套件報告。它會更新應用程式現有的 Tuist Run Report，而不是在每次上傳時發布新留言。

安裝此應用程式不會執行建置或測試。你現有的工作流程會繼續將結果上傳至 Tuist，而此整合會將這些結果帶入你的拉取請求中。

## 設定 {#setup}

Tuist 帳戶的管理員應開啟 **設定 → 整合**, ，選擇 **安裝 Origin 應用程式** 卡片中的選項，並在 Cursor 中核准存取權限。選擇 Tuist 應存取的 Origin 帳戶或命名空間及儲存庫，然後返回 Tuist。此連線屬於 Tuist 帳戶，而非單一專案。

你也可以直接從 Origin 安裝應用程式。核准存取權限後，視需要登入 Tuist 並選擇要連線的組織。僅列出你管理的組織和你的個人帳戶。即使你的個人帳戶是唯一選項，Tuist 仍會進行確認。如果未列出你團隊的 Tuist 組織，請選擇 **建立組織**, ，或要求其中一位管理員將你設為管理員。清單會在頁面開啟時更新，因此只要在返回 Tuist 後十分鐘內選擇該組織，它就會出現而無需重新開始。如果你是從 Tuist 開始操作，則組織已選取，此步驟會被略過。

選擇 **新增專案連線** 以開啟儲存庫選取視窗。選取一個未連線的 Tuist 專案，以及從已連線的 Origin 帳戶探索到的其中一個儲存庫，然後選擇 **建立連線**. 如果已連線多個 Origin 帳戶，請先選擇帳戶。僅原生 Origin 儲存庫可供連線。Tuist 會在連線專案前再次驗證拉取請求存取權限，並採用儲存庫的預設分支。

使用 **管理整合** 以在新分頁中開啟 Cursor 的同意流程，並調整儲存庫存取權限或連線另一個 Origin 帳戶。儲存庫載入失敗時會顯示 **重試**, ，與成功載入但為空的儲存庫清單分開顯示。

使用<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>來驗證結果上傳。

## 報告與權限 {#reports-and-permissions}

核准此應用程式時，你將授予連線儲存庫和發布報告所需的權限：

| 權限 | 用途 |
| --- | --- |
| 拉取請求：讀取 | 尋找所報告提交的開啟拉取請求。 |
| 拉取請求審查：讀取與寫入 | 讀取、發布及更新 Tuist Run Report 留言。 |
| 儲存庫中繼資料：讀取 | 探索儲存庫及其預設分支。由 Origin 自動包含。 |

Tuist 不需要存取你的原始碼或合併拉取請求的權限。

若要將結果與拉取請求關聯，上傳內容必須包含儲存庫的 Origin 複製 URL、Git 參照和完整的提交 SHA。只有當這些資訊能識別出目前頭部提交的單一開啟拉取請求時，Tuist 才會發布報告。已取代提交的結果不會覆寫目前的報告。

Origin 卡片會列出專案至儲存庫的連線。選擇 **管理 → 移除連線** 在專案連線上即可停止其回報而無需解除安裝應用程式。在 Cursor 中解除安裝應用程式以撤銷其存取權限；Tuist 在處理安裝通知時，會移除該安裝及其專案連線。

## 自架伺服器 {#server-configuration}

如果你自行架設 Tuist 伺服器，請先為你的部署環境註冊並設定 Origin 應用程式。請參閱 <.localized_link href="/guides/server/self-host/server#platform-origin">Origin 自架說明</.localized_link>，然後返回上述設定步驟以連線帳戶與專案。
