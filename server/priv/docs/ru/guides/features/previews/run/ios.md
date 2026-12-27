---
{
  "title": "Запуск превью в приложении для iPhone",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "Поиск, фильтрация и доступ к превью Apple с помощью iOS-приложения Tuist."
}
---
# Запуск превью в приложении для iPhone

Установите [iOS-приложение Tuist из App Store](https://apps.apple.com/us/app/tuist/id6748460335) чтобы находить и открывать превью Apple. Требования к подписи и совместимости устройств в процессе публикации остаются в силе.

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/images/guides/features/ios-icon.png" style="height: 100px;" />
    <img src="/images/guides/features/tuist-app.png" style="width: 220px; padding-top: 8px;" />
    <a href="https://apps.apple.com/us/app/tuist/id6748460335" target="_blank" style="padding-top: 10px;">
        <img src="https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg" alt="Download on the App Store" style="height: 40px;">
    </a>
</div>

Ищите по названию приложения или примечаниям к выпуску, затем выберите трек для фильтрации превью. Выберите **Все** для просмотра всех треков, включая превью без трека. Откройте превью, чтобы прочитать полные примечания к выпуску.

## Совместимость клиента и сервера {#client-and-server-compatibility}

Поддерживайте приложение Tuist в актуальном состоянии. Если вы используете собственный хостинг Tuist, обновите сервер, чтобы использовать фильтрацию по трекам и примечания к выпуску. Вы по-прежнему можете просматривать превью без фильтрации на старых версиях сервера.

## Уведомления об обновлениях в приложении {#in-app-update-notifications}

Этот [Tuist SDK](https://github.com/tuist/sdk) позволяет вашему приложению Apple обнаруживать новые превью и уведомлять тестировщиков. Проверка обновлений выполняется в рамках одного **трека превью**. Для превью, опубликованных с помощью `tuist share --track`, используется этот явный трек. Без явного трека используется ветка git, поэтому превью, собранное из `main`, уведомляет только о новых превью из `main`.

### Установка {#sdk-installation}

Добавьте Tuist SDK как зависимость Swift Package:

```swift
.package(url: "https://github.com/tuist/sdk", .upToNextMajor(from: "0.1.0"))
```

### Мониторинг обновлений {#sdk-monitor-updates}

Используйте `monitorPreviewUpdates` для периодической проверки новых версий превью:

```swift
import TuistSDK

struct MyApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .task {
                    TuistSDK(
                        fullHandle: "myorg/myapp",
                        apiKey: "your-api-key"
                    )
                    .monitorPreviewUpdates()
                }
        }
    }
}
```

### Разовая проверка обновлений {#sdk-single-check}

Для ручной проверки обновлений:

```swift
let sdk = TuistSDK(
    fullHandle: "myorg/myapp",
    apiKey: "your-api-key"
)

if let preview = try await sdk.checkForUpdate() {
    print("New version available: \(preview.version ?? "unknown")")
}
```

### Остановка мониторинга обновлений {#sdk-stop-monitoring}

`monitorPreviewUpdates` возвращает `Task`, который можно отменить:

```swift
let task = sdk.monitorPreviewUpdates { preview in
    // Handle update
}

// Later, to stop monitoring:
task.cancel()
```

> [!NOTE]
> Проверка обновлений автоматически отключается в симуляторах и сборках для App Store.
