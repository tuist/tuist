---
{
  "title": "Теги метаданных",
  "titleTemplate": ":title · Проекты · Возможности · Руководства · Tuist",
  "description": "Узнайте, как использовать теги метаданных таргетов для организации и фокусировки на определенных частях проекта"
}
---
# Теги метаданных {#metadata-tags}

По мере роста размеров и сложности проектов работа со всей кодовой базой одновременно может стать неэффективной. Tuist предоставляет **теги метаданных** как способ организации таргетов в логические группы и фокусировки на определенных частях проекта во время разработки.

## Что такое теги метаданных? {#what-are-metadata-tags}

Теги метаданных — это строковые метки, которые можно прикреплять к таргетам в проекте. Они служат маркерами, позволяющими:

- **Группировать связанные таргеты** - Помечать таргеты, относящиеся к одной функциональности, команде или архитектурному слою
- **Фокусировать рабочее пространство** - Генерировать проекты, включающие только таргеты с определенными тегами
- **Оптимизировать рабочий процесс** - Работать над определенными функциональностями без загрузки несвязанных частей кодовой базы
- **Выбирать таргеты для сохранения в качестве исходников** - Выбирать, какую группу таргетов вы хотите оставить в качестве исходников при кэшировании

Теги определяются с помощью свойства `metadata` у таргетов и хранятся в виде массива строк.

## Определение тегов метаданных {#defining-metadata-tags}

Вы можете добавлять теги к любому таргету в манифесте проекта:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "Authentication",
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.authentication",
            sources: ["Sources/**"],
            metadata: .metadata(tags: ["feature:auth", "team:identity"])
        ),
        .target(
            name: "Payment",
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.payment",
            sources: ["Sources/**"],
            metadata: .metadata(tags: ["feature:payment", "team:commerce"])
        ),
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "com.example.app",
            sources: ["Sources/**"],
            dependencies: [
                .target(name: "Authentication"),
                .target(name: "Payment")
            ]
        )
    ]
)
```

## Фокусировка на таргетах с тегами {#focusing-on-tagged-targets}

После добавления тегов к таргетам вы можете использовать команду `tuist generate` для создания сфокусированного проекта, включающего только определенные таргеты:

### Фокусировка по тегу

Используйте префикс `tag:` для генерации проекта со всеми таргетами, соответствующими определенному тегу:

```bash
# Generate project with all authentication-related targets
tuist generate tag:feature:auth

# Generate project with all targets owned by the identity team
tuist generate tag:team:identity
```

### Фокусировка по имени

Вы также можете фокусироваться на определенных таргетах по имени:

```bash
# Generate project with the Authentication target
tuist generate Authentication
```

### Как работает фокусировка

При фокусировке на таргетах:

1. **Включаемые таргеты** - Таргеты, соответствующие вашему запросу, включаются в сгенерированный проект
2. **Зависимости** - Все зависимости сфокусированных таргетов автоматически включаются
3. **Тестовые таргеты** - Тестовые таргеты для сфокусированных таргетов включаются
4. **Исключение** - Все остальные таргеты исключаются из рабочего пространства

Это означает, что вы получаете меньшее и более удобное рабочее пространство, содержащее только то, что нужно для работы над вашей функциональностью.

## Соглашения об именовании тегов {#tag-naming-conventions}

Хотя в качестве тега можно использовать любую строку, соблюдение единого соглашения об именовании помогает поддерживать порядок в тегах:

```swift
// Organize by feature
metadata: .metadata(tags: ["feature:authentication", "feature:payment"])

// Organize by team ownership
metadata: .metadata(tags: ["team:identity", "team:commerce"])

// Organize by architectural layer
metadata: .metadata(tags: ["layer:ui", "layer:business", "layer:data"])

// Organize by platform
metadata: .metadata(tags: ["platform:ios", "platform:macos"])

