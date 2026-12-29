---
{
  "title": "Gradle",
  "titleTemplate": ":title · Снимки · Возможности · Руководства · Tuist",
  "description": "Делайте снимки каждого превью Compose или загружайте результаты, записанные Paparazzi и Roborazzi, с помощью плагина Tuist для Gradle."
}
---
# Снимки Gradle {#gradle-snapshots}

> [ВАЖНО]
> **Требования**
>
> - Снимки включены для вашей учетной записи. Сейчас доступ только по приглашению: [свяжитесь с нами](mailto:contact@tuist.dev) или напишите нам в [сообщество Discord](https://discord.gg/VDX5Tq8x99) чтобы запросить доступ.
> - Плагин <.localized_link href="/guides/install-gradle-plugin">Tuist для Gradle</.localized_link>.
> - [Paparazzi](https://github.com/cashapp/paparazzi) или [Roborazzi](https://github.com/takahirom/roborazzi) в модулях, для которых вы делаете снимки.

Плагин Tuist для Gradle загружает изображения, записанные Paparazzi и Roborazzi, а Tuist сравнивает их с <.localized_link href="/guides/features/snapshots#how-it-works">базовым уровнем</.localized_link>. В модулях, где используется Paparazzi, плагин также генерирует тест, который рендерит каждое превью Compose `@Preview`, чтобы вам не приходилось писать тесты снимков вручную.

## Настройка {#set-up}

Включите снимки в `settings.gradle.kts`:

```kotlin
tuist {
    snapshots {
        enabled = true
        set = "android-phone" // Defaults to the Gradle project's path.
    }
}
```

## Запуск {#run}

В CI `./gradlew test` рендерит превью и загружает их, а сборка завершается с ошибкой, если они изменились и никто не одобрил изменения. При локальном запуске ничего не загружается, так как иначе были бы загружены незакоммиченные изменения. Передайте `-Ptuist.snapshots=false`, чтобы отключить загрузку в CI.

Задачи записи Paparazzi и Roborazzi, такие как `recordPaparazziDebug`, всегда выполняют загрузку, когда снимки включены.

## Параметры {#options}

Блок `snapshots` принимает следующие параметры:

- `enabled`: загружаются ли снимки. По умолчанию `false`.
- `set`: набор, в рамках которого сравниваются сборки. По умолчанию используется путь проекта Gradle.
- `directory`: каталог с изображениями для загрузки, относительно проекта Gradle. По умолчанию это каталог, в который записывает сгенерированный тест превью или библиотека снимков.
- `failOnChanges`: завершается ли сборка ошибкой при изменениях, которые никто не одобрил. По умолчанию `true`.
- `diffThreshold`: доля пикселей от 0 до 1, которые могут отличаться, чтобы изображение считалось измененным. По умолчанию `0`.
- `previews { generateTests }`: генерируется ли тест превью Compose. По умолчанию `true`.
- `previews { packageTrees }`: пакеты, в которых ищутся превью. По умолчанию используется пространство имен Android.
- `previews { includePrivatePreviews }`: рендерятся ли также приватные функции `@Preview`. По умолчанию `false`.
- `previews { theme }`: тема Android, в которой рендерятся превью. По умолчанию используется тема Paparazzi.
