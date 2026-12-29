Registry 标识符的格式始终为 `{organization}.{repository}`。例如，要使用  `swift-composable-architecture`  包的 Registry，请执行以下操作：

```diff
dependencies: [
-   .package(url: "https://github.com/pointfreeco/swift-composable-architecture", from: "1.0.0")
+   .package(id: "pointfreeco.swift-composable-architecture", from: "1.0.0")
]
```
