---
{
  "title": "Server",
  "titleTemplate": ":title · 代码 · 贡献者 · Tuist",
  "description": "为 Tuist Server 做贡献。"
}
---
# Server {#server}

来源： [github.com/tuist/tuist/tree/main/server](https://github.com/tuist/tuist/tree/main/server)

## 用途 {#what-it-is-for}

Server 为 Tuist 的服务端功能提供支持，包括身份验证、账户与项目、缓存存储、Insights、Previews、Registry 以及集成（GitHub、Slack 和 SSO）。它是一个基于 Phoenix/Elixir 构建的应用，使用 Postgres 和 ClickHouse。

## 如何贡献 {#how-to-contribute}

向 Server 贡献代码需要签署 CLA（`server/CLA.md`).

### 本地设置 {#set-up-locally}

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

打开 `http://localhost:8080` 在你的浏览器中。在开发环境下，登录页面包含一个 **以测试用户身份登录** 按钮，可使用预置账户登录 (`tuistrocks@tuist.dev` / `tuistrocks`).

> [!NOTE]
> 第一方开发者通过 fnox 从 1Password 加载开发密钥 - `mise run dev` 将服务器封装在 `fnox exec` (请参阅 `server/fnox.toml`）。外部贡献者无需 1Password 访问权限；Server 可以在没有它的情况下本地运行。OAuth、Stripe 和其他第三方集成将被禁用，但核心功能可正常使用。

### 本地 Helm 测试 {#local-helm-testing}

你可以在本地机器上使用 [kind](https://kind.sigs.k8s.io/) 以及附带的 mise 任务。这会在本地构建 Docker 镜像，创建 kind 集群，安装 chart，并自动进行所有服务的端口转发：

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

**前提条件：** `docker`, `kind`, `helm`，以及 `kubectl`.

### 测试与格式化 {#tests-and-formatting}

- 测试： `mix test`
- 格式： `mise run format`
