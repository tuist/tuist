---
{
  "title": "Android",
  "titleTemplate": ":title · Bundle 洞察 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist Bundle Insights 分析 Android app bundle (.aab) 同可安裝檔案 (.apk)。"
}
---
# Android {#bundle-insights-android}

分析 Android bundle 時，只要指向 `tuist inspect bundle` app bundle 或可安裝檔案：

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
> **分析 `.apk` 需要 `aapt2`**, ，此工具隨 Android SDK build tools 提供。設定 `ANDROID_HOME` 或 `ANDROID_SDK_ROOT` 令 Tuist 搵到佢，或者將 `aapt2` 放入 `PATH`。分析 `.aab` 唔需要任何外部工具。

<!-- @snippet: ./_upload-result -->

<!-- @snippet: ./_shared -->

