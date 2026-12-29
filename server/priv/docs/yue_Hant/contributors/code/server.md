---
{
  "title": "伺服器",
  "titleTemplate": ":title · 程式碼 · 貢獻者 · Tuist",
  "description": "為 Tuist Server 作出貢獻。"
}
---
# 伺服器 {#server}

來源： [github.com/tuist/tuist/tree/main/server](https://github.com/tuist/tuist/tree/main/server)

## 用途 {#what-it-is-for}

伺服器驅動 Tuist 嘅伺服器端功能，例如認證、帳戶同專案、快取儲存、洞察、Registry，以及整合（GitHub、Slack 同 SSO）。佢係一個使用 Postgres 同 ClickHouse 嘅 Phoenix/Elixir 應用程式。

## 如何貢獻 {#how-to-contribute}

為伺服器貢獻需要簽署 CLA（`server/CLA.md`).

### 本機設定 {#set-up-locally}

```bash
cd server
mise install

# Dependencies
brew services start postgresql@16
mise run clickhouse:start

# Install dependencies + set up the database
mise run install

# Run the server
mise run dev
```

開啟 `http://localhost:8080` 喺你嘅瀏覽器入面。開發環境下，登入頁面包含一個 **以測試用戶身分登入** 按鈕，可以幫你用預設帳戶登入（`tuistrocks@tuist.dev` / `tuistrocks`).

> [!NOTE]
> 第一方開發者透過 fnox 從 1Password 載入開發機密 — `mise run dev` 將伺服器封裝喺 `fnox exec` （見 `server/fnox.toml`）。外部貢獻者唔需要 1Password 存取權限；伺服器可以喺本機運行而唔需要佢。OAuth、Stripe 同其他第三方整合會被停用，但核心功能運作正常。

### 本機 Helm 測試 {#local-helm-testing}

你可以喺你部機使用 [kind](https://kind.sigs.k8s.io/) 同埋內建嘅 mise 任務。這會喺本機建構 Docker 映像檔、建立 kind cluster、安裝 chart，並自動 port-forward 所有服務：

```bash
# Deploy everything (builds images from source)
mise run helm:up --license "YOUR_LICENSE_KEY"

# Include the observability stack (Grafana, Prometheus, Loki, Tempo)
mise run helm:up --license "YOUR_LICENSE_KEY" --observability

# Check status
mise run helm:status

# Tear down
mise run helm:down
```

**先決條件：** `docker`, `kind`, `helm`，以及 `kubectl`.

### 測試同格式化 {#tests-and-formatting}

- 測試： `mix test`
- 格式： `mise run format`
