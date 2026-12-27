---
{
  "title": "Android",
  "titleTemplate": ":title · Análisis de paquetes · Funcionalidades · Guías · Tuist",
  "description": "Analiza paquetes de apps de Android (.aab) e instalables (.apk) con el Análisis de paquetes de Tuist."
}
---
# Android {#bundle-insights-android}

Analiza un paquete de Android apuntando `tuist inspect bundle` a un paquete de app o a un instalable:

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
> **Analizar un `.apk` requiere `aapt2`**, que se incluye con las herramientas de compilación del SDK de Android. Configura `ANDROID_HOME` o `ANDROID_SDK_ROOT` para que Tuist pueda encontrarlo, o pon `aapt2` en `PATH`. Analizar un `.aab` no requiere herramientas externas.

<!-- @snippet: ./_upload-result -->

<!-- @snippet: ./_shared -->

