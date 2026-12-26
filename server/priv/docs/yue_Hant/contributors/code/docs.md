---
{
  "title": "文件",
  "titleTemplate": ":title · 代碼 · 貢獻者 · Tuist",
  "description": "為 Tuist 文件網站作出貢獻。"
}
---
# 文件 {#docs}

來源： [github.com/tuist/tuist/tree/main/server/priv/docs](https://github.com/tuist/tuist/tree/main/server/priv/docs)

## 用途 {#what-it-is-for}

文件網站託管 Tuist 嘅產品同貢獻者文件。佢係 Tuist server 嘅一部分，呢個係一個 Phoenix 應用程式，負責渲染位於 `server/priv/docs/en` 喺 `/docs`.

## 如何貢獻 {#how-to-contribute}

編輯位於 `server/priv/docs/en`。翻譯係獨立管理嘅，所以唔好編輯其他語言目錄。側邊欄定義喺 `server/lib/tuist/docs_sidebar.ex`；喺嗰度新增頁面，方便讀者搵到。

當多個頁面共用相同文字時，例如跨建構系統嘅相同章節，請將佢放入名稱以 `_` 開頭嘅檔案中，放喺嗰啲頁面旁邊，並用 `@snippet:` HTML 註解指向該檔案，好似不穩定測試頁面咁做。以 `_` 開頭嘅檔案唔會獨立發佈為頁面。

### 本機設定 {#set-up-locally}

由 `server` 目錄執行 server，並遵循其 [設定說明](https://github.com/tuist/tuist/blob/main/server/AGENTS.md):

```bash
cd server
mise install
mise run dev
```

。然後開啟 [http://localhost:8080/en/docs](http://localhost:8080/en/docs).

### 生成內容 {#generated-content}

CLI 參考文件係根據最新 CLI 版本嘅指令規格生成嘅，所以唔需要喺本機構建。

ProjectDescription API 參考文件獨立託管為 DocC 網站，位於 [projectdescription.tuist.dev](https://projectdescription.tuist.dev)。要喺本機建構，請執行 `mise run docs:project-description` ，由儲存庫根目錄執行。
