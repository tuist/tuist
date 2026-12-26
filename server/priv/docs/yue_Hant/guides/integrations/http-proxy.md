---
{
  "title": "HTTP proxy",
  "titleTemplate": ":title | Integrations | Guides | Tuist",
  "description": "了解當設定咗 HTTPS_PROXY 或 HTTP_PROXY 時，Tuist 點樣透過企業 proxy 路由佢嘅 HTTP 流量。"
}
---
# HTTP proxy {#http-proxy}

當環境變數設定咗 `HTTPS_PROXY` 或 `HTTP_PROXY` 時，Tuist 會自動將佢管理嘅 HTTP 連線透過該 proxy 路由。呢個設定同時適用於 Tuist CLI 同 Tuist Gradle plugin，無需額外配置。

呢個行為同 `curl` 使用嘅慣例一致, `git` 同大部分開發工具一樣，所以任何已經為其他工具設定呢啲變數嘅環境，都可以直接配合 Tuist 使用。

## 經過 proxy 嘅流量 {#what-is-proxied}

只有 Tuist 擁有嘅 HTTP 客戶端先會透過 proxy 路由：

- 快取、預覽、分析同 registry 端點，
- 以及 Gradle plugin 返回 Tuist 服務嘅呼叫（遠端建置快取、建置洞察、測試洞察、測試隔離、測試分片）。

## 變數查找順序 {#variable-lookup-order}

Tuist 會按以下順序讀取第一個非空值：

1. `HTTPS_PROXY`
2. `https_proxy`
3. `HTTP_PROXY`
4. `http_proxy`

該值必須係 URL，例如 `http://proxy.corp:8080`。內嵌憑證（`http://user:password@proxy.corp:8080`）亦會被採用。
