---
{
  "title": "Документация",
  "titleTemplate": ":title · Код · Участникам · Tuist",
  "description": "Внесите вклад в сайт документации Tuist."
}
---
# Документация {#docs}

Источник: [github.com/tuist/tuist/tree/main/server/priv/docs](https://github.com/tuist/tuist/tree/main/server/priv/docs)

## Назначение {#what-it-is-for}

Сайт документации содержит документацию по продукту Tuist и материалы для контрибьюторов. Он является частью сервера Tuist — приложения на Phoenix, которое рендерит страницы Markdown в каталоге `server/priv/docs/en` по адресу `/docs`.

## Как внести вклад {#how-to-contribute}

Редактируйте английские страницы в `server/priv/docs/en`. Переводы управляются отдельно, поэтому не редактируйте каталоги других локалей. Боковая панель определяется в `server/lib/tuist/docs_sidebar.ex`; добавляйте новые страницы туда, чтобы читатели могли их найти.

Если несколько страниц содержат одинаковый текст, например, одну и ту же секцию для разных систем сборки, поместите его в файл, имя которого начинается с `_` рядом с этими страницами и подключите его с помощью `@snippet:` HTML-комментария, указывающего на файл, как это сделано на страницах о нестабильных тестах. Файлы, начинающиеся с `_` не публикуются как самостоятельные страницы.

### Локальная настройка {#set-up-locally}

Запустите сервер из `server` каталога, следуя его [инструкциям по настройке](https://github.com/tuist/tuist/blob/main/server/AGENTS.md):

```bash
cd server
mise install
mise run dev
```

Затем откройте [http://localhost:8080/en/docs](http://localhost:8080/en/docs).

### Генерируемое содержимое {#generated-content}

Справочник CLI генерируется из спецификации команд последнего релиза CLI, поэтому его не нужно собирать локально.

Справочник API ProjectDescription размещен отдельно как сайт DocC по адресу [projectdescription.tuist.dev](https://projectdescription.tuist.dev). Чтобы собрать его локально, выполните `mise run docs:project-description` из корня репозитория.
