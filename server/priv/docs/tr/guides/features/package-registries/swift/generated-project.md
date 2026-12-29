---
{
  "title": "Xcode paket tümleştirmesiyle oluşturulan proje",
  "titleTemplate": ":title · Swift · Package Registries · Özellikler · Kılavuzlar · Tuist",
  "description": "Xcode paket tümleştirmesiyle oluşturulan bir Xcode projesinde Tuist Registry'nin nasıl kullanılacağını öğrenin."
}
---
# Xcode paket tümleştirmesiyle oluşturulan proje {#generated-project-with-xcode-based-integration}

Şunu kullanıyorsanız: <.localized_link href="/guides/features/projects/dependencies#xcodes-default-integration">Xcode'ın paketler için varsayılan tümleştirmesini</.localized_link> Tuist Projeleriyle birlikte kullanıyorsanız, paket eklerken URL yerine registry tanımlayıcısını kullanmanız gerekir:
```swift
import ProjectDescription

let project = Project(
    name: "MyProject",
    packages: [
        // Source control resolution
        // .package(url: "https://github.com/pointfreeco/swift-composable-architecture", from: "1.0.0")
        // Registry resolution
        .package(id: "pointfreeco.swift-composable-architecture", from: "1.0.0")
    ],
    targets: [
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.App",
            dependencies: [
                .package(product: "ComposableArchitecture"),
            ]
        )
    ]
)
```

> [İPUCU]
> Her paketi Registry tanımlayıcısı ile eklemeniz gerekmez. Proje oluşturulduktan sonra `tuist registry setup` komutunu çalıştırmak, Xcode'u Registry üzerinden kaynak denetimi URL'si ile tanımlanan paketleri çözümleyecek şekilde de yapılandırır; `registryEnabled` bunu tek başına yapmaz. <.localized_link href="/guides/features/package-registries/swift/xcode-project#resolving-source-control-packages">Kaynak denetimi paketlerini çözümleme</.localized_link> bölümüne bakın..
