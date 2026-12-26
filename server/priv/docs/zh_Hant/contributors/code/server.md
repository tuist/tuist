---
{
  "title": "伺服器",
  "titleTemplate": ":title · 程式碼 · 貢獻者 · Tuist",
  "description": "為 Tuist Server 做出貢獻。"
}
---
# Server {#server}

來源： [github.com/tuist/tuist/tree/main/server](https://github.com/tuist/tuist/tree/main/server)

## 用途 {#what-it-is-for}

此伺服器驅動 Tuist 的伺服器端功能，如身分驗證、帳戶與專案、快取儲存、洞察、預覽、Registry 以及整合 (GitHub、Slack 和 SSO)。它是一個搭配 Postgres 和 ClickHouse 的 Phoenix/Elixir 應用程式。

## 如何貢獻 {#how-to-contribute}

貢獻此伺服器需要簽署 CLA (`server/CLA.md`).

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

開啟 `http://localhost:8080` 在你的瀏覽器中。在開發環境中，登入頁面包含一個 **以測試使用者身分登入** 按鈕，可讓你使用預先建立的帳戶登入（`tuistrocks@tuist.dev` / `tuistrocks`).

> [!NOTE]
> 第一方開發者透過 fnox 從 1Password 載入開發機密 - `mise run dev` 將伺服器封裝在 `fnox exec` （請參閱 `server/fnox.toml`)。外部貢獻者不需要 1Password 存取權；伺服器可以在沒有它的情況下於本機執行。OAuth、Stripe 和其他第三方整合將被停用，但核心功能可正常運作。

### 本機 Helm 測試 {#local-helm-testing}

你可以使用 [kind](https://kind.sigs.k8s.io/) 及隨附的 mise 任務。這會在本地建置 Docker 映像檔、建立 kind 叢集、安裝 chart，並自動為所有服務進行連接埠轉發：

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

### 測試與格式化 {#tests-and-formatting}

- 測試： `mix test`
- 格式： `mise run format`
