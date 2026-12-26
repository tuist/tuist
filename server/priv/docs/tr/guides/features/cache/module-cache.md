---
{
  "title": "Modül önbelleği",
  "titleTemplate": ":title · Önbellek · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Modül Önbelleği ile derlenmiş ikili dosyaları önbelleğe alın ve ekibiniz genelinde paylaşın."
}
---

# Modül önbelleği {#module-cache}

> [!ÖNEMLİ]
> **Gereksinimler**
>
> - Bir <.localized_link href="/guides/features/projects">oluşturulan proje</.localized_link>. Modül önbelleği, Tuist'in arka planda tuttuğu proje grafiğini okur `Project.swift` hedeflerin hash değerini oluşturmak ve ikili dosyalarını değiştirmek için

Tuist Modül Önbelleği, modüllerinizi ikili dosyalar (`.xcframework`s) olarak önbelleğe alıp farklı ortamlar arasında paylaşarak derleme sürelerini optimize etmenin güçlü bir yolunu sunar. Bu yetenek, önceden oluşturulan ikili dosyalardan yararlanmanıza olanak tanıyarak tekrarlanan derleme ihtiyacını azaltır ve geliştirme sürecini hızlandırır. Önbelleğin yavaş bir derlemenin hangi kısmını ortadan kaldırdığını öğrenmek için bkz. [Yavaş derlemeler](https://tuist.dev/solutions/slow-builds).

> [!TIP]
> **Xcode önbelleği ile birleştirin**
>
> Modül önbelleği ile <.localized_link href="/guides/features/cache/xcode-cache">Xcode önbelleği</.localized_link> birbirini tamamlar çünkü farklı ayrıntı düzeylerinde çalışırlar. Modül önbelleği, tüm modülleri önceden derlenmiş `.xcframework`s ile değiştirir; Xcode önbelleği ise derleme sırasında derleme çıktılarını yeniden kullanır.
>
> Derleme önbelleği ayarları modül önbelleği hash değerlerinin bir parçası değildir, bu nedenle Xcode önbelleğini açıp kapatmak zaten hazırladığınız ikili dosyaları korur. Xcode 27 ve sonraki sürümlerde, bununla birlikte gelen ön ek eşleme ayarları hash'lenir. Bkz. <.localized_link href="/guides/features/cache/xcode-cache#module-cache-hashes">modül önbelleği hash değerleri</.localized_link>.

## Hazırlama {#warming}

Tuist verimli bir şekilde <.localized_link href="/guides/features/projects/hashing">hash değerlerini kullanır</.localized_link> . Bu verileri kullanarak, bu hedeflerden türetilen ikili dosyaları derler ve bunlara benzersiz tanımlayıcılar atar. Grafik oluşturma sırasında Tuist, orijinal hedefleri karşılık gelen ikili sürümleriyle sorunsuz bir şekilde değiştirir.

Bu işlem, *"hazırlama,"* olarak bilinir ve yerel kullanım için veya Tuist aracılığıyla ekip arkadaşları ve CI ortamlarıyla paylaşmak üzere ikili dosyalar üretir. Önbelleği hazırlama süreci basittir ve basit bir komutla başlatılabilir:

```bash
tuist cache
```

Komut, süreci hızlandırmak için ikili dosyaları yeniden kullanır.

Bir ikili dosya yüklenemezse, komut yine de geri kalanını yükler, ardından sıfır olmayan bir durumla çıkar ve yüklenmeyen hedefleri listeler. Tekrar denemek için `tuist cache` komutunu tekrar çalıştırın: yerel önbellekte bulduğu ikili dosyaları kontrol eder ve uzak önbellekte olmayanları yükler, böylece önce yerel önbelleği temizlemeniz gerekmez. Yalnızca yerel önbellekte depolamak için `--no-upload` ikili dosyaları yalnızca yerel önbellekte saklamak için

### xcodebuild wrapper kullanma {#xcodebuild-wrapper}

Uygulama derlemeniz özel bir araç zinciri seçmek için bir wrapper kullanıyorsa, önbelleği ısıtırken `TUIST_XCODEBUILD_PATH` değişkenini aynı yürütülebilir dosyanın mutlak yolu olarak ayarlayın:

```bash
TUIST_XCODEBUILD_PATH="$PWD/scripts/custom xcodebuild" tuist cache
```

Tuist wrapper'ı doğrudan çalıştırır. Tüm argümanları `xcodebuild`'e `"$@"` ile iletin. Yalnızca wrapper'ı değiştirmek mevcut önbelleğe alınmış ikili dosyaları geçersiz kılmaz.

### Hedef seçimi {#destination-selection}

Kullanın `--destination simulator` veya `--destination device` tek bir hedef için önbelleğe almak, oluşturmak ve test etmek için:

```bash
tuist cache --destination simulator
tuist generate --destination simulator
tuist test --destination simulator

tuist cache --destination device
tuist generate --destination device
tuist test --destination device -- -destination 'platform=iOS,id=DEVICE_IDENTIFIER'
```

Varsayılan değer `all`, hedefleriniz tarafından desteklenen Mac Catalyst de dahil olmak üzere her hedefi korur. Daha sonraki bir `tuist cache` önbelleğe alınmış dilimleri yeniden kullanır ve yalnızca eksik SDK'ları derler. Normal oluşturma, gerekli dilimlerden herhangi biri eksikse bir modülün kaynaklarını korur.

Kısıtlı oluşturma, kaynak hedefleri seçilen hedefle sınırlar ve makrolar dahil olmak üzere yerel macOS hedeflerini korur. Kısıtlı modların hiçbirinde Mac Catalyst bulunmaz. Tüm hedefleri geri yüklemek için `--destination all` ile yeniden oluşturun.

`tuist test --destination` yalnızca seçilen hedefin dilimlerini kullanır ve indirir, böylece bir simülatör test çalıştırması yalnızca simülatöre özel veya tam bir hazırlamadan gelen ikili dosyaları kullanabilir. Şuraya iletilen hedef `xcodebuild` sonra `--` eşleşmezse ve `--destination device` bir cihaz gerektirir `-destination`. Seçici test karmaları hedefe bağlı değildir, bu nedenle farklı `--destination` değerlerine sahip çalıştırmalar test sonuçlarını paylaşır.

Dilim bazlı önbellekleme iOS ve macOS'u destekler. SDK'nın standart setinden daha az mimariyi derleyen bir dilim, örneğin `EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64`, kendi mimarileri altında önbelleğe alınır ve yalnızca ayarları aynı mimarileri hariç tutan derlemeler tarafından kullanılır. Tuist bu ayarları projenin ve hedeflerin derleme ayarlarından ve xcconfig dosyalarından ve `XCODE_XCCONFIG_FILE`. Değerlendiremediği mimari ayarları, örneğin diğer derleme ayarlarına referans veren değerler, tam yapı önbelleklemesini korur; diğer platformlar ve desteklenmeyen ürünler de böyledir. Eski modül önbellekleme her zaman tam yapıları indirir ve `--destination all` ısıtma sırasında gerektirir.

### Uzak karşıya yükleme kabulü {#remote-upload-admission}

Modern modül önbellekleme REAPI kullanır. Yoğun bir önbellek, karşıya yüklemeyi `RESOURCE_EXHAUSTED`ile geçici olarak reddettiğinde, Tuist gecikme ekleyerek geri çekilir, standart `google.rpc.RetryInfo` minimum gecikmelere uyar ve sınırlı bir bekleme bütçesi içinde yeniden dener. Karşıya yükleme kabulü, çağrı başına en fazla altı yeniden denemeye izin verir. Her blob karşıya yükleme işlemi, varlık kontrolleri, toplu karşıya yüklemeler ve akış yazmaları arasında tek bir 60 saniyelik kümülatif geri çekilme bütçesini paylaşır; eşzamanlı beklemelerin her biri bütçeyi tüketir, bu nedenle tekrarlanan reddetmeler kuyruktaki her bloğa bir dakikalık yeniden deneme süresi tanımaz. Başarılı aktarımlar bu bütçeyi tüketmez ve bütçe bittiğinde iptal edilmez. Eylem sonucu yayınlamanın kendi sınırlı bütçesi vardır. Üstel gecikme bir saniyeden başlar ve orantılı gecikme eklemeden önce 30 saniyeye doğru büyür. Bir sunucunun gerekli gecikmesi kalan bütçeyi aşarsa, Tuist talimat verilenden daha erken yeniden denemek yerine başarısız olur. İptal, geri çekilmeyi kesintiye uğratır ve önbellek okumaları, aşırı yüklemenin oluşturmayı durdurmaması için kısa yeniden denemeleri korur.

Bu varsayılanlar, yeniden deneme ipuçları olmayan eski Kura sürümlerine de yardımcı olur. Daha uzun yeniden denemeler geçici çekişmeyi emer, sürekli aşırı yüklenmeyi değil: [önbellek eşzamanlılık sınırı](#cache-concurrency-limit) sınırını düşürün veya reddetmeler devam ederse sunucu kapasitesini artırın. Bakınız: [Kura karşıya yükleme boyutlandırması](https://github.com/tuist/tuist/blob/main/kura/README.md#upload-admission-and-sizing) pod belleği tahminleri ve kabul ölçütleri için.

### Yapılandırma seçimi {#configuration-selection}

Önbelleği ısıtırken `--configuration`, Tuist kullanılacak derleme yapılandırmasını aşağıdaki sırada seçer:

1. The [`defaultConfiguration`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist/generationoptions/defaultconfiguration) ayarlanan `Project.Options.generationOptions`, varsa.
2. Aksi takdirde, varyantının ilk derleme yapılandırması `debug`, ada göre alfabetik olarak sıralanır.

Belirli bir yapılandırma için önbelleği ısıtmak üzere, açıkça iletin:

```bash
tuist cache --configuration Release
```

## Kullanım {#usage}

Varsayılan olarak, Tuist komutları proje oluşturmayı gerektirdiğinde, varsa bağımlılıkları otomatik olarak önbellekteki ikili eşdeğerleriyle değiştirir. Ayrıca, odaklanılacak hedeflerin bir listesini belirtirseniz, Tuist ayrıca bağımlı hedefleri de varsa önbelleğe alınmış ikili dosyalarıyla değiştirir. Farklı bir yaklaşımı tercih edenler için, belirli bir bayrak kullanarak bu davranışı tamamen devre dışı bırakma seçeneği vardır:

::: code-group
```bash [Project generation]
tuist generate # Only dependencies
tuist generate Search # Dependencies + Search dependencies
tuist generate Search Settings # Dependencies, and Search and Settings dependencies
tuist generate --cache-profile none # No cache at all
```

```bash [Testing]
tuist test
```
<!-- -->
:::

> [!WARNING]
> İkili önbellekleme, uygulamayı bir simülatörde veya cihazda çalıştırma ya da testleri çalıştırma gibi geliştirme iş akışları için tasarlanmış bir özelliktir. Yayın derlemeleri için tasarlanmamıştır. Uygulamayı arşivlerken, kaynaklarla birlikte bir proje oluşturmak için `--cache-profile none`.

## Önbellek profilleri {#cache-profiles}

Tuist, proje oluştururken hedeflerin önbelleğe alınmış ikili dosyalarla ne kadar agresif bir şekilde değiştirileceğini kontrol etmek için önbellek profillerini destekler.

- Yerleşik profiller:
  - `only-external`: yalnızca harici bağımlılıkları değiştirir (sistem varsayılanı)
  - `all-possible`: mümkün olduğunca çok hedefi değiştirir (dahili hedefler dahil)
  - `none`: asla önbelleğe alınmış ikili dosyalarla değiştirmez

Bir profili `--cache-profile` seçin `tuist generate`:

```bash
# Built-in profiles
tuist generate --cache-profile all-possible

# Custom profiles (defined in Tuist Config)
tuist generate --cache-profile development

# Use config default (no flag)
tuist generate

# Focus on specific targets (implies all-possible)
tuist generate MyModule AnotherTarget

# Disable binary replacement entirely
tuist generate --cache-profile none
```

> [!NOTE]
> **Kullanımdan kaldırılan bayrak**
>
> The `--no-binary-cache` bayrak kullanımdan kaldırıldı. Şunun yerine `--cache-profile none` kullanın. Kullanımdan kaldırılan bayrak, geriye dönük uyumluluk için hâlâ çalışmaktadır.

Etkin davranış çözümlenirken öncelik sırası (yüksekten düşüğe):

1. `--cache-profile none`
2. Hedef odağı (hedefleri şuraya iletme: `generate`) → profil `all-possible`
3. `--cache-profile <value>`
4. Yapılandırma varsayılanı (ayarlanmışsa)
5. Sistem varsayılanı (`only-external`)

## Desteklenen ürünler {#supported-products}

Tuist tarafından yalnızca aşağıdaki hedef ürünler önbelleğe alınabilir:

- Çatılar (statik ve dinamik), şuna bağlı test destek çatıları dahil: [XCTest](https://developer.apple.com/documentation/xctest) veya Swift Testing
- Kütüphaneler (statik ve dinamik), XCTest veya Swift Testing'e bağlı test destek kütüphaneleri dahil
- Paketler
- Swift Makroları

Test paketleri modül önbelleğinin dışında kalmaya devam eder. Bu, `unitTests` ve `uiTests` hedefleri ikili dosyalar olarak önbelleğe alınmaz, ancak testlerin bağımlı olduğu normal çatı ve kütüphane hedefleri, XCTest veya Swift Testing'e bağlansalar bile önbelleğe alınabilir.

Önbelleğe alınan kütüphane `.xcframework`ler, oluşturulan projelerin bunları içe aktarmak için ihtiyaç duyduğu meta verileri korur; buna, kaynak hedef ortak üstbilgileri bildiriyorsa Swift modülleri ve ortak C/Objective-C üstbilgileri de dahildir.

> [!NOTE]
> **Yukarı akış bağımlılıkları**
>
> Bir hedef önbelleğe alınamaz olduğunda, yukarı akış hedeflerini de önbelleğe alınamaz hâle getirir. Örneğin, bağımlılık grafiğiniz `A > B`, A'nın B'ye bağımlı olduğu durumda, B önbelleğe alınamazsa A da önbelleğe alınamaz olur.

## Analitik {#analytics}

Açın **Modül Önbelleği → Modüller** sık ıskalaması olan modülleri bulmak için proje panonuzda. İyileştirmek istediğiniz ortamı seçin, örneğin **CI**, ve bir tarih aralığı. Genel bakış, önbellek isabetlerini, ıskalamaları ve ıskalaması olan modülleri gösterir; bir modülü açmak, geçmişini ve her gözleme atanan nedeni gösterir.

The **Iskalamalar** açılır menüsü, bir neden için bir sayı ve açıklama seçer. Grafik, dört nedenin dağılımını gösterir. Bir modülün sayfasında, geçmişin **Neden** filtresini kullanarak tekil oluşumları inceleyin. Tanımı için bir neden rozetinin üzerine gelin veya klavyeyle odaklayın.

### Iskalaması nedenleri {#miss-reasons}

| Neden | Ne anlama gelir |
| --- | --- |
| **Değişti** | Modülün kendi karşılaştırılan girdileri değişti. Bunlara dosya karmaları, derleme ayarları, çözümlenmiş yapılandırma ve derleyici tanımlayıcısı dahildir. Kaynak düzenlemesi yalnızca olası nedenlerden biridir. |
| **Yukarı Akış** | Modülün kendi karşılaştırılan girdileri aynı kalırken, bağımlılığının veya harici paketinin karması değişti. Modülün kaynak dosyalarına dokunulmamış olabilir. |
| **Soğuk** | Karşılaştırılacak daha önceki bir modül gözlemi yok veya bildirilen girdiler ıskalamayı açıklamıyor ve daha önceki uzak kullanılabilirliğe dair uygun bir kanıt yok. Soğuk, modülün hiçbir zaman önbelleğe alınmadığını kanıtlamaz. |
| **Tahliye Edildi** | Tam önbellek anahtarı daha önce aynı projede aynı kayıtlı önbellek uç noktasında bir uzak isabetine sahipti, ancak şimdi ıskalıyor. |

Şu şekilde etiketlenen ıskalamalar için **Tahliye Edildi**, artefakt daha önce uzak önbellekten indirilmiş ancak bu kez yeniden kullanılamamıştır. Tahliye muhtemel nedendir, ancak erişim veya indirme hataları da ıskalamayı açıklayabilir. Tuist bu etiketi yalnızca daha önceki bir uzak isabeti bulduğunda atar; önceki ıskalamalar ve yerel isabetler yeterli değildir.

Örneğin:

| Senaryo | Sınıflandırma |
| --- | --- |
| Daha önceki bir gözlem veya uygun bir uzak isabeti olmadan ıskalayan bir modül | Soğuk |
| A değişir; B, A'ya ve C, B'ye bağımlıdır; üç anahtar da değişir | A Değişti; B ve C Yukarı Akış |
| Kaynaklar ve ayarlar değişmeden, ısıtma işleminden sonra derleyici sürümü değişir | Her iki gözlem de derleyici girdilerini bildirdiğinde, etkilenen ıskalamalar Değişti olarak işaretlenir |
| Tam bir anahtar uzaktan indirilir, ardından artefaktı tahliye edildikten sonra ıskalar | Tahliye Edildi, daha önceki isabet bir kanıt olarak nitelendirildiğinde |
| Bir anahtar tekrar tekrar ıskalar ve hiçbir zaman başarılı bir şekilde ısıtılmaz | Soğuk olarak kalabilir |

Nedenler gözlemleri tanımlar; bir anahtara eklenmiş kalıcı etiketler değildir. Örneğin, bir derleyici yükseltmesinden sonraki ilk ıskalama Değişti olabilirken, o yeni anahtar için daha sonraki bir ıskalama, uzakta kullanılabilir olarak hiç gözlemlenmemişse Soğuk olabilir.

### Önbellek isabet oranını iyileştirme {#improving-cache-hit-rate}

1. **Tutarlı bir temel seçin.** CI ve temsili bir tarih aralığı ile başlayın. Modülleri ıskalamalara göre sıralayın, ardından isabet oranlarını, bağımlıları ve derleme maliyetlerini göz önünde bulundurun. Sıkça ıskalanan, maliyetli bir bağımlılığı düzeltmek, küçük bir modülün isabet oranını iyileştirmekten daha fazla zaman kazandırabilir. Bir değişiklik yaptıktan sonra aynı ortamı ve benzer iş yüklerini karşılaştırın.
2. **Değişti ıskalamalarını araştırın.** İlgili çalıştırmaları açın ve tam anahtarlarını ve bildirilen girdilerini karşılaştırın. Isıtma ve tüketme işlerini hedeflenen Xcode/derleyici sürümü, yapılandırma ve hedefler üzerinde hizalayın. Kasıtlı değişikliklerden sonra tekrar ısıtın. Değişken oluşturulan dosyalar veya ortama bağlı ayarlar aksi takdirde kararlı olan modülleri geçersiz kılıyorsa, bu girdileri araştırın. İkili uyumluluğu etkileyen girdileri karmada tutun.
3. **Yukarı Akış ıskalamalarını değişen bağımlılığa kadar takip edin.** Doğrudan değişikliği bulmak için geçmişini inceleyin. Ortaya çıkan anahtarları ısıtmak yeniden kullanımı geri kazandırabilir. Sık sık değişen bir uygulama birçok maliyetli bağımlıyı geçersiz kılıyorsa, aşağıda açıklandığı gibi daha küçük modüller veya kararlı arayüzler değerlendirin [Verimlilik](#efficiency).
4. **Soğuk ıskalamaları için ısıtma kapsamını kontrol edin.** Isıtmanın gerekli modülleri seçtiğini, tüketen işin yapılandırmasını ve ortamını kullandığını ve artefaktları başarıyla yüklediğini doğrulayın. Gerçek CI işleri tarafından kullanılan tam anahtarları kontrol edin. Isıtma ve tüketme farklı anahtarlar talep ediyorsa, önbelleğin tahliye edildiğini varsaymadan önce karma girdilerini inceleyin. Modülün kaynakları değişmemiş olsa bile, daha önce başarılı bir yükleme olmadan tekrarlanan ıskalamalar mümkündür.
5. **Tahliye Edildi ıskalamaları için kanıtı kullanın.** Tüketen çalıştırmanın anahtarını ve uç noktasını doğrulayın, ardından tüketen çalıştırmanın önbellek uyarılarını ve ısıtma işinin yükleme sonucunu inceleyin. Uygun olduğunda saklama veya tahliyeyi kontrol edin. Gerekli artefaktları yeniden ısıtın ve sonraki bir isabeti doğrulayın. Hala ıskalıyorlarsa, ilgili çalıştırma bağlantılarını ve günlüklerini destek ekibiyle paylaşın.

Bir karma karşılaştırması için, ısıtmak ve tüketmek niyetinde olduğunuz yapılandırmayı kullanarak bunu her ilgili ortamda çalıştırın:

```bash
tuist hash cache --configuration Debug --verbose
```

Modülün tam karmasını ve bileşen bloğunu karşılaştırın. Komutu aynı değişmemiş makinede tekrarlamak normalde aynı sonucu vermelidir; bir uyumsuzluğu araştırmak için gerçek ısıtma ve tüketme ortamlarını karşılaştırın. Her iki komutun da önbelleği isabet etmesi gerekmez. Bakınız <.localized_link href="/guides/features/projects/hashing#debugging">hash tanılama</.localized_link> daha fazla kontrol için.

## Verimlilik {#efficiency}

İkili önbelleğe alma ile sağlanabilecek verimlilik düzeyi büyük ölçüde grafik yapısına bağlıdır. En iyi sonuçları elde etmek için şunları öneririz:

1. Çok iç içe geçmiş bağımlılık grafiklerinden kaçının. Grafik ne kadar sığsa, o kadar iyidir.
2. Bağımlılıkları uygulama hedefleri yerine protokol/arayüz hedefleriyle tanımlayın ve uygulamaları en üst hedeflerden bağımlılık enjeksiyonu ile sağlayın.
3. Sık değiştirilen hedefleri, değişme olasılığı daha düşük olan daha küçük hedeflere bölün.

Yukarıdaki öneriler <.localized_link href="/guides/features/projects/tma-architecture">Modüler Mimari</.localized_link>, yalnızca ikili önbelleğe almanın değil, aynı zamanda Xcode'un yeteneklerinin de faydalarını en üst düzeye çıkarmak için projelerinizi yapılandırmanın bir yolu olarak önerdiğimiz

## Önerilen kurulum {#recommended-setup}

Şu işlemleri yapan bir CI işi bulundurmanızı öneririz: **ana dalda her commit'te çalışır** ve önbelleği ısıtır. Bu, önbelleğin her zaman `main`  değişikliklerine ait ikili dosyaları içerdiğini garanti eder, böylece yerel ve CI dalları bunların üzerine artımlı olarak derleme yapar.

> [!TIP]
> **Önbellek ısıtmayı izole tutun**
>
> Çalıştırın `tuist cache` komutunu, oluşturulan çalışma alanına bağlı sonraki adımlar olmadan özel bir CI adımında çalıştırın. Çünkü `tuist cache` çalışma alanını önbellek oluşturma amacıyla değiştirdiğinden, çalışma alanına ihtiyaç duyan tüm CI adımları `tuist generate` temiz ve kullanılabilir bir çalışma alanı elde etmek için önce çalışmalıdır.

> [!TIP]
> **Önbellek ısıtma ikili dosyaları kullanır**
>
> The `tuist cache` komutu ayrıca ısıtmayı hızlandırmak için ikili önbelleği kullanır.

Aşağıda yaygın iş akışlarından bazı örnekler verilmiştir:

### Bir geliştirici yeni bir özellik üzerinde çalışmaya başlar {#a-developer-starts-to-work-on-a-new-feature}

1. Şuradan yeni bir dal oluşturur: `main`.
2. Şunu çalıştırır: `tuist generate`.
3. Tuist en son ikili dosyaları `main` şuradan çeker ve bunlarla projeyi oluşturur.

### Bir geliştirici değişiklikleri uzak depoya iter {#a-developer-pushes-changes-upstream}

1. CI hattı `xcodebuild build` veya `tuist test` komutlarını projeyi derlemek veya test etmek için çalıştırır.
2. İş akışı en son ikili dosyaları `main` şuradan çeker ve bunlarla projeyi oluşturur.
3. Ardından projeyi artımlı olarak derleyecek veya test edecektir.

## Yapılandırma {#configuration}

### Önbellek eşzamanlılık sınırı {#cache-concurrency-limit}

Ayarla `TUIST_CACHE_CONCURRENCY_LIMIT` pozitif bir tam sayı olarak ayarlayarak hem indirmeleri hem de yüklemeleri sınırlayın. Örneğin, ısınma işlemlerinde küçük, kendi sunucunuzda barındırılan bir önbellek üzerindeki yükü azaltmak için:

```bash
TUIST_CACHE_CONCURRENCY_LIMIT=2 tuist cache
```

Ayarlanmadığında, REAPI yüklemeleri sekiz aktarım görevi kullanır. İndirmeler, herhangi bir blob ByteStream gerektirdiğinde sekiz, yalnızca toplu iş planlarında ise 32 kullanır. Eski HTTP önbellek yolu 100 varsayılanını kullanır; bu varsayılan REAPI için geçerli değildir. Daha önce belgelenmiş olanlar da dahil olmak üzere geçersiz değerler `none`, sınırları kaldırmak yerine varsayılanları korur. Varsayılanları geri yüklemek için `unset TUIST_CACHE_CONCURRENCY_LIMIT` kullanarak varsayılanları geri yükleyin.

Sınırlar işlemler veya CI işleri arasında genel olarak değil, aktarım işlemi başına uygulanır. İki sınırı olan üç eşzamanlı ısınma işlemi, aynı önbelleğe karşı altı yükleme aktif hale getirebilir. Tüketici işleri, varsayılan indirme paralelliğini korumak için değişkeni ayarlanmamış olarak bırakabilir.

### Önbellek ısınma geçici dizini {#cache-warm-scratch-directory}

Varsayılan olarak, `tuist cache` derleme ara dosyaları ve birleştirilmiş önbellek yapımları için geçici bir çalışma dizini oluşturur ve önbellek ısınma işlemi bittiğinde bu dizini kaldırır. Bu dosyaları sizin yönettiğiniz bir dizin altında tutmak için `TUIST_CACHE_WARM_SCRATCH_DIRECTORY`.

Yol mutlak veya geçerli çalışma dizinine göreli olabilir. Tuist, dizin mevcut değilse onu oluşturur. Zaten mevcutsa, boş bir dizin olmalıdır.

Bu ortam değişkeni ayarlandığında, Tuist komut tamamlandıktan sonra dizini ve içeriğini olduğu gibi bırakır. Çağıran, bir sonraki önbellek ısınma işleminden önce dizini temizlemekten sorumludur. Değişken ayarlanmadığında, Tuist geçici bir dizini kullanmaya ve kaldırmaya devam eder.

Yabancı bir derleme hedefinin ısınması gerektiğinde, Tuist çağıran tarafından sahiplenilen bir geçici dizini reddeder. Yabancı derleme komut dosyaları kendi çıktı konumlarını kontrol ettiğinden, Tuist bu çıktıların geçici dizin içinde kalmasını garanti edemez.

### Kod kapsamı {#code-coverage}

Modül önbelleğinden gelen bir hedef önceden derlenmiş bir ikili dosyadır ve bir test çalıştırması, kodunu yalnızca bu ikili dosya kapsam sayaçlarıyla derlenmişse ölçer. Bu bölüm, önbelleğin kapsamı nasıl işlediğini açıklar; kapsamı uçtan uca kurmak için bkz. <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">Kod Kapsamı</.localized_link>. Projeniz için kapsamı şurada açın: `Tuist.swift`:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            coverage: .coverage(enabled: true)
        )
    )
)
```

Şununla `enabled`, her komut ve her ortam, projenizin kendi hedefleri için önbelleğin enstrümante edilmiş bir varyantını okur, böylece CI üzerindeki tek bir ısınma işlemi hem CI hem de yerel makineler için hizmet verir:

| Komut | Projenizin hedefleri | Harici paketler |
| --- | --- | --- |
| `tuist cache` (Debug yapılandırması) | Enstrümante edilmiş ikili dosyaları ısıtır | Düz ikili dosyaları ısıtır |
| `tuist cache` (Release yapılandırması) | Düz ikili dosyaları ısıtır | Düz ikili dosyaları ısıtır |
| `tuist hash cache` | Enstrümante edilmiş anahtarları yazdırır | Düz anahtarları yazdırır |
| `tuist generate` | Enstrümante edilmiş ikili dosyaları okur | Düz ikili dosyaları okur |
| `tuist test` | Enstrümante edilmiş ikili dosyaları okur | Düz ikili dosyaları okur |

Seçenek, Xcode'un Debug olarak değerlendirdiği her yapılandırmaya uygulanır. Release derlemeleri hiçbir zaman enstrümante edilmez. Tuist ayrıca bu yapılandırmalarda profil çalışma zamanını da bağlar (`CLANG_COVERAGE_MAPPING_LINKER_ARGS`), bu nedenle kapsam toplamayan derlemeler yine de enstrümante edilmiş ikili dosyaları bağlar ve otomatik olarak oluşturduğu şemaların test eyleminde ve sizin tanımladığınız şemaların test eyleminde kapsamı açar; `coverage` ayarlanmamış bırakılır.

Tanımladığınız bir şema, kendisi kapsam ayarlamadığı sürece seçeneği takip eder: `.options(coverage: false)` onu kapalı tutar ve `.options(coverage: true)` seçenek ne derse desin onu açık tutar. Test planları kapsama kendileri karar verir ve `-enableCodeCoverage` Xcode'daki gibi bir çalıştırmayı yine de geçersiz kılar. Kapsam toplamadan enstrümante edilmiş ikili dosyaları okuyan bir çalıştırma normal şekilde derlenir ve test edilir. Bir çalıştırma kapsam topladığında ancak projenizin hedefleri önbellekten düz ikili dosyalar olarak geldiğinde, Tuist kapsamlarının ölçülmediğine dair bir uyarı verir.

The `TUIST_COVERAGE_ENABLED` ortam değişkeni (`1` veya `0`) öncelik kazanır `coverage: .coverage(enabled:)`. Önbelleği hazırlayan komutlar ve onu okuyan komutlar aynı fikirde olsun diye, onu tek bir komut için değil, CI iş akışı gibi tüm bir ortam için ayarlayın.

`prefixMapping` (bkz. <.localized_link href="/guides/features/cache/xcode-cache#coverage-with-prefix-mapping">Xcode önbelleği</.localized_link>) kendi geçersiz kılma seçeneğine sahiptir: `TUIST_COVERAGE_PREFIX_MAPPING` ortam değişkeni (`1` veya `0`) öncelik kazanır `coverage: .coverage(prefixMapping:)`.

Geçersiz kılmayı kapalı konuma getirmek, kapsama açıkken hazırlanan bir önbelleğin doldurmadığı düz varyantı okur, bu yüzden bu hedefler kaynaktan derlenir. Release hazırlığı her zaman düz ikili dosyaları hazırlar.

> [!ÖNEMLİ] DEĞERLERİ HER YERDE AYNI TUTUN
> `enabled` ve `prefixMapping` projenizin hedeflerinin derleme ayarlarını ve önbellek anahtarlarını ve test hedeflerinin seçici test karmalarını değiştirin. Önbelleği paylaşan her makinede aynı değere ayarlayın ve bunları ortamdan türetmeyin (örneğin şuradan: `Environment.isCI`): CI ve yerel makineler arasındaki farklı bir değer onlara farklı anahtarlar verir. Ortam değişkenleri için de aynı durum geçerlidir: şununla yapılan bir çalıştırma `TUIST_COVERAGE_ENABLED=0` , kapsama açık olan çalıştırmaların ikili dosyalarını veya seçici test sonuçlarını yeniden kullanmaz.

Şunları unutmayın:

- Enstrümantasyonlu ikili dosyalar daha büyüktür: statik arşivler ve dinamik kütüphaneler için yaklaşık %20-30. Debug derlemeleri aynı hızda çalışır.
- Xcode'un kapsama raporu, bu seçenekle veya seçenek olmadan önbellekten gelen kodu asla göstermez. Tuist'in kapsama yüklemesi bunu ölçer. Xcode'da bir hedefin kapsamını görmek için, onu şununla odaklayın: `tuist generate <target>` , böylece kaynaktan derlenir.

## Sorun Giderme {#troubleshooting}

### Hedeflerim için ikili dosyaları kullanmıyor {#it-doesnt-use-binaries-for-my-targets}

Şundan emin olun: <.localized_link href="/guides/features/projects/hashing#debugging">karmaları deterministiktir</.localized_link> ortamlar ve çalıştırmalar arasında. Bu durum, proje ortama referanslar içeriyorsa, örneğin mutlak yollar aracılığıyla ortaya çıkabilir. Şunu kullanabilirsiniz: `diff` komutunu, şunun ardışık iki çağrısı tarafından oluşturulan projeleri karşılaştırmak için `tuist generate` veya ortamlar ya da çalıştırmalar arasında karşılaştırabilirsiniz.

Ayrıca hedefin doğrudan veya dolaylı olarak şuna bağımlı olmadığından emin olun: <.localized_link href="/guides/features/cache/module-cache#supported-products">önbelleğe alınamayan bir hedef</.localized_link>.

### Eksik semboller {#missing-symbols}

Kaynaklar kullanılırken Xcode'un derleme sistemi Derived Data aracılığıyla açıkça bildirilmemiş bağımlılıkları çözebilir. Ancak ikili önbelleğe güvenildiğinde bağımlılıklar açıkça bildirilmelidir; aksi takdirde semboller bulunamadığında derleme hataları alınması muhtemeldir. Bu durumu hata ayıklamak için şunu kullanmanızı öneririz: <.localized_link href="/guides/features/projects/inspect/implicit-dependencies">`tuist inspect dependencies --only implicit`</.localized_link> komutunu ve örtük bağlantıdaki gerilemeleri önlemek için onu CI'da ayarlamanızı öneririz.
