---
{
  "title": "Apple",
  "titleTemplate": ":title · バンドルインサイト · 機能 · ガイド · Tuist",
  "description": "Tuist Bundle Insightsを使用して、iOS、iPadOS、macOS、watchOS、およびtvOSのバンドル（.ipa、.xcarchive、.app）を分析します。"
}
---
# Apple {#bundle-insights-apple}

Appleバンドルを分析するには、 `tuist inspect bundle` アーカイブ、インストール可能ファイル、またはビルド済みアプリを指定します。

::: code-group
```bash [Analyze an .ipa]
tuist inspect bundle App.ipa
```
```bash [Analyze an .xcarchive]
tuist inspect bundle App.xcarchive
```
```bash [Analyze an app bundle]
tuist inspect bundle App.app
```
```bash [Analyze by app name]
tuist inspect bundle App --platforms ios --configuration Debug
```
<!-- -->
:::

macOSでパスの代わりにアプリ名を指定すると、Tuistはビルド済みアプリを `.app` Xcodeのビルド成果物から解決します（設定されている場合は `--derived-data-path` を考慮します）。これは `tuist share` と同じ動作です。

<!-- @snippet: ./_upload-result -->

## App Store Connectとの比較 {#app-store-connect}

Tuistは提供されたバンドルをそのまま測定し、 [App Thinning](https://developer.apple.com/documentation/xcode/reducing-your-app-s-size)を適用しません。報告されるサイズは、 **ユニバーサル** （シニングなし）バリアント、つまりApp Store Connectのアプリファイルサイズレポートの「ユニバーサル」というラベルの行に対応し、デバイスごとのバリアントではありません。

数値はユニバーサルの行と同じ範囲になりますが、完全に一致するわけではありません。

- **インストールサイズ** はユニバーサルのインストールサイズに近い値です。App Store Connectは、ファイルシステムブロックの割り当てやApple独自の推定など、生のファイルサイズ測定では捕捉できないデバイス上のオーバーヘッドを含むため、わずかに高い値を報告します。
- **ダウンロードサイズ** はユニバーサルのダウンロードサイズより小さくなります。Appleはアップロード後にアプリバイナリを暗号化し、暗号化されたデータは圧縮効率が低下するため、App Storeの圧縮ダウンロードは、 `.ipa` Tuistが測定するアーカイブよりも大きくなります。これはアップロード後にApple側で発生するため、Tuistの数値には反映されません。

App Store Connectのデバイスごとの行はさらに小さくなります。これは、App Thinningが特定のデバイスで不要なCPUアーキテクチャやアセットバリアントを削除するためです。Tuistは現在、デバイスごと（シニング済み）のサイズを報告していません。

<!-- @snippet: ./_shared -->

