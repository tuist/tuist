---
{
  "title": "Шаблоны",
  "titleTemplate": ":title · Проекты · Возможности · Руководства · Tuist",
  "description": "Узнайте, как создавать и использовать шаблоны в Tuist для генерации кода в ваших проектах."
}
---
# Шаблоны {#templates}

В проектах с устоявшейся архитектурой разработчикам может понадобиться быстро создавать новые компоненты или возможности, соответствующие проекту. С помощью команды `tuist scaffold` можно генерировать файлы из шаблона. Вы можете определить собственные шаблоны или использовать те, что поставляются вместе с Tuist. Вот несколько сценариев, где может быть полезна генерация каркаса:

- Создание новой возможности, следующей заданной архитектуре: `tuist scaffold viper --name MyFeature`.
- Создание новых проектов: `tuist scaffold feature-project --name Home`

> [!NOTE]
> **Без жестких предписаний**
>
> Tuist не навязывает подход к содержанию ваших шаблонов и их назначению. Единственное требование: они должны находиться в определенном каталоге.


## Определение шаблона {#defining-a-template}

Чтобы определить шаблоны, выполните команду <.localized_link href="/guides/features/projects/editing">`tuist edit`</.localized_link>, а затем создайте каталог с именем `name_of_template` в `Tuist/Templates`, который будет представлять ваш шаблон. Шаблонам нужен файл манифеста `name_of_template.swift`, описывающий шаблон. Например, если вы создаете шаблон с именем `framework`, создайте новый каталог `framework` в `Tuist/Templates` с файлом манифеста `framework.swift`, который может выглядеть следующим образом:


```swift
import ProjectDescription

let nameAttribute: Template.Attribute = .required("name")

let template = Template(
    description: "Custom template",
    attributes: [
        nameAttribute,
        .optional("platform", default: "ios"),
    ],
    items: [
        .string(
            path: "Project.swift",
            contents: "My template contents of name \(nameAttribute)"
        ),
        .file(
            path: "generated/Up.swift",
            templatePath: "generate.stencil"
        ),
        .directory(
            path: "destinationFolder",
            sourcePath: "sourceFolder"
        ),
    ]
)
```

## Использование шаблона {#using-a-template}

После определения шаблона его можно использовать с помощью команды `scaffold`:

```bash
tuist scaffold name_of_template --name Name --platform macos
```

> [!NOTE]
> Поскольку platform — необязательный аргумент, мы также можем вызвать команду без аргумента `--platform macos`.


Если `.string` и `.files` не обеспечивают достаточной гибкости, вы можете использовать язык шаблонов [Stencil](https://stencil.fuller.li/en/latest/) через вариант `.file`. Кроме того, вы можете использовать дополнительные фильтры, определенные здесь.

При использовании строковой интерполяции `\(nameAttribute)` выше будет преобразовано в `{{ name }}`. Если вы хотите использовать фильтры Stencil в определении шаблона, можно применить эту интерполяцию вручную и добавить любые нужные фильтры. Например, можно использовать `{ { name | lowercase } }` вместо `\(nameAttribute)`, чтобы получить значение атрибута name в нижнем регистре.

Также можно использовать `.directory`, что позволяет копировать целые папки по заданному пути.

> [!TIP]
> **Хелперы описания проекта**
>
> Шаблоны поддерживают использование <.localized_link href="/guides/features/projects/code-sharing">хелперов описания проекта</.localized_link> для повторного использования кода в разных шаблонах.

