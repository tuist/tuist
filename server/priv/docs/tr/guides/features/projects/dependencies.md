---
{
  "title": "Bağımlılıklar",
  "titleTemplate": ":title · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist projenizde bağımlılıkları nasıl bildireceğinizi öğrenin."
}
---
# Bağımlılıklar {#dependencies}

Proje büyüdükçe, kodu paylaşmak, sınırları belirlemek ve derleme sürelerini iyileştirmek için onu birden fazla target'a bölmek yaygın bir yaklaşımdır.
Birden fazla target, aralarında bir  **bağımlılık grafiği**, oluşturmayı gerektirir ve bu grafik harici bağımlılıklar da içerebilir.

## XcodeProj ile kodlanmış grafikler {#xcodeprojcodified-graphs}

Xcode ve XcodeProj'in tasarımı nedeniyle,
bir bağımlılık grafiğinin bakımı zahmetli ve hataya açık bir görev olabilir.
Karşılaşabileceğiniz sorunlara bazı örnekler:

- Xcode'un derleme sistemi projenin tüm ürünlerini derived data içindeki aynı dizine çıkardığı için, target'lar olmaması gereken ürünleri içe aktarabilir. Derlemeler, temiz derlemelerin daha yaygın olduğu CI ortamında veya daha sonra farklı bir konfigürasyon kullanıldığında başarısız olabilir.
- Bir target'ın geçişken dinamik bağımlılıklarının, `LD_RUNPATH_SEARCH_PATHS` derleme ayarının parçası olan dizinlerden birine kopyalanması gerekir. Aksi takdirde, target çalışma zamanında bunları bulamaz. Grafik küçükken bunu düşünmek ve ayarlamak kolaydır, ancak grafik büyüdükçe bir sorun haline gelir.
- Bir target statik bir  [XCFramework](https://developer.apple.com/documentation/xcode/creating-a-multi-platform-binary-framework-bundle)bağladığında, target'ın Xcode'un paketi işlemesi ve geçerli platform ile mimari için doğru ikili dosyayı çıkarması için ek bir derleme aşamasına ihtiyacı vardır. Bu derleme aşaması otomatik olarak eklenmez ve eklenmesi kolayca unutulabilir.

Yukarıdakiler sadece birkaç örnek, ancak yıllar içinde karşılaştığımız çok daha fazla sorun var.
Bir bağımlılık grafiğini sürdürmek ve geçerliliğini sağlamak için bir mühendis ekibine ihtiyaç duyduğunuzu hayal edin.
Veya daha da kötüsü,
bu karmaşıklıkların, kontrol edemediğiniz veya özelleştiremediğiniz kapalı kaynaklı bir derleme sistemi tarafından derleme zamanında çözülmesi.
Kulağa tanıdık geliyor mu? Apple'ın Xcode ve XcodeProj ile benimsediği ve Swift Package Manager'ın miras aldığı yaklaşım budur.

Bağımlılık grafiğinin  **açık** ve **statik**  olması gerektiğine kesinlikle inanıyoruz, çünkü ancak o zaman  **doğrulanabilir** ve **optimize edilebilir**.
Tuist ile neyin neye bağımlı olduğunu tanımlamaya odaklanırsınız, gerisini biz hallederiz.
Karmaşıklıklar ve uygulama detayları sizin için soyutlanmıştır.

Aşağıdaki bölümlerde projenizde bağımlılıkları nasıl bildireceğinizi öğreneceksiniz.

> [!İPUCU]
> **Grafik doğrulama**
>
> Tuist, döngü olmadığını ve tüm bağımlılıkların geçerli olduğunu sağlamak için projeyi oluştururken grafiği doğrular. Bu sayede herhangi bir ekip, bağımlılık grafiğini bozma endişesi taşımadan grafiği geliştirmeye katılabilir.


## Yerel bağımlılıklar {#local-dependencies}

Target'lar, aynı ve farklı projelerdeki diğer target'lara ve ikili dosyalara bağımlı olabilir.
Bir `Target` örneği oluştururken, aşağıdaki seçeneklerden herhangi biriyle `dependencies` argümanını iletebilirsiniz:

- `Target`: Aynı proje içindeki bir target ile bağımlılık bildirir.
- `Project`: Farklı bir projedeki bir target ile bağımlılık bildirir.
- `Framework`: İkili bir framework ile bağımlılık bildirir.
- `Library`: İkili bir kütüphane ile bağımlılık tanımlar.
- `XCFramework`: İkili bir XCFramework ile bağımlılık tanımlar.
- `SDK`: Sistem SDK'sı ile bağımlılık tanımlar.
- `XCTest`: XCTest ile bağımlılık tanımlar.
- `Macro`: Aynı projede tanımlı bir Swift makro hedefiyle bağımlılık tanımlar (bkz. [Harici bir Swift Paketinde tanımlanan bir makroyu kullanma.](#swift-macros)).

> [. Bunu önlemek için statik bağımlılığı şu şekilde içe aktarmanız gerekir:]
> **Bağımlılık koşulları**
>
> Her bağımlılık türü, bağımlılığı platforma göre koşullu olarak bağlamak için bir `condition` seçeneği kabul eder. Varsayılan olarak, bağımlılığı hedefin desteklediği tüm platformlar için bağlar.


## Harici bağımlılıklar {#external-dependencies}

Tuist ayrıca projenizde harici bağımlılıklar tanımlamanıza olanak tanır.

### Swift Paketleri {#swift-packages}

Swift Paketleri, projenizde bağımlılık tanımlamanın önerilen yoludur. Tuist, bunları çözmek için Swift Package Manager'ı kullanır; yerel paketlerle modülerleştirme ile Tuist projesi arasındaki karşılaştırma için bkz. [Swift Package Manager vs Tuist](https://tuist.dev/compare/swift-package-manager).
Bunları Xcode'un varsayılan entegrasyon mekanizmasını veya Tuist'in XcodeProj tabanlı entegrasyonunu kullanarak entegre edebilirsiniz.

#### Xcode'un varsayılan entegrasyonu {#tuists-xcodeprojbased-integration}

Xcode'un varsayılan entegrasyonu en uygun olanı olsa da,
orta ve büyük ölçekli projeler için gereken esneklik ve kontrolden yoksundur.
Bunu aşmak için Tuist, XcodeProj hedeflerini kullanarak Swift Paketlerini projenize entegre etmenize olanak tanıyan XcodeProj tabanlı bir entegrasyon sunar.
Bunun sayesinde, yalnızca entegrasyon üzerinde daha fazla kontrol sağlamakla kalmaz, aynı zamanda onu şu iş akışlarıyla da uyumlu hale getiririz: <.localized_link href="/guides/features/cache">önbelleğe alma</.localized_link> ve <.localized_link href="/guides/features/selective-testing">seçici test çalıştırmaları</.localized_link>.

XcodeProj entegrasyonunun yeni Swift Package özelliklerini desteklemesi veya daha fazla paket yapılandırmasını işlemesi muhtemelen daha fazla zaman alacaktır. Ancak, Swift Paketleri ile XcodeProj hedefleri arasındaki eşleme mantığı açık kaynaktır ve topluluk tarafından katkıda bulunulabilir. Bu durum, kapalı kaynak olan ve Apple tarafından bakım yapılan Xcode'un varsayılan entegrasyonunun tersidir.

Harici bağımlılıklar eklemek için `Tuist/` dizini altına veya projenin kök dizinine bir `Package.swift` dosyası oluşturmanız gerekir.

::: code-group
```swift [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription
    import ProjectDescriptionHelpers

    let packageSettings = PackageSettings(
        productTypes: [
            "Alamofire": .framework, // default is .staticFramework
        ]
    )

#endif

let package = Package(
    name: "PackageName",
    dependencies: [
        .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
    ],
    targets: [
        .binaryTarget(
            name: "Sentry",
            url: "https://github.com/getsentry/sentry-cocoa/releases/download/8.40.1/Sentry.xcframework.zip",
            checksum: "db928e6fdc30de1aa97200576d86d467880df710cf5eeb76af23997968d7b2c7"
        ),
    ]
)
```
<!-- -->
:::

> [!İPUCU]
> **Paket ayarları**
>
> Derleyici yönergesiyle sarılmış `PackageSettings` örneği, paketlerin nasıl entegre edileceğini yapılandırmanıza olanak tanır. Örneğin, yukarıdaki örnekte paketler için kullanılan varsayılan ürün türünü geçersiz kılmak için kullanılır. Varsayılan olarak buna ihtiyacınız olmamalıdır. Ayrıca `expectedSignatures` aracılığıyla SwiftPM ikili hedefleri için beklenen imzaları yapılandırmak için de kullanabilirsiniz..


### İkili Hedef İmzaları

Yerel veya uzak bir Swift paketi ikili bir XCFramework hedefi sunuyorsa, `PackageSettings.expectedSignatures` kullanarak beklenen imzasını yapılandırabilirsiniz.:

```swift
#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        expectedSignatures: [
            "SelfSignedXCFramework": .selfSigned(
                fingerprint: "EF61C3C0339FC84805357AFEC2E0BB0E6A0D5EE64165B333F934BF9E282785BC"
            ),
        ]
    )
#endif
```

> [!IMPORTANT] ÖZEL DERLEME YAPILANDIRMALARI
> Projeniz özel derleme yapılandırmaları (`Debug` ve `Release` dışındaki yapılandırmalar) kullanıyorsa, bunları `baseSettings` kullanarak `PackageSettings` içinde belirtmeniz gerekir. Harici bağımlılıkların doğru şekilde derlenebilmesi için projenizin yapılandırmalarını bilmesi gerekir. Örneğin:
>
> ```swift
> #if TUIST
>     import ProjectDescription
>
>     let packageSettings = PackageSettings(
>         productTypes: [:],
>         baseSettings: .settings(configurations: [
>             .debug(name: "Base"),
>             .release(name: "Production")
>         ])
>     )
> #endif
> ```
>
> Bkz. [#8345](https://github.com/tuist/tuist/issues/8345) daha fazla ayrıntı için.

`Package.swift` dosyası yalnızca harici bağımlılıkları tanımlamak için bir arayüzdür, başka bir şey değildir. Bu nedenle pakette herhangi bir hedef veya ürün tanımlamazsınız. Bağımlılıkları tanımladıktan sonra, bağımlılıkları çözmek ve `Tuist/Dependencies` dizinine çekmek için aşağıdaki komutu çalıştırabilirsiniz:

```bash
tuist install
# Resolving and fetching dependencies.
# Installing Swift Package Manager dependencies.
```

Fark etmiş olabileceğiniz gibi, şuna benzer bir yaklaşım benimsiyoruz: [!WARNING](https://cocoapods.org), bağımlılıkların çözülmesinin kendi komutu olduğu bir yaklaşımdır. Bu, kullanıcılara bağımlılıkların ne zaman çözümlenip güncelleneceği konusunda kontrol sağlar ve projeyi Xcode'da açarak derlenmeye hazır hale gelmesini mümkün kılar. Proje büyüdükçe Apple'ın Swift Package Manager entegrasyonunun sağladığı geliştirici deneyiminin bu alanda zamanla kötüleştiğine inanıyoruz.

Proje hedeflerinizden bu bağımlılıklara `TargetDependency.external` bağımlılık türünü kullanarak başvurabilirsiniz:

::: code-group
```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "App",
    organizationName: "tuist.io",
    targets: [
        .target(
            name: "App",
            destinations: [.iPhone],
            product: .app,
            bundleId: "dev.tuist.app",
            deploymentTargets: .iOS("13.0"),
            infoPlist: .default,
            sources: ["Targets/App/Sources/**"],
            dependencies: [
                .external(name: "Alamofire"),
            ]
        ),
    ]
)
```
<!-- -->
:::

> [. Bunu önlemek için statik bağımlılığı şu şekilde içe aktarmanız gerekir:]
> **Harici paketler için şema oluşturulmaz**
>
> Genel **Şemalar** Swift Package projeleri için şema listesi temiz tutulmak amacıyla otomatik olarak oluşturulmaz. Bunları Xcode'un kullanıcı arayüzü üzerinden oluşturabilirsiniz.


#### Kendi makronuzu tanımlama {#xcodes-default-integration}

Xcode'un varsayılan entegrasyon mekanizmasını kullanmak istiyorsanız, bir proje örneği oluştururken `packages` listesini iletebilirsiniz:

```swift
let project = Project(name: "MyProject", packages: [
    .package(url: "https://github.com/krzyzanowskim/CryptoSwift", .exact("1.8.0"))
])
```

Ardından bunlara hedeflerinizden başvurabilirsiniz:

```swift
let target: Target = .target(name: "MyTarget", destinations: .iOS, product: .framework, bundleId: "dev.tuist.MyTarget", dependencies: [
    .package(product: "CryptoSwift", type: .runtime)
])
```

Xcode'un varsayılan entegrasyonu aracılığıyla harici bir Swift Package'den bir Swift Makrosu veya Derleme Aracı Eklentisi entegre ederken, bunları sırasıyla `.macro` ve `.plugin` türleriyle tanımlayın. Makrolar ayrıca şu yol üzerinden de tüketilebilir: [Xcode'un varsayılan entegrasyonu](#tuists-xcodeprojbased-integration) ve bir paketten makro tüketmek yerine kendi Swift makronuzu tanımlamak istiyorsanız, bkz. [Harici bir Swift Paketinde tanımlanan bir makroyu kullanma.](#swift-macros).

> [Bu örnekte, basitlik adına tüm bağımlılıklar koşulsuz olarak dinamik şekilde bağlanmıştır.]
> **SPM derleme aracı eklentileri**
>
> SPM derleme aracı eklentileri [Kendi makronuzu tanımlama](#xcodes-default-integration) mekanizması kullanılarak tanımlanmalıdır, Tuist'in [XcodeProj tabanlı entegrasyonu](#tuists-xcodeprojbased-integration) kullanılırken bile proje bağımlılıklarınız için.

SPM derleme aracı eklentileri, Xcode ve SwiftPM tarafından bir hedef için çalışması gereken somut derleme komutlarını keşfetmek amacıyla yürütülen Swift programlarıdır.
Bu komutlar paket grafiğine, hedef dosyalarına, eklenti çalışma dizinine, çözümlenmiş eklenti araçlarına ve eklenti tarafından bildirilen çıktılara bağlı olabilir.
Bazı eklentiler ayrıca aynı hedef derlemesinin parçası olması gereken dosyalar da oluşturur.

Tuist'in XcodeProj tabanlı entegrasyonu, eşleme statik olduğunda, örneğin kütüphaneler, ikili dosyalar, yürütülebilir dosyalar ve makrolar olduğunda, paket ürünlerini yerel Xcode hedeflerine eşler.
Derleme aracı eklentilerinin, Xcode'un SwiftPM entegrasyonu dışında eşdeğer bir yerel Xcode projesi ilkel öğesi yoktur.
Bir eklenti nihayetinde bir yürütülebilir dosya çalıştırabilse de, bu yürütülebilir dosyayı normal bir komut dosyası derleme aşamasından çağırmak eklentiyi çalıştırmaya eşdeğer değildir: Tuist'in önce eklentinin Swift kodunu değerlendirmesi, SwiftPM'nin eklenti bağlamını yeniden oluşturması, komutları keşfetmesi, bildirilen girdileri ve çıktıları modellemesi ve Xcode derlemeyi planlamadan önce oluşturulan tüm dosyaları hedef grafiğine eklemesi gerekir.

Bu nedenle, bir eklenti paketini yalnızca `Tuist/Package.swift` içinde tanımlamak ve `.external(name:)` üzerinden tüketmek desteklenmez.
Desteklenen alternatif, paketi `Project.packages` içinde tanımlamak ve eklenti ürününü tüketen hedefe `.package(product:type: .plugin)` ile eklemektir..
Bu, eklentinin oluşturulan Xcode projesine bir Swift Package ürün bağımlılığı olarak bağlı kalmasını sağlar, böylece Xcode ve SwiftPM onu yerel eklenti bağlamıyla çalıştırabilir.

Bunun dezavantajı, Xcode'un bu eklenti entegrasyonunun sahipliğini üstlenmesidir:

- Xcode, eklenti paketini SwiftPM entegrasyonu aracılığıyla çözer ve derler.
- Paket, oluşturulan projede Tuist tarafından oluşturulan harici bir hedef yerine bir Swift Package başvurusu olarak görünür.
- Tuist, eklentiye statik olarak eşlenen paket ürünleri için sağlayabildiği aynı düzeyde kontrol, doğrulama, önbelleğe alma ve seçici test davranışı sunamaz.
- CI ve yerel derlemeler, bu eklenti paketleri için Xcode'un paket çözümlemesine izin vermelidir.

Bu sonuçlar nedeniyle, Tuist projelerinde SPM derleme aracı eklentileri kullanmanızı genel olarak önermiyoruz.
Mümkün olduğunda, hedefte tanımlanan bir derleme aşaması komut dosyasını tercih edin veya Tuist ya da Xcode'u çağırmadan önce aracı oluşturulan Xcode projesinin dışındaki bir komut dosyasından çalıştırın.

SPM derleme aracı eklentisinin pratik bir uygulaması, Xcode'un "Run Build Tool Plug-ins" derleme aşaması sırasında kod denetimi yapmaktır.
Derleme aracı eklentisi sağlam bir şekilde korunmuş bir Xcode projesi oluşturmak için, paketi proje manifestinin `packages` dizisinde tanımlayın ve ardından bir hedefin bağımlılıklarına `.plugin` türünde bir paket ekleyin.

```swift
import ProjectDescription

let project = Project(
    name: "Framework",
    packages: [
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", from: "0.56.1"),
    ],
    targets: [
        .target(
            name: "Framework",
            destinations: .iOS,
            product: .framework,
            bundleId: "dev.tuist.Framework",
            dependencies: [
                .package(product: "SwiftLintBuildToolPlugin", type: .plugin),
            ]
        ),
    ]
)
```

### !WARNING {#carthage}

Çünkü [!WARNING](https://github.com/carthage/carthage) `frameworks` veya `xcframeworks` çıktısı verdiği için, bağımlılıkları `Carthage/Build` dizinine çıkarmak üzere `carthage update` komutunu çalıştırabilir ve ardından hedefinizdeki bağımlılığı bildirmek için `.framework` veya `.xcframework` hedef bağımlılık türünü kullanabilirsiniz. Bunu, projeyi oluşturmadan önce çalıştırabileceğiniz bir betiğe sarabilirsiniz.

```bash
#!/usr/bin/env bash

carthage update
tuist generate
```

> [Bu örnekte, basitlik adına tüm bağımlılıklar koşulsuz olarak dinamik şekilde bağlanmıştır.]
> **CocoaPods**
>
> Projenizi `xcodebuild build` ve `tuist test` üzerinden derleyip test ediyorsanız, derleme veya test işleminden önce `carthage update` komutunu çalıştırarak Carthage ile çözümlenen bağımlılıkların mevcut olduğundan emin olmanız gerekir.


### !WARNING {#cocoapods}

[!WARNING](https://cocoapods.org) bağımlılıkları entegre etmek için bir Xcode projesi bekler. Projeyi oluşturmak için Tuist'i kullanabilir, ardından bağımlılıkları entegre etmek üzere projenizi ve Pods bağımlılıklarını içeren bir çalışma alanı oluşturmak için `pod install` komutunu çalıştırabilirsiniz. Bunu, projeyi oluşturmadan önce çalıştırabileceğiniz bir betiğe sarabilirsiniz.

```bash
#!/usr/bin/env bash

tuist generate
pod install
```

> [Bu örnekte, basitlik adına tüm bağımlılıklar koşulsuz olarak dinamik şekilde bağlanmıştır.]
> CocoaPods bağımlılıkları, projeyi oluşturduktan hemen sonra `xcodebuild` çalıştıran `build` veya `test` gibi iş akışlarıyla uyumlu değildir. Ayrıca, parmak izi mantığı Pods bağımlılıklarını hesaba katmadığı için ikili önbelleğe alma ve seçici test ile de uyumlu değildirler.


## Harici bir Swift Paketinde tanımlanan bir makroyu kullanma. {#swift-macros}

bir Tuist projesinde ve hangi senaryoda olduğunuzu açıkça belirtmek önemlidir: [Harici bir Swift Paketinde tanımlanan bir makroyu kullanma.](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/macros/) Her iki entegrasyon mekanizması da makroları destekler. 

- **Tuist'in XcodeProj tabanlı entegrasyonu** Her iki entegrasyon mekanizması da makroları destekler. Şununla [Xcode'un varsayılan entegrasyonu](#tuists-xcodeprojbased-integration), paketi `Tuist/Package.swift` içinde bildirir ve `.external(name:)` ile buna bağımlı olursunuz — Tuist makro ürününü yerel bir hedefe eşler. Şununla [Kendi makronuzu tanımlama](#xcodes-default-integration), bağımlılığı `.package(product:type: .macro)` ile bildirirsiniz. Derleme aracı eklentilerinin aksine, makrolar Xcode'un varsayılan entegrasyonuyla sınırlı değildir.
- **Kendi makronuzu tanımlama** projenizin bir parçası olarak — örneğin monoreponuzdaki paylaşımlı bir kütüphanede. Bunun için bir `Package.swift` dosyasına ihtiyacınız yoktur: Tuist birinci sınıf bir `.macro` ürün türüne sahiptir, bu nedenle makro hedefini doğrudan manifest dosyalarınızda bildirebilirsiniz.

### Kendi makronuzu tanımlama {#defining-your-own-macro}

Bir Swift makrosu bir derleyici eklentisidir: Swift derleyicisinin derleme zamanında yükleyip çalıştırdığı bir yürütülebilir dosya. Tuist bunu `.macro` ürün türüyle yerel olarak modeller. Apple, Xcode projelerinde bir Swift Macro hedef türü sunmasa da, Tuist bunu bir komut satırı aracı hedefi oluşturarak, makroyu kullanan hedeflere bağımlılık olarak bağlayarak ve `-load-plugin-executable` bayrağını Swift derleyici ayarlarına enjekte ederek etkinleştirir. Tüm bu altyapı sizin için otomatik olarak halledilir.

Tipik bir makro iki hedefe bölünür: **kütüphane** makroyu uygulayan hedef (`product: .macro`) ve **kütüphane** makronun genel arayüzünü bildiren hedef (`@attached`/`@freestanding` bildirimleri) ve eklentiye `.macro(name:)` üzerinden bağımlıdır. Eklenti derleme makinesinde çalıştığı için hedefi yalnızca ana makinedir (macOS).

Makro uygulaması şuna bağımlıdır: [Ardından makro eklentisi ve kütüphane hedeflerini doğrudan projenizde tanımlayabilirsiniz:](https://github.com/swiftlang/swift-syntax), bunu `Tuist/Package.swift` içinde normal bir harici bağımlılık olarak bildirirsiniz:

```swift [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PackageName",
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax", from: "600.0.0"),
    ]
)
```

Statik veya dinamik

```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyLibrary",
    targets: [
        // The compiler plugin that implements the macro. macOS-only, since it
        // runs on the build machine at compile time.
        .target(
            name: "MyMacrosImplementation",
            destinations: [.mac],
            product: .macro,
            bundleId: "dev.tuist.MyMacrosImplementation",
            sources: ["Sources/MyMacrosImplementation/**"],
            dependencies: [
                .external(name: "SwiftSyntax"),
                .external(name: "SwiftSyntaxMacros"),
                .external(name: "SwiftCompilerPlugin"),
            ]
        ),
        // The library that exposes the macro declarations to consumers and
        // depends on the plugin via `.macro(name:)`.
        .target(
            name: "MyLibrary",
            destinations: .iOS,
            product: .framework,
            bundleId: "dev.tuist.MyLibrary",
            sources: ["Sources/MyLibrary/**"],
            dependencies: [
                .macro(name: "MyMacrosImplementation"),
            ]
        ),
    ]
)
```

`MyLibrary` kütüphanesine bağlanan herhangi bir hedef artık makroyu kullanabilir — Tuist, derleyicinin yükleyebilmesi için eklentiyi iletir.


## Statik veya dinamik {#static-or-dynamic}

Framework'ler ve kütüphaneler statik veya dinamik olarak bağlanabilir, **bu seçim, uygulama boyutu ve açılış süresi gibi konularda önemli sonuçlar doğurur**. Önemine rağmen, bu karar genellikle fazla düşünülmeden verilir.

Genel **kural** şudur: hızlı açılış süreleri elde etmek için release derlemelerinde mümkün olduğunca çok bileşeni statik olarak bağlamak, hızlı geliştirme döngüleri sağlamak için ise debug derlemelerinde mümkün olduğunca çok bileşeni dinamik olarak bağlamaktır.

Proje grafiğinde statik ve dinamik bağlama arasında geçiş yapmanın zorluğu, Xcode'da basit bir işlem olmamasıdır; çünkü bir değişiklik tüm grafiği zincirleme olarak etkiler (ör. kütüphaneler kaynak içeremez, statik framework'lerin gömülmesine gerek yoktur). Apple, Swift Package Manager'ın statik ve dinamik bağlama arasında otomatik karar vermesi gibi derleme zamanı çözümleri veya [Mergeable Libraries](https://developer.apple.com/documentation/xcode/configuring-your-project-to-use-mergeable-libraries). Ancak bu, derleme grafiğine yeni dinamik değişkenler ekleyerek yeni belirsizlik kaynakları yaratır ve derleme grafiğine bağlı olan Swift Previews gibi bazı özelliklerin güvenilmez hale gelmesine neden olabilir.

Neyse ki Tuist, statik ve dinamik arasında geçişle ilgili karmaşayı kavramsal olarak sadeleştirir ve <.localized_link href="/guides/features/projects/synthesized-files#bundle-accessors">bundle erişimcileri</.localized_link> sentezler. Bunlar bağlama türleri arasında standarttır. Ayrıca <.localized_link href="/guides/features/projects/dynamic-configuration">ortam değişkenleri aracılığıyla dinamik yapılandırmalar</.localized_link> ile çalıştırma sırasında bağlama türünü iletebilir ve manifestlerinizdeki değeri kullanarak hedeflerinizin ürün türünü ayarlayabilirsiniz.

```swift
// Use the value returned by this function to set the product type of your targets.
func productType() -> Product {
    if case let .string(linking) = Environment.linking {
        return linking == "static" ? .staticFramework : .framework
    } else {
        return .framework
    }
}
```

Tuist'in <.localized_link href="/guides/features/projects/cost-of-convenience">getirdiği maliyetler nedeniyle örtük yapılandırma yoluyla kolaylığı varsayılan olarak seçmediğini</.localized_link> unutmayın. Bu, bağlama türünü ve bazen gerekli olan ek derleme ayarlarını, örneğin [`-ObjC` bağlayıcı bayrağını](https://github.com/pointfreeco/swift-composable-architecture/discussions/1657#discussioncomment-4119184) doğru ayarlamanıza güvendiğimiz anlamına gelir. Bu nedenle benimsediğimiz yaklaşım, doğru kararları verebilmeniz için size genellikle dokümantasyon şeklinde kaynaklar sağlamaktır.

> [!İPUCU]
> **Örnek: The Composable Architecture**
>
> Birçok projenin entegre ettiği bir Swift Paketi [The Composable Architecture](https://github.com/pointfreeco/swift-composable-architecture)'dır. Daha fazla ayrıntı için [bu bölüm](#the-composable-architecture).


### Senaryolar {#scenarios}

Bağlamayı tamamen statik veya dinamik olarak ayarlamanın uygun olmadığı veya iyi bir fikir olmadığı bazı senaryolar vardır. Aşağıda, statik ve dinamik bağlamayı karıştırmanız gerekebilecek senaryoların tamamlanmamış bir listesi yer almaktadır:

- **Eklentili uygulamalar:** Uygulamaların ve eklentilerinin kod paylaşması gerektiğinden, bu hedefleri dinamik yapmanız gerekebilir. Aksi takdirde, aynı kod hem uygulamada hem de eklentide çoğaltılır ve bu da binary boyutunun artmasına neden olur.
- **Önceden derlenmiş harici bağımlılıklar:** Bazen statik veya dinamik olan önceden derlenmiş binary'ler sağlanır. Statik binary'ler, dinamik olarak bağlanmak üzere dinamik framework'ler veya kütüphaneler içine sarılabilir.

Grafikte değişiklik yaparken Tuist, grafiği analiz eder ve bir "statik yan etki" tespit ederse bir uyarı görüntüler. Bu uyarı, dinamik hedefler üzerinden geçişli olarak statik bir hedefe bağlı olan bir hedefi statik olarak bağlamaktan kaynaklanabilecek sorunları tanımlamanıza yardımcı olmayı amaçlar. Bu yan etkiler genellikle artan binary boyutu veya en kötü durumlarda çalışma zamanı çökmeleri olarak ortaya çıkar.

## Sorun Giderme {#troubleshooting}

### Objective-C Bağımlılıkları {#objectivec-dependencies}

Objective-C bağımlılıklarını entegre ederken, çalışma zamanı çökmelerini önlemek için aşağıdakilerde ayrıntıları verilen belirli bayrakların tüketici hedefe dahil edilmesi gerekebilir: [Apple Technical Q&A QA1490](https://developer.apple.com/library/archive/qa/qa1490/_index.html).

Derleme sistemi ve Tuist, bayrağın gerekli olup olmadığını çıkarmanın bir yoluna sahip olmadığı ve bu bayrak potansiyel olarak istenmeyen yan etkilerle geldiği için Tuist bu bayraklardan hiçbirini otomatik olarak uygulamaz. Ayrıca Swift Package Manager, `-ObjC` bayrağının bir `.unsafeFlag` aracılığıyla dahil edilmesi gerektiğini değerlendirdiğinden, çoğu paket gerektiğinde bunu varsayılan bağlama ayarlarının bir parçası olarak dahil edemez.

Objective-C bağımlılıklarının tüketicileri (veya dahili Objective-C hedefleri), gerektiğinde tüketici hedeflerde `OTHER_LDFLAGS` ayarlayarak `-ObjC` veya `-force_load` bayraklarını uygulamalıdır.

### Firebase ve diğer Google kütüphaneleri {#firebase-other-google-libraries}

Google'ın açık kaynaklı kütüphaneleri — güçlü olsalar da — genellikle derlenmelerinde standart olmayan mimariler ve teknikler kullandıkları için Tuist içinde entegre edilmesi zor olabilir.

Firebase ve Google'ın diğer Apple platformu kütüphanelerini entegre etmek için uyulması gerekebilecek birkaç ipucu:

#### `-ObjC` bayrağının `OTHER_LDFLAGS` içine eklendiğinden emin olun {#ensure-objc-is-added-to-other_ldflags}

Google'ın kütüphanelerinin çoğu Objective-C ile yazılmıştır. Bu nedenle, tüketen her target'ın `OTHER_LDFLAGS` derleme ayarına `-ObjC` etiketini eklemesi gerekir. Bu, bir `.xcconfig` dosyasında ayarlanabilir veya Tuist manifestlerinizdeki target ayarlarında manuel olarak belirtilebilir. Bir örnek:

```swift
Target.target(
    ...
    settings: .settings(
        base: ["OTHER_LDFLAGS": "$(inherited) -ObjC"]
    )
    ...
)
```

Daha fazla ayrıntı için [Objective-C Bağımlılıkları](#objectivec-dependencies) yukarıdaki bölümüne bakın.

#### `FBLPromises` için ürün türünü dinamik framework olarak ayarlayın {#set-the-product-type-for-fblpromises-to-dynamic-framework}

Bazı Google kütüphaneleri, Google'ın bir başka kütüphanesi olan `FBLPromises`'a bağımlıdır. `FBLPromises`'dan bahseden ve aşağıdakine benzeyen bir çökme ile karşılaşabilirsiniz:

```
NSInvalidArgumentException. Reason: -[FBLPromise HTTPBody]: unrecognized selector sent to instance 0x600000cb2640.
```

`Package.swift` dosyanızda `FBLPromises` ürün türünü açıkça `.framework` olarak ayarlamak sorunu çözecektir:

```swift [Tuist/Package.swift]
// swift-tools-version: 5.10

import PackageDescription

#if TUIST
import ProjectDescription
import ProjectDescriptionHelpers

let packageSettings = PackageSettings(
    productTypes: [
        "FBLPromises": .framework,
    ]
)
#endif

let package = Package(
...
```

### The Composable Architecture {#the-composable-architecture}

Açıklandığı üzere [burada](https://github.com/pointfreeco/swift-composable-architecture/discussions/1657#discussioncomment-4119184) ve [sorun giderme bölümünde](#troubleshooting), paketleri statik olarak bağlarken `OTHER_LDFLAGS` derleme ayarını `$(inherited) -ObjC` olarak ayarlamanız gerekir; bu, Tuist'in varsayılan bağlama türüdür. Alternatif olarak, paketin ürün türünü dinamik olacak şekilde geçersiz kılabilirsiniz.
Statik bağlama yapılırken test ve app target'ları genellikle sorunsuz çalışır, ancak SwiftUI önizlemeleri bozulur. Bu durum her şeyi dinamik olarak bağlayarak çözülebilir. Aşağıdaki örnekte [Sharing](https://github.com/pointfreeco/swift-sharing) de bir bağımlılık olarak eklenir, çünkü genellikle The Composable Architecture ile birlikte kullanılır ve kendine has [yapılandırma tuzakları](https://github.com/pointfreeco/swift-sharing/issues/150#issuecomment-2797107032).

Aşağıdaki yapılandırma her şeyi dinamik olarak bağlayacaktır - böylece app + test target'ları ve SwiftUI önizlemeleri çalışır hale gelir.

> [!İPUCU]
> **Statik veya dinamik**
>
> Dinamik bağlama her zaman önerilmez. Şu [Statik veya dinamik](#static-or-dynamic) bölümüne bakın.


```swift [Tuist/Package.swift]
// swift-tools-version: 6.0
import PackageDescription

#if TUIST
import enum ProjectDescription.Environment
import struct ProjectDescription.PackageSettings

let packageSettings = PackageSettings(
    productTypes: [
        "CasePaths": .framework,
        "CasePathsCore": .framework,
        "Clocks": .framework,
        "CombineSchedulers": .framework,
        "ComposableArchitecture": .framework,
        "ConcurrencyExtras": .framework,
        "CustomDump": .framework,
        "Dependencies": .framework,
        "DependenciesTestSupport": .framework,
        "IdentifiedCollections": .framework,
        "InternalCollectionsUtilities": .framework,
        "IssueReporting": .framework,
        "IssueReportingPackageSupport": .framework,
        "IssueReportingTestSupport": .framework,
        "OrderedCollections": .framework,
        "Perception": .framework,
        "PerceptionCore": .framework,
        "Sharing": .framework,
        "SnapshotTesting": .framework,
        "SwiftNavigation": .framework,
        "SwiftUINavigation": .framework,
        "UIKitNavigation": .framework,
        "XCTestDynamicOverlay": .framework
    ],
    targetSettings: [
        "ComposableArchitecture": .settings(base: [
            "OTHER_SWIFT_FLAGS": ["-module-alias", "Sharing=SwiftSharing"]
        ]),
        "Sharing": .settings(base: [
            "PRODUCT_NAME": "SwiftSharing",
            "OTHER_SWIFT_FLAGS": ["-module-alias", "Sharing=SwiftSharing"]
        ])
    ]
)
#endif
```

> [Bu örnekte, basitlik adına tüm bağımlılıklar koşulsuz olarak dinamik şekilde bağlanmıştır.]
> `import Sharing` yerine `import SwiftSharing` kullanmanız gerekir.


### `.swiftmodule` üzerinden sızan geçişli statik bağımlılıklar {#transitive-static-dependencies-leaking-through-swiftmodule}

Bir dinamik framework veya kütüphane `import StaticSwiftModule` üzerinden statik modüllere bağımlı olduğunda, semboller dinamik framework veya kütüphanenin `.swiftmodule` dosyasına dahil edilir ve bu durum derlemenin başarısız olmasına <.localized_link href="https://forums.swift.org/t/compiling-a-dynamic-framework-with-a-statically-linked-library-creates-dependencies-in-swiftmodule-file/22708/1">neden olabilir</.localized_link>. Bunu önlemek için statik bağımlılığı <.localized_link href="https://github.com/swiftlang/swift-evolution/blob/main/proposals/0409-access-level-on-imports.md">`internal import`</.localized_link> ile içe aktarmanız gerekir.:

```swift
internal import StaticModule
```

> [. Bunu önlemek için statik bağımlılığı şu şekilde içe aktarmanız gerekir:]
> !NOT <.localized_link href="https://github.com/apple/swift/blob/main/docs/ReferenceGuides/UnderscoredAttributes.md#_implementationonly">`@_implementationOnly`</.localized_link> İçe aktarmalarda erişim düzeyi Swift 6'da eklenmiştir. Swift'in eski sürümlerini kullanıyorsanız,


```swift
@_implementationOnly import StaticModule
```

## bunun yerine şunu kullanmanız gerekir: {#related}

İlgili [Okuyun:](https://tuist.dev/customers/monday)monday.com'un Tuist ile modüler bir proje grafiğini nasıl benimsediği", en az bağımlılığa sahip target'lardan başlayarak.
