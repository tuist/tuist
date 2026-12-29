---
{
  "title": "Xcode 项目",
  "titleTemplate": ":title · Swift · 包注册表 · 功能 · 指南 · Tuist",
  "description": "了解如何在 Xcode 项目中使用 Tuist Registry。"
}
---
# Xcode 项目 {#xcode-project}

要在 Xcode 项目中使用注册表添加包，请使用 Xcode 默认 UI。你可以点击 Xcode 中 `Package Dependencies` 标签页的 `+` 按钮来搜索注册表中的包。如果该包在注册表中可用，你将在右上角看到 `tuist.dev` 注册表：

![添加包依赖](/images/guides/features/build/registry/registry-add-package.png)

## 解析源代码管理包 {#resolving-source-control-packages}

默认情况下，使用源代码管理 URL 声明的包（例如你添加的包的传递依赖）会从源代码管理进行解析。`tuist registry setup` 会通过写入以下用户默认配置，将 Xcode 配置为从注册表解析这些包：

```bash
defaults write com.apple.dt.Xcode IDEPackageDependencySCMToRegistryTransformation useRegistryIdentityAndSources
```

随后，只要注册表中存在等效包，Xcode 就会从注册表解析源代码管理包，否则回退到源代码管理。

> [!NOTE]
> 这是每台机器上的 Xcode 偏好设置，而不是项目设置，因此提交注册表配置文件不会与团队其他成员共享。每位开发者都需要在自己的机器上运行一次 `tuist registry setup`。该偏好设置随后会应用于该机器上的所有 Xcode 项目。
