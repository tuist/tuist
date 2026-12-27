---
{
  "title": "Миграция проекта Bazel",
  "titleTemplate": ":title · Миграция · Внедрение · Проекты · Возможности · Руководства · Tuist",
  "description": "Узнайте, как перенести проекты с Bazel на Tuist."
}
---
# Миграция проекта Bazel {#migrate-a-bazel-project}

[Bazel](https://bazel.build) — это система сборки, которую Google сделала open-source в 2015 году. Это мощный инструмент, позволяющий быстро и надежно собирать и тестировать программное обеспечение любого масштаба. Его используют такие крупные компании, как [Spotify](https://engineering.atspotify.com/2023/10/switching-build-systems-seamlessly/), [Tinder](https://medium.com/tinder/bazel-hermetic-toolchain-and-tooling-migration-c244dc0d3ae), или [Lyft](https://semaphoreci.com/blog/keith-smiley-bazel) , однако его внедрение и поддержка требуют первоначальных (например, изучение технологии) и постоянных (например, отслеживание обновлений Xcode) инвестиций. Хотя такой подход работает для некоторых организаций, рассматривающих его как сквозную задачу, он может не подойти другим, желающим сосредоточиться на разработке продукта. Например, мы сталкивались с компаниями, где команда iOS-платформы внедрила Bazel, но была вынуждена от него отказаться после ухода инженеров, руководивших этим процессом. Позиция Apple в отношении жесткой связи между Xcode и системой сборки — еще один фактор, усложняющий долгосрочную поддержку проектов на Bazel.

> [СОВЕТ]
> **Уникальность Tuist заключается в его элегантном подходе**
>
> Вместо того чтобы бороться с Xcode и проектами Xcode, Tuist принимает их как есть. Это те же концепции (например, цели, схемы, настройки сборки), знакомый язык (Swift) и простой, приятный опыт, который делает поддержку и масштабирование проектов общей задачей, а не только заботой команды iOS-платформы.


## Правила {#rules}

В Bazel правила используются для определения того, как собирать и тестировать программное обеспечение. Правила пишутся на языке [Starlark](https://github.com/bazelbuild/starlark), похожем на Python. Tuist использует Swift в качестве языка конфигурации, что дает разработчикам удобство использования автодополнения, проверки типов и функций валидации Xcode. Например, следующее правило описывает, как собрать Swift-библиотеку в Bazel:

::: code-group
```txt [BUILD (Bazel)]
swift_library(
    name = "MyLibrary.library",
    srcs = glob(["**/*.swift"]),
    module_name = "MyLibrary"
)
```

```swift [Project.swift (Tuist)]
let project = Project(
    // ...
    targets: [
        .target(
            name: "MyLibrary",
            destinations: .iOS,
            product: .staticLibrary,
            bundleId: "dev.tuist.MyLibrary",
            sources: ["**/*.swift"]
        )
    ]
)
```
<!-- -->
:::

Вот еще один пример, но уже со сравнением того, как определять модульные тесты в Bazel и Tuist:

::: code-group
```txt [BUILD (Bazel)]
ios_unit_test(
    name = "MyLibraryTests",
    bundle_id = "dev.tuist.MyLibraryTests",
    minimum_os_version = "16.0",
    test_host = "//MyApp:MyLibrary",
    deps = [":MyLibraryTests.library"],
)

```
```swift [Project.swift (Tuist)]
let project = Project(
    // ...
    targets: [
        .target(
            name: "MyLibraryTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.MyLibraryTests",
            sources: "Tests/MyLibraryTests/**",
            dependencies: [
                .target(name: "MyLibrary"),
            ]
        )
    ]
)
```
<!-- -->
:::


## Зависимости Swift Package Manager {#swift-package-manager-dependencies}

В Bazel можно использовать плагин [`rules_swift_package_manager`](https://github.com/cgrindel/rules_swift_package_manager) [Gazelle](https://github.com/bazelbuild/bazel-gazelle/blob/master/extend.md)  для использования Swift-пакетов в качестве зависимостей. Плагин требует наличия файла `Package.swift` в качестве единого источника истины для зависимостей. Интерфейс Tuist в этом смысле похож на Bazel. Вы можете использовать команду `tuist install` для разрешения и загрузки зависимостей пакета. После завершения разрешения вы можете сгенерировать проект с помощью команды `tuist generate`.

```bash
tuist install # Fetch dependencies defined in Tuist/Package.swift
tuist generate # Generate an Xcode project
```

## Генерация проекта {#project-generation}

Сообщество предоставляет набор правил [rules_xcodeproj](https://github.com/MobileNativeFoundation/rules_xcodeproj) для генерации проектов Xcode на основе проектов, объявленных в Bazel. В отличие от Bazel, где нужно добавлять конфигурацию в файл `BUILD`, Tuist вообще не требует никакой конфигурации. Вы можете запустить `tuist generate` в корневом каталоге проекта, и Tuist сгенерирует проект Xcode за вас.
