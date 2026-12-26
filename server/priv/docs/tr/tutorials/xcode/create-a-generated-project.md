---
{
  "title": "Oluşturulan bir proje oluşturma",
  "titleTemplate": ":title · Xcode · Eğitimler · Tuist",
  "description": "İlk Tuist tarafından oluşturulan Xcode projenizi nasıl oluşturacağınızı ve buna bağımlılıklar ekleyeceğinizi öğrenin"
}
---
# Oluşturulan bir proje oluşturma {#create-a-generated-project}

Boş bir dizinde veya mevcut bir projenin dizininde `tuist init` komutunu çalıştırın:

::: code-group

```bash [Mise]
mise x tuist@latest -- tuist init
```

```bash [Global Tuist (Homebrew)]
tuist init
```
<!-- -->
:::

Bu komut, <.localized_link href="/guides/features/projects">oluşturulan bir proje oluşturmanız</.localized_link> veya mevcut bir Xcode projesini ya da çalışma alanını entegre etmeniz için gereken adımlarda size rehberlik edecektir. Kurulumunuzu uzak sunucuya bağlamanıza yardımcı olarak <.localized_link href="/guides/features/selective-testing">seçici test</.localized_link> gibi özelliklere erişmenizi sağlar., <.localized_link href="/guides/features/previews">önizlemeler</.localized_link> ve <.localized_link href="/guides/features/package-registries/swift">kayıt defteri</.localized_link>.

> [!NOTE]
> **Mevcut bir projeyi taşıma**
>
> Geliştirici deneyimini iyileştirmek ve <.localized_link href="/guides/features/cache">önbellek</.localized_link> avantajlarından yararlanmak için mevcut bir projeyi oluşturulan projelere taşımak istiyorsanız, <.localized_link href="/guides/features/projects/adoption/migrate/xcode-project">taşıma kılavuzumuza</.localized_link> göz atın..


## Bağımlılıkları ekleme {#add-dependencies}

Projelerin ek işlevsellik sağlamak için üçüncü taraf kütüphanelere bağımlı olması yaygındır. Bunu yapmak ve projenizi düzenlerken en iyi deneyimi yaşamak için aşağıdaki komutu çalıştırın:

```bash
tuist edit
```

Proje dosyalarınızı içeren bir Xcode projesi açılacaktır. `Tuist/Package.swift` dosyasını düzenleyin ve Kingfisher'ı ekleyin:

```swift
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        // Customize the product types for specific package product
        // Default is .staticFramework
        // productTypes: ["Alamofire": .framework,]
        productTypes: [:]
    )
#endif

let package = Package(
    name: "MyApp",
    dependencies: [
        // Add your own dependencies here:
        // .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
        // You can read more about dependencies here: https://tuist.dev/en/docs/guides/features/projects/dependencies
        .package(url: "https://github.com/onevcat/Kingfisher", .upToNextMajor(from: "7.12.0"))
    ]
)
```

Ardından, `Kingfisher`'ı bir bağımlılık olarak bildirmek için projenizdeki uygulama hedefini düzenleyin:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "MyApp",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.MyApp",
            infoPlist: .extendingDefault(
                with: [
                    "UILaunchStoryboardName": "LaunchScreen.storyboard",
                ]
            ),
            buildableFolders: [
                "MyApp/Sources",
                "MyApp/Resources",
            ],
            dependencies: [
                .external(name: "Kingfisher")
            ]
        ),
        .target(
            name: "MyAppTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.MyAppTests",
            infoPlist: .default,
            sources: ["MyApp/Tests/**"],
            resources: [],
            dependencies: [.target(name: "MyApp")]
        ),
    ]
)
```

Ardından, bağımlılıkları çözmek ve çekmek için `tuist install` komutunu kullanarak [Swift Package Manager](https://www.swift.org/documentation/package-manager/).

> [!NOTE]
> **Bağımlılık çözücü olarak SwiftPM**
>
> Tuist'in bağımlılıklar için önerdiği yaklaşım, Swift Package Manager (SPM) yalnızca bağımlılıkları çözmek için kullanır. Tuist daha sonra maksimum yapılandırılabilirlik ve kontrol için bunları Xcode projelerine ve hedeflerine dönüştürür.


## Projeyi görselleştirme {#visualize-the-project}

Aşağıdaki komutu çalıştırarak proje yapısını görselleştirebilirsiniz:

```bash
tuist graph
```

Komut, proje dizininde bir `graph.png` dosyası oluşturacak ve açacaktır:

![Proje grafiği](/images/guides/quick-start/graph.png)

## Bağımlılığı kullanma {#use-the-dependency}

Projeyi Xcode'da açmak için `tuist generate` komutunu çalıştırın ve `ContentView.swift` dosyasında aşağıdaki değişiklikleri yapın:

```swift
import SwiftUI
import Kingfisher

public struct ContentView: View {
    public init() {}

    public var body: some View {
        KFImage(URL(string: "https://tuist.dev/images/tuist_logo_32x32@2x.png")!)
    }
}


struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
```

Uygulamayı Xcode'dan çalıştırın ve URL'den yüklenen görseli görmelisiniz.
