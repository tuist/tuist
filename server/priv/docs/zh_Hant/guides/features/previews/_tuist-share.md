## 使用 tuist share 的軌道 {#share-tracks}

對於使用 `tuist share` 發佈的工作流程，請使用 `--track` 來選擇軌道：

```bash
tuist share App --track beta
tuist share App --track nightly
```

## 發行備註 {#release-notes}

使用軌道來區分環境群組，並使用發行備註來說明個別建置的用途：

```bash
tuist share App --track QA --release-notes "Fix sign-in and improve the checkout flow"
```

將 `App` 替換為你的應用程式名稱、應用程式檔案路徑，或是可執行檔發佈及其 `--executable` 選項。發行備註為選填的純文字，最多 10,000 個字元。第一個非空白行會以單行摘要的形式顯示在預覽清單中，讓建置版本號和其他識別資訊一目了然。過長的行會被截斷；完整備註會顯示在詳細資訊頁面。搜尋功能會比對顯示名稱和完整的發行備註，包含未顯示在摘要中的行。支援多行備註，例如 `--release-notes "$(< release-notes.txt)"`。這些備註不會改變應用程式的顯示名稱或其所在的軌道。

### 相容性 {#preview-metadata-compatibility}

發行備註不會改變建置所屬的預覽。預覽收到的第一份備註會被保留：後續上傳可以為沒有備註的預覽新增備註，但無法覆寫或清除現有的備註。在發行備註功能推出前上傳的預覽，即使沒有備註也依然有效。

自行託管的部署需要支援發行備註和軌道篩選的伺服器版本，並搭配更新的用戶端。較舊的伺服器會忽略備註。如需清單端點的軌道和搜尋篩選器，請參閱 [API 參考文件](https://tuist.dev/api/docs).

## 拉取/合併請求留言 {#pullmerge-request-comments}

> [!WARNING]
> **需要整合 Git 代管平台**
>
> 若要取得自動的拉取/合併請求留言，請將你的 <.localized_link href="/guides/server/accounts-and-projects">遠端專案</.localized_link> 與 Git 代管平台整合： <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>，或 <.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.

當你的 Tuist 專案與 Git 平台連線後，請新增 <.localized_link href="/cli/share">`tuist share`</.localized_link> 在 CI 中應用程式建置成功後。Tuist 會直接在拉取/合併請求中發佈預覽連結，讓審查人員無需在本機建置即可進行測試：

![附有 Tuist 預覽連結的 GitHub 應用程式留言](/images/guides/features/github-app-with-preview.png)

## 自動化 {#automations}

若要在不新增 CI 步驟的情況下通知測試人員，請選擇 **預覽已發布** 在<.localized_link href="/guides/features/automations#project-events">自動化</.localized_link>中，並新增 Slack 或 Webhook 動作。

若使用自訂 CI 工作流程，請使用 `--json` 從 `tuist share` 取得 JSON 輸出:

```bash
tuist share --json
```

將結果用於自訂自動化，例如從 CI 發送 Slack 訊息。`url` 鍵包含完整的預覽連結；`qrCodeURL` 指向 QR code 圖片，用於在裝置上開啟預覽：

```json
{
  "id": 1234567890,
  "url": "https://tuist.dev/preview/1234567890",
  "qrCodeURL": "https://tuist.dev/preview/1234567890/qr-code.svg"
}
```
