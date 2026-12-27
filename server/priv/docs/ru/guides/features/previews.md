---
{
  "title": "Previews",
  "titleTemplate": ":title · Возможности · Руководства · Tuist",
  "description": "Делитесь мобильными и десктопными приложениями, а также инструментами командной строки с помощью Tuist Previews, чтобы коллеги могли тестировать сборки без локальной пересборки."
}
---
# Previews {#previews}

Tuist Previews позволяют коллегам тестировать мобильные и десктопные приложения, а также инструменты командной строки без локальной пересборки. Опубликуйте сборку в проекте Tuist и поделитесь ссылкой на превью.

## Что можно публиковать в Previews {#what-you-can-preview}

- **Мобильные приложения:** Android APK и бандлы приложений Apple или IPA. Поддерживаемые устройства, симуляторы и требования к подписи зависят от рабочего процесса публикации.
- **Десктопные приложения:** Бандлы приложений macOS.
- **Инструменты командной строки:** Исполняемые файлы macOS или Linux, как сами по себе, так и в комплекте с зависимостями.

См. <.localized_link href="/guides/features/previews/types">Поддерживаемые типы</.localized_link> для получения информации о требованиях к упаковке и совместимости. Тип артефакта определяет, где можно запустить превью, но не определяет, какая система сборки его создает.

## Публикация превью {#publish-a-preview}

Выберите систему сборки для команд настройки и публикации:

<.home_cards>
  <.home_card
    title="Xcode"
    details="Share applications from existing Xcode projects or Tuist-generated projects."
    link="/guides/features/previews/xcode"
  />
  <.home_card
    title="Gradle"
    details="Share Android apps and native command-line tools from Gradle projects."
    link="/guides/features/previews/gradle"
  />
  <.home_card
    title="Bazel"
    details="Share Android apps, Apple apps, and command-line tools with companion Bazel rules."
    link="/guides/features/previews/bazel"
  />
  <.home_card
    title="Struo"
    details="Publish eligible Android, Apple simulator, and macOS applications with Struo's native artifact provider."
    link="/guides/features/previews/struo"
  />
</.home_cards>

Если у вас уже есть поддерживаемая сборка, используйте <.localized_link href="/cli/share">`tuist share`</.localized_link> для публикации без интеграции с системой сборки. Требования к упаковке и подписи остаются в силе.

## Запуск превью {#run-a-preview}

Получателям не нужна система сборки, создавшая превью. Выберите способ доступа к совместимой сборке:

<.home_cards>
  <.home_card
    title="CLI"
    details="Run mobile apps, macOS apps, and command-line previews with tuist run."
    link="/guides/features/previews/run/cli"
  />
  <.home_card
    title="macOS app"
    details="Run compatible Apple previews through the Tuist menu bar app."
    link="/guides/features/previews/run/macos"
  />
  <.home_card
    title="iPhone app"
    details="Find and access your Apple previews on iPhone."
    link="/guides/features/previews/run/ios"
  />
</.home_cards>

## Видимость {#visibility}

Превью используют настройки видимости проекта по умолчанию. Приватные превью требуют аутентификации и доступа к проекту. Превью, созданные с помощью <.localized_link href="/guides/features/remote-builds">удаленных сборок</.localized_link>, всегда остаются приватными, даже в публичном проекте. Делайте превью публичными в настройках проекта только в том случае, если сборку можно передать кому угодно. Публичная видимость не отменяет требования к подписи и установке на устройство.

## Треки {#tracks}

Треки организуют превью в именованные группы, например, `beta` для внутреннего тестирования или `nightly` для автоматических сборок. Укажите трек в команде публикации для вашего рабочего процесса; треки создаются автоматически при первом использовании. Используйте их для группировки превью по назначению и фильтрации превью в дашборде Tuist.

## Бейдж для README {#readme-badge}

Добавьте бейдж в `README` вашего репозитория, указывающий на последнее превью:

[![Tuist Preview](https://tuist.dev/Dimillian/IcySky/previews/latest/badge.svg)](https://tuist.dev/Dimillian/IcySky/previews/latest)

Замените идентификаторы аккаунта и проекта на свои:

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest)
```

Если проект содержит несколько приложений с разными идентификаторами бандла, добавьте параметр запроса `bundle-id`, чтобы выбрать нужное приложение:

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest?bundle-id=com.example.app)
```
