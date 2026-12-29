რეესტრის იდენტიფიკატორი ყოველთვის არის ფორმატის `{organization}.{repository}`. მაგალითად, რეესტრის გამოსაყენებლად `swift-composable-architecture`  პაკეტისთვის, შეასრულეთ შემდეგი:

```diff
dependencies: [
-   .package(url: "https://github.com/pointfreeco/swift-composable-architecture", from: "1.0.0")
+   .package(id: "pointfreeco.swift-composable-architecture", from: "1.0.0")
]
```
