---
{
  "title": "Сгенерированный проект с интеграцией пакетов Xcode",
  "titleTemplate": ":title · Swift · Package Registries · Features · Guides · Tuist",
  "description": "Узнайте, как использовать Tuist Registry в сгенерированном проекте Xcode с интеграцией пакетов Xcode."
}
---
# Сгенерированный проект с интеграцией пакетов Xcode {#generated-project-with-xcode-based-integration}

Если вы используете <.localized_link href="/guides/features/projects/dependencies#xcodes-default-integration">стандартную интеграцию Xcode</.localized_link> пакетов в проектах Tuist, при добавлении пакета необходимо использовать идентификатор реестра вместо URL:
```swift
import ProjectDescription

let project = Project(
    name: "MyProject",
    packages: [
        // Source control resolution
        // .package(url: "https://github.com/pointfreeco/swift-composable-architecture", from: "1.0.0")
        // Registry resolution
        .package(id: "pointfreeco.swift-composable-architecture", from: "1.0.0")
    ],
    targets: [
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.App",
            dependencies: [
                .package(product: "ComposableArchitecture"),
            ]
        )
    ]
)
```

> [СОВЕТ]
> Вам не нужно добавлять каждый пакет по его идентификатору в реестре. Запуск `tuist registry setup` после генерации проекта также настраивает Xcode для разрешения пакетов, объявленных с URL-адресом системы контроля версий из реестра, чего сам по себе не делает `registryEnabled`. См. <.localized_link href="/guides/features/package-registries/swift/xcode-project#resolving-source-control-packages">Разрешение пакетов системы контроля версий</.localized_link>.
