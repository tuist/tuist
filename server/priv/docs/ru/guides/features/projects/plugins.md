---
{
  "title": "Плагины",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "Узнайте, как создавать и использовать плагины в Tuist для расширения его функциональности."
}
---
# Плагины {#plugins}

Плагины — это инструмент для обмена и повторного использования артефактов Tuist в нескольких проектах. Поддерживаются следующие артефакты:

- <.localized_link href="/guides/features/projects/code-sharing">Хелперы описания проектов</.localized_link> в нескольких проектах.
- <.localized_link href="/guides/features/projects/templates">Шаблоны</.localized_link> в нескольких проектах.
- Задачи в нескольких проектах.
- <.localized_link href="/guides/features/projects/synthesized-files">Шаблон аксессора ресурсов</.localized_link> в нескольких проектах

Обратите внимание, что плагины задуманы как простой способ расширения функциональности Tuist. Поэтому существуют **некоторые ограничения, которые следует учитывать**:

- Плагин не может зависеть от другого плагина.
- Плагин не может зависеть от сторонних Swift-пакетов
- Плагин не может использовать хелперы описания проектов из проекта, в котором этот плагин используется.

Если вам нужна большая гибкость, рассмотрите возможность предложить новую функцию для инструмента или создать собственное решение на основе фреймворка генерации Tuist, [`TuistGenerator`](https://github.com/tuist/tuist/tree/main/cli/Sources/TuistGenerator).

## Типы плагинов {#plugin-types}

### Плагин хелперов описания проектов {#project-description-helper-plugin}

Плагин хелперов описания проектов представляет собой директорию, содержащую манифест-файл `Plugin.swift`, который объявляет имя плагина, и директорию `ProjectDescriptionHelpers`, содержащую вспомогательные Swift-файлы.

::: code-group
```bash [Plugin.swift]
import ProjectDescription

let plugin = Plugin(name: "MyPlugin")
```
```bash [Directory structure]
.
├── ...
├── Plugin.swift
├── ProjectDescriptionHelpers
└── ...
```
<!-- -->
:::

### Плагин шаблонов аксессоров ресурсов {#resource-accessor-templates-plugin}

Если вам нужно поделиться <.localized_link href="/guides/features/projects/synthesized-files#resource-accessors">синтезированными аксессорами ресурсов</.localized_link>, вы можете использовать
этот тип плагина. Плагин представляет собой директорию, содержащую манифест-файл `Plugin.swift`, который объявляет имя плагина, и директорию `ResourceSynthesizers`, содержащую файлы шаблонов аксессоров ресурсов.


::: code-group
```bash [Plugin.swift]
import ProjectDescription

let plugin = Plugin(name: "MyPlugin")
```
```bash [Directory structure]
.
├── ...
├── Plugin.swift
├── ResourceSynthesizers
├───── Strings.stencil
├───── Plists.stencil
├───── CustomTemplate.stencil
└── ...
```
<!-- -->
:::

Имя шаблона — это [camel case](https://en.wikipedia.org/wiki/Camel_case) версия типа ресурса:

| Тип ресурса | Имя файла шаблона |
| ------------- | ------------------ |
| Strings | Strings.stencil |
| Assets | Assets.stencil |
| Property Lists | Plists.stencil |
| Fonts | Fonts.stencil |
| Core Data | CoreData.stencil |
| Interface Builder | InterfaceBuilder.stencil |
| JSON | JSON.stencil |
| YAML | YAML.stencil |

При определении синтезаторов ресурсов в проекте вы можете указать имя плагина, чтобы использовать шаблоны из этого плагина:

```swift
let project = Project(resourceSynthesizers: [.strings(plugin: "MyPlugin")])
```

### Плагин задач <Badge type="warning" text="deprecated" /> {#task-plugin-badge-typewarning-textdeprecated-}

> [!WARNING]
> **Устарело**
>
> Плагины задач устарели. Ознакомьтесь с [этой статьей в блоге](https://tuist.dev/blog/2025/04/15/automation-in-swift-projects) если вы ищете решение для автоматизации проекта.


Задачи — это исполняемые файлы, доступные через `$PATH`, которые можно вызывать с помощью команды `tuist`, если они следуют соглашению об именовании `tuist-<task-name>`. В ранних версиях Tuist предоставлял некоторые базовые соглашения и инструменты в рамках `tuist plugin` для `build`, `run`, `test` и `archive`, представленные исполняемыми файлами в Swift-пакетах, но мы отказались от этой функции, так как она увеличивает нагрузку на поддержку и сложность инструмента.

Если вы распространяли задачи как плагины, собирайте их как отдельные исполняемые файлы:

- Вы можете продолжать использовать `ProjectAutomation.xcframework`, который распространяется с каждым релизом Tuist, чтобы получить доступ к графу проекта из вашей логики с помощью `let graph = try Tuist.graph()`. Он запускает `tuist` как подпроцесс и возвращает представление графа проекта в памяти.
- Для распространения задач мы рекомендуем публиковать универсальный бинарный файл с поддержкой `arm64` и `x86_64` в релизах GitHub и использовать [Mise](https://mise.jdx.dev) в качестве инструмента установки. Чтобы указать Mise, как устанавливать ваш инструмент, вам понадобится репозиторий плагинов. Вы можете использовать [Tuist](https://github.com/asdf-community/asdf-tuist) в качестве примера.
- Если вы назовете свой инструмент `tuist-{xxx}` и пользователи смогут установить его с помощью `mise install`, они смогут запускать его как напрямую, так и через `tuist xxx`.

> [!NOTE]
> **Будущее ProjectAutomation**
>
> Мы планируем объединить модели `ProjectAutomation` и `XcodeGraph` в единую обратно совместимую среду, которая предоставит пользователю полный доступ к графу проекта. Кроме того, мы вынесем логику генерации в новый слой `XcodeGraph`, который вы также сможете использовать из собственного CLI. Фактически, это возможность создать собственный Tuist.


## Использование плагинов {#using-plugins}

Чтобы использовать плагин, его необходимо добавить в [`Tuist.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) файл манифеста:

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .local(path: "/Plugins/MyPlugin")
    ])
)
```

Если вы хотите использовать плагин в нескольких проектах из разных репозиториев, вы можете отправить его в Git-репозиторий и указать на него в файле `Tuist.swift`:

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .git(url: "https://url/to/plugin.git", tag: "1.0.0"),
        .git(url: "https://url/to/plugin.git", sha: "e34c5ba")
    ])
)
```

После добавления плагинов команда `tuist install` загрузит их в глобальный каталог кэша.

> [!NOTE]
> **Разрешение версий не предусмотрено**
>
> Как вы могли заметить, мы не предоставляем разрешение версий для плагинов. Мы рекомендуем использовать Git-теги или SHA-хэши для обеспечения воспроизводимости.


> [!TIP]
> **Плагины помощников описания проекта**
>
> При использовании плагина помощников описания проекта имя модуля, содержащего помощники, совпадает с именем плагина
> ```swift
> import ProjectDescription
> import MyTuistPlugin
> let project = Project.app(name: "MyCoolApp", platform: .iOS)
> ```

