---
{
  "title": "Entire",
  "titleTemplate": ":title | Git forges | 整合 | 指南 | Tuist",
  "description": "喺 Entire Trails 發佈 Tuist 嘅 build、test、bundle 同 preview 分析結果。"
}
---
# Entire 整合 {#entire}

Tuist 可以將 build、test、preview 同 bundle 嘅分析結果發佈至公開同草稿狀態嘅 [Trails](https://docs.entire.com/guides/trails/overview) ，喺 [Entire](https://entire.com) 代碼庫。每個 Trail 都會獲分配一個 Tuist gate，內有執行報告、失敗同不穩定測試嘅整體變更分析，以及摘要留言；Tuist 會喺收到新分析結果時更新該留言，而唔係每次上傳都發佈新留言。

安裝外掛程式唔會執行 build 或 test。你現有嘅 workflow 會繼續將結果上傳到 Tuist，而整合功能會將呢啲結果帶入你嘅 Trails。

## 設定 {#setup}

Tuist 帳戶嘅管理員會安裝外掛程式，然後將代碼庫連接至 Tuist 專案，做法同 <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link> 同 <.localized_link href="/guides/integrations/gitforge/origin">Origin</.localized_link> 整合一樣。

1. 開啟你帳戶嘅 **設定 → 整合**.
2. 喺 Entire 卡片入面，選擇 **安裝 Entire 外掛程式**. 選擇你想同 Tuist 分享嘅 Entire 專案同代碼庫。

   ![從帳戶整合安裝 Entire 外掛程式](/images/guides/integrations/gitforge/entire/integrations.png)

3. 返回 Tuist，選擇 **新增專案連接**. 喺 **選擇要連接嘅代碼庫**, 中選擇你嘅 Tuist 專案同 Entire 代碼庫，然後選擇 **建立連接**. 如果只有一個 Tuist 專案可用，系統會自動選取。

   ![將 Tuist 專案連接至 Entire 代碼庫](/images/guides/integrations/gitforge/entire/add-project-connection.png)

4. 繼續使用你現有嘅已驗證 Tuist 指令從 CI 上傳結果，例如使用 <.localized_link href="/guides/server/authentication#account-tokens">帳戶 token</.localized_link>。Tuist 會將結果配對到每個 Trail 嘅目前 head commit，所以唔需要 Entire 專屬嘅 flags。

Tuist 專案可以保留其 GitHub 連接，同時發佈到 Entire，當 Entire 代碼庫鏡像 GitHub 代碼庫時，呢個功能好有用。呢個整合唔需要 Tuist 嘅 CI 執行器，亦唔會改變你嘅 CI 供應商。

## 報告同權限 {#reports-and-permissions}

安裝外掛程式時，你需要授予佢尋找 Trails 同發佈報告所需嘅權限：

| 權限 | 用途 |
| --- | --- |
| 代碼庫內容：讀取 | 接收 Trail 事件，並尋找公開同草稿狀態嘅 Trails 及其 head commits。 |
| Checks：寫入 | 喺 Trail 嘅 head commit 上發佈 Tuist gate。 |
| Findings：寫入 | 將失敗同不穩定測試發佈為 findings，並解決被較新報告取代嘅 findings。 |
| Discussions：寫入 | 發佈同更新摘要留言。如果冇呢個權限，Tuist 仍然會發佈 gate 同 findings。 |

Tuist 唔需要對你原始碼嘅寫入權限，亦唔需要合併 Trails 嘅權限。

Tuist 會喺每個 Trail 發佈三樣嘢：

- **Gate：** Tuist 檢查會顯示喺 **Gates** 入面，附有執行報告同埋 Tuist 上嘅專案連結。佢會列喺 Tuist 外掛之下，同 GitHub mirror 嘅 **Checks** gate 分開。佢會以 `neutral` 結論完成，Entire 會將佢顯示為通過，因為上傳嘅結果唔會話畀 Tuist 知每個預期嘅 CI 作業係咪已經完成。即使有 findings，佢都唔會阻擋合併，所以請保留你 CI 供應商嘅必要檢查嚟強制執行通過或失敗。
- **Findings：** 失敗測試同不穩定測試會顯示為整體變更嘅 findings，並連結到 Tuist 上嘅測試案例。Findings 唔會計入 Entire 嘅 Agent 審查 gate。
- **Summary comment：** 就好似 GitHub 同 Origin 上嘅 pull request 留言一樣，每個專案喺每個 Trail 都會保留一個 Tuist Run Report 留言。如果你刪除佢，下一個報告會再張貼一次。

隨住新結果到達，Tuist 會為 Trail 目前嘅 head commit 發佈更新報告，並解決佢取代嘅 findings。重試唔會建立重複嘅審查、findings 或留言，即使 Entire 對發佈嘅回應丟失都係一樣。開啟或重新開啟 Trail 會接手已經為其 head commit 上傳嘅結果。如果目前嘅 head commit 冇結果，Tuist 就唔會發佈新內容，所以舊 commit 嘅 gate 唔能夠滿足新 head 嘅要求。已關閉同合併嘅 Trail 唔會更新。

Entire 卡片會列出專案到儲存庫嘅連線。選擇 **Manage → Remove connection** 喺專案連線上，可以停止佢嘅報告而唔使解除安裝外掛。已經發佈嘅報告會保留喺 Entire 上，重新連線會開始新嘅報告。要更改外掛嘅儲存庫存取權或解除安裝佢，請使用專案嘅 **Plugins** 設定。

## 自託管伺服器 {#server-configuration}

如果你自託管 Tuist 伺服器，請先為你嘅部署註冊同設定 Entire 外掛。請遵循 <.localized_link href="/guides/server/self-host/server#platform-entire">Entire 自託管說明</.localized_link>，然後返回上面嘅設定步驟嚟連線帳戶同專案。
