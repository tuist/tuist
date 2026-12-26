---
{
  "title": "Swift Paketini Taşı",
  "titleTemplate": ":title · Taşıma · Benimseme · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Swift Package Manager proje yönetiminden Tuist'e geçiş yapın."
}
---
# Swift Paketini Taşı {#migrate-a-swift-package}

Swift Package Manager, Swift kodları için bir bağımlılık yöneticisi olarak ortaya çıktı ve istemeden de olsa projeleri yönetme ve Objective-C gibi diğer programlama dillerini destekleme sorununu çözmeye başladı. Araç farklı bir amaç göz önünde bulundurularak tasarlandığından, Tuist'in sağladığı esneklik, performans ve güçten yoksun olduğu için büyük ölçekli projeleri yönetmek için kullanılması zorlayıcı olabilir. Bu durum, Swift Package Manager ile yerel Xcode projelerinin performansını karşılaştıran aşağıdaki tabloyu içeren [Bumble'da iOS Ölçekleme](https://medium.com/bumble-tech/scaling-ios-at-bumble-239e0fa009f2) makalesinde iyi bir şekilde özetlenmiştir:

<img style="max-width: 400px;" alt="A table that compares the regression in performance when using SPM over native Xcode projects" src="/images/guides/start/migrate/performance-table.webp">

Swift Package Manager'ın benzer bir proje yönetimi rolü üstlenebileceğini düşünerek Tuist'in gerekliliğini sorgulayan geliştiriciler ve organizasyonlarla sık sık karşılaşıyoruz. Bazıları taşımaya girişiyor ve daha sonra geliştirici deneyimlerinin önemli ölçüde kötüleştiğini fark ediyor. Örneğin, bir dosyanın yeniden adlandırılması yeniden indeksleme için 15 saniyeye kadar sürebilir. 15 saniye!

**Apple'ın Swift Package Manager'ı büyük ölçekli projeler için tasarlanmış bir proje yöneticisi haline getirip getirmeyeceği belirsiz.** Ancak, bunun gerçekleştiğine dair herhangi bir işaret görmüyoruz. Aslında, tam tersini görüyoruz. Örtük yapılandırmalar aracılığıyla kolaylık sağlamak gibi Xcode'dan ilham alan kararlar alıyorlar ve bu da <.localized_link href="/guides/features/projects/cost-of-convenience">bildiğiniz üzere,</.localized_link> büyük ölçekte karmaşıklıkların kaynağıdır. Apple'ın ilk ilkelerine dönmesi ve bir bağımlılık yöneticisi olarak mantıklı olan ancak bir proje yöneticisi olarak mantıklı olmayan bazı kararları, örneğin projeleri tanımlamak için bir arayüz olarak derlenmiş bir dilin kullanımını yeniden gözden geçirmesi gerektiğine inanıyoruz.

> [!TIP]
> **Yalnızca bir bağımlılık yöneticisi olarak SwiftPM**
>
> Tuist, Swift Package Manager'ı bir bağımlılık yöneticisi olarak ele alır ve bu konuda oldukça başarılıdır. Bağımlılıkları çözümlemek ve derlemek için kullanırız. Projeleri tanımlamak için kullanmayız çünkü bunun için tasarlanmamıştır. Yan yana bir karşılaştırma için [Swift Package Manager ve Tuist](https://tuist.dev/compare/swift-package-manager).


## Swift Package Manager'dan Tuist'e Geçiş {#migrating-from-swift-package-manager-to-tuist}

Swift Package Manager ile Tuist arasındaki benzerlikler geçiş sürecini basit hale getirir. Temel fark, projelerinizi `Package.swift` yerine Tuist'in DSL'ini kullanarak tanımlayacak olmanızdır..

İlk olarak, `Package.swift` dosyanızın yanına bir `Project.swift` dosyası oluşturun. `Project.swift` dosyası projenizin tanımını içerecektir. İşte tek bir hedef içeren bir projeyi tanımlayan bir `Project.swift` dosyası örneği:

```swift
import ProjectDescription

let project = Project(
    name: "App",
    targets: [
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.App",
            sources: ["Sources/**/*.swift"]*
        ),
    ]
)
```

Dikkat edilmesi gereken bazı noktalar:

- **ProjectDescription**: `PackageDescription` kullanmak yerine `ProjectDescription` kullanacaksınız..
- **Proje:** Bir `package` örneğini dışa aktarmak yerine bir `project` örneğini dışa aktaracaksınız.
- **Xcode dili:** Projenizi tanımlamak için kullandığınız temel öğeler Xcode'un dilini taklit eder, bu nedenle şemalar, hedefler ve derleme aşamaları gibi öğelerle karşılaşırsınız.

Ardından aşağıdaki içeriğe sahip bir `Tuist.swift` dosyası oluşturun:

```swift
import ProjectDescription

let tuist = Tuist()
```

`Tuist.swift` dosyası projenizin yapılandırmasını içerir ve yolu, projenizin kök dizinini belirlemek için bir referans noktası görevi görür. Tuist projelerinin yapısı hakkında daha fazla bilgi edinmek için <.localized_link href="/guides/features/projects/directory-structure">dizin yapısı</.localized_link> belgesini inceleyebilirsiniz.

## Projeyi düzenleme {#editing-the-project}

Kullanarak <.localized_link href="/guides/features/projects/editing">`tuist edit`</.localized_link> Xcode'da projeyi düzenleyebilirsiniz. Komut, açıp üzerinde çalışmaya başlayabileceğiniz bir Xcode projesi oluşturacaktır.

```bash
tuist edit
```

Projenin boyutuna bağlı olarak, tek seferde veya aşamalı olarak kullanmayı düşünebilirsiniz. DSL ve iş akışıyla tanışmak için küçük bir projeden başlamanızı öneririz. Tavsiyemiz her zaman en çok bağımlılık duyulan hedeften başlamak ve en üst düzey hedefe kadar ilerlemektir.
