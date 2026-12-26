---
{
  "title": "Modüler Mimari (TMA)",
  "titleTemplate": ":title · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Modüler Mimari (TMA) hakkında bilgi edinin ve projelerinizi bunu kullanarak nasıl yapılandıracağınızı öğrenin."
}
---
# Modüler Mimari (TMA) {#the-modular-architecture-tma}

TMA, uygulamaları ölçeklenebilirliği sağlamak, derleme ve test döngülerini optimize etmek ve ekibinizde iyi uygulamaları güvence altına almak için yapılandıran bir mimari yaklaşımdır. Temel fikri, uygulamalarınızı net ve öz API'ler kullanılarak birbirine bağlanan bağımsız özellikler inşa ederek geliştirmektir.

Bu kılavuz, mimarinin ilkelerini tanıtarak uygulama özelliklerinizi farklı katmanlarda belirlemenize ve düzenlemenize yardımcı olur. Ayrıca bu mimariyi kullanmaya karar verirseniz ipuçları, araçlar ve tavsiyeler de sunar.

> [!NOTE]
> **µFeatures**
>
> Bu mimari daha önce µFeatures olarak biliniyordu. Amacını ve arkasındaki ilkeleri daha iyi yansıtması için adını Modüler Mimari (TMA) olarak değiştirdik.


## Temel ilke {#core-principle}

Geliştiriciler **derlemek, test etmek ve denemek** kendi özelliklerini ana uygulamadan bağımsız olarak hızlı bir şekilde yapabilmeli ve UI önizlemeleri, kod tamamlama ve hata ayıklama gibi Xcode özelliklerinin güvenilir bir şekilde çalışmasını sağlamalıdır.

## Modül nedir {#what-is-a-module}

Bir modül, bir uygulama özelliğini temsil eder ve aşağıdaki beş hedefin bir kombinasyonudur (burada hedef, bir Xcode hedefini ifade eder):

- **Kaynak:** Özelliğin kaynak kodunu (Swift, Objective-C, C++, JavaScript...) ve kaynaklarını (görüntüler, yazı tipleri, storyboard'lar, xib'ler) içerir.
- **Arayüz:** Özelliğin genel arayüzünü ve modellerini içeren eşlik eden bir hedeftir.
- **Testler:** Özelliğin birim ve entegrasyon testlerini içerir.
- **Test:** Testlerde ve örnek uygulamada kullanılabilecek test verileri sağlar. Ayrıca, daha sonra göreceğimiz gibi diğer özellikler tarafından kullanılabilecek modül sınıfları ve protokolleri için mock'lar sağlar.
- **Örnek:** Geliştiricilerin özelliği belirli koşullar altında (farklı diller, ekran boyutları, ayarlar) denemek için kullanabileceği bir örnek uygulama içerir.

Hedefler için bir adlandırma kuralı izlemenizi öneririz; Tuist'in DSL'si sayesinde bunu projenizde zorunlu kılabilirsiniz.

| Hedef | Bağımlılıklar | İçerik |
| ---- | ---- | ---- |
| `Feature` | `FeatureInterface` | Kaynak kodu ve kaynaklar |
| `FeatureInterface` | - | Genel arayüz ve modeller |
| `FeatureTests` | `Feature`, `FeatureTesting` | Birim ve entegrasyon testleri |
| `FeatureTesting` | `FeatureInterface` | Test verileri ve mock'lar |
| `FeatureExample` | `FeatureTesting`, `Feature` | Örnek uygulama |

> [!TIP]
> **UI önizlemeleri**
>
> `Feature`, UI önizlemelerine izin vermek için `FeatureTesting`'i Development Asset olarak kullanabilir


> [!WARNING]
> **Test hedefleri yerine derleyici yönergeleri**
>
> Alternatif olarak, `Debug` için derleme yaparken test verilerini ve mock'ları `Feature` veya `FeatureInterface` hedeflerine dahil etmek için derleyici yönergelerini kullanabilirsiniz. Bu, grafikleri basitleştirir, ancak uygulama çalıştırmak için ihtiyaç duymayacağınız kodları derlemek zorunda kalırsınız.


