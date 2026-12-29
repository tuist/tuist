---
{
  "title": "Origin",
  "titleTemplate": ":title | Git 代管平台 | 整合 | 指南 | Tuist",
  "description": "將原生 Cursor Origin 儲存庫連接至 Tuist 拉取請求報告。"
}
---
# Origin 整合 {#origin}

Tuist 可以喺原生 [Cursor Origin](https://cursor.com/docs/api/origin) 儲存庫發佈建置、測試、預覽同封裝報告。佢會更新 app 現有嘅 Tuist Run Report，而唔係每次上傳都發表新留言。

設定

## Tuist 帳戶嘅管理員應該開啟 {#setup}

設定 → 整合 **選擇**, 安裝 Origin App **喺 Origin 卡片中，並喺 Cursor 批准存取。選擇 Tuist 應該存取嘅 Origin 帳戶或命名空間同儲存庫，然後返回 Tuist。連接屬於 Tuist 帳戶，而唔係單個專案。** 你亦可以直接從 Origin 安裝 app。批准存取後，如有需要請登入 Tuist 並選擇要連接嘅組織。只有你管理嘅組織同你嘅個人帳戶可供選擇。即使你嘅個人帳戶係唯一選項，Tuist 都一定會詢問。如果團隊嘅 Tuist 組織未列出，請選擇

建立組織 **或要求其管理員將你設為管理員。清單會喺頁面開啟時更新，所以只要你喺返回 Tuist 後十分鐘內選擇，組織就會出現而唔使重新開始。如果你從 Tuist 開始，組織已經被選中，呢個步驟會被跳過。**, 選擇

新增專案連接 **開啟儲存庫選擇彈出視窗。選擇一個未連接嘅 Tuist 專案同從已連接嘅 Origin 帳戶發現嘅其中一個儲存庫，然後選擇** 建立連接 **如果連接咗多個 Origin 帳戶，請先選擇帳戶。只有原生 Origin 儲存庫可供連接。Tuist 會喺連接專案前再次驗證拉取請求存取權，並採用儲存庫嘅預設分支。**. 使用

管理整合 **喺新分頁開啟 Cursor 嘅同意流程，並調整儲存庫存取權或連接另一個 Origin 帳戶。儲存庫載入失敗會顯示** 重試 **，同成功但為空嘅儲存庫清單分開顯示。**, 同成功嘅空儲存庫清單分開。

使用 <.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link> 嚋驗證結果上傳。

## 批准 app 時，你會授予連接儲存庫同發佈報告所需嘅權限： {#reports-and-permissions}

權限

| 用途 | 拉取請求：讀取 |
| --- | --- |
| 搵出已報告 commit 嘅開放拉取請求。 | 拉取請求審查：讀取同寫入 |
| 讀取、發佈同更新 Tuist Run Report 留言。 | 儲存庫元數據：讀取 |
| 探索儲存庫同佢哋嘅預設分支。由 Origin 自動包含。 | Tuist 唔需要存取你嘅原始碼或合併拉取請求嘅權限。 |

要將結果同拉取請求關聯，上傳必須包含儲存庫嘅 Origin clone URL、Git ref 同完整 commit SHA。只有當呢啲資訊識別出當前 head commit 嘅單個開放拉取請求時，Tuist 先會發佈報告。已取代 commit 嘅結果唔會覆蓋當前報告。

Origin 卡片列出專案至儲存庫嘅連接。選擇

管理 → 移除連接 **管理 → 移除連接** 喺項目連接上停用其報告，而無需卸載應用程式。喺 Cursor 中卸載應用程式以撤銷其存取權限；Tuist 會喺處理安裝通知時，移除該安裝及其項目連接。

## 自託管伺服器 {#server-configuration}

如果你自託管自己嘅 Tuist 伺服器，請先為你嘅部署註冊並設定 Origin 應用程式。請按照 <.localized_link href="/guides/server/self-host/server#platform-origin">Origin 自託管說明</.localized_link>，然後返回上面嘅設定步驟連接帳戶同項目。
