Registry tanımlayıcısı her zaman şu biçimdedir: `{organization}.{repository}`. Örneğin, Registry'yi kullanmak üzere `swift-composable-architecture` paketi için şunları yapın:

```diff
dependencies: [
-   .package(url: "https://github.com/pointfreeco/swift-composable-architecture", from: "1.0.0")
+   .package(id: "pointfreeco.swift-composable-architecture", from: "1.0.0")
]
```
