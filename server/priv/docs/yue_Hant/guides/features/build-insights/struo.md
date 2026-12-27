---
{
  "title": "Struo 構建洞察",
  "titleTemplate": ":title · 構建洞察 · 功能 · 指南 · Tuist",
  "description": "實時追蹤 Struo 執行，並喺 Tuist 儀表板入面檢查動作、耗時、失敗同快取決策。"
}
---
# Struo 構建洞察 {#struo-build-insights}

<a id="once-build-insights"></a>

Struo 會喺執行期間將運行串流傳輸至 Tuist，等你唔使等待最終 CI 日誌即可追蹤進度。開啟運行開始時輸出嘅儀表板連結，即可檢查其圖表、動作狀態同快取決策。

> [!IMPORTANT]
> **要求**
>
> - 完成 <.localized_link href="/guides/get-started/struo-project">開始使用 Struo</.localized_link> 並驗證運行 Struo 嘅機器。

## 上報你嘅構建 {#report-your-builds}

繼續使用你嘅 Struo 指令：

```bash
struo build MyApplication
```

實時上報盡力而為。無法使用嘅上報端點或過期嘅工作階段唔會導致構建失敗。請重新登入 `struo auth login --provider tuist` 如果工作階段過期。

## 儀表板顯示嘅內容 {#what-the-dashboard-shows}

使用 **構建** 同 **構建執行** 比較唔同時間、分支以及本地或 CI 環境嘅執行。每次執行可以包括：

- 請求嘅指令、狀態、開始時間同持續時間。
- Struo 版本同上報嘅主機資訊。
- 動作及其依賴、狀態、持續時間同快取結果。
- 上報嘅動作錯誤。
- 客戶端上報嘅 Git 分支、提交同 CI 上下文。

搜尋同篩選動作以搵出失敗或緩慢嘅工作。上報嘅動作名稱同原始碼檔案有助將工作對應返原始碼；較舊嘅客戶端可能提供較少細節。已快取或跳過嘅動作唔係已執行嘅工作，缺少時間記錄亦唔係零耗時執行。

Tuist 目前唔會攝取 Struo 嘅原始動作日誌串流。請保留 CI 日誌以獲取完整嘅程序輸出；執行摘要同結構化錯誤唔係呢啲日誌嘅替代品。

「 **快取** 」視圖將動作決策同內容物件傳輸分開。請參閱 <.localized_link href="/guides/features/cache/struo">Struo 快取</.localized_link> 以解讀快取活動。

## 「測試」 {#tests}

測試指令亦會產生 Struo 執行。其上報嘅套件同案例會顯示喺 **「測試」**; 下。託管分片亦會發布合併嘅測試執行。請參閱 <.localized_link href="/guides/features/test-insights/struo">Struo 測試洞察</.localized_link>.

## 編碼代理同 Grafana {#coding-agents-and-grafana}

「 <.localized_link href="/guides/features/agentic-coding/mcp#struo-runs">Model Context Protocol 工具</.localized_link> 」允許代理列出 Struo 執行並讀取執行嘅動作同快取總數。同樣嘅讀取亦可透過 HTTP API 取得。

使用 <.localized_link href="/guides/integrations/grafana">Grafana 整合</.localized_link> 用於 Struo 最終嘅構建健康指標。Struo 目前並未報告節省嘅快取時間，因此該項測量會顯示為無法使用，而唔係零。
