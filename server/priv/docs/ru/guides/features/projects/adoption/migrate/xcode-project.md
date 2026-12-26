---
{
  "title": "Миграция проекта Xcode",
  "titleTemplate": ":title · Миграция · Внедрение · Проекты · Возможности · Руководства · Tuist",
  "description": "Узнайте, как мигрировать проект Xcode в проект Tuist."
}
---
# Миграция проекта Xcode {#migrate-an-xcode-project}

Если вы не <.localized_link href="/guides/features/projects/adoption/new-project">создаете новый проект с помощью Tuist</.localized_link>, где все настраивается автоматически, вам придется определять проекты Xcode с помощью примитивов Tuist. Насколько утомителен этот процесс, зависит от сложности ваших проектов.

Как вы, вероятно, знаете, со временем проекты Xcode могут стать запутанными и сложными: группы, не соответствующие структуре каталогов, файлы, используемые в разных таргетах, или ссылки на несуществующие файлы (и это лишь некоторые примеры). Вся эта накопленная сложность затрудняет создание надежной команды для миграции проекта.

Кроме того, ручная миграция служит отличной возможностью привести проекты в порядок и упростить их. За это будут благодарны не только разработчики, но и сам Xcode, который станет быстрее обрабатывать и индексировать файлы. После полного внедрения Tuist будет следить за тем, чтобы проекты определялись единообразно и оставались простыми.

Чтобы облегчить эту работу, мы подготовили рекомендации, основанные на отзывах наших пользователей.

## Создание каркаса проекта {#create-project-scaffold}

Прежде всего, создайте каркас проекта с помощью следующих файлов Tuist:

::: code-group

```js [Tuist.swift]
import ProjectDescription

let tuist = Tuist()
```

```js [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyApp-Tuist",
    targets: [
        /** Targets will go here **/
    ]
)
```

```js [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        // Customize the product types for specific package product
        // Default is .staticFramework
        // productTypes: ["Alamofire": .framework,]
        productTypes: [:]
    )
#endif

let package = Package(
    name: "MyApp",
    dependencies: [
        // Add your own dependencies here:
        // .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
        // You can read more about dependencies here: https://tuist.dev/en/docs/guides/features/projects/dependencies
    ]
)
```
<!-- -->
:::

`Project.swift` — это файл манифеста, в котором вы определяете свой проект, а `Package.swift` — файл манифеста для определения зависимостей. В файле `Tuist.swift` можно задать настройки Tuist для всего проекта.

> [!TIP]
> **Имя проекта с суффиксом -Tuist**
>
> Чтобы избежать конфликтов с существующим проектом Xcode, рекомендуем добавить к имени проекта суффикс `-Tuist`. Его можно будет убрать после полного переноса проекта на Tuist.


## Сборка и тестирование проекта Tuist в CI {#build-and-test-the-tuist-project-in-ci}

Чтобы убедиться в корректности миграции каждого изменения, рекомендуем расширить конвейер непрерывной интеграции, добавив сборку и тестирование проекта, сгенерированного Tuist из вашего файла манифеста:

```bash
tuist install
tuist generate
xcodebuild build {xcodebuild flags} # or tuist test
```

## Извлечение настроек сборки проекта в файлы `.xcconfig` {#extract-the-project-build-settings-into-xcconfig-files}

Извлеките настройки сборки из проекта в файл `.xcconfig`, чтобы сделать проект более легким и удобным для миграции. Для извлечения настроек сборки из проекта в файл `.xcconfig` можно использовать следующую команду:


```bash
mkdir -p xcconfigs/
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -x xcconfigs/MyApp-Project.xcconfig
```

Затем обновите файл `Project.swift`, чтобы он указывал на только что созданный файл `.xcconfig`:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    settings: .settings(configurations: [
        .debug(name: "Debug", xcconfig: "./xcconfigs/MyApp-Project.xcconfig"),
        .release(name: "Release", xcconfig: "./xcconfigs/MyApp-Project.xcconfig"),
    ]),
    targets: [
        /** Targets will go here **/
    ]
)
```

Затем расширьте конвейер непрерывной интеграции, чтобы он выполнял следующую команду. Это гарантирует, что изменения в настройках сборки будут вноситься непосредственно в файлы `.xcconfig`:

```bash
tuist migration check-empty-settings -p Project.xcodeproj
```

## Извлечение зависимостей пакетов {#extract-package-dependencies}

Извлеките все зависимости вашего проекта в файл `Tuist/Package.swift`:

```swift
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        // Customize the product types for specific package product
        // Default is .staticFramework
        // productTypes: ["Alamofire": .framework,]
        productTypes: [:]
    )