// Combine multiple dimensions
metadata: .metadata(tags: ["feature:auth", "team:identity", "layer:ui"])
```

Использование префиксов, таких как `feature:`, `team:` или `layer:` облегчает понимание назначения каждого тега и помогает избежать конфликтов имен.

## Системные теги {#system-tags}

Tuist использует префикс `tuist:` для системных тегов. Эти теги автоматически добавляются Tuist и могут использоваться в профилях кэша для выбора определенных типов генерируемого контента.

### Доступные системные теги

| Тег | Описание |
| --- | --- |
| `tuist:synthesized` | Применяется к синтезированным таргетам бандлов, которые Tuist создает для обработки ресурсов в статических библиотеках и статических фреймворках. Эти бандлы существуют по историческим причинам для предоставления API доступа к ресурсам. |

### Использование системных тегов в профилях кэша

Вы можете использовать системные теги в профилях кэша, чтобы включать или исключать синтезированные таргеты:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        cacheOptions: .options(
            profiles: .profiles(
                [
                    "development": .profile(
                        .onlyExternal,
                        and: ["tag:tuist:synthesized"]  // Also cache synthesized bundles
                    )
                ],
                default: .onlyExternal
            )
        )
    )
)
```

> [СОВЕТ]
> **Синтезированные бандлы наследуют теги родительского таргета**
>
> Синтезированные таргеты бандлов наследуют все теги своего родительского таргета в дополнение к получению тега `tuist:synthesized`. Это означает, что если вы пометите статическую библиотеку тегом `feature:auth`, ее синтезированный бандл ресурсов будет иметь оба тега: `feature:auth` и `tuist:synthesized`.


## Использование тегов с хелперами описания проекта {#using-tags-with-helpers}

Вы можете использовать <.localized_link href="/guides/features/projects/code-sharing">хелперы описания проекта</.localized_link>, чтобы стандартизировать применение тегов во всем проекте:

```swift
// Tuist/ProjectDescriptionHelpers/Project+Templates.swift
import ProjectDescription

extension Target {
    public static func feature(
        name: String,
        team: String,
        dependencies: [TargetDependency] = []
    ) -> Target {
        .target(
            name: name,
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.\(name.lowercased())",
            sources: ["Sources/**"],
            dependencies: dependencies,
            metadata: .metadata(tags: [
                "feature:\(name.lowercased())",
                "team:\(team.lowercased())"
            ])
        )
    }
}
```

Затем используйте их в своих манифестах:

```swift
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project(
    name: "Features",
    targets: [
        .feature(name: "Authentication", team: "Identity"),
        .feature(name: "Payment", team: "Commerce"),
    ]
)
```

## Преимущества использования метатегов {#benefits}

### Улучшение процесса разработки

Сосредоточившись на определенных частях проекта, вы можете:

- **Уменьшить размер проекта Xcode** - Работать с проектами меньшего размера, которые быстрее открываются и в которых проще ориентироваться
- **Ускорить сборки** - Собирать только то, что нужно для текущей работы
- **Повысить концентрацию** - Избежать отвлечения на несвязанный код
- **Оптимизировать индексацию** - Xcode индексирует меньше кода, что ускоряет автодополнение

### Улучшение организации проекта

Теги предоставляют гибкий способ организации кодовой базы:

- **Несколько измерений** - Размечайте таргеты по функциям, командам, слоям, платформам или любому другому признаку
- **Без структурных изменений** - Добавляйте организационную структуру без изменения структуры каталогов
- **Сквозные аспекты** - Один таргет может принадлежать к нескольким логическим группам

### Интеграция с кэшированием

Метатеги отлично работают с <.localized_link href="/guides/features/cache">возможностями кэширования Tuist</.localized_link>:

```bash
# Cache all targets
tuist cache

# Focus on targets with a specific tag and use cached dependencies
tuist generate tag:feature:payment
```

## Рекомендации {#best-practices}

1. **Начните с простого** - Начните с одного измерения для тегов (например, функции) и расширяйте по мере необходимости
2. **Соблюдайте единообразие** - Используйте одни и те же соглашения об именовании во всех манифестах
3. **Документируйте теги** - Ведите список доступных тегов и их значений в документации проекта
4. **Используйте хелперы** - Используйте хелперы описания проекта для стандартизации применения тегов
5. **Периодически пересматривайте** - По мере развития проекта пересматривайте и обновляйте стратегию использования тегов

## Связанные возможности {#related-features}

- <.localized_link href="/guides/features/projects/code-sharing">Совместное использование кода</.localized_link> - Используйте хелперы описания проекта для стандартизации использования тегов
- <.localized_link href="/guides/features/cache">Кэширование</.localized_link> - Сочетайте теги с кэшированием для оптимальной производительности сборки
- <.localized_link href="/guides/features/selective-testing">Выборочное тестирование</.localized_link> - Запускайте тесты только для измененных таргетов
