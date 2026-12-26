---
{
  "title": "Swift 套件",
  "titleTemplate": ":title · Swift · Package Registries · 功能 · 指南 · Tuist",
  "description": "了解如何在 Swift 套件中使用 Tuist Registry。"
}
---
# Swift 套件 {#swift-package}

如果你正在開發 Swift 套件，可以使用 `--replace-scm-with-registry` 旗標，喺依賴項目可用時從 Registry 解析：

```bash
swift package --replace-scm-with-registry resolve
```

如果你想確保每次解析依賴項目時都使用 Registry，就需要更新 `Package.swift` 檔案中嘅 `dependencies`，使用 Registry 識別碼代替 URL。

<!-- @snippet: ./_registry-identifier -->
