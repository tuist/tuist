---
{
  "title": "Struo 建置見解",
  "titleTemplate": ":title · 建置見解 · 功能 · 指南 · Tuist",
  "description": "即時追蹤 Struo 執行並檢查 Tuist 儀表板中的動作、耗時、失敗與快取決策。"
}
---
# Struo 建置見解 {#struo-build-insights}

<a id="once-build-insights"></a>

Struo 會在執行時將執行串流傳送至 Tuist，讓你能即時追蹤進度，無需等待最終的 CI 日誌。開啟執行開始時印出的儀表板連結，即可檢查其圖表、動作狀態與快取決策。

> [!IMPORTANT]
> **需求**
>
> - 完成 <.localized_link href="/guides/get-started/struo-project">開始使用 Struo</.localized_link> 並驗證執行 Struo 的機器。

## 回報建置 {#report-your-builds}

繼續使用 Struo 指令：

```bash
struo build MyApplication
```

即時回報為盡力而為。無法使用的回報端點或過期的工作階段不會導致建置失敗。若工作階段過期，請使用 `struo auth login --provider tuist` 重新登入。

## 儀表板顯示內容 {#what-the-dashboard-shows}

使用 **「建置」** 與 **「建置執行」** 來比較不同時間、分支以及本機或 CI 環境的執行。每次執行可包含：

- 要求的指令、狀態、開始時間與耗時。
- Struo 版本與回報的主機資訊。
- 動作及其相依性、狀態、耗時與快取結果。
- 回報的動作錯誤。
- 用戶端回報的 Git 分支、提交與 CI 上下文。

搜尋並篩選動作以找出失敗或緩慢的工作。回報的動作名稱與原始檔有助於將工作連結回程式碼；較舊的用戶端可能提供的細節較少。已快取或跳過的動作並非已執行的工作，而缺少計時並非耗時為零的執行。

Tuist 目前不會擷取 Struo 的原始動作日誌串流。請保留 CI 日誌以取得完整的處理程序輸出；執行摘要與結構化錯誤無法取代這些日誌。

「 **快取** 」檢視將動作決策與內容物件傳輸分開。請參閱 <.localized_link href="/guides/features/cache/struo">Struo 快取</.localized_link> 以解讀快取活動。

## 測試 {#tests}

測試指令也會產生 Struo 執行。其回報的套件與案例會顯示在「 **測試**; 」下。託管的分片還會發布合併的測試執行。請參閱 <.localized_link href="/guides/features/test-insights/struo">Struo 測試見解</.localized_link>.

## 程式碼代理與 Grafana {#coding-agents-and-grafana}

「 <.localized_link href="/guides/features/agentic-coding/mcp#struo-runs">模型內容協定工具</.localized_link> 」可讓代理列出 Struo 執行並讀取執行的動作與快取總數。相同的讀取也可透過 HTTP API 取得。

使用 <.localized_link href="/guides/integrations/grafana">Grafana 整合</.localized_link> 用於最終版 Struo 建置健康度指標。Struo 目前不會回報快取時間節省量，因此該測量值會顯示為無法使用，而非零。
