---
{
  "title": "Android",
  "titleTemplate": ":title · バンドルインサイト · 機能 · ガイド · Tuist",
  "description": "Tuist Bundle InsightsでAndroidアプリバンドル(.aab)とインストール可能ファイル(.apk)を分析します。"
}
---
# Android {#bundle-insights-android}

Androidバンドルを分析するには、 `tuist inspect bundle` アプリバンドルまたはインストール可能ファイルを指定します:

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
> **を分析するには `.apk` に必要な `aapt2`**, が必要です。Android SDKビルドツールに付属しています。" を設定するか、 `ANDROID_HOME` または `ANDROID_SDK_ROOT` がTuistに検出されるようにするか、 `aapt2` に `PATH`。を分析するには `.aab` には外部ツールは必要ありません。

<!-- @snippet: ./_upload-result -->

<!-- @snippet: ./_shared -->

