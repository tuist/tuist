---
{
  "title": "Обмен кодом",
  "titleTemplate": ":title · Проекты · Возможности · Руководства · Tuist",
  "description": "Узнайте, как использовать общий код в файлах манифестов, чтобы избежать дублирования и обеспечить согласованность"
}
---
# Обмен кодом {#code-sharing}

Одно из неудобств Xcode при работе с крупными проектами заключается в том, что он не позволяет повторно использовать элементы проекта, за исключением настроек сборки через файлы `.xcconfig`. Возможность повторного использования определений проектов полезна по следующим причинам:

- Это упрощает **сопровождение** , поскольку изменения можно вносить в одном месте, и они автоматически применяются во всех проектах.
- Это позволяет определять **соглашения** , которым должны следовать новые проекты.
- Проекты становятся более **согласованными** , поэтому вероятность сбоев сборки из-за несоответствий значительно снижается.
- Добавление новых проектов становится простой задачей, поскольку можно переиспользовать существующую логику.

Повторное использование кода в файлах манифестов возможно в Tuist благодаря концепции **хелперов описания проектов**.

> [!TIP]
> **Уникальное преимущество Tuist**
>
> Многие организации выбирают Tuist, потому что видят в хелперах описания проектов платформу, позволяющую платформенным командам формализовать собственные соглашения и создать собственный язык для описания проектов. Например, генераторам проектов на основе YAML приходится разрабатывать собственные проприетарные решения для шаблонов на базе YAML или заставлять организации создавать свои инструменты на их основе.


## Хелперы описания проектов {#project-description-helpers}

Хелперы описания проектов — это Swift-файлы, которые компилируются в модуль `ProjectDescriptionHelpers`, доступный для импорта в файлах манифестов. Модуль компилируется из всех файлов, находящихся в директории `Tuist/ProjectDescriptionHelpers`.

Их можно импортировать в файл манифеста, добавив оператор импорта в начало файла:

```swift
// Project.swift
import ProjectDescription
import ProjectDescriptionHelpers
```

`ProjectDescriptionHelpers` доступны в следующих манифестах:
- `Project.swift`
- `Package.swift` (только при использовании флага компилятора `#TUIST`)
- `Workspace.swift`

## Пример {#example}

В приведенных ниже фрагментах показано, как расширить модель `Project` для добавления статических конструкторов и как использовать их в файле `Project.swift`:

::: code-group
```swift [Tuist/Project+Templates.swift]
import ProjectDescription

extension Project {
  public static func featureFramework(name: String, dependencies: [TargetDependency] = []) -> Project {
    return Project(
        name: name,
        targets: [
            .target(
                name: name,
                destinations: .iOS,
                product: .framework,
                bundleId: "dev.tuist.\(name)",
                infoPlist: "\(name).plist",
                sources: ["Sources/\(name)/**"],
                resources: ["Resources/\(name)/**",],
                dependencies: dependencies
            ),
            .target(
                name: "\(name)Tests",
                destinations: .iOS,
                product: .unitTests,
                bundleId: "dev.tuist.\(name)Tests",
                infoPlist: "\(name)Tests.plist",
                sources: ["Sources/\(name)Tests/**"],
                resources: ["Resources/\(name)Tests/**",],
                dependencies: [.target(name: name)]
            )
        ]
    )
  }
}
```

```swift {2} [Project.swift]
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project.featureFramework(name: "MyFeature")
```
<!-- -->
:::

> [!TIP]
> **Инструмент для установления соглашений**
>
> Обратите внимание, как с помощью этой функции мы задаем соглашения об именах таргетов, идентификаторах бандла и структуре папок.

