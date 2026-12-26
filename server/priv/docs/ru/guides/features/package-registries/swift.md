---
{
  "title": "Swift",
  "titleTemplate": ":title · Реестры пакетов · Возможности · Руководства · Tuist",
  "description": "Ускорьте разрешение зависимостей Swift Package Manager с минут до секунд с помощью реестра пакетов Swift от Tuist, поддерживаемого глобальной сетью кэшей Tuist."
}
---
# Swift Package Registry {#swift-package-registry}

По мере роста числа зависимостей увеличивается и время их разрешения. В то время как другие менеджеры пакетов, такие как [CocoaPods](https://cocoapods.org/) или [npm](https://www.npmjs.com/) централизованы, Swift Package Manager не имеет централизации. Из-за этого SwiftPM приходится разрешать зависимости, выполняя глубокое клонирование каждого репозитория, что может занимать много времени и требует больше памяти, чем при централизованном подходе. Чтобы решить эту проблему, Tuist предоставляет реализацию [Package Registry](https://github.com/swiftlang/swift-package-manager/blob/main/Documentation/PackageRegistry/PackageRegistryUsage.md), чтобы вы могли загружать только те коммиты, которые _действительно нужны_. Пакеты в реестре основаны на [Swift Package Index](https://swiftpackageindex.com/) - если пакет можно найти там, он также доступен в Tuist Registry. Кроме того, пакеты распределены по всему миру с использованием edge-хранилища для минимизации задержки при их разрешении.

## Использование {#usage}

Есть два способа настроить реестр:

### Вариант 1: Автоматическая настройка во время генерации (рекомендуется) {#automatic-setup}

Если вы используете Tuist для генерации проекта, вы можете включить реестр, установив параметр `registryEnabled` в вашей `Tuist.swift` конфигурации:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            registryEnabled: true
        )
    )
)
```

При использовании этого параметра `tuist generate` автоматически создаст файл конфигурации реестра в вашем рабочем пространстве. Это устраняет необходимость запускать `tuist registry setup` отдельно.

> [!TIP]
> `registryEnabled` также настраивает реестр для проектов, которые интегрируют зависимости через стандартную интеграцию Swift Package Manager в Xcode, а не через интеграцию Tuist на базе XcodeProj. Это не настраивает Xcode на разрешение пакетов, объявленных с URL-адресом системы контроля версий из реестра. Чтобы сделать это, выполните `tuist registry setup` один раз на каждой машине, как описано в <.localized_link href="/guides/features/package-registries/swift/xcode-project#resolving-source-control-packages">Разрешение пакетов системы контроля версий</.localized_link>.


### Вариант 2: Ручная настройка {#manual-setup}

Чтобы настроить реестр вручную, выполните следующую команду в каталоге вашего проекта:

```bash
tuist registry setup
```

Эта команда генерирует файл конфигурации реестра, который включает реестр для вашего проекта. Убедитесь, что этот файл закоммичен, чтобы ваша команда также могла использовать преимущества реестра.

### Аутентификация (необязательно) {#authentication}

Аутентификация **необязательна**. Без аутентификации вы можете использовать реестр с лимитом **1000 запросов в минуту** на IP-адрес. Чтобы получить более высокий лимит в **20 000 запросов в минуту**, вы можете пройти аутентификацию, выполнив:

```bash
tuist registry login
```

> [!NOTE]
> Для аутентификации требуется <.localized_link href="/guides/server/accounts-and-projects">учетная запись и проект Tuist</.localized_link>.


### Разрешение зависимостей {#resolving-dependencies}

Чтобы разрешать зависимости из реестра, а не из системы контроля версий, продолжите чтение в зависимости от конфигурации вашего проекта:
- <.localized_link href="/guides/features/package-registries/swift/xcode-project">Проект Xcode</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/generated-project">Сгенерированный проект с интеграцией пакетов Xcode</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/xcodeproj-integration">Сгенерированный проект с интеграцией пакетов на основе XcodeProj</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/swift-package">Пакет Swift</.localized_link>

Чтобы настроить реестр в CI, следуйте этому руководству: <.localized_link href="/guides/features/package-registries/swift/continuous-integration">Непрерывная интеграция</.localized_link>.

### Идентификаторы реестра пакетов {#package-registry-identifiers}

При использовании идентификаторов реестра пакетов в `Package.swift` или `Project.swift` файле необходимо преобразовать URL пакета в формат реестра. Идентификатор реестра всегда имеет вид `{organization}.{repository}`. Например, чтобы использовать реестр для пакета `https://github.com/pointfreeco/swift-composable-architecture` , идентификатор реестра будет `pointfreeco.swift-composable-architecture`.

> [!NOTE]
> Идентификатор не может содержать более одной точки. Если имя репозитория содержит точку, она заменяется на подчеркивание.
> Например, для пакета `https://github.com/groue/GRDB.swift` идентификатор реестра будет `groue.GRDB_swift`.

