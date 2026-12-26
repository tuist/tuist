---
{
  "title": "Kolaylığın bedeli",
  "titleTemplate": ":title · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Xcode'un örtülü davranışlarının nasıl sorunlara yol açtığı ve Tuist'in bunları nasıl önlediği."
}
---
# Kolaylığın bedeli {#the-cost-of-convenience}

Her boyuttaki projeler için çalışan bir kod editörü tasarlamak **küçükten büyük ölçeğe, her boyuttaki projeler**, zorlu bir görevdir.
Birçok araç, çözümünü katmanlara ayırarak ve genişletilebilirlik sağlayarak bu soruna yaklaşır. En alt katman çok düşük seviyelidir ve temel derleme sistemine yakındır; en üst katman ise kullanımı kolay ancak daha az esnek olan üst düzey bir soyutlamadır.
Bunu yaparak basit şeyleri kolay, diğer her şeyi ise mümkün hale getirirler.

Ancak,
**[Apple](https://www.apple.com) Xcode ile farklı bir yaklaşım benimsemeyi seçti**.
Nedeni bilinmiyor, ancak büyük ölçekli projelerin zorluklarına göre optimize etmenin hiçbir zaman hedefleri olmadığı anlaşılıyor.
Küçük projeler için kullanım kolaylığına aşırı yatırım yaptılar,
çok az esneklik sağladılar,
ve araçları temel derleme sistemiyle güçlü bir şekilde bağladılar.
Bu kolaylığı sağlamak için kolayca değiştirebileceğiniz mantıklı varsayılanlar sunuyorlar,
ve ölçeklendiğinde birçok sorunun sorumlusu olan, derleme zamanında çözümlenen çok sayıda örtülü davranış eklediler.

## Açık tanımlama ve ölçek {#explicitness-and-scale}

Büyük ölçekte çalışırken, **açık tanımlama esastır**.
Bu, derleme sisteminin proje yapısını ve bağımlılıkları önceden analiz edip anlamasını
ve aksi takdirde imkansız olacak optimizasyonlar yapmasını sağlar.
Aynı açık tanımlama, şu gibi editör özelliklerinin [SwiftUI önizlemelerinin](https://developer.apple.com/documentation/swiftui/previews-in-xcode) veya [Swift Makrolarının](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/macros/) güvenilir ve öngörülebilir bir şekilde çalışmasını sağlamak için de esastır.
Xcode ve Xcode projeleri, kolaylığı sağlamak için örtüklüğü geçerli bir tasarım seçimi olarak benimsediğinden
ve Swift Package Manager bu ilkeyi devraldığından
Xcode kullanmanın zorlukları Swift Package Manager'da da mevcuttur.

> [!NOTE]
> **Tuist'in rolü**
>
> Tuist'in rolünü, örtülü tanımlanan projeleri engelleyen ve daha iyi bir geliştirici deneyimi sağlamak için açık tanımlamadan yararlanan (örn. doğrulamalar, optimizasyonlar) bir araç olarak özetleyebiliriz. Şunun gibi araçlar [Bazel](https://bazel.build) bunu derleme sistemi seviyesine indirerek daha da ileri götürür.


Bu, toplulukta nadiren tartışılan bir konu olsa da oldukça önemli bir sorundur.
Tuist üzerinde çalışırken
karşılaştıkları mevcut zorlukların şu araç tarafından çözüleceğini düşünen pek çok kuruluş ve geliştirici fark ettik [Swift Package Manager](https://www.swift.org/documentation/package-manager/),
ancak fark etmedikleri şey, aynı ilkeler üzerine inşa edildiği için
çok bilinen Git çakışmalarını hafifletse de
diğer alanlarda geliştirici deneyimini olumsuz etkiler ve projelerin optimize edilemez kalmasına neden olmaya devam eder.

Aşağıdaki bölümlerde, örtüklüğün geliştirici deneyimini ve projenin sağlığını nasıl etkilediğine dair bazı gerçek örnekleri ele alacağız. Liste kapsamlı olmasa da, Xcode projeleri veya Swift Paketleri ile çalışırken karşılaşabileceğiniz zorluklar hakkında iyi bir fikir verecektir.

## Kolaylıkların yolunuza çıkması {#convenience-getting-in-your-way}

### Paylaşılan derlenmiş ürünler dizini {#shared-built-products-directory}

Xcode, her ürün için türetilmiş veri dizininin içinde bir dizin kullanır.
Bu dizinde, derlenmiş ikili dosyalar, dSYM dosyaları ve günlükler gibi derleme çıktılarını saklar.
Bir projenin tüm ürünleri aynı dizine yerleştirildiği için,
ve bu dizin varsayılan olarak diğer hedefler tarafından bağlantı kurmak için görülebildiğinden,
**birbirine örtük olarak bağımlı hale gelen hedeflerle karşılaşabilirsiniz.**
Sadece birkaç hedef olduğunda bu bir sorun olmayabilir,
ancak proje büyüdükçe hata ayıklaması zor derleme hataları olarak ortaya çıkabilir.

Bu tasarım kararının bir sonucu olarak, birçok proje yanlışlıkla iyi tanımlanmamış bir bağımlılık grafiği ile derlenir.

> [!TIP]
> **Tuist ile örtük bağımlılıkların tespiti**
>
> Tuist, örtük bağımlılıkları tespit etmek için bir <.localized_link href="/guides/features/projects/inspect/implicit-dependencies">komut</.localized_link> sağlar. Tüm bağımlılıklarınızın açık olduğunu doğrulamak için bu komutu CI'da kullanabilirsiniz.


### Şemalardaki örtük bağımlılıkları bulma {#find-implicit-dependencies-in-schemes}

Xcode'da bir bağımlılık grafiğini tanımlamak ve sürdürmek, proje büyüdükçe zorlaşır.
Zor olmasının nedeni, `.pbxproj` dosyalarında derleme aşamaları ve derleme ayarları olarak kodlanmış olmaları,
grafiği görselleştirmek ve üzerinde çalışmak için araçların bulunmaması
ve grafikteki değişikliklerin (ör. yeni bir dinamik önceden derlenmiş çerçeve eklemek),
yukarı akışta yapılandırma değişiklikleri gerektirmesidir (ör. çerçeveyi pakete kopyalamak için yeni bir derleme aşaması eklemek).

Apple bir noktada, grafik modelini daha yönetilebilir bir hale getirmek yerine,
derleme zamanında örtük bağımlılıkları çözmek için bir seçenek eklemenin daha mantıklı olacağına karar verdi.
Bu, daha yavaş derleme sürelerine veya öngörülemez derlemelere yol açabileceğinden, bir kez daha tartışmalı bir tasarım seçimidir.
Örneğin, bir derleme, türetilmiş verilerdeki bazı durumlar nedeniyle yerel olarak başarılı olabilir,
bu durum bir [singleton](https://en.wikipedia.org/wiki/Singleton_pattern),
ancak durum farklı olduğu için CI'da derlenemez.

> [!TIP]
> Bunu proje şemalarınızda devre dışı bırakmanızı ve bağımlılık grafiğinin yönetimini kolaylaştıran Tuist gibi bir araç kullanmanızı öneririz.


### SwiftUI Önizlemeleri ve statik kütüphaneler/çerçeveler {#swiftui-previews-and-static-librariesframeworks}

SwiftUI Önizlemeleri veya Swift Makroları gibi bazı düzenleyici özellikleri, düzenlenmekte olan dosyadan bağımlılık grafiğinin derlenmesini gerektirir. Düzenleyici ile bu entegrasyon, derleme sisteminin herhangi bir örtüklüğü çözmesini ve bu özelliklerin çalışması için gerekli olan doğru çıktıları üretmesini gerektirir. Tahmin edebileceğiniz gibi, **grafik ne kadar örtük olursa, derleme sistemi için görev o kadar zorlayıcı olur**, ve bu nedenle bu özelliklerin çoğunun güvenilir bir şekilde çalışmaması şaşırtıcı değildir. Geliştiricilerden sık sık, çok güvenilmez oldukları için uzun zaman önce SwiftUI önizlemelerini kullanmayı bıraktıklarını duyuyoruz. Bunun yerine ya örnek uygulamalar kullanıyorlar ya da özelliğin bozulmasına neden oldukları için statik kütüphaneler veya betik derleme aşamaları gibi belirli yaklaşımlardan kaçınıyorlar.

### Birleştirilebilir kütüphaneler {#mergeable-libraries}

Dinamik çerçeveler daha esnek ve kullanımı daha kolay olsa da, uygulamaların açılış süresini olumsuz etkiler. Diğer yandan, statik kütüphaneler açılışı hızlandırır ancak derleme süresini etkiler ve özellikle karmaşık grafik senaryolarında kullanımı biraz daha zordur. *Yapılandırmaya bağlı olarak bunlardan birini veya diğerini seçebilseniz harika olmaz mıydı?* Apple, birleştirilebilir kütüphaneler üzerinde çalışmaya karar verdiğinde muhtemelen tam olarak bunu düşünmüştür. Ancak bir kez daha, daha fazla derleme zamanı çıkarımını derleme zamanına taşıdılar. Bir bağımlılık grafiği hakkında düşünmek zaten zorken, hedefin statik veya dinamik doğasının bazı hedeflerdeki derleme ayarlarına bağlı olarak derleme zamanında çözüleceği bir durumda bunu yapmanız gerektiğini hayal edin. Bu yapıyı güvenilir bir şekilde çalıştırırken SwiftUI önizlemeleri gibi özelliklerin bozulmadığından emin olmaya çalışırken iyi şanslar.

**Birçok kullanıcı Tuist'e birleştirilebilir kütüphaneler kullanmak isteğiyle geliyor ve bizim cevabımız her zaman aynı: Buna ihtiyacınız yok.** Hedeflerinizin statik veya dinamik doğasını oluşturma aşamasında kontrol edebilir ve derleme öncesi grafiği bilinen bir proje elde edebilirsiniz. Derleme zamanında hiçbir değişkenin çözümlenmesine gerek yoktur.

```bash
# The value of TUIST_DYNAMIC can be read from the project {#the-value-of-tuist_dynamic-can-be-read-from-the-project}
# to set the product as static or dynamic based on the value.
TUIST_DYNAMIC=1 tuist generate
```

## Açık, açık ve açık {#explicit-explicit-and-explicit}

Xcode ile geliştirme süreçlerini ölçeklendirmek isteyen her geliştiriciye veya kuruluşa önerdiğimiz, yazılı olmayan önemli bir ilke varsa, o da açıklığı benimsemeleridir. Ve eğer açıklık ham Xcode projeleriyle yönetilmesi zorsa, başka bir şey düşünmeliler, ya [Tuist](https://tuist.dev) veya [Bazel](https://bazel.build). **Ancak o zaman güvenilirlik, öngörülebilirlik ve optimizasyonlar mümkün olacaktır.**

## Gelecek {#future}

Apple'ın yukarıdaki sorunların tümünü önlemek için bir şey yapıp yapmayacağı bilinmiyor.
Xcode ve Swift Package Manager'a yerleştirdikleri sürekli kararlar, bunu yapacaklarını göstermiyor.
Örtük yapılandırmayı geçerli bir durum olarak kabul ettiğinizde,
**oradan kırılma yaratan değişiklikler yapmadan ilerlemek zordur.**
İlk ilkelere geri dönmek ve araçların tasarımını yeniden düşünmek, yıllarca yanlışlıkla derlenen birçok Xcode projesini bozabilir. Böyle bir şey olursa topluluktaki infiali hayal edin.

Apple kendini bir nevi tavuk-yumurta probleminin içinde buluyor.
Kolaylık, geliştiricilerin hızlı bir şekilde başlamasına ve ekosistemleri için daha fazla uygulama oluşturmasına yardımcı olan şeydir.
Ancak deneyimi bu ölçekte kolay hale getirme kararları,
bazı Xcode özelliklerinin güvenilir bir şekilde çalışmasını sağlamalarını zorlaştırıyor.

Gelecek bilinmediği için,
mümkün olduğunca **endüstri standartlarına ve Xcode projelerine yakın olmaya çalışıyoruz**.
Yukarıdaki sorunları önlüyoruz,
ve daha iyi bir geliştirici deneyimi sunmak için sahip olduğumuz bilgiden yararlanıyoruz.
İdeal olarak bunun için proje oluşturmaya başvurmak zorunda kalmazdık,
ancak Xcode ve Swift Package Manager'ın genişletilebilirlik eksikliği bunu tek geçerli seçenek haline getiriyor.
Ve bu aynı zamanda güvenli bir seçenek çünkü Tuist projelerini bozmak için önce Xcode projelerini bozmaları gerekecek.

İdeal olarak, **derleme sistemi daha genişletilebilir olurdu**,
ancak örtük bir dünyayla sözleşme yapan eklentilere/uzantılara sahip olmak kötü bir fikir olmaz mıydı?
İyi bir fikir gibi görünmüyor.
Bu yüzden Tuist veya [Bazel](https://bazel.build) gibi harici araçlara daha iyi bir geliştirici deneyimi sunmak için ihtiyacımız olacak gibi görünüyor.
Ya da belki Apple hepimizi şaşırtır ve Xcode'u daha genişletilebilir ve açık hale getirir...

O zamana kadar, Xcode'un kolaylığını benimseyip bununla birlikte gelen borcu üstlenmeyi mi yoksa daha iyi bir geliştirici deneyimi sunmak için bu yolculukta bize güvenmeyi mi seçmeniz gerekiyor.
Sizi hayal kırıklığına uğratmayacağız.
