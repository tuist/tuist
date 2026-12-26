---
{
  "title": "Xcode",
  "titleTemplate": ":title · Snapshots · Features · Guides · Tuist",
  "description": "Делайте снимки всех превью SwiftUI в проекте Xcode и просматривайте изменения в Tuist."
}
---
# Снимки Xcode {#xcode-snapshots}

> [!IMPORTANT]
> **Требования**
>
> - Снимки включены для вашей учетной записи. Сейчас доступ предоставляется только по приглашению: [свяжитесь с нами](mailto:contact@tuist.dev) или напишите нам в [сообщество Discord](https://discord.gg/VDX5Tq8x99) чтобы запросить доступ.
> - Проект <.localized_link href="/guides/get-started/existing-xcode-project">подключенный к Tuist</.localized_link>.
> - iOS 17 или macOS 14 для отрисовки превью.

Библиотека [tuist/snapshots](https://github.com/tuist/snapshots) отрисовывает каждое превью SwiftUI в вашем приложении в изображение, чтобы вам не приходилось писать снимочные тесты вручную. `tuist xcodebuild test` загружает изображения после прогона, и Tuist сравнивает их с <.localized_link href="/guides/features/snapshots#how-it-works">эталонными снимками</.localized_link>.

## Настройка {#set-up}

1. В Xcode добавьте пакет `https://github.com/tuist/snapshots`, начиная с версии `0.1.0`.
2. Создайте таргет модульных тестов, размещенный в вашем приложении, например `AppSnapshotTests`, и подключите к нему продукт `TuistSnapshotsTesting` из пакета.
3. Добавьте тестовый класс в этот таргет. Каждое превью становится отдельным тестом:

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

4. Добавьте схему, запускающую этот таргет, например `AppSnapshots`. Схема задает имя набору снимков.

## Запуск {#run}

Запускайте тесты с помощью `tuist xcodebuild test` всегда на одном и том же симуляторе, так как другое устройство отрисовывает изображения другого размера:

```bash
tuist xcodebuild test -scheme AppSnapshots -destination 'platform=iOS Simulator,name=iPhone 17'
```

В CI изображения, созданные тестами, загружаются после прогона, и команда завершается с ошибкой, если они изменились, а изменения никто не одобрил. Локальные прогоны ничего не загружают, так как иначе они бы загружали незакоммиченные изменения.

<!-- @snippet: ./_previews-library -->
