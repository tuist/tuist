---
{
  "title": "İlkeler",
  "titleTemplate": ":title · Katkıda Bulunanlar · Tuist",
  "description": "Bu belge, Tuist'in geliştirilmesine yön veren ilkeleri açıklar."
}
---
# İlkeler {#principles}

Bu sayfa, Tuist'in tasarımına ve geliştirilmesine temel oluşturan ilkeleri açıklar. Projeyle birlikte gelişirler ve proje temeliyle uyumlu, sürdürülebilir bir büyümeyi sağlamayı amaçlarlar.

## Varsayılan olarak kuralları benimseyin {#default-to-conventions}

Tuist'in var olma nedenlerinden biri, Xcode'ın konvansiyonlar konusunda zayıf olması ve bunun ölçeklenmesi ve sürdürülmesi zor karmaşık projelere yol açmasıdır. Bu nedenle Tuist, basit ve özenle tasarlanmış konvansiyonları varsayılan olarak benimseyerek farklı bir yaklaşım sergiler. **Geliştiriciler bu kuralların dışına çıkabilir, ancak bu doğal hissettirmeyen bilinçli bir karardır.**

Örneğin, sağlanan genel arayüz kullanılarak hedefler arasındaki bağımlılıkları tanımlamak için bir konvansiyon vardır. Bunu yaparak Tuist, projelerin bağlama işleminin çalışması için doğru yapılandırmalarla oluşturulmasını sağlar. Geliştiricilerin bağımlılıkları derleme ayarları aracılığıyla tanımlama seçeneği vardır, ancak bunu dolaylı olarak yaparlardı ve bu nedenle aşağıdaki gibi Tuist özelliklerini bozarlar: `tuist graph` veya `tuist cache` belirli konvansiyonların takip edilmesine dayanan.

Kuralları varsayılan olarak kullanmamızın nedeni, geliştiriciler adına ne kadar çok karar verebilirsek, onların uygulamaları için özellikler üretmeye o kadar odaklanabilmeleridir. Birçok projede olduğu gibi hiçbir kuralımız olmadığında, diğer kararlarla tutarlı olmayacak kararlar vermek zorunda kalırız ve bunun sonucunda da yönetilmesi zor olan tesadüfi bir karmaşıklık ortaya çıkar.

## Manifestler tek doğru kaynaktır {#manifests-are-the-source-of-truth}

Aralarında birçok yapılandırma katmanı ve sözleşme bulunması, anlaşılması ve sürdürülmesi zor bir proje kurulumuyla sonuçlanır. Ortalama bir proje hakkında bir saniye düşünün. Projenin tanımı `.xcodeproj` dizinlerinde, CLI betiklerde (örn. `Fastfiles`) ve CI mantığı pipeline'larda yer alır. Bunlar, aralarında sözleşmeler bulunan ve sürdürmemiz gereken üç katmandır. *Projelerinizde bir şeyi değiştirdiğiniz ve bir hafta sonra release betiklerinin bozulduğunu fark ettiğiniz durumlar ne sıklıkla başınıza geldi?*

Bunu, tek bir doğru kaynak olan manifest dosyalarına sahip olarak basitleştirebiliriz. Bu dosyalar Tuist'e, geliştiricilerin dosyalarını düzenlemek için kullanabileceği Xcode projelerini oluşturmak için ihtiyaç duyduğu bilgileri sağlar. Ayrıca, yerel veya CI ortamından projeleri derlemek için standart komutlara sahip olmayı mümkün kılar.

**Tuist karmaşıklığı kendi üzerine almalı ve projelerini mümkün olduğunca açık bir şekilde tanımlamaları için basit, güvenli ve keyifli bir arayüz sunmalıdır.**

## Dolaylı olanı açık hale getirin {#make-the-implicit-explicit}

Xcode dolaylı yapılandırmaları destekler. Bunun iyi bir örneği, dolaylı olarak tanımlanan bağımlılıkların çıkarılmasıdır. Dolaylılık, yapılandırmaların basit olduğu küçük projeler için sorun olmasa da, projeler büyüdükçe yavaşlamaya veya garip davranışlara neden olabilir.

Tuist, dolaylı Xcode davranışları için açık API'ler sağlamalıdır. Ayrıca Xcode'un dolaylılığını tanımlamayı da desteklemeli, ancak bunu geliştiricileri açık yaklaşımı seçmeye teşvik edecek şekilde uygulamalıdır. Xcode'un dolaylılığını ve karmaşıklıklarını desteklemek Tuist'in benimsenmesini kolaylaştırır; bundan sonra ekipler dolaylılıktan kurtulmak için biraz zaman ayırabilir.

Bağımlılıkların tanımlanması bunun iyi bir örneğidir. Geliştiriciler bağımlılıkları derleme ayarları ve aşamaları aracılığıyla tanımlayabilirken, Tuist benimsenmesini teşvik eden güzel bir API sunar.

**API'yi açık olacak şekilde tasarlamak, Tuist'in projelerde aksi takdirde mümkün olmayacak bazı kontroller ve optimizasyonlar çalıştırmasına olanak tanır.** Ayrıca, `tuist graph`gibi, bağımlılık grafiğinin bir temsilini dışa aktaran veya `tuist cache` gibi tüm hedefleri ikili dosya olarak önbelleğe alan özellikleri etkinleştirir.

> [!TIP]
> Xcode'dan özellikleri aktarma taleplerinin her birini, kavramları basit ve açık API'lerle basitleştirme fırsatı olarak görmeliyiz.


## Basit tutun {#keep-it-simple}

