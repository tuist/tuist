---
{
  "title": "Android",
  "titleTemplate": ":title · Аналитика бандлов · Возможности · Руководства · Tuist",
  "description": "Анализируйте бандлы приложений Android (.aab) и установочные пакеты (.apk) с помощью Tuist Bundle Insights."
}
---
# Android {#bundle-insights-android}

Проанализируйте бандл Android, указав `tuist inspect bundle` на бандл приложения или установочный пакет:

::: code-group
```bash [Analyze an .aab (recommended)]
tuist inspect bundle App.aab
```
```bash [Analyze an .apk]
tuist inspect bundle App.apk
```
<!-- -->
:::

> [!NOTE]
> **Анализ `.apk` требует `aapt2`**, который поставляется с инструментами сборки Android SDK. Установите `ANDROID_HOME` или `ANDROID_SDK_ROOT` , чтобы Tuist мог его найти, или поместите `aapt2` в `PATH`. Анализ `.aab` не требует внешних инструментов.

<!-- @snippet: ./_upload-result -->

<!-- @snippet: ./_shared -->

