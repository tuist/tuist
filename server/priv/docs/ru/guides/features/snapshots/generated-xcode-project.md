---
{
  "title": "Сгенерированный проект Xcode",
  "titleTemplate": ":title · Снимки · Возможности · Руководства · Tuist",
  "description": "Делайте снимки всех превью SwiftUI в сгенерированном проекте Tuist и просматривайте изменения в Tuist."
}
---
# Снимки сгенерированного проекта Xcode {#generated-xcode-project-snapshots}

> [!IMPORTANT]
> **Требования**
>
> - Функция снимков включена для вашего аккаунта. Сейчас она доступна только по приглашению: [свяжитесь с нами](mailto:contact@tuist.dev) или напишите нам в [сообщество в Discord](https://discord.gg/VDX5Tq8x99) чтобы запросить доступ.
> - Проект <.localized_link href="/guides/get-started/generated-xcode-project">подключен к Tuist</.localized_link>.
> - iOS 17 или macOS 14 для отрисовки превью.

Библиотека [tuist/snapshots](https://github.com/tuist/snapshots) создает снимок каждого превью SwiftUI в вашем приложении, поэтому вам не нужно писать тесты снимков вручную. `tuist test` загружает изображения после прогона, а Tuist сравнивает их с <.localized_link href="/guides/features/snapshots#how-it-works">базовым вариантом</.localized_link>.

## Настройка {#set-up}

Добавьте пакет в `Tuist/Package.swift`:

```swift
let package = Package(
    name: "App",
    dependencies: [
        .package(url: "https://github.com/tuist/snapshots", .upToNextMinor(from: "0.1.0")),
    ]
)
```

Затем добавьте таргет модульных тестов, который зависит от вашего приложения и `TuistSnapshotsTesting`, а также схему для его запуска. Схема задает имя набора снимков:

```swift
import ProjectDescription

let project = Project(
    name: "App",
    targets: [
        // Your app target, named "App".
        .target(
            name: "AppSnapshotTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.app-snapshot-tests",
            deploymentTargets: .iOS("17.0"),
            sources: ["Tests/AppSnapshotTests/**"],
            dependencies: [
                .target(name: "App"),
                .external(name: "TuistSnapshotsTesting"),
            ]
        ),
    ],
    schemes: [
        .scheme(
            name: "AppSnapshots",
            buildAction: .buildAction(targets: [.target("App")]),
            testAction: .targets([.testableTarget(target: "AppSnapshotTests")])
        ),
    ]
)
```

Добавьте тестовый класс в таргет. Каждое превью становится отдельным тестом:

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

Выполните `tuist install`, чтобы загрузить пакет.

## Запуск {#run}

Запустите схему с помощью `tuist test`, всегда на одном и том же симуляторе, так как другое устройство отрисовывает изображения другого размера:

```bash
tuist test AppSnapshots --device "iPhone 17"
```

В CI изображения, созданные тестами, загружаются после прогона, и команда завершается с ошибкой, если они изменились, а изменения никто не одобрил. Локальные прогоны ничего не загружают, так как это привело бы к загрузке незакоммиченных изменений.

> [!TIP]
> При использовании <.localized_link href="/guides/features/selective-testing">выборочного тестирования</.localized_link> таргет тестов снимков пропускается только после того, как его изображения пройдут проверку или будут одобрены, поэтому повторный прогон не может пропустить таргет, изменения в котором никто не проверил. Если прогон пропускает таргеты, изображения, которые он не отрисовал, считаются пропущенными, а не удаленными.

<!-- @snippet: ./_previews-library -->
