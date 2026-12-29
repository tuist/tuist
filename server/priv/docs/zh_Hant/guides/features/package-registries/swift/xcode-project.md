---
{
  "title": "Xcode 專案",
  "titleTemplate": ":title · Swift · Package Registries · 功能 · 指南 · Tuist",
  "description": "了解如何在 Xcode 專案中使用 Tuist Registry。"
}
---
# Xcode 專案 {#xcode-project}

若要在 Xcode 專案中使用 Registry 新增套件，請使用 Xcode 預設的 UI。你可以點擊 Xcode 中 `Package Dependencies` 分頁的 `+` 按鈕來搜尋 Registry 中的套件。如果該套件在 Registry 中可用，你會在右上角看到 `tuist.dev` Registry：

![新增套件相依性](/images/guides/features/build/registry/registry-add-package.png)

## 解析原始碼控制套件 {#resolving-source-control-packages}

以原始碼控制 URL 宣告的套件（例如你新增的套件之傳遞相依性）預設會從原始碼控制進行解析。`tuist registry setup` 會寫入下列使用者預設值，將 Xcode 設定為改為從 Registry 解析這些套件：

```bash
defaults write com.apple.dt.Xcode IDEPackageDependencySCMToRegistryTransformation useRegistryIdentityAndSources
```

接著，只要 Registry 中存在對應的套件，Xcode 就會從 Registry 解析原始碼控制套件；若不存在，則退回使用原始碼控制。

> [!NOTE]
> 這是單機版 Xcode 偏好設定，而非專案設定，因此提交 Registry 設定檔並不會與團隊的其他成員共用。每位開發人員都需要在自己的機器上執行一次 `tuist registry setup`。該偏好設定隨後會套用到該機器上的所有 Xcode 專案。
