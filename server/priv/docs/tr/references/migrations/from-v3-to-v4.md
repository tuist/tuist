---
{
  "title": "v3'ten v4'e",
  "titleTemplate": ":title · Geçişler · Referanslar · Tuist",
  "description": "Bu sayfa, Tuist CLI'yi 3. sürümden 4. sürüme geçirme adımlarını belgelemektedir."
}
---
# Tuist v3'ten v4'e {#from-tuist-v3-to-v4}

Sürümüyle birlikte [Tuist 4](https://github.com/tuist/tuist/releases/tag/4.0.0), projeye bazı geriye dönük uyumsuz değişiklikler getirmek için bu fırsatı değerlendirdik; bu değişikliklerin uzun vadede projenin kullanımını ve bakımını kolaylaştıracağına inanıyoruz. Bu belge, Tuist 3'ten Tuist 4'e yükseltmek için projenizde yapmanız gereken değişiklikleri özetlemektedir.

## `tuistenv` aracılığıyla sürüm yönetimi kaldırıldı {#dropped-version-management-through-tuistenv}

Tuist 4'ten önce, kurulum betiği kurulum sırasında `tuist` olarak yeniden adlandırılan bir araç olan `tuistenv` kurardı. Bu araç, ortamlar arası determinizmi sağlayarak Tuist sürümlerinin kurulmasından ve etkinleştirilmesinden sorumluydu. Tuist'in özellik yelpazesini daraltmak amacıyla, `tuistenv` yerine aynı işi yapan ancak daha esnek olan ve farklı araçlar arasında kullanılabilen [Mise](https://mise.jdx.dev/) aracını tercih etmeye karar verdik. Eğer `tuistenv` kullanıyorsanız, `curl -Ls https://uninstall.tuist.io | bash` komutunu çalıştırarak mevcut Tuist sürümünü kaldırmalı ve ardından tercih ettiğiniz kurulum yöntemini kullanarak yeniden kurmalısınız. Ortamlar arası deterministik olarak sürüm kurup etkinleştirebildiği için Mise kullanımını şiddetle tavsiye ediyoruz.

::: code-group

```bash [Uninstall tuistenv]
curl -Ls https://uninstall.tuist.io | bash
```
<!-- -->
:::

> [!WARNING]
> **CI ortamlarında ve Xcode projelerinde Mise**
>
> Mise'ın sağladığı determinizmi genel olarak benimsemeye karar verirseniz, Mise'ı [CI ortamlarında](https://mise.jdx.dev/continuous-integration.html) ve [Xcode projelerinde](https://mise.jdx.dev/ide-integration.html#xcode).


> [!NOT]
> **Homebrew desteklenmektedir**
>
> macOS için popüler bir paket yöneticisi olan Homebrew kullanarak Tuist'i kurmaya devam edebileceğinizi unutmayın. Tuist'i Homebrew kullanarak nasıl kuracağınıza ilişkin talimatları <.localized_link href="/guides/install-tuist#recommended-homebrew">kurulum kılavuzunda</.localized_link> bulabilirsiniz..


## `ProjectDescription` modellerinden `init` yapıcıları kaldırıldı {#dropped-init-constructors-from-projectdescription-models}

API'lerin okunabilirliğini ve ifade gücünü artırmak amacıyla, tüm `ProjectDescription` modellerinden `init` yapıcılarını kaldırmaya karar verdik. Artık her model, modellerin örneklerini oluşturmak için kullanabileceğiniz statik bir yapıcı sağlıyor. Eğer `init` yapıcılarını kullanıyorsanız, bunun yerine statik yapıcıları kullanmak için projenizi güncellemeniz gerekecektir.

> [!İPUCU]
> **Adlandırma kuralı**
>
> İzlediğimiz adlandırma kuralı, modelin adını statik yapıcının adı olarak kullanmaktır. Örneğin, `Target` modeli için statik yapıcı `Target.target` şeklindedir..


## `--no-cache` bayrağı `--no-binary-cache` olarak yeniden adlandırıldı {#renamed-nocache-to-nobinarycache}

`--no-cache` bayrağı belirsiz olduğu için, ikili önbelleğe atıfta bulunduğunu netleştirmek adına onu `--no-binary-cache` olarak yeniden adlandırmaya karar verdik. Eğer `--no-cache` bayrağını kullanıyorsanız, bunun yerine `--no-binary-cache` bayrağını kullanmak için projenizi güncellemeniz gerekecektir.

## `tuist fetch` komutu `tuist install` olarak yeniden adlandırıldı {#renamed-tuist-fetch-to-tuist-install}

Sektör standartlarıyla uyumlu olmak için `tuist fetch` komutunu `tuist install` olarak yeniden adlandırdık. Eğer `tuist fetch` komutunu kullanıyorsanız, bunun yerine `tuist install` komutunu kullanmak için projenizi güncellemeniz gerekecektir.

## [Bağımlılıklar için DSL olarak `Package.swift` benimsendi](https://github.com/tuist/tuist/pull/5862) {#adopt-packageswift-as-the-dsl-for-dependencieshttpsgithubcomtuisttuistpull5862}

Tuist 4'ten önce, bağımlılıkları bir `Dependencies.swift` dosyasında tanımlayabilirdiniz. Bu özel biçim, bağımlılıkları otomatik olarak güncellemek için [Dependabot](https://github.com/dependabot) veya [Renovatebot](https://github.com/renovatebot/renovate)  gibi araçlardaki desteği bozuyordu. Ayrıca, kullanıcılar için gereksiz dolaylılıklar yaratıyordu. Bu nedenle, Tuist'te bağımlılıkları tanımlamanın tek yolu olarak `Package.swift`'i benimsemeye karar verdik. Eğer `Dependencies.swift` dosyasını kullanıyorsanız, içeriği `Tuist/Dependencies.swift` dosyasından kök dizindeki bir `Package.swift` dosyasına taşımalı ve entegrasyonu yapılandırmak için `#if TUIST` direktifini kullanmalısınız. Swift Package bağımlılıklarının nasıl entegre edileceği hakkında daha fazla bilgiyi <.localized_link href="/guides/features/projects/dependencies#swift-packages">burada</.localized_link> okuyabilirsiniz.

## `tuist cache warm` komutu `tuist cache` olarak yeniden adlandırıldı {#renamed-tuist-cache-warm-to-tuist-cache}

Kısa tutmak amacıyla, `tuist cache warm` komutunu `tuist cache` olarak yeniden adlandırmaya karar verdik. Eğer `tuist cache warm` komutunu kullanıyorsanız, bunun yerine `tuist cache` komutunu kullanmak için projenizi güncellemeniz gerekecektir.


## `tuist cache print-hashes` komutu `tuist cache --print-hashes` olarak yeniden adlandırıldı {#renamed-tuist-cache-printhashes-to-tuist-cache-printhashes}

`tuist cache print-hashes` komutunu, `tuist cache` komutunun bir bayrağı olduğunu netleştirmek için `tuist cache --print-hashes` olarak yeniden adlandırmaya karar verdik. Eğer `tuist cache print-hashes` komutunu kullanıyorsanız, bunun yerine `tuist cache --print-hashes` bayrağını kullanmak için projenizi güncellemeniz gerekecektir.

## Önbellek profilleri kaldırıldı {#removed-caching-profiles}

Tuist 4'ten önce, önbellek için bir yapılandırma içeren `Tuist/Config.swift` dosyasında önbellek profilleri tanımlayabilirdiniz. Projeyi oluşturmak için kullanılan profil dışında bir profille oluşturma sürecinde kullanıldığında kafa karışıklığına yol açabileceğinden bu özelliği kaldırmaya karar verdik. Ayrıca, kullanıcıların uygulamanın sürüm (release) derlemesini oluşturmak için hata ayıklama (debug) profilini kullanmasına ve bunun beklenmeyen sonuçlara yol açmasına neden olabiliyordu. Bunun yerine, projeyi oluştururken kullanmak istediğiniz yapılandırmayı belirtebileceğiniz `--configuration` seçeneğini getirdik. Eğer önbellek profillerini kullanıyorsanız, bunun yerine `--configuration` seçeneğini kullanmak için projenizi güncellemeniz gerekecektir.

## `--skip-cache` seçeneği kaldırıldı, yerine argümanlar kullanılıyor {#removed-skipcache-in-favor-of-arguments}

İkili önbelleğin hangi hedefler için atlanacağını argümanlar kullanarak kontrol etmeyi sağlamak amacıyla `--skip-cache` bayrağını `generate` komutundan kaldırdık. `--skip-cache` bayrağını kullanıyorsanız, bunun yerine argümanları kullanmak için projenizi güncellemeniz gerekecek.

::: code-group

```bash [Before]
tuist generate --skip-cache Foo
```

```bash [After]
tuist generate Foo
```
<!-- -->
:::

## [İmzalama yetenekleri kaldırıldı](https://github.com/tuist/tuist/pull/5716) {#dropped-signing-capabilitieshttpsgithubcomtuisttuistpull5716}

İmzalama işlemi zaten şu topluluk araçları tarafından çözülmektedir: [Fastlane](https://fastlane.tools/) ve Xcode'un kendisi gibi araçlar bu işi çok daha iyi yapmaktadır. İmzalamanın Tuist için ulaşılması zor bir hedef olduğunu ve projenin temel özelliklerine odaklanmanın daha iyi olacağını düşündük. Eğer Tuist'in imzalama yeteneklerini kullanıyorsanız, bu yetenekler depodaki sertifikaları ve profilleri şifreleyip oluşturma sırasında bunları doğru yerlere yüklemekten ibaretti; bu mantığı proje oluşturmadan önce çalışan kendi betiklerinizde çoğaltmak isteyebilirsiniz. Özellikle:
  - Dosya sisteminde veya bir ortam değişkeninde saklanan bir anahtarı kullanarak sertifikaların ve profillerin şifresini çözen, sertifikaları anahtarlığa ve sağlama profillerini `~/Library/MobileDevice/Provisioning\ Profiles` dizinine yükleyen bir betik.
  - Mevcut profilleri ve sertifikaları alıp şifreleyebilen bir betik.

> [!İPUCU]
> **İmzalama gereksinimleri**
>
> İmzalama, doğru sertifikaların anahtarlıkta ve sağlama profillerinin `~/Library/MobileDevice/Provisioning\ Profiles` dizininde bulunmasını gerektirir. Sertifikaları anahtarlığa yüklemek için `security` komut satırı aracını ve sağlama profillerini doğru dizine kopyalamak için `cp` komutunu kullanabilirsiniz.


## `Dependencies.swift` aracılığıyla Carthage entegrasyonu kaldırıldı {#dropped-carthage-integration-via-dependenciesswift}

Tuist 4'ten önce, Carthage bağımlılıkları bir `Dependencies.swift` dosyasında tanımlanabiliyor ve kullanıcılar ardından `tuist fetch` komutunu çalıştırarak bunları çekebiliyordu. Ayrıca, özellikle Swift Package Manager'ın bağımlılıkları yönetmek için tercih edilen yöntem olacağı bir geleceği göz önüne alarak, bunun Tuist için ulaşılması zor bir hedef olduğunu düşündük. Carthage bağımlılıklarını kullanıyorsanız, önceden derlenmiş framework'leri ve XCFramework'leri Carthage'ın standart dizinine çekmek için doğrudan `Carthage` kullanmanız ve ardından bu ikili dosyaları hedeflerinize `TargetDependency.xcframework` ve `TargetDependency.framework` durumlarını kullanarak referans vermeniz gerekecektir.

> [!NOT]
> **Carthage hala desteklenmektedir**
>
> Bazı kullanıcılar Carthage desteğini bıraktığımızı anladı. Bırakmadık. Tuist ile Carthage'ın çıktısı arasındaki sözleşme, sistemde depolanan framework'lere ve XCFramework'lere yöneliktir. Değişen tek şey, bağımlılıkları çekmekten kimin sorumlu olduğudur. Eskiden bu, Carthage aracılığıyla Tuist idi, şimdi ise Carthage'ın kendisi.


## `TargetDependency.packagePlugin` API'si kaldırıldı {#dropped-the-targetdependencypackageplugin-api}

Tuist 4'ten önce, `TargetDependency.packagePlugin` durumunu kullanarak bir paket eklentisi bağımlılığı tanımlayabiliyordunuz. Swift Package Manager'ın yeni paket türlerini tanıttığını gördükten sonra, API'yi daha esnek ve geleceğe dönük bir yapıya doğru geliştirmeye karar verdik. `TargetDependency.packagePlugin` kullanıyorsanız, bunun yerine `TargetDependency.package` kullanmanız ve kullanmak istediğiniz paket türünü bir argüman olarak iletmeniz gerekecektir.

## [Kullanımdan kaldırılan API'ler kaldırıldı](https://github.com/tuist/tuist/pull/5560) {#dropped-deprecated-apishttpsgithubcomtuisttuistpull5560}

Tuist 3'te kullanımdan kaldırılmış olarak işaretlenen API'leri kaldırdık. Kullanımdan kaldırılan API'lerden herhangi birini kullanıyorsanız, yeni API'leri kullanmak için projenizi güncellemeniz gerekecektir.
