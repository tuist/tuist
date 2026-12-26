---
{
  "title": "Xcode 專案",
  "titleTemplate": ":title · Swift · Package Registries · Features · Guides · Tuist",
  "description": "了解如何喺 Xcode 專案入面使用 Tuist Registry。"
}
---
# Xcode 專案 {#xcode-project}

要喺 Xcode 專案使用 Registry 加入套件，請使用 Xcode 預設介面。你可以喺 Xcode 嘅 `Package Dependencies` 分頁撳 `+` 按鈕搜尋 Registry 入面嘅套件。如果 Registry 有該套件，你會喺右上角見到 `tuist.dev` registry：

![加入套件依賴項](/images/guides/features/build/registry/registry-add-package.png)

## 解析原始碼控制套件 {#resolving-source-control-packages}

以原始碼控制 URL 宣告嘅套件，例如你加入套件嘅傳遞依賴項，預設會從原始碼控制解析。`tuist registry setup` 會寫入以下使用者預設值，設定 Xcode 改為從 Registry 解析佢哋：

```bash
defaults write com.apple.dt.Xcode IDEPackageDependencySCMToRegistryTransformation useRegistryIdentityAndSources
```

之後 Xcode 會喺 Registry 有對應套件時，優先從 Registry 解析原始碼控制套件；如果冇對應套件，就會退回從原始碼控制解析。

> [!NOTE]
> 呢個係每部電腦嘅 Xcode 偏好設定，而唔係專案設定，所以提交 Registry 設定檔並唔會同團隊其他成員共用。每位開發者都需要喺自己嘅電腦上執行一次 `tuist registry setup`。之後呢個偏好設定就會套用喺該電腦上嘅所有 Xcode 專案。
