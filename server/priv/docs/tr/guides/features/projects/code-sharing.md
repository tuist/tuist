---
{
  "title": "Kod paylaşımı",
  "titleTemplate": ":title · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Tekrarları azaltmak ve tutarlılığı sağlamak için manifest dosyaları arasında kodun nasıl paylaşılacağını öğrenin"
}
---
# Kod paylaşımı {#code-sharing}

Xcode'u büyük projelerle kullandığımızda karşılaştığımız rahatsızlıklardan biri, derleme ayarları dışında proje öğelerini `.xcconfig` dosyaları aracılığıyla yeniden kullanmaya izin vermemesidir. Proje tanımlarını yeniden kullanabilmek aşağıdaki nedenlerle faydalıdır:

- Şunu kolaylaştırır **bakımı** çünkü değişiklikler tek bir yerde uygulanabilir ve tüm projeler değişiklikleri otomatik olarak alır.
- Tanımlamayı mümkün kılar **kuralları** yeni projelerin uymasını sağlar.
- Projeler daha **tutarlıdır** ve bu nedenle tutarsızlıklardan kaynaklanan hatalı derlemelerin olasılığı önemli ölçüde azalır.
- Mevcut mantığı yeniden kullanabildiğimiz için yeni projeler eklemek kolay bir iş haline gelir.

Tuist'te manifest dosyaları arasında kodu yeniden kullanmak, şu kavram sayesinde mümkündür: **proje tanımı yardımcıları**.

> [!TIP]
> **Tuist'in benzersiz bir özelliği**
>
> Birçok kuruluş Tuist'i seviyor çünkü proje tanımı yardımcılarında, platform ekiplerinin kendi kurallarını kodlamaları ve projelerini tanımlamak için kendi dillerini oluşturmaları için bir platform görüyorlar. Örneğin, YAML tabanlı proje oluşturucuların kendi YAML tabanlı tescilli şablon çözümlerini bulmaları veya kuruluşları kendi araçlarını bunun üzerine inşa etmeye zorlamaları gerekir.


## Proje tanımı yardımcıları {#project-description-helpers}

Proje tanımı yardımcıları, manifest dosyalarının içe aktarabileceği bir modüle, `ProjectDescriptionHelpers` modülüne derlenen Swift dosyalarıdır. Modül, `Tuist/ProjectDescriptionHelpers` dizinindeki tüm dosyalar toplanarak derlenir.

Dosyanın en üstüne bir import ifadesi ekleyerek bunları manifest dosyanıza içe aktarabilirsiniz:

```swift
// Project.swift
import ProjectDescription
import ProjectDescriptionHelpers
```

`ProjectDescriptionHelpers` aşağıdaki manifestlerde kullanılabilir:
- `Project.swift`
- `Package.swift` (yalnızca `#TUIST` derleyici bayrağının arkasında)
- `Workspace.swift`

## Örnek {#example}

Aşağıdaki kod parçacıkları, `Project` modelini genişleterek statik oluşturucular eklediğimizin ve bunları bir `Project.swift` dosyasından nasıl kullandığımızın bir örneğini içermektedir:

::: code-group
```swift [Tuist/Project+Templates.swift]
import ProjectDescription

extension Project {
  public static func featureFramework(name: String, dependencies: [TargetDependency] = []) -> Project {
    return Project(
        name: name,
        targets: [
            .target(
                name: name,
                destinations: .iOS,
                product: .framework,
                bundleId: "dev.tuist.\(name)",
                infoPlist: "\(name).plist",
                sources: ["Sources/\(name)/**"],
                resources: ["Resources/\(name)/**",],
                dependencies: dependencies
            ),
            .target(
                name: "\(name)Tests",
                destinations: .iOS,
                product: .unitTests,
                bundleId: "dev.tuist.\(name)Tests",
                infoPlist: "\(name)Tests.plist",
                sources: ["Sources/\(name)Tests/**"],
                resources: ["Resources/\(name)Tests/**",],
                dependencies: [.target(name: name)]
            )
        ]
    )
  }
}
```

```swift {2} [Project.swift]
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project.featureFramework(name: "MyFeature")
```
<!-- -->
:::

> [!TIP]
> **Kuralları belirlemek için bir araç**
>
> Fonksiyon aracılığıyla hedeflerin adı, paket tanımlayıcısı ve klasör yapısı hakkında nasıl kurallar tanımladığımıza dikkat edin.

