---
{
  "title": "Bir Xcode projesini taşıma",
  "titleTemplate": ":title · Taşıma · Benimseme · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Bir Xcode projesinin Tuist projesine nasıl taşınacağını öğrenin."
}
---
# Bir Xcode projesini taşıma {#migrate-an-xcode-project}

Eğer <.localized_link href="/guides/features/projects/adoption/new-project">Tuist ile yeni bir proje oluşturmuyorsanız</.localized_link>, bu durumda her şey otomatik olarak yapılandırılır, Xcode projelerinizi Tuist'in temel yapı taşlarını kullanarak tanımlamanız gerekir. Bu sürecin ne kadar zahmetli olduğu, projelerinizin ne kadar karmaşık olduğuna bağlıdır.

Muhtemelen bildiğiniz gibi, Xcode projeleri zamanla karmaşıklaşabilir ve dağınık bir hal alabilir: dizin yapısıyla eşleşmeyen gruplar, hedefler arasında paylaşılan dosyalar veya var olmayan dosyalara işaret eden dosya referansları (sadece birkaçını saymak gerekirse). Tüm bu birikmiş karmaşıklık, projeyi güvenilir bir şekilde taşıyacak bir komut sunmamızı zorlaştırıyor.

Ayrıca, manuel taşıma, projelerinizi temizlemek ve basitleştirmek için mükemmel bir alıştırmadır. Bundan dolayı sadece projenizdeki geliştiriciler değil, onları daha hızlı işleyip indeksleyecek olan Xcode da memnun kalacaktır. Tuist'i tam olarak benimsediğinizde, projelerin tutarlı bir şekilde tanımlanmasını ve basit kalmasını sağlayacaktır.

Bu çalışmayı kolaylaştırmak amacıyla, kullanıcılardan aldığımız geri bildirimlere dayanarak size bazı yönergeler sunuyoruz.

## Proje iskelesi oluşturma {#create-project-scaffold}

Öncelikle, aşağıdaki Tuist dosyalarıyla projeniz için bir iskele oluşturun:

::: code-group

```js [Tuist.swift]
import ProjectDescription

let tuist = Tuist()
```

```js [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyApp-Tuist",
    targets: [
        /** Targets will go here **/
    ]
)
```

```js [Tuist/Package.swift]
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
    ]
)
```
<!-- -->
:::

`Project.swift`, projenizi tanımlayacağınız manifest dosyasıdır ve `Package.swift`, bağımlılıklarınızı tanımlayacağınız manifest dosyasıdır. `Tuist.swift` dosyası, projeniz için proje kapsamındaki Tuist ayarlarını tanımlayabileceğiniz yerdir.

> [!TIP]
> **-Tuist son ekine sahip proje adı**
>
> Mevcut Xcode projesiyle çakışmaları önlemek için proje adına `-Tuist` son ekini eklemenizi öneririz. Projenizi Tuist'e tamamen taşıdıktan sonra bu son eki kaldırabilirsiniz.


## Tuist projesini CI'da derleme ve test etme {#build-and-test-the-tuist-project-in-ci}

Her değişikliğin taşınmasının geçerli olduğundan emin olmak için, sürekli entegrasyonunuzu manifest dosyanızdan Tuist tarafından oluşturulan projeyi derleyip test edecek şekilde genişletmenizi öneririz:

```bash
tuist install
tuist generate
xcodebuild build {xcodebuild flags} # or tuist test
```

## Proje derleme ayarlarını `.xcconfig` dosyalarına çıkarma {#extract-the-project-build-settings-into-xcconfig-files}

Projeyi daha yalın ve taşınması daha kolay hale getirmek için derleme ayarlarını projeden bir `.xcconfig` dosyasına çıkarın. Derleme ayarlarını projeden bir `.xcconfig` dosyasına çıkarmak için aşağıdaki komutu kullanabilirsiniz:


```bash
mkdir -p xcconfigs/
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -x xcconfigs/MyApp-Project.xcconfig
```

