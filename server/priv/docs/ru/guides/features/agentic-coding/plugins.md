---
{
  "title": "Плагины",
  "titleTemplate": ":title · Агентная разработка · Возможности · Руководства · Tuist",
  "description": "Установите плагин Tuist для Cursor или вендор-независимый пакет Agent Plugins."
}
---

# Плагины

Tuist оформляет навыки для агентов и размещенный MCP-сервер в виде плагинов, чтобы вы могли установить их вместе. Выберите пакет, подходящий для вашего агента программирования.

## Claude Code

Плагин [маркетплейсе Tuist Claude Code](https://github.com/tuist/claude-plugin) плагин Tuist доступен для установки вместе с:

```bash
claude plugin marketplace add tuist/claude-plugin
claude plugin install tuist@tuist-plugins
```

Плагин предоставляет навыки Tuist и подключает Claude Code к размещенному MCP-серверу.

## Cursor

Установите [плагин Tuist для Cursor](https://github.com/tuist/cursor-plugin) из [маркетплейса Cursor](https://cursor.com/marketplace):

1. Откройте **Настроить** на боковой панели Cursor.
2. Найдите **Tuist**.
3. Выберите **Установить**, , затем выберите, установить его для текущего проекта или для вашей учетной записи пользователя.

Вы также можете ввести `/add-plugin` в Cursor, чтобы открыть тот же процесс установки. Плагин предоставляет навыки Tuist и подключает Cursor к размещенному MCP-серверу.

Если ваша организация управляет маркетплейсами Cursor, импортируйте `https://github.com/tuist/cursor-plugin` из **Настройки → Плагины → Командные маркетплейсы → Импортировать маркетплейс** сначала.

## Другие агенты программирования

Плагин [Tuist Agent Plugin](https://github.com/tuist/agent-plugin) соответствует открытому, независимому от вендора [Agent Plugins](https://agent-plugins.org/) стандарту. Укажите совместимому клиенту на репозиторий, следуя инструкциям этого клиента по установке или подключению каталогов плагинов:

```bash
git clone https://github.com/tuist/agent-plugin.git
```

Он устанавливает навыки Tuist и регистрирует `https://tuist.dev/mcp` как удаленный MCP-сервер. Для клиентов, которые еще не поддерживают Agent Plugins, установите <.localized_link href="/guides/features/agentic-coding/skills">навыки</.localized_link> или настройте <.localized_link href="/guides/features/agentic-coding/mcp">MCP-сервер</.localized_link> отдельно.

## Аутентификация

Большинство навыков используют интерфейс командной строки Tuist, поэтому выполните аутентификацию один раз, прежде чем разрешать агенту доступ к данным вашего проекта:

```bash
tuist auth login
```

Размещенный сервер MCP при необходимости требует отдельной аутентификации. См. <.localized_link href="/guides/features/agentic-coding/mcp">руководство по MCP</.localized_link> с подробностями по настройке и аутентификации для конкретных клиентов.
