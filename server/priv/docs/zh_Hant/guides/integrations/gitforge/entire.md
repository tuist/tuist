---
{
  "title": "Entire",
  "titleTemplate": ":title | Git 代管平台 | 整合 | 指南 | Tuist",
  "description": "在 Entire Trails 上發布 Tuist 的建置、測試、套件與預覽洞察。"
}
---
# Entire 整合 {#entire}

Tuist 可將建置、測試、預覽與套件的洞察發布至公開與草稿狀態的 [Trails](https://docs.entire.com/guides/trails/overview) 於 [Entire](https://entire.com) 儲存庫。每個 Trail 都會獲得一個 Tuist 閘道，包含執行報告、針對失敗與不穩定測試的整體變更發現，以及摘要評論；Tuist 會在收到新洞察時更新該評論，而不是每次上傳都發布新評論。

安裝外掛程式不會執行建置或測試。你現有的工作流程會繼續將結果上傳至 Tuist，而此整合會將這些結果帶入你的 Trails 中。

## 設定 {#setup}

Tuist 帳戶的管理員會安裝此外掛程式，然後將儲存庫連線至 Tuist 專案，做法與 <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link> 和 <.localized_link href="/guides/integrations/gitforge/origin">Origin</.localized_link> 整合相同。

1. 開啟你帳戶的 **設定 → 整合**.
2. 在 Entire 卡片中，選擇 **安裝 Entire 外掛程式**. 選擇要與 Tuist 分享的 Entire 專案與儲存庫。

   ![從帳戶整合安裝 Entire 外掛程式](/images/guides/integrations/gitforge/entire/integrations.png)

3. 回到 Tuist，選擇 **新增專案連線**. 在 **選擇要連線的儲存庫**, 中選擇你的 Tuist 專案與 Entire 儲存庫，然後選擇 **建立連線**. 如果只有一個 Tuist 專案可用，系統會自動選取它。

   ![將 Tuist 專案連線至 Entire 儲存庫](/images/guides/integrations/gitforge/entire/add-project-connection.png)

4. 繼續使用現有且已驗證的 Tuist 指令從 CI 上傳結果，例如使用<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>。Tuist 會將結果與每個 Trail 目前的 head commit 進行比對，因此不需要 Entire 專屬的旗標。

Tuist 專案可以保留其 GitHub 連線，同時發布至 Entire，這在 Entire 儲存庫鏡像 GitHub 儲存庫時非常有用。此整合不需要 Tuist 的 CI 執行器，也不會變更你的 CI 提供者。

## 報告與權限 {#reports-and-permissions}

安裝外掛程式時，你需要授予它尋找 Trails 與發布報告所需的權限：

| 權限 | 用途 |
| --- | --- |
| 儲存庫內容：讀取 | 接收 Trail 事件，並尋找包含其 head commit 的公開與草稿 Trails。 |
| 檢查：寫入 | 在 Trail 的 head commit 上發布 Tuist 閘道。 |
| 發現：寫入 | 將失敗與不穩定測試發布為發現，並解決被較新報告取代的發現。 |
| 討論：寫入 | 發布與更新摘要評論。若無此權限，Tuist 仍會發布閘道與發現。 |

Tuist 不需要你原始碼的寫入權限，也不需要合併 Trails 的權限。

Tuist 會在每個 Trail 上發布三項內容：

- **閘道:** Tuist 檢查會顯示在 **閘道** ，並附上執行報告與指向 Tuist 專案的連結。它列在 Tuist 外掛下，與 GitHub 鏡像的 **檢查** 閘道。它會以 `neutral` 結論完成，Entire 會將其顯示為通過，因為上傳的結果不會告知 Tuist 每個預期的 CI 任務是否已完成。即使有發現問題，它也不會阻擋合併，因此請保留 CI 提供商的必填檢查以強制執行通過/失敗狀態。
- **發現問題:** 失敗的測試與不穩定測試會顯示為整體變更的發現問題，並連結至 Tuist 上的測試案例。發現問題不會影響 Entire 的 Agent 審查閘道。
- **摘要留言:** 與 GitHub 和 Origin 上的拉取請求留言類似，每個專案在每個 Trail 中保留一則 Tuist 執行報告留言。如果你刪除了它，下一份報告會再次發布。

當新結果傳入時，Tuist 會為 Trail 目前的 head commit 發布更新的報告，並解決它所取代的發現問題。重試不會建立重複的審查、發現問題或留言，包括當 Entire 對發布的回應遺失時。開啟或重新開啟 Trail 會取得已為其 head commit 上傳的結果。如果目前的 head commit 沒有結果，Tuist 不會發布任何新內容，因此較舊 commit 的閘道無法滿足新 head 的需求。已關閉和已合併的 Trail 不會更新。

Entire 卡片列出專案與儲存庫的連線。選擇 **管理 → 移除連線** 在專案連線上以停止其報告，而無需解除安裝外掛。已發布的報告會保留在 Entire 上，重新連線會開始新的報告。若要變更外掛的儲存庫存取權或解除安裝它，請使用專案的 **外掛** 在 Entire 中的設定。

## 自行託管的伺服器 {#server-configuration}

如果你託管自己的 Tuist 伺服器，請先為你的部署環境註冊並設定 Entire 外掛。請遵循<.localized_link href="/guides/server/self-host/server#platform-entire">Entire 自行託管說明</.localized_link>，然後返回上述設定步驟以連線帳號和專案。