#endif

let package = Package(
    name: "MyApp",
    dependencies: [
        // Add your own dependencies here:
        // .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
        // You can read more about dependencies here: https://tuist.dev/en/docs/guides/features/projects/dependencies
        .package(url: "https://github.com/onevcat/Kingfisher", .upToNextMajor(from: "7.12.0"))
    ]
)
```

> [!TIP]
> **Типы продуктов**
>
> Вы можете переопределить тип продукта для конкретного пакета, добавив его в словарь `productTypes` в структуре `PackageSettings`. По умолчанию Tuist предполагает, что все пакеты являются статическими фреймворками.


## Определение порядка миграции {#determine-the-migration-order}

Рекомендуем мигрировать таргеты в порядке убывания количества зависимостей от них. Чтобы вывести список таргетов проекта, отсортированный по числу зависимостей, используйте следующую команду:

```bash
tuist migration list-targets -p Project.xcodeproj
```

Начните миграцию с таргетов в начале списка, так как именно от них зависит больше всего других таргетов.


## Миграция таргетов {#migrate-targets}

Мигрируйте таргеты по одному. Рекомендуем создавать отдельный pull request для каждого таргета, чтобы изменения проверялись и тестировались перед слиянием.

### Извлечение настроек сборки таргета в файлы `.xcconfig` {#extract-the-target-build-settings-into-xcconfig-files}

Как и в случае с настройками сборки проекта, извлеките настройки сборки таргета в файл `.xcconfig`, чтобы сделать таргет более простым и удобным для миграции. Для извлечения настроек сборки из таргета в файл `.xcconfig` можно использовать следующую команду:

```bash
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -t TargetX -x xcconfigs/TargetX.xcconfig
```

### Определение таргета в файле `Project.swift` {#define-the-target-in-the-projectswift-file}

Определите таргет в `Project.targets`:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    settings: .settings(configurations: [
        .debug(name: "Debug", xcconfig: "./xcconfigs/Project.xcconfig"),
        .release(name: "Release", xcconfig: "./xcconfigs/Project.xcconfig"),
    ]),
    targets: [
        .target(
            name: "TargetX",
            destinations: .iOS,
            product: .framework, // or .staticFramework, .staticLibrary...
            bundleId: "dev.tuist.targetX",
            sources: ["Sources/TargetX/**"],
            dependencies: [
                /** Dependencies go here **/
                /** .external(name: "Kingfisher") **/
                /** .target(name: "OtherProjectTarget") **/
            ],
            settings: .settings(configurations: [
                .debug(name: "Debug", xcconfig: "./xcconfigs/TargetX.xcconfig"),
                .release(name: "Release", xcconfig: "./xcconfigs/TargetX.xcconfig"),
            ])
        ),
    ]
)
```

> [!NOTE]
> **Тестовые таргеты**
>
> Если у таргета есть связанный тестовый таргет, его также следует определить в файле `Project.swift`, повторив те же шаги.


### Проверка миграции таргета {#validate-the-target-migration}

Выполните `tuist generate`, а затем `xcodebuild build`, чтобы убедиться, что проект собирается, и `tuist test`, чтобы убедиться, что тесты проходят. Кроме того, вы можете использовать [xcdiff](https://github.com/bloomberg/xcdiff) для сравнения сгенерированного проекта Xcode с существующим и проверки правильности внесённых изменений.

### Повторите {#repeat}

Повторяйте, пока все цели не будут полностью мигрированы. После завершения рекомендуем обновить конвейеры CI и CD, чтобы собирать и тестировать проект с помощью `tuist generate`, затем `xcodebuild build` и `tuist test`..

## Устранение неполадок {#troubleshooting}

### Ошибки компиляции из-за отсутствующих файлов. {#compilation-errors-due-to-missing-files}

Если файлы, связанные с целями проекта Xcode, не были полностью размещены в каталогах файловой системы, соответствующих каждой цели, итоговый проект может не скомпилироваться. Убедитесь, что список файлов после генерации проекта с помощью Tuist совпадает со списком файлов в проекте Xcode, и заодно приведите файловую структуру в соответствие со структурой целей.
