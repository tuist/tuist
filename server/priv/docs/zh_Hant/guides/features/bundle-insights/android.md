---
{
  "title": "Android",
  "titleTemplate": ":title · 套件分析 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 套件分析來分析 Android 應用程式套件 (.aab) 與可安裝檔 (.apk)。"
}
---
# Android {#bundle-insights-android}

分析 Android 應用程式套件，只需指向 `tuist inspect bundle` 應用程式套件或可安裝檔：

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
> **分析 `.apk` 需要 `aapt2`**, ，此工具隨附於 Android SDK 建置工具中。請設定 `ANDROID_HOME` 或 `ANDROID_SDK_ROOT` ，讓 Tuist 能夠找到它，或將 `aapt2` 加入至 `PATH`。分析 `.aab` 不需要外部工具。

<!-- @snippet: ./_upload-result -->

<!-- @snippet: ./_shared -->

