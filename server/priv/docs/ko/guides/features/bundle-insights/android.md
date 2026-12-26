---
{
  "title": "Android",
  "titleTemplate": ":title · 번들 인사이트 · 기능 · 가이드 · Tuist",
  "description": "Tuist 번들 인사이트로 Android 앱 번들(.aab) 및 설치 파일(.apk)을 분석하세요."
}
---
# Android {#bundle-insights-android}

Android 번들을 분석하려면 `tuist inspect bundle` 앱 번들 또는 설치 파일을 지정하세요:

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
> **번들을 분석하려면 `.apk` 다음 도구가 필요합니다 `aapt2`**, 이는 Android SDK 빌드 도구와 함께 제공됩니다.  `ANDROID_HOME` 또는 `ANDROID_SDK_ROOT` Tuist가 찾을 수 있도록 설정하거나 `aapt2` PATH에 `PATH`. 다음 파일을 `.aab` 분석할 때는 외부 도구가 필요 없습니다.

<!-- @snippet: ./_upload-result -->

<!-- @snippet: ./_shared -->