Xcode projelerini ölçeklendirirken karşılaşılan ana zorluklardan biri, **Xcode'un kullanıcılara çok fazla karmaşıklık göstermesidir.** Bu nedenle, ekiplerin otobüs faktörü yüksektir ve ekipteki yalnızca birkaç kişi projeyi ve derleme sisteminin verdiği hataları anlar. Ekip birkaç kişiye güvendiği için bu kötü bir durumdur.

Xcode harika bir araçtır, ancak bunca yıllık iyileştirmeler, yeni platformlar ve programlama dilleri, basit kalmakta zorlanan yüzeyine yansımıştır.

Tuist, işleri basit tutma fırsatını değerlendirmelidir çünkü basit şeyler üzerinde çalışmak eğlencelidir ve bizi motive eder. Kimse derleme sürecinin en sonunda oluşan bir hatayı ayıklamaya veya uygulamayı cihazlarında neden çalıştıramadıklarını anlamaya zaman harcamak istemez. Xcode, görevleri temel derleme sistemine devreder ve bazı durumlarda hataları harekete geçirici adımlara dönüştürme konusunda çok zayıf kalır. Hiç *“X framework bulunamadı”* hatası aldınız mı ve ne yapacağınızı bilmediniz mi? Hata için olası kök nedenlerin bir listesini aldığımızı hayal edin.

## Geliştirici deneyiminden başlayın {#start-from-the-developers-experience}

Xcode etrafında yeniliğin eksik olmasının, veya başka bir deyişle, diğer programlama ortamlarındaki kadar çok olmamasının bir nedeni, **sorunları genellikle mevcut çözümlerden yola çıkarak analiz etmemizdir.** Sonuç olarak, günümüzde bulduğumuz çözümlerin çoğu aynı fikirler ve iş akışları etrafında dönüyor. Mevcut çözümleri denklemlere dahil etmek iyi olsa da, yaratıcılığımızı kısıtlamalarına izin vermemeliyiz.

Şöyle düşünmeyi seviyoruz: [Tom Preston](https://tom.preston-werner.com/) ifade ettiği gibi [bu podcast'te ](https://tom.preston-werner.com/): *“Evrendeki kısıtlamalar dahilinde mümkün olduğu sürece, aklınızdan geçen her şeyi kodla hayata geçirebilirsiniz; çoğu şey başarılabilir.”* Eğer **geliştirici deneyiminin nasıl olmasını istediğimizi hayal edersek**, Başarmamız sadece bir zaman meselesi. Sorunları geliştirici deneyimi perspektifinden analiz etmeye başlamak, bize kullanıcıların severek kullanacağı çözümlere götürecek benzersiz bir bakış açısı kazandırıyor.

Herkesin yaptığını takip etmeye meyilli olabiliriz, bu herkesin şikayet etmeye devam ettiği rahatsızlıklara katlanmak anlamına gelse bile. Bunu yapmayalım. Uygulamamı arşivlemeyi nasıl hayal ediyorum? Kod imzalamanın nasıl olmasını isterim? Tuist ile hangi süreçleri daha akıcı hale getirmeme yardımcı olabilirim? Örneğin, [Fastlane](https://fastlane.tools/) önce anlamamız gereken bir sorunun çözümüdür. Sorunun köküne "neden" sorularını sorarak inebiliriz. Motivasyonun nereden geldiğini daralttığımızda, Tuist'in onlara en iyi şekilde nasıl yardımcı olabileceğini düşünebiliriz. Belki çözüm Fastlane ile entegre olmaktır, ancak ödünleşimler yapmadan önce masaya sunabileceğimiz diğer eşit derecede geçerli çözümleri göz ardı etmememiz önemlidir.

## Hatalar oluşabilir ve oluşacaktır {#errors-can-and-will-happen}

Biz geliştiriciler, hataların oluşabileceğini görmezden gelme konusunda doğuştan gelen bir eğilime sahibizdir. Bunun sonucunda, yazılımları yalnızca ideal senaryoyu göz önünde bulundurarak tasarlıyor ve test ediyoruz.

Swift, onun tip sistemi ve iyi mimarlanmış bir kod bazı hataları önlemeye yardımcı olabilir, ancak hepsini önleyemez çünkü bazıları bizim kontrolümüz dışındadır. Kullanıcının her zaman internet bağlantısına sahip olduğunu veya sistem komutlarının başarılı bir şekilde döneceğini varsayamayız. Tuist'in çalıştığı ortamlar bizim kontrol ettiğimiz sandbox'lar değildir, bu nedenle bunların nasıl değişebileceğini ve Tuist'i nasıl etkileyebileceğini anlamak için çaba göstermemiz gerekir.

Kötü yönetilen hatalar kötü bir kullanıcı deneyimine yol açar ve kullanıcılar projeye olan güvenlerini yitirebilir. Kullanıcıların Tuist'in her bir parçasından, hatta onlara hataları sunma biçimimizden bile keyif almalarını istiyoruz.

Kendimizi kullanıcıların yerine koyup hatanın bize ne söylemesini beklediğimizi hayal etmeliyiz. Eğer programlama dili hataların iletildiği iletişim kanalıysa ve kullanıcılar bu hataların muhatabıysa, hatalar hedef kitlenin (kullanıcıların) konuştuğu dille yazılmalıdır. Ne olduğunu anlamak için yeterli bilgiyi içermeli, ancak alakasız bilgileri gizlemelidir. Ayrıca, kullanıcılara durumu düzeltmek için atabilecekleri adımları söyleyerek onları harekete geçirmelidir.

Ve son olarak, test senaryolarımız hata durumlarını da kapsamalıdır. Bu yalnızca hataları olması gerektiği gibi ele aldığımızdan emin olmanızı sağlamakla kalmaz, aynı zamanda gelecekteki geliştiricilerin bu mantığı bozmasını da engeller.
