---
{
  "title": "文件",
  "titleTemplate": ":title · 程式碼 · 貢獻者 · Tuist",
  "description": "為 Tuist 文件網站做出貢獻。"
}
---
# 文件 {#docs}

來源： [github.com/tuist/tuist/tree/main/server/priv/docs](https://github.com/tuist/tuist/tree/main/server/priv/docs)

## 用途 {#what-it-is-for}

文件網站託管 Tuist 的產品與貢獻者文件。它是 Tuist 伺服器的一部分，這是一個 Phoenix 應用程式，負責算繪位於 `server/priv/docs/en` 在 `/docs`.

## 如何貢獻 {#how-to-contribute}

編輯位於 `server/priv/docs/en`。翻譯是獨立管理的，因此請勿編輯其他語系目錄。側邊欄定義於 `server/lib/tuist/docs_sidebar.ex`；請將新頁面新增至此處，以便讀者尋找。

當多個頁面共用相同文字時，例如不同建置系統中的相同章節，請將其放入名稱以 `_` 開頭的檔案中，並將其放在這些頁面旁邊，然後透過 `@snippet:` 指向該檔案的 HTML 註解來引入，如同不穩定測試頁面所做的那樣。名稱以 `_` 開頭的檔案不會獨立發布為頁面。

### 本機設定 {#set-up-locally}

請從 `server` 目錄執行伺服器，並遵循其 [設定說明](https://github.com/tuist/tuist/blob/main/server/AGENTS.md):

```bash
cd server
mise install
mise run dev
```

然後開啟 [http://localhost:8080/en/docs](http://localhost:8080/en/docs).

### 產生的內容 {#generated-content}

CLI 參考文件是根據最新 CLI 發布版本的指令規格自動產生的，因此不需要在本機建置。

ProjectDescription API 參考文件獨立託管為 DocC 網站，位於 [projectdescription.tuist.dev](https://projectdescription.tuist.dev)。若要在本機建置，請執行 `mise run docs:project-description` 從儲存庫根目錄。
