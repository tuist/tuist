---
{
  "title": "Навыки",
  "titleTemplate": ":title · Агентное кодирование · Возможности · Руководства · Tuist",
  "description": "Готовые навыки, которые ИИ-агенты могут использовать для выполнения типичных задач Tuist, таких как миграция проектов."
}
---

# Навыки

Навыки — это готовые наборы инструкций для выполнения сложных, многоэтапных задач в Tuist. Вместо того чтобы вручную направлять агента через процесс миграции или настройки, вы устанавливаете навык и позволяете агенту справиться с ним самостоятельно.

Если ваш агент поддерживает плагины, <.localized_link href="/guides/features/agentic-coding/plugins">плагины Tuist</.localized_link> устанавливают эти навыки и размещённый сервер Model Context Protocol.

## Доступные навыки

| Навык | Описание |
| --- | --- |
| `migrate` | Мигрирует существующие проекты Xcode в рабочие пространства, сгенерированные Tuist, с проверкой сборки и запуска, сопоставлением внешних зависимостей и чек-листами миграции. |
| `generated-projects` | Помогает в повседневной работе с рабочими пространствами, сгенерированными Tuist: генерация, команды сборки и тестирования, папки для сборки. |
| `fix-flaky-tests` | Исправляет нестабильные тесты, анализируя закономерности сбоев на основе аналитики тестов Tuist, выявляя корневые причины и применяя точечные исправления. |
| `debug-generated-project` | Отлаживает проблемы с проектами, сгенерированными Tuist, воспроизводя сценарий, при необходимости собирая Tuist из исходного кода и определяя, является ли это ошибкой, неправильной конфигурацией или требует участия команды. |
| `compare-gradle-builds` | Сравнивает два запуска сборки Gradle для выявления регрессий по времени, изменений в кэше и различий в результатах задач. Может вызываться с использованием идентификаторов сборки, URL-адресов панели управления или имен веток. |

## Установка {#installation}

Рекомендуемый способ установки навыков Tuist — использование [`skills`](https://github.com/vercel-labs/skills) CLI. Он автоматически определяет ваших агентов и размещает `SKILL.md` файлы в нужной директории.

### Установить все навыки

```bash
npx skills add tuist/agent-skills
```

Интерактивный запрос позволяет выбрать, какие навыки и для каких агентов установить.

### Установить конкретный навык

```bash
npx skills add tuist/agent-skills --skill migrate
```

### Установить для конкретного агента

```bash
npx skills add tuist/agent-skills -a claude-code
```

### Установить глобально

Добавьте `-g` флаг для установки навыков в домашнюю директорию, чтобы они были доступны во всех проектах:

```bash
npx skills add tuist/agent-skills -g
```

### Обновить навыки

```bash
npx skills update
```

### Неинтерактивный режим (CI)

```bash
npx skills add tuist/agent-skills --all -y
```

### Ручная установка {#manual}

Если вы предпочитаете не использовать `skills` CLI, вы можете загрузить `SKILL.md` файлы напрямую. Задайте переменные для нужного навыка и выполните `curl` команду для вашего агента:

```bash
SKILL_NAME=tuist-migrate          # or tuist-generated-projects
SKILL_URL=https://tuist.dev/skills/migrate/SKILL.md  # or .../generated-projects/SKILL.md
```

::: code-group

```bash [Claude Code]
mkdir -p .claude/skills/$SKILL_NAME
curl -o .claude/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

```bash [Codex]
mkdir -p .codex/skills/$SKILL_NAME
curl -o .codex/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

```bash [Amp]
mkdir -p .agents/skills/$SKILL_NAME
curl -o .agents/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

```bash [OpenCode]
mkdir -p .opencode/skills/$SKILL_NAME
curl -o .opencode/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

:::
