---
{
  "title": "Android",
  "titleTemplate": ":title · ბანდლის ინსაითები · ფუნქციები · გიდები · Tuist",
  "description": "ანალიზირეთ Android-ის აპლიკაციის ბანდლები (.aab) და ინსტალირებადი ფაილები (.apk) Tuist Bundle Insights-ის გამოყენებით."
}
---
# Android {#bundle-insights-android}

ანალიზირეთ Android-ის ბანდლი მითითებით `tuist inspect bundle` აპლიკაციის ბანდლზე ან ინსტალირებად ფაილზე:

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
> **ანალიზი `.apk` მოითხოვს `aapt2`**, , რომელიც მოყვება Android SDK build tools-ს. მიუთითეთ `ANDROID_HOME` ან `ANDROID_SDK_ROOT` რომ Tuist-მა იპოვოს, ან მოათავსეთ `aapt2` პათზე `PATH`. ანალიზი `.aab` არ საჭიროებს გარე ხელსაწყოებს.

<!-- @snippet: ./_upload-result -->

<!-- @snippet: ./_shared -->

