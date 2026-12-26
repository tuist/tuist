---
{
  "title": "Создание генерируемого проекта",
  "titleTemplate": ":title · Xcode · Обучение · Tuist",
  "description": "Узнайте, как создать первый генерируемый Tuist-проект для Xcode и добавить в него зависимости"
}
---
# Создание генерируемого проекта {#create-a-generated-project}

Выполните `tuist init` в пустом каталоге или в каталоге существующего проекта:

::: code-group

```bash [Mise]
mise x tuist@latest -- tuist init
```

```bash [Global Tuist (Homebrew)]
tuist init
```
<!-- -->
:::

Команда проведет вас через шаги по <.localized_link href="/guides/features/projects">созданию генерируемого проекта</.localized_link> или интеграции существующего проекта или рабочего пространства Xcode. Она поможет подключить вашу среду к удаленному серверу, открыв доступ к таким возможностям, как <.localized_link href="/guides/features/selective-testing">выборочное тестирование</.localized_link>, <.localized_link href="/guides/features/previews">Previews</.localized_link> и <.localized_link href="/guides/features/package-registries/swift">Registry</.localized_link>.

> [!NOTE]
> **Миграция существующего проекта**
>
> Если вы хотите мигрировать существующий проект на генерируемые проекты, чтобы улучшить опыт разработчика и воспользоваться нашим <.localized_link href="/guides/features/cache">кэшем</.localized_link>, ознакомьтесь с нашим <.localized_link href="/guides/features/projects/adoption/migrate/xcode-project">руководством по миграции</.localized_link>.


## Добавление зависимостей {#add-dependencies}

Проекты часто используют сторонние библиотеки для расширения функциональности. Чтобы сделать это с максимальным удобством, выполните следующую команду:

```bash
tuist edit
```

Откроется проект Xcode, содержащий файлы вашего проекта. Отредактируйте `Tuist/Package.swift` и добавьте Kingfisher:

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

Затем отредактируйте цель приложения в вашем проекте, чтобы объявить `Kingfisher` зависимостью:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "MyApp",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.MyApp",
            infoPlist: .extendingDefault(
                with: [
                    "UILaunchStoryboardName": "LaunchScreen.storyboard",
                ]
            ),
            buildableFolders: [
                "MyApp/Sources",
                "MyApp/Resources",
            ],
            dependencies: [
                .external(name: "Kingfisher")
            ]
        ),
        .target(
            name: "MyAppTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.MyAppTests",
            infoPlist: .default,
            sources: ["MyApp/Tests/**"],
            resources: [],
            dependencies: [.target(name: "MyApp")]
        ),
    ]
)
```

Затем выполните `tuist install`, чтобы разрешить и загрузить зависимости с помощью [Swift Package Manager](https://www.swift.org/documentation/package-manager/).

> [!NOTE]
> **SwiftPM как инструмент разрешения зависимостей**
>
> Рекомендуемый подход Tuist к управлению зависимостями использует Swift Package Manager (SPM) только для разрешения зависимостей. Затем Tuist преобразует их в проекты и цели Xcode для обеспечения максимальной настраиваемости и контроля.


## Визуализация проекта {#visualize-the-project}

Вы можете визуализировать структуру проекта, выполнив:

```bash
tuist graph
```

Команда выведет и откроет файл `graph.png` в каталоге проекта:

![Граф проекта](/images/guides/quick-start/graph.png)

## Использование зависимости {#use-the-dependency}

Выполните `tuist generate`, чтобы открыть проект в Xcode, и внесите следующие изменения в файл `ContentView.swift`:

```swift
import SwiftUI
import Kingfisher

public struct ContentView: View {
    public init() {}

    public var body: some View {
        KFImage(URL(string: "https://tuist.dev/images/tuist_logo_32x32@2x.png")!)
    }
}


struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
```

Запустите приложение в Xcode, и вы увидите изображение, загруженное по URL-адресу.
