---
{
  "title": "Apple",
  "titleTemplate": ":title · Bundle Insights · Features · Guides · Tuist",
  "description": "使用 Tuist Bundle Insights 分析 iOS、iPadOS、macOS、watchOS 和 tvOS 套件（.ipa、.xcarchive、.app）。"
}
---
# Apple {#bundle-insights-apple}

透過指向 `tuist inspect bundle` 封存檔、可安裝檔或已建置的 App 來分析 Apple 套件：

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

在 macOS 上傳遞 App 名稱而非路徑時，Tuist 會解析已建置的 `.app` App，取自 Xcode 的建置產品（遵循 `--derived-data-path` 設定時），其做法與 `tuist share` 之相同。

<!-- @snippet: ./_upload-result -->

## 與 App Store Connect 的比較 {#app-store-connect}

Tuist 會完全按照你提供的方式測量套件，且不會套用 [App 瘦身](https://developer.apple.com/documentation/xcode/reducing-your-app-s-size)。回報的大小對應於 **通用** （未瘦身）變體，即 App Store Connect 的 App 檔案大小報告中標記為「Universal」的列，而非各裝置變體。

預期數值會與 Universal 列相近，但不完全相同：

- **安裝大小** 接近通用安裝大小。App Store Connect 回報的值略高，因為它包含了裝置上的額外開銷，例如檔案系統區塊配置和 Apple 自身的估算，而這些是原始檔案大小測量無法擷取的。
- **下載大小** 低於通用下載大小。Apple 會在上傳後加密 App 二進位檔，而加密資料的壓縮效率較低，因此 App Store 的壓縮下載最終會大於 `.ipa` Tuist 測量的封存檔。這發生在上傳後的 Apple 端，因此不會反映在 Tuist 的數值中。

App Store Connect 中各裝置的列數值更小，因為 App 瘦身會移除特定裝置不需要的 CPU 架構和資源變體。Tuist 目前不會回報各裝置（瘦身後）的大小。

<!-- @snippet: ./_shared -->