## Neden modül {#why-a-module}

### Net ve öz API'ler {#clear-and-concise-apis}

Tüm uygulama kaynak kodu aynı target'ta yer aldığında, kod içinde örtük bağımlılıklar oluşturmak ve sonunda meşhur spagetti kodla karşılaşmak çok kolaydır. Her şey birbiriyle sıkı sıkıya bağlıdır, durum bazen öngörülemez hale gelir ve yeni değişiklikler eklemek tam bir kabusa dönüşür. Özellikleri bağımsız target'larda tanımladığımızda, özellik implementasyonumuzun bir parçası olarak açık API'ler tasarlamamız gerekir. Nelerin açık, nelerin gizli kalması gerektiğine ve özelliğimizin nasıl tüketileceğine karar vermeliyiz. Özellik istemcilerinin özelliği nasıl kullanacağı konusunda daha fazla kontrole sahip oluruz ve güvenli API'ler tasarlayarak iyi pratikleri zorunlu kılabiliriz.

### Küçük modüller {#small-modules}

[Böl ve yönet](https://en.wikipedia.org/wiki/Divide_and_conquer). Küçük modüller üzerinde çalışmak daha fazla odaklanmanıza ve özelliği yalıtılmış bir ortamda test edip denemenize olanak tanır. Ayrıca, yalnızca özelliğimizin çalışması için gerekli olan bileşenleri derlediğimiz daha seçici bir derlemeye sahip olduğumuz için geliştirme döngüleri çok daha hızlıdır. Tüm uygulamanın derlenmesi yalnızca işimizin en sonunda, özelliği uygulamaya entegre etmemiz gerektiğinde gereklidir.

### Yeniden kullanılabilirlik {#reusability}

Framework'ler veya kütüphaneler kullanılarak uygulamalar ve uzantılar gibi diğer ürünler arasında kodun yeniden kullanılması teşvik edilir. Modüller oluşturarak bunları yeniden kullanmak oldukça kolaydır. Yalnızca mevcut modülleri birleştirerek ve _(gerekli olduğunda)_ platforma özgü UI katmanları.

## Bağımlılıklar {#dependencies}

Bir modül başka bir modüle bağımlı olduğunda, arayüz target'ına karşı bir bağımlılık bildirir. Bunun faydası iki yönlüdür. Bir modülün implementasyonunun başka bir modülün implementasyonuna bağlanmasını engeller ve yalnızca özelliğimizin implementasyonunu, doğrudan ve geçişli bağımlılıkların arayüzlerini derlemeleri gerektiği için temiz derlemeleri hızlandırır. Bu yaklaşım, SwiftRock'un [Arayüz Modülleri Kullanarak iOS Derleme Sürelerini Kısaltma](https://swiftrocks.com/reducing-ios-build-times-by-using-interface-targets).

Arayüzlere bağımlı olmak, uygulamaların çalışma zamanında implementasyon grafiklerini oluşturmasını ve bunu ihtiyaç duyan modüllere bağımlılık enjeksiyonu ile aktarmasını gerektirir. TMA bu konuda belirli bir görüşe sahip olmasa da, derleme zamanında dolaylı yollar eklemeyen veya bu amaç için tasarlanmamış platform API'lerini kullanmayan bağımlılık enjeksiyonu çözümleri veya kalıpları kullanmanızı öneririz.

## Ürün türleri {#product-types}

Bir modül oluştururken **kütüphaneler ve framework'ler**, ile **statik ve dinamik bağlama** target'lar için. Tuist olmadan, bağımlılık grafiğini manuel olarak yapılandırmanız gerektiğinden bu kararı vermek biraz daha karmaşıktır. Ancak Tuist Projects sayesinde bu artık bir sorun değil.

Geliştirme sırasında, bundle erişim mantığını target'ın kütüphane veya framework doğasından ayırmak için <.localized_link href="/guides/features/projects/synthesized-files#bundle-accessors">bundle erişimcilerini</.localized_link> kullanarak dinamik kütüphaneler veya framework'ler kullanmanızı öneririz. Bu, hızlı derleme süreleri ve [SwiftUI Önizlemelerinin](https://developer.apple.com/documentation/swiftui/previews-in-xcode) güvenilir bir şekilde çalışması için anahtardır. Ve uygulama açılışının hızlı olmasını sağlamak için sürüm derlemelerinde statik kütüphaneler veya framework'ler kullanın. Ürün türünü oluşturma zamanında değiştirmek için <.localized_link href="/guides/features/projects/dynamic-configuration#configuration-through-environment-variables">dinamik yapılandırmayı</.localized_link> kullanabilirsiniz:

```bash
# You'll have to read the value of the variable from the manifest
# and use it to change the linking type
TUIST_PRODUCT_TYPE=static-library tuist generate
```

```swift
// You can place this in your manifest files or helpers
// and use the returned value when instantiating targets.
func productType() -> Product {
    if case let .string(productType) = Environment.productType {
        return productType == "static-library" ? .staticLibrary : .framework
    } else {
        return .framework
    }
}
```


> [!WARNING]
> **Birleştirilebilir kütüphaneler**
>
> Apple, statik ve dinamik kütüphaneler arasında geçiş yapmanın zorluğunu hafifletmek için [birleştirilebilir kütüphaneler](https://developer.apple.com/documentation/xcode/configuring-your-project-to-use-mergeable-libraries). Ancak bu, derlemenizi tekrarlanamaz ve optimize edilmesi daha zor hale getiren derleme zamanı belirsizliği getirdiğinden kullanmasını önermiyoruz.


## Kod {#code}

TMA, modülleriniz için kod mimarisi ve kalıpları konusunda belirli bir görüşe sahip değildir. Ancak, deneyimlerimize dayanarak bazı ipuçları paylaşmak istiyoruz:

- **Derleyiciden yararlanmak harikadır.** Derleyiciyi aşırı kullanmak verimsiz olabilir ve önizlemeler gibi bazı Xcode özelliklerinin güvenilmez çalışmasına neden olabilir. Derleyiciyi iyi pratikleri zorunlu kılmak ve hataları erken yakalamak için kullanmanızı öneririz, ancak kodu okumayı ve bakımını zorlaştıracak kadar değil.
- **Swift Makrolarını tutumlu kullanın.** Çok güçlü olabilirler ama kodu okumayı ve bakımını zorlaştırabilirler.
- **Platformu ve dili benimseyin, onları soyutlamayın.** Karmaşık soyutlama katmanları oluşturmaya çalışmak ters tepebilir. Platform ve dil, ek soyutlama katmanlarına ihtiyaç duymadan harika uygulamalar oluşturmak için yeterince güçlüdür. Özelliklerinizi oluştururken referans olarak iyi programlama ve tasarım kalıplarını kullanın.


## Kaynaklar {#resources}

- [µFeatures Oluşturma](https://speakerdeck.com/pepibumur/building-ufeatures)
- [Framework Yönelimli Programlama](https://speakerdeck.com/pepibumur/framework-oriented-programming-mobilization-dot-pl)
- [Framework'lere ve Swift'e Bir Yolculuk](https://speakerdeck.com/pepibumur/a-journey-into-frameworks-and-swift)
- [iOS'ta geliştirmemizi hızlandırmak için framework'lerden yararlanma - Bölüm 1](https://developers.soundcloud.com/blog/leveraging-frameworks-to-speed-up-our-development-on-ios-part-1)
- [Kütüphane Yönelimli Programlama](https://academy.realm.io/posts/justin-spahr-summers-library-oriented-programming/)
- [Modern Framework Oluşturma](https://developer.apple.com/videos/play/wwdc2014/416/)
- [xcconfig Dosyaları İçin Resmi Olmayan Kılavuz](https://pewpewthespells.com/blog/xcconfig_guide.html)
- [Statik ve Dinamik Kütüphaneler](https://pewpewthespells.com/blog/static_and_dynamic_libraries.html)
