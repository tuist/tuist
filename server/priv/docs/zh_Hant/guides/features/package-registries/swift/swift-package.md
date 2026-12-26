---
{
  "title": "Swift 套件",
  "titleTemplate": ":title · Swift · Package Registries · 功能 · 指南 · Tuist",
  "description": "了解如何在 Swift 套件中使用 Tuist Registry。"
}
---
# Swift 套件 {#swift-package}

若您正在開發 Swift 套件，可以使用 `--replace-scm-with-registry` 旗標，從 Registry 解析可用的相依性：

```bash
swift package --replace-scm-with-registry resolve
```

若要確保每次解析相依性時都使用 Registry，您需要更新 `Package.swift` 檔案中的 `dependencies`，改用 Registry 識別碼而非 URL。

<!-- @snippet: ./_registry-identifier -->
