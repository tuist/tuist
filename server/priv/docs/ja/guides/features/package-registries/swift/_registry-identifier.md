レジストリ識別子は常に次の形式になります `{organization}.{repository}`。たとえば、 `swift-composable-architecture` パッケージの場合は、次のようにします。

```diff
dependencies: [
-   .package(url: "https://github.com/pointfreeco/swift-composable-architecture", from: "1.0.0")
+   .package(id: "pointfreeco.swift-composable-architecture", from: "1.0.0")
]
```
