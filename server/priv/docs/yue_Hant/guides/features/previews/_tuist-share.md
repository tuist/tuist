## tuist share 嘅 Tracks {#share-tracks}

對於使用 `tuist share` 發佈嘅工作流程，請使用 `--track` 嚟選擇 track：

```bash
tuist share App --track beta
tuist share App --track nightly
```

## Release notes {#release-notes}

使用 tracks 嚟分組環境，並使用 release notes 嚟說明個別 build 嘅用途：

```bash
tuist share App --track QA --release-notes "Fix sign-in and improve the checkout flow"
```

將 `App` 替換為你嘅 app 名稱、應用程式檔案路徑、或者可執行檔發佈及其 `--executable` 選項。Release notes 係選填嘅純文字，最多 10,000 個字元。第一個非空白行會喺預覽清單中顯示為單行摘要，方便你一眼睇到 build 號碼同其他識別資訊。過長嘅行會被截斷；完整說明會顯示喺詳細頁面。搜尋會比對顯示名稱同完整 release notes，包括摘要中未顯示嘅行。支援多行說明，例如 `--release-notes "$(< release-notes.txt)"`。佢哋唔會改變 app 嘅顯示名稱或其所屬 track。

### 相容性 {#preview-metadata-compatibility}

Release notes 唔會改變 build 所屬嘅預覽。預覽收到嘅第一份說明會被保留：之後嘅上傳可以為未有說明嘅預覽新增說明，但唔可以覆寫或清除現有嘅說明。喺 release notes 功能推出前上傳嘅預覽，即使冇說明都依然有效。

Self-hosted 部署需要支援 release notes 同 track 篩選嘅伺服器版本，並配合更新嘅用戶端。較舊嘅伺服器會忽略呢啲說明。關於 list endpoints 嘅 track 同搜尋篩選，請參閱 [API 參考](https://tuist.dev/api/docs).

## Pull/merge request 留言 {#pullmerge-request-comments}

> [!WARNING]
> **需要整合 Git forge**
>
> 要取得自動 pull/merge request 留言，請將你嘅 <.localized_link href="/guides/server/accounts-and-projects">遠端專案</.localized_link> 同 Git forge 整合： <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>，或者 <.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.

當你嘅 Tuist 專案同 Git 平台連接後，請加入 <.localized_link href="/cli/share">`tuist share`</.localized_link> 喺 CI 成功 build 應用程式之後。Tuist 會直接喺你嘅 pull/merge request 發佈預覽連結，令審閱者唔使喺本機 build 都可以進行測試：

![附有 Tuist Preview 連結嘅 GitHub app 留言](/images/guides/features/github-app-with-preview.png)

## 自動化 {#automations}

要喺唔加 CI 步驟嘅情況下通知測試人員，請選擇 **Preview 已發佈** 喺<.localized_link href="/guides/features/automations#project-events">Automations</.localized_link>入面，並加入 Slack 或 webhook 動作。

如果要自訂 CI 工作流程，請使用 `--json` 從 `tuist share` 取得 JSON 輸出:

```bash
tuist share --json
```

將結果用於自訂自動化，例如從 CI 發送 Slack 訊息。`url` 鍵包含完整嘅預覽連結；`qrCodeURL` 指向一個 QR code 圖片，方便喺裝置上開啟預覽：

```json
{
  "id": 1234567890,
  "url": "https://tuist.dev/preview/1234567890",
  "qrCodeURL": "https://tuist.dev/preview/1234567890/qr-code.svg"
}
```
