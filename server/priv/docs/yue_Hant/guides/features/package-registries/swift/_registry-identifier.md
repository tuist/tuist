Registry 識別碼嘅格式永遠係 `{organization}.{repository}`。例如，要使用 `swift-composable-architecture` 套件嘅 Registry，請執行以下操作：

```diff
dependencies: [
-   .package(url: "https://github.com/pointfreeco/swift-composable-architecture", from: "1.0.0")
+   .package(id: "pointfreeco.swift-composable-architecture", from: "1.0.0")
]
```
