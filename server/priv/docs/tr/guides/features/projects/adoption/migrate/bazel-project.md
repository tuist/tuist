---
{
  "title": "Bazel projesini taşıma",
  "titleTemplate": ":title · Taşıma · Benimseme · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Projelerinizi Bazel'den Tuist'e nasıl taşıyacağınızı öğrenin."
}
---
# Bazel projesini taşıma {#migrate-a-bazel-project}

[Bazel](https://bazel.build) 2015 yılında Google tarafından açık kaynak hale getirilen bir derleme sistemidir. Herhangi bir boyuttaki yazılımı hızlı ve güvenilir bir şekilde derlemenize ve test etmenize olanak tanıyan güçlü bir araçtır. Spotify gibi bazı büyük kuruluşlar [Spotify](https://engineering.atspotify.com/2023/10/switching-build-systems-seamlessly/), [Tinder](https://medium.com/tinder/bazel-hermetic-toolchain-and-tooling-migration-c244dc0d3ae), veya [Lyft](https://semaphoreci.com/blog/keith-smiley-bazel) bunu kullanıyor; ancak, bu sistemi kuruma kazandırmak ve sürdürmek için başlangıçta (yani teknolojiyi öğrenmek) ve devamında (yani Xcode güncellemelerine ayak uydurmak) yatırım yapılması gerekiyor. Bu durum, bunu kurum genelini ilgilendiren bir konu olarak ele alan bazı kuruluşlar için işe yarasa da, ürün geliştirmeye odaklanmak isteyen diğerleri için en iyi seçim olmayabilir. Örneğin, iOS platform ekibinin Bazel'i getirdiği ve bu çabaya öncülük eden mühendisler şirketten ayrıldıktan sonra Bazel'den vazgeçmek zorunda kalan kuruluşlar gördük. Apple'ın Xcode ile derleme sistemi arasındaki güçlü bağ konusundaki tutumu, Bazel projelerini uzun vadede sürdürmeyi zorlaştıran bir diğer faktördür.

> [!TIP]
> **Tuist'i farklı kılan şey inceliğidir**
>
> Xcode ve Xcode projeleriyle savaşmak yerine Tuist, onları benimser. Aynı kavramlar (örneğin hedefler, şemalar, derleme ayarları), tanıdık bir dil (yani Swift) ve projeleri sürdürmeyi ve ölçeklendirmeyi yalnızca iOS platform ekibinin değil, herkesin işi haline getiren basit ve keyifli bir deneyim sunar.


## Kurallar {#rules}

Bazel, yazılımın nasıl derleneceğini ve test edileceğini tanımlamak için kuralları kullanır. Kurallar [Starlark](https://github.com/bazelbuild/starlark)adlı Python benzeri bir dilde yazılır. Tuist, yapılandırma dili olarak Swift kullanır ve bu da geliştiricilere Xcode'un otomatik tamamlama, tür denetimi ve doğrulama özelliklerini kullanma kolaylığı sağlar. Örneğin, aşağıdaki kural Bazel'de bir Swift kütüphanesinin nasıl derleneceğini açıklar:

::: code-group
```txt [BUILD (Bazel)]
swift_library(
    name = "MyLibrary.library",
    srcs = glob(["**/*.swift"]),
    module_name = "MyLibrary"
)
```

```swift [Project.swift (Tuist)]
let project = Project(
    // ...
    targets: [
        .target(
            name: "MyLibrary",
            destinations: .iOS,
            product: .staticLibrary,
            bundleId: "dev.tuist.MyLibrary",
            sources: ["**/*.swift"]
        )
    ]
)
```
<!-- -->
:::

İşte Bazel ve Tuist'te birim testlerinin nasıl tanımlanacağını karşılaştıran başka bir örnek:

::: code-group
```txt [BUILD (Bazel)]
ios_unit_test(
    name = "MyLibraryTests",
    bundle_id = "dev.tuist.MyLibraryTests",
    minimum_os_version = "16.0",
    test_host = "//MyApp:MyLibrary",
    deps = [":MyLibraryTests.library"],
)

```
```swift [Project.swift (Tuist)]
let project = Project(
    // ...
    targets: [
        .target(
            name: "MyLibraryTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.MyLibraryTests",
            sources: "Tests/MyLibraryTests/**",
            dependencies: [
                .target(name: "MyLibrary"),
            ]
        )
    ]
)
```
<!-- -->
:::


## Swift Package Manager bağımlılıkları {#swift-package-manager-dependencies}

Bazel'de, bağımlılıklar olarak Swift Paketlerini kullanmak için [`rules_swift_package_manager`](https://github.com/cgrindel/rules_swift_package_manager) [Gazelle](https://github.com/bazelbuild/bazel-gazelle/blob/master/extend.md) eklentisini kullanabilirsiniz. Eklenti, bağımlılıklar için tek gerçek kaynağı olarak bir `Package.swift` dosyası gerektirir. Tuist'in arayüzü bu anlamda Bazel'inkine benzer. Paketin bağımlılıklarını çözümlemek ve çekmek için `tuist install` komutunu kullanabilirsiniz. Çözümleme tamamlandıktan sonra, `tuist generate` komutuyla projeyi oluşturabilirsiniz.

```bash
tuist install # Fetch dependencies defined in Tuist/Package.swift
tuist generate # Generate an Xcode project
```

## Proje oluşturma {#project-generation}

Topluluk, bir dizi kural sunar, [rules_xcodeproj](https://github.com/MobileNativeFoundation/rules_xcodeproj), Bazel'de tanımlanan projelerden Xcode projeleri oluşturmak için. `BUILD` dosyanıza bazı yapılandırmalar eklemeniz gereken Bazel'in aksine, Tuist hiçbir yapılandırma gerektirmez. Projenizin kök dizininde `tuist generate` komutunu çalıştırabilirsiniz ve Tuist sizin için bir Xcode projesi oluşturur.
