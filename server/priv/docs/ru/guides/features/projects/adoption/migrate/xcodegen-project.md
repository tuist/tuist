---
{
  "title": "Миграция проекта XcodeGen",
  "titleTemplate": ":title · Миграция · Внедрение · Проекты · Возможности · Руководства · Tuist",
  "description": "Узнайте, как перенести проекты из XcodeGen в Tuist."
}
---
# Миграция проекта XcodeGen {#migrate-an-xcodegen-project}

[XcodeGen](https://github.com/yonaskolb/XcodeGen) — это инструмент генерации проектов, использующий YAML в качестве [формата конфигурации](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md) для определения проектов Xcode. Многие организации **выбрали его, пытаясь избавиться от частых конфликтов в Git, возникающих при работе с проектами Xcode.** Однако частые конфликты в Git — лишь одна из множества проблем, с которыми сталкиваются организации. Xcode предоставляет разработчикам множество сложных и неявных конфигураций, что затрудняет поддержку и оптимизацию проектов в масштабе. XcodeGen изначально не решает эту проблему, так как это инструмент для генерации проектов Xcode, а не менеджер проектов. Если вам нужен инструмент, который помогает не только генерировать проекты Xcode, стоит рассмотреть Tuist. Для использования Tuist миграция не обязательна: [XcodeGen и Tuist](https://tuist.dev/compare/xcodegen) объясняет, какие возможности, такие как кэш Xcode и аналитика сборок, работают с проектом XcodeGen и когда стоит переходить на Tuist.

> [!TIP]
> **Swift вместо YAML**
>
> Многие организации также выбирают Tuist в качестве инструмента генерации проектов, потому что он использует Swift в качестве формата конфигурации. Swift — это язык программирования, знакомый разработчикам, который предоставляет им удобство использования автодополнения, проверки типов и функций валидации Xcode.


Далее приведены рекомендации и инструкции, которые помогут вам перенести проекты из XcodeGen в Tuist.

## Генерация проектов {#project-generation}

И Tuist, и XcodeGen предоставляют команду `generate`, которая преобразует описание проекта в проекты и рабочие пространства Xcode.

::: code-group

```bash [XcodeGen]
xcodegen generate
```

```bash [Tuist]
tuist generate
```
<!-- -->
:::

Разница заключается в процессе редактирования. В Tuist вы можете выполнить команду `tuist edit`, которая на лету генерирует проект Xcode, который можно открыть и сразу начать работу. Это особенно полезно, когда нужно быстро внести изменения в проект.

## `project.yaml` {#projectyaml}

Файл описания `project.yaml` из XcodeGen становится `Project.swift`. Кроме того, вы можете использовать `Workspace.swift` для настройки группировки проектов в рабочих пространствах. Вы также можете создать проект `Project.swift` с целями, которые ссылаются на цели из других проектов. В таких случаях Tuist сгенерирует рабочее пространство Xcode, включающее все эти проекты.

::: code-group

```bash [XcodeGen directory structure]
/
  project.yaml
```

```bash [Tuist directory structure]
/
  Tuist.swift
  Project.swift
  Workspace.swift
```
<!-- -->
:::

> [!TIP]
> **Язык Xcode**
>
> И XcodeGen, и Tuist используют язык и концепции Xcode. Однако конфигурация Tuist на основе Swift предоставляет вам удобство использования автодополнения, проверки типов и функций валидации Xcode.


## Шаблоны спецификаций {#spec-templates}

Один из недостатков YAML как языка для конфигурации проектов заключается в том, что он не поддерживает повторное использование кода между YAML-файлами из коробки. Это частая потребность при описании проектов, которую XcodeGen пришлось решать с помощью собственного проприетарного решения под названием *"шаблоны"*. В Tuist возможность повторного использования встроена в сам язык, Swift, а также через Swift-модуль под названием <.localized_link href="/guides/features/projects/code-sharing">project description helpers</.localized_link>, которые позволяют повторно использовать код во всех файлах манифестов.

::: code-group
```swift [Tuist/ProjectDescriptionHelpers/Target+Features.swift]
import ProjectDescription

extension Target {
  /**
    This function is a factory of targets that together represent a feature.
  */
  static func featureTargets(name: String) -> [Target] {
    // ...
  }
}
```
```swift [Project.swift]
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project(name: "MyProject",
                      targets: Target.featureTargets(name: "MyFeature"))
```
:::
