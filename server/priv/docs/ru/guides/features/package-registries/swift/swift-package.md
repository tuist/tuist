---
{
  "title": "Пакет Swift",
  "titleTemplate": ":title · Swift · Реестры пакетов · Возможности · Руководства · Tuist",
  "description": "Узнайте, как использовать Tuist Registry в пакете Swift."
}
---
# Пакет Swift {#swift-package}

Если вы работаете над пакетом Swift, можете использовать флаг `--replace-scm-with-registry` для разрешения зависимостей из реестра, если они там доступны:

```bash
swift package --replace-scm-with-registry resolve
```

Чтобы гарантировать использование реестра при каждом разрешении зависимостей, обновите раздел `dependencies` в файле `Package.swift`, указав идентификатор реестра вместо URL.

<!-- @snippet: ./_registry-identifier -->