Ardından, `Project.swift` dosyanızı az önce oluşturduğunuz `.xcconfig` dosyasını işaret edecek şekilde güncelleyin:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    settings: .settings(configurations: [
        .debug(name: "Debug", xcconfig: "./xcconfigs/MyApp-Project.xcconfig"),
        .release(name: "Release", xcconfig: "./xcconfigs/MyApp-Project.xcconfig"),
    ]),
    targets: [
        /** Targets will go here **/
    ]
)
```

Ardından, derleme ayarlarında yapılan değişikliklerin doğrudan `.xcconfig` dosyalarına yapılmasını sağlamak için aşağıdaki komutu çalıştıracak şekilde sürekli entegrasyon hattınızı genişletin:

```bash
tuist migration check-empty-settings -p Project.xcodeproj
```

## Paket bağımlılıklarını çıkarma {#extract-package-dependencies}

Projenizin tüm bağımlılıklarını `Tuist/Package.swift` dosyasına çıkarın:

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

> [!TIP]
> **Ürün türleri**
>
> Belirli bir paket için ürün türünü, `PackageSettings` yapısındaki `productTypes` sözlüğüne ekleyerek geçersiz kılabilirsiniz. Varsayılan olarak Tuist, tüm paketlerin statik framework'ler olduğunu varsayar.


## Taşıma sırasını belirleme {#determine-the-migration-order}

Hedefleri, en çok bağımlılık duyulandan en aza doğru taşımanızı öneririz. Bir projenin hedeflerini bağımlılık sayısına göre sıralanmış olarak listelemek için aşağıdaki komutu kullanabilirsiniz:

```bash
tuist migration list-targets -p Project.xcodeproj
```

Listenin en üstünden itibaren hedefleri taşımaya başlayın, çünkü en çok bağımlılık duyulanlar bunlardır.


## Hedefleri taşıma {#migrate-targets}

Hedefleri tek tek taşıyın. Değişikliklerin birleştirilmeden önce incelenmesini ve test edilmesini sağlamak için her hedef için bir pull request açmanızı öneririz.

### Hedef derleme ayarlarını `.xcconfig` dosyalarına çıkarma {#extract-the-target-build-settings-into-xcconfig-files}

Proje derleme ayarlarında yaptığınız gibi, hedefi daha yalın ve taşınması daha kolay hale getirmek için hedef derleme ayarlarını bir `.xcconfig` dosyasına çıkarın. Derleme ayarlarını hedeften bir `.xcconfig` dosyasına çıkarmak için aşağıdaki komutu kullanabilirsiniz:

```bash
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -t TargetX -x xcconfigs/TargetX.xcconfig
```

### Hedefi `Project.swift` dosyasında tanımlama {#define-the-target-in-the-projectswift-file}

Hedefi `Project.targets` içinde tanımlayın:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    settings: .settings(configurations: [
        .debug(name: "Debug", xcconfig: "./xcconfigs/Project.xcconfig"),
        .release(name: "Release", xcconfig: "./xcconfigs/Project.xcconfig"),
    ]),
    targets: [
        .target(
            name: "TargetX",
            destinations: .iOS,
            product: .framework, // or .staticFramework, .staticLibrary...
            bundleId: "dev.tuist.targetX",
            sources: ["Sources/TargetX/**"],
            dependencies: [
                /** Dependencies go here **/
                /** .external(name: "Kingfisher") **/
                /** .target(name: "OtherProjectTarget") **/
            ],
            settings: .settings(configurations: [
                .debug(name: "Debug", xcconfig: "./xcconfigs/TargetX.xcconfig"),
                .release(name: "Release", xcconfig: "./xcconfigs/TargetX.xcconfig"),
            ])
        ),
    ]
)
```

> [!NOTE]
> **Test hedefleri**
>
> Eğer hedefin ilişkili bir test hedefi varsa, aynı adımları tekrarlayarak onu da `Project.swift` dosyasında tanımlamalısınız.


### Hedef taşımasını doğrulama {#validate-the-target-migration}

Projenin derlendiğinden emin olmak için `tuist generate` ardından `xcodebuild build` komutlarını, testlerin geçtiğinden emin olmak için ise `tuist test` komutunu çalıştırın. Ayrıca, şunları da kullanabilirsiniz [xcdiff](https://github.com/bloomberg/xcdiff) oluşturulan Xcode projesini mevcut olanla karşılaştırmak ve değişikliklerin doğru olduğundan emin olmak için.

### Tekrarla {#repeat}

Tüm hedefler tamamen taşınana kadar tekrarlayın. İşlemler tamamlandığında, CI ve CD pipeline'larınızı projeyi derlemek ve test etmek için önce `tuist generate`, ardından `xcodebuild build` ve `tuist test` komutlarını kullanacak şekilde güncellemenizi öneririz..

## Sorun Giderme {#troubleshooting}

### Eksik dosyalar nedeniyle derleme hataları {#compilation-errors-due-to-missing-files}

Xcode projesi hedefleriyle ilişkilendirilen dosyaların tamamı, hedefi temsil eden bir dosya sistemi dizininde bulunmuyorsa, derlenemeyen bir proje elde edebilirsiniz. Tuist ile projeyi oluşturduktan sonra dosya listesinin Xcode projesindeki dosya listesiyle eşleştiğinden emin olun ve bu fırsatı dosya yapısını hedef yapısıyla hizalamak için değerlendirin.
