---
{
  "title": "Сервер",
  "titleTemplate": ":title · Код · Контрибьюторы · Tuist",
  "description": "Внесите вклад в разработку сервера Tuist."
}
---
# Сервер {#server}

Источник: [github.com/tuist/tuist/tree/main/server](https://github.com/tuist/tuist/tree/main/server)

## Назначение {#what-it-is-for}

Сервер обеспечивает работу серверной части Tuist: аутентификацию, управление аккаунтами и проектами, хранение кэша, аналитику, превью, реестр и интеграции (GitHub, Slack и SSO). Это приложение на Phoenix/Elixir с использованием Postgres и ClickHouse.

## Как внести вклад {#how-to-contribute}

Для внесения вклада в сервер необходимо подписать CLA (`server/CLA.md`).

### Локальная настройка {#set-up-locally}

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

Откройте `http://localhost:8080` в браузере. В режиме разработки страница входа содержит **Войти как тестовый пользователь** кнопку для входа с готовой учетной записью (`tuistrocks@tuist.dev` / `tuistrocks`).

> [!NOTE]
> Штатные разработчики загружают dev-секреты из 1Password через fnox - `mise run dev` оборачивает сервер в `fnox exec` (см. `server/fnox.toml`). Внешним контрибьюторам доступ к 1Password не нужен; сервер работает локально и без него. OAuth, Stripe и другие сторонние интеграции будут отключены, но основной функционал работает.

### Локальное тестирование Helm {#local-helm-testing}

Вы можете развернуть полный стек на своей машине с помощью [kind](https://kind.sigs.k8s.io/) и включенных задач mise. Это собирает Docker-образы локально, создает кластер kind, устанавливает чарт и автоматически пробрасывает порты для всех сервисов:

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

**Предварительные требования:** `docker`, `kind`, `helm`, и `kubectl`.

### Тесты и форматирование {#tests-and-formatting}

- Тесты: `mix test`
- Формат: `mise run format`
