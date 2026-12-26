---
{
  "title": "Build Insights",
  "titleTemplate": ":title · Возможности · Руководства · Tuist",
  "description": "Отслеживайте производительность сборок для проектов Xcode, Gradle, Bazel, Elixir, Rust и Struo с помощью Tuist Build Insights."
}
---
# Build Insights {#build-insights}

Используйте Build Insights для отслеживания производительности локальных сборок и сборок в CI. В настоящее время поддерживаются Xcode, Gradle, Bazel, Elixir, Rust и Struo. Пошаговые инструкции по анализу медленных сборок и росту затрат на CI см. в разделах [Медленные сборки](https://tuist.dev/solutions/slow-builds) и [затраты на CI](https://tuist.dev/solutions/ci-costs).

Используйте <.localized_link href="/guides/features/automations">Автоматизации</.localized_link>, чтобы уведомить команду о сбоях сборки или увеличении времени сборки.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Track Xcode scheme post-action timings, build settings, and build metadata in the Tuist dashboard."
    link="/guides/features/build-insights/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Track build insights in Tuist generated projects with custom schemes."
    link="/guides/features/build-insights/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Track Gradle task timing and cache effectiveness with the Tuist Gradle plugin."
    link="/guides/features/build-insights/gradle"
/>
  <.home_card
    title="Bazel"
    details="Track Bazel command duration, cache totals, and critical-path diagnostics through the Build Event Protocol."
    link="/guides/features/build-insights/bazel"
/>
  <.home_card
    title="Elixir"
    details="Track how long your Elixir project takes to compile, its warnings, and the files that hold a build back."
    link="/guides/features/build-insights/elixir"
/>
  <.home_card
    title="Rust"
    details="Track Cargo command duration, observed rustc invocations, and compiler diagnostics with the Tuist CLI."
    link="/guides/features/build-insights/rust"
/>
  <.home_card
    title="Struo"
    details="Follow runs live and inspect graph actions, durations, failures, and cache decisions."
    link="/guides/features/build-insights/struo"
/>
</.home_cards>

## Фиксация релиза {#record-a-release}

После того как сервис дистрибуции предоставит пользователям доступ к сборке, зафиксируйте релиз в вашем пайплайне. Эта команда лишь фиксирует факт выпуска обновления, но не публикует саму сборку.

```sh
tuist build release "$BUILD_ID" --project acme/mobile --version 3.2.0 --channel production
```

Используйте ID сборки из Build Insights, ID вызова для `bazel build` или ID запуска для сборки Struo. Tuist находит сборку в настроенной системе сборки проекта. Дождитесь появления отчета о сборке, прежде чем фиксировать релиз.

Если вы используете собственный сервер Tuist, обновите все его реплики перед добавлением этой команды в CI. Клиенты старых версий могут продолжать отправлять отчеты о сборках. Новая конечная точка требуется только для `tuist build release`. Если она отсутствует на сервере, команда завершится с ошибкой, не зафиксировав релиз.

По умолчанию используется канал `production`. Одну и ту же сборку можно зафиксировать отдельно для каналов `beta` и `production`. Tuist сохраняет время первой фиксации, если не передан флаг `--released-at 2026-12-16T10:00:00Z`. Повторные попытки сохраняют исходное время. Указание другой версии или явного времени для той же сборки и канала приведет к конфликту. Tuist сравнивает временные метки в UTC с точностью до микросекунды.

При наличии доступа build-write можно также отправить запрос `PUT /api/projects/acme/mobile/builds/{build_id}/release` с телом в формате JSON, например `{"version":"3.2.0","channel":"production"}`. Для чтения истории с доступом build-read используйте `GET /api/projects/acme/mobile/releases?channel=production`. Фильтрация по `channel`, `version` или `build_id`. Результаты возвращаются начиная с самого нового релиза. Увеличивайте значение `page` начиная с 1, пока `has_more` равно true, чтобы получить следующие 50 релизов.
