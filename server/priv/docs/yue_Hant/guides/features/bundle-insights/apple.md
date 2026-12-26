---
{
  "title": "Apple",
  "titleTemplate": ":title · Bundle 洞察 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist Bundle Insights 分析 iOS、iPadOS、macOS、watchOS 同 tvOS bundle（.ipa、.xcarchive、.app）。"
}
---
# Apple {#bundle-insights-apple}

透過指向 `tuist inspect bundle` archive、可安裝檔案或已編譯嘅 app：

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

喺 macOS 上，當你傳入 app 名稱而唔係路徑時，Tuist 會從 Xcode 嘅編譯產品中解析已編譯 `.app` （遵循 `--derived-data-path` （如果已設定），方式同 `tuist share` 一樣。

<!-- @snippet: ./_upload-result -->

## 同 App Store Connect 比較 {#app-store-connect}

Tuist 會完全按照你提供嘅狀態嚟測量 bundle，並唔會套用 [app thinning](https://developer.apple.com/documentation/xcode/reducing-your-app-s-size)。報告嘅大小對應 **universal** （未瘦身）變體 — 即 App Store Connect app 檔案大小報告中標記為「Universal」嘅一行 — 而唔係各設備變體。

預計數值會同 Universal 行相近，但唔會完全相同：

- **安裝大小** 接近 Universal 安裝大小。App Store Connect 報告嘅數值略高，因為佢包含咗裝置上嘅額外開銷，例如檔案系統區塊配置同 Apple 自己嘅估算，而呢啲係原始檔案大小測量無法捕捉嘅。
- **下載大小** 低於 Universal 下載大小。Apple 會喺上傳後加密 app 二進制檔，而加密數據嘅壓縮效率較低，所以 App Store 壓縮後嘅下載檔案會比 `.ipa` Tuist 測量嘅 archive 大。呢個過程發生喺上傳後嘅 Apple 端，所以唔會反映喺 Tuist 嘅數值入面。

App Store Connect 中各設備嘅行數值會再細啲，因為 app thinning 會移除特定設備唔需要嘅 CPU 架構同資源變體。Tuist 目前唔會報告各設備（已瘦身）嘅大小。

<!-- @snippet: ./_shared -->

