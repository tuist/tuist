---
{
  "title": "Зависимости",
  "titleTemplate": ":title · Проекты · Возможности · Руководства · Tuist",
  "description": "Узнайте, как объявлять зависимости в проекте Tuist."
}
---
# Зависимости {#dependencies}

По мере роста проекта его часто разбивают на несколько целей, чтобы совместно использовать код, определять границы и сокращать время сборки.
Наличие нескольких целей означает определение зависимостей между ними, что формирует **граф зависимостей**, , который может также включать внешние зависимости.

## Графы, описанные в XcodeProj {#xcodeprojcodified-graphs}

Из-за особенностей архитектуры Xcode и XcodeProj
поддержка графа зависимостей может быть утомительной и чреватой ошибками задачей.
Вот несколько примеров проблем, с которыми вы можете столкнуться:

- Поскольку система сборки Xcode выводит все продукты проекта в один и тот же каталог в derived data, цели могут импортировать продукты, которые им не следует импортировать. Сборки могут завершаться ошибками в CI, где чистые сборки встречаются чаще, или позже при использовании другой конфигурации.
- Транзитивные динамические зависимости цели необходимо скопировать в любой из каталогов, указанных в настройке сборки `LD_RUNPATH_SEARCH_PATHS`. Если этого не сделать, цель не сможет найти их во время выполнения. Об этом легко позаботиться и настроить всё при небольшом графе, но по мере его роста это становится проблемой.
- Когда цель линкует статический [XCFramework](https://developer.apple.com/documentation/xcode/creating-a-multi-platform-binary-framework-bundle), цели требуется дополнительная фаза сборки, чтобы Xcode обработал бандл и извлек правильный бинарный файл для текущей платформы и архитектуры. Эта фаза сборки не добавляется автоматически, и её легко забыть добавить.

Выше приведены лишь несколько примеров, но за эти годы мы столкнулись со многими другими.
Представьте, что вам требуется команда инженеров для поддержки графа зависимостей и обеспечения его корректности.
Или, что ещё хуже,
что все сложности разрешаются во время сборки проприетарной системой сборки, которую вы не можете контролировать или настраивать.
Знакомо? Именно такой подход Apple использовала в Xcode и XcodeProj, и который унаследовал Swift Package Manager.

Мы твердо уверены, что граф зависимостей должен быть **явным** и **статичным** , потому что только тогда его можно **проверить** и **оптимизировать**.
С Tuist вы сосредотачиваетесь на описании того, что от чего зависит, а мы берем на себя остальное.
Все сложности и детали реализации скрыты от вас.

В следующих разделах вы узнаете, как объявлять зависимости в вашем проекте.

> [!СОВЕТ]
> **Проверка графа**
>
> Tuist проверяет граф при генерации проекта, чтобы убедиться в отсутствии циклов и корректности всех зависимостей. Благодаря этому любая команда может участвовать в развитии графа зависимостей, не боясь его сломать.


## Локальные зависимости {#local-dependencies}

Цели могут зависеть от других целей в том же или других проектах, а также от бинарных файлов.
При создании экземпляра `Target` вы можете передать аргумент `dependencies` с любым из следующих вариантов:

- `Target`: объявляет зависимость от цели в том же проекте.
- `Project`: объявляет зависимость от цели в другом проекте.
- `Framework`: объявляет зависимость от бинарного фреймворка.
- `Library`: объявляет зависимость от бинарной библиотеки.
- `XCFramework`: объявляет зависимость от бинарного XCFramework.
- `SDK`: объявляет зависимость от системного SDK.
- `XCTest`: объявляет зависимость от XCTest.
- `Macro`: объявляет зависимость от цели макроса Swift, определенного в том же проекте (см. [макросами Swift](#swift-macros)).

> [!ПРИМЕЧАНИЕ]
> **Условия зависимостей**
>
> Каждый тип зависимости поддерживает опцию `condition` для условного линкования на основе платформы. По умолчанию зависимость линкуется для всех платформ, поддерживаемых целью.


## Внешние зависимости {#external-dependencies}

Tuist также позволяет объявлять внешние зависимости в проекте.

### Swift-пакеты {#swift-packages}

Swift-пакеты - рекомендуемый нами способ объявления зависимостей в проекте. Tuist использует Swift Package Manager для их разрешения; чтобы узнать, как модуляризация с помощью локальных пакетов соотносится с проектом Tuist, см. [Swift Package Manager и Tuist](https://tuist.dev/compare/swift-package-manager).
Вы можете интегрировать их с помощью стандартного механизма интеграции Xcode или с помощью интеграции на базе XcodeProj от Tuist.

#### интеграции Tuist на основе XcodeProj {#tuists-xcodeprojbased-integration}

Стандартная интеграция Xcode, хотя и является самой удобной,
не обеспечивает гибкости и контроля, необходимых для средних и крупных проектов.
Чтобы решить эту проблему, Tuist предлагает интеграцию на базе XcodeProj, позволяющую подключать Swift-пакеты к проекту через цели XcodeProj.
Благодаря этому мы не только даем вам больше контроля над интеграцией, но и делаем ее совместимой с такими рабочими процессами, как <.localized_link href="/guides/features/cache">кэширование</.localized_link> и <.localized_link href="/guides/features/selective-testing">выборочные запуски тестов</.localized_link>.

Интеграция на базе XcodeProj, скорее всего, потребует больше времени для поддержки новых функций Swift Packages или обработки дополнительных конфигураций пакетов. Однако логика сопоставления между Swift-пакетами и целями XcodeProj имеет открытый исходный код и может быть дополнена сообществом. Это отличает ее от стандартной интеграции Xcode, которая имеет закрытый исходный код и поддерживается Apple.

Чтобы добавить внешние зависимости, вам нужно будет создать `Package.swift` либо в директории `Tuist/`, либо в корне проекта.

::: code-group
```swift [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription
    import ProjectDescriptionHelpers

    let packageSettings = PackageSettings(
        productTypes: [
            "Alamofire": .framework, // default is .staticFramework
        ]
    )

#endif

let package = Package(
    name: "PackageName",
    dependencies: [
        .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
    ],
    targets: [
        .binaryTarget(
            name: "Sentry",
            url: "https://github.com/getsentry/sentry-cocoa/releases/download/8.40.1/Sentry.xcframework.zip",
            checksum: "db928e6fdc30de1aa97200576d86d467880df710cf5eeb76af23997968d7b2c7"
        ),
    ]
)
```
<!-- -->
:::

> [!СОВЕТ]
> **Настройки пакета**
>
> Экземпляр `PackageSettings`, обернутый в директиву компилятора, позволяет настраивать способ интеграции пакетов. Например, в приведенном выше примере он используется для переопределения типа продукта по умолчанию, используемого для пакетов. По умолчанию он вам не понадобится. Вы также можете использовать его для настройки ожидаемых подписей для бинарных целей SwiftPM через `expectedSignatures`.


### Подписи бинарных целей

Если локальный или удаленный Swift-пакет предоставляет бинарную цель XCFramework, вы можете настроить ее ожидаемую подпись с помощью `PackageSettings.expectedSignatures`:

```swift
#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        expectedSignatures: [
            "SelfSignedXCFramework": .selfSigned(
                fingerprint: "EF61C3C0339FC84805357AFEC2E0BB0E6A0D5EE64165B333F934BF9E282785BC"
            ),
        ]
    )
#endif
```

> [!IMPORTANT] ПОЛЬЗОВАТЕЛЬСКИЕ КОНФИГУРАЦИИ СБОРКИ
> Если в вашем проекте используются пользовательские конфигурации сборки (конфигурации, отличные от стандартных `Debug` и `Release`), вы должны указать их в `PackageSettings` с помощью `baseSettings`. Внешним зависимостям необходимо знать о конфигурациях вашего проекта для корректной сборки. Например:
>
> ```swift
> #if TUIST
>     import ProjectDescription
>
>     let packageSettings = PackageSettings(
>         productTypes: [:],
>         baseSettings: .settings(configurations: [
>             .debug(name: "Base"),
>             .release(name: "Production")
>         ])
>     )
> #endif
> ```
>
> См. [#8345](https://github.com/tuist/tuist/issues/8345) для получения более подробной информации.

Файл `Package.swift` служит лишь интерфейсом для объявления внешних зависимостей и не более того. Именно поэтому в пакете не определяются никакие цели или продукты. После определения зависимостей вы можете выполнить следующую команду, чтобы разрешить и загрузить их в директорию `Tuist/Dependencies`:

```bash
tuist install
# Resolving and fetching dependencies.
# Installing Swift Package Manager dependencies.
```

Как вы могли заметить, мы используем подход, аналогичный [CocoaPods](https://cocoapods.org), где разрешение зависимостей выполняется отдельной командой. Это дает пользователям контроль над тем, когда зависимости должны быть разрешены и обновлены, и позволяет открыть проект в Xcode сразу готовым к компиляции. Мы считаем, что это та область, где удобство работы, обеспечиваемое интеграцией Apple со Swift Package Manager, со временем ухудшается по мере роста проекта.

Затем в целях вашего проекта вы можете ссылаться на эти зависимости, используя тип зависимости `TargetDependency.external`:

::: code-group
```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "App",
    organizationName: "tuist.io",
    targets: [
        .target(
            name: "App",
            destinations: [.iPhone],
            product: .app,
            bundleId: "dev.tuist.app",
            deploymentTargets: .iOS("13.0"),
            infoPlist: .default,
            sources: ["Targets/App/Sources/**"],
            dependencies: [
                .external(name: "Alamofire"),
            ]
        ),
    ]
)
```
<!-- -->
:::

> [!ПРИМЕЧАНИЕ]
> **Схемы не генерируются для внешних пакетов**
>
> Основное **схемы** не создаются автоматически для проектов Swift Package, чтобы список схем оставался чистым. Вы можете создать их через интерфейс Xcode.


#### стандартной интеграции Xcode {#xcodes-default-integration}

Если вы хотите использовать стандартный механизм интеграции Xcode, вы можете передать список `packages` при инициализации проекта:

```swift
let project = Project(name: "MyProject", packages: [
    .package(url: "https://github.com/krzyzanowskim/CryptoSwift", .exact("1.8.0"))
])
```

А затем ссылаться на них из целей:

```swift
let target: Target = .target(name: "MyTarget", destinations: .iOS, product: .framework, bundleId: "dev.tuist.MyTarget", dependencies: [
    .package(product: "CryptoSwift", type: .runtime)
])
```

При интеграции Swift Macro или Build Tool Plugin из внешнего пакета Swift через стандартную интеграцию Xcode, объявите их с типами `.macro` и `.plugin` соответственно. Макросы также можно использовать через [интеграции Tuist на основе XcodeProj](#tuists-xcodeprojbased-integration), а если вы хотите определить собственный макрос Swift вместо использования макроса из пакета, см. [макросами Swift](#swift-macros).

> [!ВНИМАНИЕ]
> **Плагины инструментов сборки SPM**
>
> Плагины инструментов сборки SPM должны быть объявлены с помощью [стандартной интеграции Xcode](#xcodes-default-integration) даже при использовании [интеграции Tuist на основе XcodeProj](#tuists-xcodeprojbased-integration) для зависимостей вашего проекта.

Плагины инструментов сборки SPM представляют собой программы на Swift, которые Xcode и SwiftPM выполняют для определения конкретных команд сборки, необходимых для цели.
Эти команды могут зависеть от графа пакетов, файлов цели, рабочего каталога плагина, разрешенных инструментов плагина и выходных данных, объявленных плагином.
Некоторые плагины также генерируют файлы, которые должны стать частью сборки той же цели.

Интеграция Tuist на основе XcodeProj сопоставляет продукты пакета с нативными целями Xcode, когда сопоставление статично, например, для библиотек, бинарных файлов, исполняемых файлов и макросов.
Плагины инструментов сборки не имеют эквивалентного нативного примитива проекта Xcode вне интеграции SwiftPM в Xcode.
Хотя плагин в конечном итоге может запускать исполняемый файл, вызов этого исполняемого файла из обычной фазы сборки скриптов не эквивалентен запуску плагина: Tuist сначала должен будет проанализировать Swift-код плагина, воссоздать контекст плагина SwiftPM, обнаружить команды, смоделировать объявленные входные и выходные данные и добавить любые сгенерированные файлы в граф целей до того, как Xcode спланирует сборку.

По этой причине объявление пакета плагина только в `Tuist/Package.swift` и его использование через `.external(name:)` не поддерживается.
Поддерживаемая альтернатива заключается в объявлении пакета в `Project.packages` и добавлении продукта плагина в потребляющую цель с помощью `.package(product:type: .plugin)`.
Это сохраняет привязку плагина к сгенерированному проекту Xcode как зависимости продукта Swift Package, чтобы Xcode и SwiftPM могли запускать его в нативном контексте плагина.

Компромисс заключается в том, что Xcode берет на себя управление этой интеграцией плагина:

- Xcode разрешает и собирает пакет плагина через свою интеграцию со SwiftPM.
- Пакет появляется в сгенерированном проекте как ссылка на Swift Package, а не как внешняя цель, сгенерированная Tuist.
- Tuist не может предоставить плагину тот же уровень контроля, валидации, кэширования и поведения выборочного тестирования, который он может обеспечить для статически сопоставленных продуктов пакета.
- Сборки в CI и локальные сборки должны позволять Xcode выполнять разрешение зависимостей для этих пакетов плагинов.

Из-за этих особенностей мы обычно не рекомендуем использовать плагины инструментов сборки SPM в проектах Tuist.
По возможности отдавайте предпочтение скрипту фазы сборки, объявленному в цели, или запускайте инструмент из скрипта вне сгенерированного проекта Xcode перед вызовом Tuist или Xcode.

Практическим применением плагина инструментов сборки SPM является выполнение линтинга кода во время фазы сборки Xcode "Run Build Tool Plug-ins".
Чтобы сгенерировать проект Xcode с сохранением плагина инструментов сборки, объявите пакет в массиве `packages` манифеста проекта, а затем включите пакет с типом `.plugin` в зависимости цели.

```swift
import ProjectDescription

let project = Project(
    name: "Framework",
    packages: [
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", from: "0.56.1"),
    ],
    targets: [
        .target(
            name: "Framework",
            destinations: .iOS,
            product: .framework,
            bundleId: "dev.tuist.Framework",
            dependencies: [
                .package(product: "SwiftLintBuildToolPlugin", type: .plugin),
            ]
        ),
    ]
)
```

### Carthage {#carthage}

Поскольку [Carthage](https://github.com/carthage/carthage) выводит `frameworks` или `xcframeworks`, вы можете выполнить `carthage update`, чтобы выгрузить зависимости в директорию `Carthage/Build`, а затем использовать тип зависимости таргета `.framework` или `.xcframework` для объявления зависимости в вашем таргете. Вы можете обернуть это в скрипт, который можно запускать перед генерацией проекта.

```bash
#!/usr/bin/env bash

carthage update
tuist generate
```

> [!ВНИМАНИЕ]
> **Сборка и тестирование**
>
> Если вы собираете и тестируете проект с помощью `xcodebuild build` и `tuist test`, вам также потребуется убедиться, что разрешенные Carthage зависимости доступны, выполнив команду `carthage update` перед сборкой или тестированием.


### CocoaPods {#cocoapods}

[CocoaPods](https://cocoapods.org) ожидает наличие проекта Xcode для интеграции зависимостей. Вы можете использовать Tuist для генерации проекта, а затем выполнить `pod install`, чтобы интегрировать зависимости, создав рабочее пространство, содержащее ваш проект и зависимости Pods. Вы можете обернуть это в скрипт, который можно запускать перед генерацией проекта.

```bash
#!/usr/bin/env bash

tuist generate
pod install
```

> [!ВНИМАНИЕ]
> Зависимости CocoaPods несовместимы с такими рабочими процессами, как `build` или `test`, которые запускают `xcodebuild` сразу после генерации проекта. Они также несовместимы с бинарным кэшированием и выборочным тестированием, поскольку логика расчета отпечатков не учитывает зависимости Pods.


## макросами Swift {#swift-macros}

Существует два различных сценария работы с [макросами Swift](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/macros/) в проекте Tuist, и стоит явно указать, в каком из них вы находитесь:

- **Использование макроса, определенного во внешнем Swift-пакете.** Оба механизма интеграции поддерживают макросы. При использовании [интеграции Tuist на основе XcodeProj](#tuists-xcodeprojbased-integration), вы объявляете пакет в `Tuist/Package.swift` и зависите от него с помощью `.external(name:)` — Tuist сопоставляет продукт макроса с нативным таргетом. При использовании [стандартной интеграции Xcode](#xcodes-default-integration), вы объявляете зависимость с помощью `.package(product:type: .macro)`. В отличие от плагинов инструментов сборки, макросы не ограничены стандартной интеграцией Xcode.
- **Определение собственного макроса** в рамках вашего проекта — например, в общей библиотеке внутри монорепозитория. Для этого не нужен `Package.swift`: в Tuist есть полноценный тип продукта `.macro`, поэтому вы можете объявить таргет макроса прямо в ваших манифестах.

### Определение собственного макроса {#defining-your-own-macro}

Макрос Swift — это плагин компилятора: исполняемый файл, который компилятор Swift загружает и запускает во время компиляции. Tuist моделирует это нативно с помощью типа продукта `.macro`. Хотя Apple не предоставляет тип таргета Swift Macro в проектах Xcode, Tuist реализует это, генерируя таргет инструмента командной строки, подключая его как зависимость для таргетов, использующих макрос, и внедряя флаг `-load-plugin-executable` в их настройки компилятора Swift. Вся эта техническая обвязка выполняется автоматически.

Типичный макрос разделяется на два таргета:  **плагин** таргет, реализующий макрос (`product: .macro`), и  **библиотечный** таргет, объявляющий публичный интерфейс макроса (`@attached`/объявления `@freestanding`) и зависящий от плагина через `.macro(name:)`. Поскольку плагин запускается на сборочной машине, его таргет предназначен только для хоста (macOS).

Реализация макроса зависит от [swift-syntax](https://github.com/swiftlang/swift-syntax), который вы объявляете как обычную внешнюю зависимость в `Tuist/Package.swift`:

```swift [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PackageName",
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax", from: "600.0.0"),
    ]
)
```

Затем вы можете определить таргеты плагина и библиотеки макроса прямо в вашем проекте:

```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyLibrary",
    targets: [
        // The compiler plugin that implements the macro. macOS-only, since it
        // runs on the build machine at compile time.
        .target(
            name: "MyMacrosImplementation",
            destinations: [.mac],
            product: .macro,
            bundleId: "dev.tuist.MyMacrosImplementation",
            sources: ["Sources/MyMacrosImplementation/**"],
            dependencies: [
                .external(name: "SwiftSyntax"),
                .external(name: "SwiftSyntaxMacros"),
                .external(name: "SwiftCompilerPlugin"),
            ]
        ),
        // The library that exposes the macro declarations to consumers and
        // depends on the plugin via `.macro(name:)`.
        .target(
            name: "MyLibrary",
            destinations: .iOS,
            product: .framework,
            bundleId: "dev.tuist.MyLibrary",
            sources: ["Sources/MyLibrary/**"],
            dependencies: [
                .macro(name: "MyMacrosImplementation"),
            ]
        ),
    ]
)
```

Теперь любой таргет, подключающий `MyLibrary`, может использовать макрос — Tuist распространяет плагин, чтобы компилятор мог его загрузить.


## Статическая или динамическая {#static-or-dynamic}

Фреймворки и библиотеки могут быть связаны либо статически, либо динамически, **и этот выбор существенно влияет на такие аспекты, как размер приложения и время запуска**. Несмотря на свою важность, это решение часто принимается без должного внимания.

Основное **эмпирическое правило** заключается в том, что в релизных сборках нужно статически линковать как можно больше сущностей для быстрого запуска, а в отладочных — динамически линковать как можно больше сущностей для быстрой итерации.

Сложность переключения между статической и динамической линковкой в графе проекта заключается в том, что в Xcode это нетривиальная задача, так как изменение имеет каскадный эффект на весь граф (например, библиотеки не могут содержать ресурсы, а статические фреймворки не нужно встраивать). Apple пыталась решить эту проблему с помощью решений на этапе компиляции, таких как автоматический выбор между статической и динамической линковкой в Swift Package Manager или [Mergeable Libraries](https://developer.apple.com/documentation/xcode/configuring-your-project-to-use-mergeable-libraries). Однако это добавляет новые динамические переменные в граф компиляции, создавая новые источники недетерминированности и потенциально делая некоторые функции, такие как Swift Previews, которые зависят от графа компиляции, ненадежными.

К счастью, Tuist концептуально упрощает сложность, связанную с переключением между статической и динамической линковкой, и генерирует <.localized_link href="/guides/features/projects/synthesized-files#bundle-accessors">аксессоры бандлов</.localized_link> , которые являются стандартными для всех типов линковки. В сочетании с <.localized_link href="/guides/features/projects/dynamic-configuration">динамическими конфигурациями через переменные окружения</.localized_link>, вы можете передавать тип линковки во время вызова и использовать это значение в манифестах для установки типа продукта ваших таргетов.

```swift
// Use the value returned by this function to set the product type of your targets.
func productType() -> Product {
    if case let .string(linking) = Environment.linking {
        return linking == "static" ? .staticFramework : .framework
    } else {
        return .framework
    }
}
```

Обратите внимание, что Tuist <.localized_link href="/guides/features/projects/cost-of-convenience">не использует неявные конфигурации ради удобства из-за их издержек</.localized_link>. Это означает, что мы полагаемся на вас в вопросе настройки типа линковки и любых дополнительных настроек сборки, которые иногда требуются, таких как [флаг линковщика `-ObjC`](https://github.com/pointfreeco/swift-composable-architecture/discussions/1657#discussioncomment-4119184), чтобы гарантировать корректность итоговых бинарных файлов. Поэтому наша позиция заключается в предоставлении вам ресурсов, обычно в виде документации, для принятия правильных решений.

> [!СОВЕТ]
> **Пример: The Composable Architecture**
>
> Swift-пакет, который интегрируют многие проекты, — это [The Composable Architecture](https://github.com/pointfreeco/swift-composable-architecture). Подробнее см. в [этом разделе](#the-composable-architecture).


### Сценарии {#scenarios}

Существуют сценарии, в которых полная установка статической или динамической линковки нецелесообразна или нежелательна. Ниже приведен неполный список сценариев, где может потребоваться смешивание статической и динамической линковки:

- **Приложения с расширениями:** Поскольку приложения и их расширения должны совместно использовать код, возможно, потребуется сделать эти таргеты динамическими. В противном случае вы получите дублирование одного и того же кода как в приложении, так и в расширении, что приведет к увеличению размера бинарного файла.
- **Предварительно скомпилированные внешние зависимости:** Иногда вам предоставляются предварительно скомпилированные бинарные файлы, которые являются либо статическими, либо динамическими. Статические бинарные файлы можно обернуть в динамические фреймворки или библиотеки для динамической линковки.

При внесении изменений в граф Tuist анализирует его и выводит предупреждение, если обнаруживает «статический побочный эффект». Это предупреждение призвано помочь вам выявить проблемы, которые могут возникнуть при статической линковке таргета, который транзитивно зависит от статического таргета через динамические таргеты. Эти побочные эффекты часто проявляются в виде увеличения размера бинарного файла или, в худшем случае, сбоев во время выполнения.

## Устранение неполадок {#troubleshooting}

### Зависимости Objective-C {#objectivec-dependencies}

При интеграции зависимостей Objective-C может потребоваться включение определенных флагов в потребляющий таргет, чтобы избежать сбоев во время выполнения, как описано в [Apple Technical Q&A QA1490](https://developer.apple.com/library/archive/qa/qa1490/_index.html).

Поскольку система сборки и Tuist не могут определить, необходим ли флаг, и поскольку флаг может иметь потенциально нежелательные побочные эффекты, Tuist не будет автоматически применять эти флаги. Кроме того, поскольку Swift Package Manager считает, что `-ObjC` должен включаться через `.unsafeFlag`, большинство пакетов не могут включать его в свои стандартные настройки линковки, когда это требуется.

Потребители зависимостей Objective-C (или внутренние таргеты Objective-C) должны применять флаги `-ObjC` или `-force_load`, когда это необходимо, устанавливая `OTHER_LDFLAGS` для потребляющих таргетов.

### Firebase и другие библиотеки Google {#firebase-other-google-libraries}

Библиотеки Google с открытым исходным кодом, несмотря на свою мощь, могут быть сложны для интеграции в Tuist, так как они часто используют нестандартную архитектуру и методы сборки.

Вот несколько советов, которые может потребоваться выполнить для интеграции Firebase и других библиотек Google для платформ Apple:

#### Убедитесь, что `-ObjC` добавлен в `OTHER_LDFLAGS` {#ensure-objc-is-added-to-other_ldflags}

Многие библиотеки Google написаны на Objective-C. Из-за этого любому потребляющему таргету необходимо включить флаг `-ObjC` в настройку сборки `OTHER_LDFLAGS`. Это можно сделать либо в файле `.xcconfig`, либо вручную указать в настройках таргета в манифестах Tuist. Пример:

```swift
Target.target(
    ...
    settings: .settings(
        base: ["OTHER_LDFLAGS": "$(inherited) -ObjC"]
    )
    ...
)
```

См. раздел [Зависимости Objective-C](#objectivec-dependencies) выше для получения подробностей.

#### Установите тип продукта для `FBLPromises` как динамический фреймворк {#set-the-product-type-for-fblpromises-to-dynamic-framework}

Некоторые библиотеки Google зависят от `FBLPromises`, еще одной библиотеки Google. Вы можете столкнуться с падением, в котором упоминается `FBLPromises`, примерно такого вида:

```
NSInvalidArgumentException. Reason: -[FBLPromise HTTPBody]: unrecognized selector sent to instance 0x600000cb2640.
```

Явное указание типа продукта `FBLPromises` как `.framework` в файле `Package.swift` должно решить проблему:

```swift [Tuist/Package.swift]
// swift-tools-version: 5.10

import PackageDescription

#if TUIST
import ProjectDescription
import ProjectDescriptionHelpers

let packageSettings = PackageSettings(
    productTypes: [
        "FBLPromises": .framework,
    ]
)
#endif

let package = Package(
...
```

### The Composable Architecture {#the-composable-architecture}

Как описано [здесь](https://github.com/pointfreeco/swift-composable-architecture/discussions/1657#discussioncomment-4119184) и в [разделе устранения неполадок](#troubleshooting), при статической компоновке пакетов, которая является типом компоновки по умолчанию в Tuist, необходимо установить для настройки сборки `OTHER_LDFLAGS` значение `$(inherited) -ObjC`. В качестве альтернативы можно переопределить тип продукта пакета на динамический.
При статической компоновке таргеты тестов и приложений обычно работают без проблем, но превью SwiftUI ломаются. Это можно решить, скомпоновав всё динамически. В примере ниже [Sharing](https://github.com/pointfreeco/swift-sharing) также добавляется как зависимость, поскольку он часто используется вместе с The Composable Architecture и имеет свои [подводные камни конфигурации](https://github.com/pointfreeco/swift-sharing/issues/150#issuecomment-2797107032).

Следующая конфигурация выполняет динамическую компоновку всех элементов, благодаря чему таргеты приложения и тестов, а также превью SwiftUI работают корректно.

> [!СОВЕТ]
> **Статическая или динамическая**
>
> Динамическая компоновка рекомендуется не всегда. См. раздел [Статическая или динамическая](#static-or-dynamic) для получения подробностей. В этом примере все зависимости скомпонованы динамически без условий для простоты.


```swift [Tuist/Package.swift]
// swift-tools-version: 6.0
import PackageDescription

#if TUIST
import enum ProjectDescription.Environment
import struct ProjectDescription.PackageSettings

let packageSettings = PackageSettings(
    productTypes: [
        "CasePaths": .framework,
        "CasePathsCore": .framework,
        "Clocks": .framework,
        "CombineSchedulers": .framework,
        "ComposableArchitecture": .framework,
        "ConcurrencyExtras": .framework,
        "CustomDump": .framework,
        "Dependencies": .framework,
        "DependenciesTestSupport": .framework,
        "IdentifiedCollections": .framework,
        "InternalCollectionsUtilities": .framework,
        "IssueReporting": .framework,
        "IssueReportingPackageSupport": .framework,
        "IssueReportingTestSupport": .framework,
        "OrderedCollections": .framework,
        "Perception": .framework,
        "PerceptionCore": .framework,
        "Sharing": .framework,
        "SnapshotTesting": .framework,
        "SwiftNavigation": .framework,
        "SwiftUINavigation": .framework,
        "UIKitNavigation": .framework,
        "XCTestDynamicOverlay": .framework
    ],
    targetSettings: [
        "ComposableArchitecture": .settings(base: [
            "OTHER_SWIFT_FLAGS": ["-module-alias", "Sharing=SwiftSharing"]
        ]),
        "Sharing": .settings(base: [
            "PRODUCT_NAME": "SwiftSharing",
            "OTHER_SWIFT_FLAGS": ["-module-alias", "Sharing=SwiftSharing"]
        ])
    ]
)
#endif
```

> [!ВНИМАНИЕ]
> Вместо `import Sharing` вам придется использовать `import SwiftSharing`.


### Транзитивные статические зависимости, просачивающиеся через `.swiftmodule` {#transitive-static-dependencies-leaking-through-swiftmodule}

Когда динамический фреймворк или библиотека зависит от статических модулей через `import StaticSwiftModule`, символы включаются в `.swiftmodule` динамического фреймворка или библиотеки, что потенциально <.localized_link href="https://forums.swift.org/t/compiling-a-dynamic-framework-with-a-statically-linked-library-creates-dependencies-in-swiftmodule-file/22708/1">может привести к сбою компиляции</.localized_link>. Чтобы этого избежать, необходимо импортировать статическую зависимость с помощью <.localized_link href="https://github.com/swiftlang/swift-evolution/blob/main/proposals/0409-access-level-on-imports.md">`internal import`</.localized_link>:

```swift
internal import StaticModule
```

> [!ПРИМЕЧАНИЕ]
> Уровни доступа для импортов были добавлены в Swift 6. Если вы используете более старые версии Swift, необходимо использовать <.localized_link href="https://github.com/apple/swift/blob/main/docs/ReferenceGuides/UnderscoredAttributes.md#_implementationonly">`@_implementationOnly`</.localized_link> вместо этого:


```swift
@_implementationOnly import StaticModule
```

## По теме {#related}

Прочитайте [о том, как monday.com внедрила модульный граф проектов с помощью Tuist](https://tuist.dev/customers/monday), начиная с таргетов с наименьшим количеством зависимостей.
