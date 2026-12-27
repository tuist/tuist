---
{
  "title": "Android",
  "titleTemplate": ":title · Paket içgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Bundle Insights ile Android uygulama paketlerini (.aab) ve kurulabilir dosyaları (.apk) analiz edin."
}
---
# Android {#bundle-insights-android}

Bir Android paketini şuraya işaretleyerek analiz edin `tuist inspect bundle` bir uygulama paketine veya kurulabilir bir dosyaya:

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
> **Bir `.apk` gerektirir `aapt2`**, Android SDK derleme araçlarıyla birlikte gelir. Şunu ayarlayın: `ANDROID_HOME` veya `ANDROID_SDK_ROOT` Tuist'in onu bulabilmesi için veya `aapt2` şuraya `PATH`. Bir `.aab` analiz etmek için harici araçlara gerek yoktur.

<!-- @snippet: ./_upload-result -->

<!-- @snippet: ./_shared -->

