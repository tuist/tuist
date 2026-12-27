---
{
  "title": "Сгенерированный проект с интеграцией пакетов на основе XcodeProj",
  "titleTemplate": ":title · Swift · Реестры пакетов · Возможности · Руководства · Tuist",
  "description": "Используйте Tuist Registry с интеграцией пакетов на основе XcodeProj в сгенерированных проектах."
}
---
# Сгенерированный проект с интеграцией пакетов на основе XcodeProj {#generated-project-with-xcodeproj-based-integration}

При использовании <.localized_link href="/guides/features/projects/dependencies#tuists-xcodeprojbased-integration">интеграции на основе XcodeProj</.localized_link> вы можете использовать флаг `--replace-scm-with-registry` для разрешения зависимостей из реестра, если они доступны. Добавьте его в `installOptions` в файле `Tuist.swift`:
```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    project: .tuist(
        installOptions: .options(passthroughSwiftPackageManagerArguments: ["--replace-scm-with-registry"])
    )
)
```

Если вы хотите гарантировать, что реестр используется каждый раз при разрешении зависимостей, вам нужно обновить `dependencies` в файле `Tuist/Package.swift`, чтобы использовать идентификатор реестра вместо URL.

<!-- @snippet: ./_registry-identifier -->
