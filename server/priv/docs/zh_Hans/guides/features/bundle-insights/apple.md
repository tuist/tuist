---
{
  "title": "Apple",
  "titleTemplate": ":title · Bundle 分析 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist Bundle 分析功能分析 iOS、iPadOS、macOS、watchOS 和 tvOS 包（.ipa、.xcarchive、.app）。"
}
---
# Apple {#bundle-insights-apple}

分析 Apple 包，只需指向 `tuist inspect bundle` 归档文件、可安装文件或已构建的应用：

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

在 macOS 上，当你传递应用名称而非路径时，Tuist 会解析已构建的 `.app` 应用，取自 Xcode 的构建产物（遵循 `--derived-data-path` 设置），方式与 `tuist share` 相同。

<!-- @snippet: ./_upload-result -->

## 与 App Store Connect 对比 {#app-store-connect}

Tuist 会严格按照你提供的内容测量包体积，且不会应用 [App 瘦身](https://developer.apple.com/documentation/xcode/reducing-your-app-s-size)。报告的大小对应于 **通用** （未瘦身）变体，即 App Store Connect 应用文件大小报告中标记为“Universal”的行，而非针对特定设备的变体。

预期数值与 Universal 行处于同一范围，但不完全相同：

- **安装大小** 接近 Universal 安装大小。App Store Connect 报告的值略高，因为它包含了设备上的开销，例如文件系统块分配和 Apple 自身的估算，而原始文件大小测量无法捕捉这些开销。
- **下载大小** 小于 Universal 下载大小。Apple 会在上传后对应用二进制文件进行加密，而加密数据的压缩效率较低，因此 App Store 压缩后的大小会大于 `.ipa` Tuist 测量的归档文件。这发生在上传后 Apple 的一侧，因此不会反映在 Tuist 的数值中。

App Store Connect 中针对特定设备的行数值更小，因为 App 瘦身会移除特定设备不需要的 CPU 架构和资源变体。Tuist 目前不报告针对特定设备（瘦身后）的大小。

<!-- @snippet: ./_shared -->

