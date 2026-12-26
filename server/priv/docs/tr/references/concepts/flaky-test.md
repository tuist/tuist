---
{
  "title": "Kararsız test nedir? Nedenleri, tespiti ve çözümleri",
  "titleTemplate": ":title · Tuist",
  "description": "Kararsız bir test aynı kod üzerinde hem geçer hem de başarısız olur. Yaygın nedenleri, Xcode, Gradle ve Bazel'de kararsız test tespitinin nasıl çalıştığını ve kararsızlığın nasıl ölçüleceğini öğrenin."
}
---
# Kararsız test nedir? {#what-is-a-flaky-test}

Kararsız test, test edilen kodda veya testin kendisinde hiçbir değişiklik olmamasına rağmen, aynı kod üzerinde çalıştırıldığında hem başarılı olan hem de başarısız olan otomatik bir testtir. Sonucu, testin kontrol edemediği zamanlama, testlerin çalıştırılma sırası, başka bir testten kalan durum, çalıştırıldığı makine veya ağ üzerinden çağırdığı bir hizmet gibi faktörlere bağlıdır. Bu nedenle kararsız bir başarısızlık, test edilen değişiklik hakkında güvenilir bir bilgi vermez; kararsız testleri maliyetli kılan da budur: herhangi biri sonuca güvenmeden önce her kırmızı sonuç araştırılmalı veya yeniden denetmelidir.

Kararsızlık her ölçekte yaygındır. Google, tüm test çalışmalarının yaklaşık %1,5'inin kararsız bir sonuç ürettiğini ve testlerinin neredeyse %16'sının bir miktar kararsızlık gösterdiğini bildirmiştir ([Google'da Kararsız Testler ve Bunları Nasıl Azaltıyoruz](https://testing.googleblog.com/2016/05/flaky-tests-at-google-and-how-we.html), 2016).

## Kararsız testler nasıl ortaya çıkar {#how-flaky-tests-show-up}

Bir testin kararsız olduğu ancak aynı girdi için her iki sonucu da ürettiğinde bilinir. Pratikte bu kanıt üç kaynaktan birinden gelir:

- **Bir çalıştırma içindeki yeniden denemeler.** Bir test başarısız olur, çalıştırıcı onu yeniden dener ve yeniden deneme başarılı olur. Bu en düşük maliyetli sinyaldir ve çoğu test çalıştırıcısı bunu üretebilir.
- **Aynı commit'in çelişen çalıştırmaları.** Aynı commit ve yapılandırma için yapılan iki CI çalıştırması, bir test için farklı sonuçlar bildirir; örneğin pull request üzerindeki bir çalıştırma ve birisi yeniden dene düğmesine tıkladıktan sonraki yeniden çalıştırma.
- **Kasıtlı tekrar.** Bir testin asla başarısız olup olmadığını görmek için art arda ve bilerek birçok kez çalıştırılması. Ekipler şüphelenilen bir kararsızlığı doğrulamak veya yeni bir testin birleştirilmeden önce kararlı olduğunu kontrol etmek için bunu kullanır.

Sonuçlar yalnızca önemli olan her şey aynı olduğunda kararsızlık kanıtı sayılır: commit, yapı yapılandırması, cihaz veya simülatör, işletim sistemi sürümü ve araç zinciri. iOS 17'de başarısız olup iOS 18'de başarılı olan bir testte, bunlardan birinde gerçek, deterministik bir hata olabilir.

## Yapı sistemine göre kararsız test tespiti nasıl çalışır {#how-it-works-per-build-system}

Her araç zinciri testleri yeniden deneyebilir ve tekrar edebilir, ancak sonuçları farklı şekillerde kaydeder ve raporlar.

### Xcode {#xcode}

`xcodebuild` ve test planları test tekrarını destekler. `-retry-tests-on-failure` başarısız olan bir testi yeniden çalıştırır, `-test-iterations <n>` kaç denemeye izin verildiğini ayarlar ve `-run-tests-until-failure` bir test başarısız olana kadar tekrar eder; bu, şüpheli bir kararsızlığı yeniden oluşturmak için kullanışlıdır. Test planları aynı seçenekleri bir test tekrar modu olarak sunar ve ayrıca gizli sıra bağımlılıklarını ortaya çıkaran testleri rastgele sırada çalıştırma seçeneği ekler.

Her deneme `.xcresult` paketinde saklanır, bu nedenle başarısız olup ardından yeniden denemede başarılı olan bir test orada görülebilir. Xcode çalıştırmalar arasında geçmişi saklamaz, bu nedenle aynı çalıştırmada hiç yeniden denenmeyen kararsızlıkları tespit etmek, aynı commit'in farklı çalıştırmalarından elde edilen sonuç paketlerinin karşılaştırılmasını gerektirir.

### Gradle {#gradle}

Gradle'ın `Test` görevi başarısız testleri kendi başına yeniden denemez.  [Test Retry eklentisi](https://github.com/gradle/test-retry-gradle-plugin) (`org.gradle.test-retry`), `Test` görevlerine `maxRetries` ve `failOnPassedAfterRetry` gibi seçeneklerle bir `retry` bloğu ekler. Başarısız olup ardından başarılı olan bir test, her iki denemesiyle birlikte test raporlarında ve JUnit XML'de görünür. Test çerçeveleri, JUnit 5'in `@RepeatedTest` özelliği gibi kendi tekrar araçlarını ekler.

Gradle'ın yapı önbelleği de kararsızlığı gizleyebilir: değişmemiş girdilere sahip önbelleğe alınabilir bir `Test` görevi, çalıştırılmak yerine önbellekten geri yüklenir, bu nedenle bir kez başarılı olan test çalıştırılmadan başarılı olmaya devam eder. Kararsızlığı ölçerken, testleri `--rerun-tasks` ile veya yapı önbelleği devre dışı bırakılarak `Test` görevini çalıştırarak çalışmaya zorlayın.

### Bazel {#bazel}

Bazel yerleşik desteğe sahiptir. Bir test hedefini `flaky = True` olarak işaretlemek, Bazel'in onu üç kez çalıştırmasını ve yalnızca her deneme başarısız olursa başarısız olarak raporlamasını sağlar. `--flaky_test_attempts` bayrağı, hedefi değiştirmeden deneme sayısını ayarlar ve hedefin sonucu, başarısız bir denemeden sonra başarılı olursa `FLAKY` olarak raporlanır. Kararsızlığı bilerek ölçmek için `--runs_per_test=<n>` bir testi birçok kez çalıştırır ve `--runs_per_test_detects_flakes`, en az bir çalıştırma başarılı olup biri başarısız olduğunda bir parçayı `FLAKY` olarak raporlar.

Bazel, test sonuçlarını yapı çıktılarıyla aynı şekilde önbelleğe alır. Aynı girdilerle başarılı olan bir test, hem yerel hem de uzak önbellekten tekrar çalıştırılmadan `(cached) PASSED` olarak raporlanır. Yeni çalıştırmalara ihtiyacınız olduğunda `--cache_test_results=no` (veya `--nocache_test_results`) kullanın. Bazel belgeleri ayrıca `flaky = True` kullanımına güvenilmesini önermez, çünkü bu, yeniden denediği hataları kalıcı olarak gizler.

### Diğer test çalıştırıcıları {#other-test-runners}

Aynı kalıp neredeyse her yerde mevcuttur: pytest `pytest-rerunfailures` eklentisine, Jest `jest.retryTimes()` işlevine sahiptir ve Elixir'ın ExUnit'i `mix test --repeat-until-failure` komutuna sahiptir ve kullanılan rastgele tohumu yazdırır, böylece sıraya bağlı bir hata `--seed` ile tekrar oynatılabilir.

## Kararsız testlerin yaygın nedenleri {#common-causes}

Açık kaynaklı projelerdeki kararsız testler üzerine ampirik bir çalışma ([Luo ve ark., FSE 2014](https://doi.org/10.1145/2635868.2635920)) asenkron bekleme, eşzamanlılık ve test sırası bağımlılığının en yaygın kök nedenler olduğunu bulmuştur. Aşağıdaki liste bunları ve ekiplerin en sık karşılaştığı diğer nedenleri kapsamaktadır.

- **Asenkron beklemeler ve sabit uyumalar.** Test, işin bitmesi için `sleep(1)` gibi sabit bir süre veya kısa zaman aşımlı bir beklentiyle bekler ve iş bazen daha uzun sürer, özellikle de yüklü bir CI makinesinde. Koşulun kendisini cömert bir üst sınırla bekleyin.
- **Eşzamanlılık.** İki iş parçacığı veya görev paylaşılan veri üzerinde yarışır ya da test bir arka plan işlemi tamamlanmadan önce iddia eder. Bu hatalar genellikle CPU sayısına ve yüke bağlıdır, bu nedenle CI'da ortaya çıkarlar ancak hızlı bir dizüstü bilgisayarda çıkmazlar.
- **Test sırası bağımlılığı ve paylaşılan durum.** Bir test, başka bir testin oluşturduğu veya temizlemeyi unuttuğu duruma güvenir: bir singleton, bir veritabanı satırı, diskteki bir dosya, `UserDefaults`, bir ortam değişkeni veya mock'lanmış bir global. Testleri rastgele sırada veya paralel olarak çalıştırmak bunu ortaya çıkarır.
- **Zaman ve tarihler.** Gerçek saati kullanan testler gece yarısında, ayın sonunda, yaz/kış saati uygulamaları geçişlerinde veya başka bir saat diliminde başarısız olur. Bunun yerine bir saat enjekte edin.
- **Tohumlanmamış rastgelelik ve sırasız koleksiyonlar.** Kaydedilmiş bir seed değeri olmayan rastgele veriler veya bir hash map ya da set'in yineleme sırasına bağlı doğrulamalar.
- **Ağ ve harici servisler.** Gerçek API'lere, paket registry'lerine veya paylaşımlı staging ortamlarına yapılan çağrılar, bu servisler yavaş olduğunda veya erişilemediğinde başarısız olur. Sınırlarda stub kullanın ve az sayıda belirli entegrasyon testi bulundurun.
- **Kaynak baskısı ve ortam durumu.** Yavaş veya aşırı yüklenmiş makineler, sıfırlanmamış bir simulator veya emulator, dolu bir disk veya başka bir işin zaten kullandığı bir port. Aynı anda birçok ilgisiz test başarısız olduğunda, testlerden önce ortamdan şüphelenin.
- **UI testleri.** Uçtan uca ve UI testleri, animasyonlar, render zamanlaması ve sistem diyaloglarıyla birlikte yukarıdaki nedenlerin çoğunu birleştirir, bu nedenle birim testlerden daha sık kararsız olurlar.

Bir değişiklikten sonra tutarlı bir şekilde başarısız olan bir test kararsız değildir; bu bir regresyondur. Kararsız etiketi, aynı kod üzerinde her iki sonucu da üretmiş testler için ayrılmalıdır.

## Düzeltme, yeniden deneme ve karantinaya alma {#fixing-retrying-and-quarantining}

Ekipler genellikle üç yanıtı birleştirir ve bunları ayrı tutmak faydalı olur:

- **Düzelt** nedenini. Testin değerini geri kazandıran tek yanıt budur. Kaydedilen denemeler, hata mesajları ve başarısız olan her çalıştırmanın koşulları, nedene işaret eden kanıtlardır.
- **Yeniden dene** pipeline'ları akışta tutmak için. Yeniden denemeler faydalı bir tespit sinyalidir, ancak genel geçer yeniden denemeler sorunu gizler ve başarısız olan her çalıştırmaya makine zamanı ekler. Başarılı olan bir yeniden deneme, sessizce atılmak yerine yine de kararsız bir sonuç olarak kaydedilmelidir.
- **Karantinaya al** bilinen bir kararsız testi, düzeltilene kadar merge'leri engellemesini durdurmak için. Karantinaya alınan bir test ya hala çalışır ve hataları yok sayılır (sessize alınır) ki bu kanıt üretmeye devam eder, ya da hiç çalışmaz (atlanır) ki bu kapsamını kaldırır. Karantinanın bir sahibi ve bir çıkış koşulu olması gerekir, aksi takdirde karantinaya alınan testler birikir ve kapsam sessizce daralır.

## Kararsızlık nasıl ölçülür {#how-to-measure-flakiness}

Kararsızlığı yalnızca pipeline başına değil, test başına takip edin:

- **Kararsızlık oranı.** Bir testin çalıştırmalarında kararsız bir sonuç üretenlerin oranı: başarısızlığı takip eden başarılı bir yeniden deneme veya aynı commit ve konfigürasyonun başka bir çalıştırmasıyla çelişen bir sonuç.
- **Etki.** Bir testin kaç pipeline'ı, pull request'i veya merge kuyruğu girişini engellediği veya yavaşlattığı ve yeniden denemelerinin ne kadar makine zamanı tükettiği. Her pipeline'da çalışan düşük kararsızlık oranına sahip bir test, nadiren çalışan çok kararsız bir testten daha maliyetli olabilir.
- **Trend.** Yeni kararsız testlerin, eskiler düzeltilenden daha hızlı mı tanıtıldığı. Yeni veya değiştirilen testleri merge edilmeden önce birkaç kez tekrarlamak, birçok kararsızlığı kaynağında yakalar.

Bir testin kararlı olduğunu doğrulamak sezgilerin öne sürdüğünden daha fazla çalıştırma gerektirir. Bir testin başarısız olma olasılığı *p* her çalıştırmada ise, en az bir hata görme olasılığı *n* çalıştırmada 1 − (1 − p)ⁿ'dir. Zamanın %1'inde başarısız olan bir test için 10 çalıştırma onu yalnızca zamanın yaklaşık %10'unda yakalar ve %95 güvenle yakalamak için yaklaşık 300 çalıştırma gerekir. Birkaç başarılı yeniden çalıştırma, bir düzeltmenin işe yaradığına dair zayıf bir kanıttır.

## Değmediği durumlar {#when-it-isnt-worth-it}

Her kararsız test bir araştırma hak etmez ve her ekibin kararsız test araçlarına ihtiyacı yoktur:

- **Düşük değerli testler.** Kararsız bir test diğer testlerin zaten sağladığı kapsamı çoğaltıyorsa, onu silmek doğru düzeltme olabilir. Kimsenin güvenmediği bir test zaten hiçbir kapsam sağlamaz.
- **Altyapı sorunları.** Hatalar tek bir makinede, runner imajında veya günün belirli bir saatinde yoğunlaştığında, ortamı düzeltmek testleri tek tek düzeltmekten daha ucuzdur.
- **Küçük, hızlı suite'ler.** Hızlı bir suite'e ve bilinen bir kararsız teste sahip küçük bir ekip için, paylaşımlı bir not ve bu hafta yapılacak bir düzeltme bir takip sisteminden daha iyidir. Suite, katkıda bulunanların sayısı veya pipeline sayısı, kimse için hangi hataların gürültü olduğunu hatırlamayı imkansız hale getirdiğinde, özel tespit ve karantina karşılığını verir.
- **Kritik yollar** Karantina, ödemeleri, veri bütünlüğünü veya güvenliği koruyan testler için doğru bir araç değildir. Bu testler, rahatsız edici olsa bile düzeltilene kadar süreci engellemelidir.

## Tuist ile kararsız test tespiti {#flaky-test-detection-with-tuist}

[Tuist](https://tuist.dev) Xcode, Gradle, Bazel, Elixir ve diğer desteklenen entegrasyonlardan gelen her test denemesini kaydeder; aynı kod üzerinde hem yeniden denemelerde hem de desteklenen entegrasyonlar için aynı commit'in CI çalıştırmalarında başarısız olup geçtiğinde testi kararsız olarak işaretler ve ekiplerin bilinen kararsız testleri düzeltilene kadar manuel olarak veya otomasyonlar aracılığıyla susturmasına ya da atlamasına olanak tanır. Destek ve gereksinimler araç zincirine göre farklılık gösterir:

- <.localized_link href="/guides/features/test-insights/flaky-tests">Kararsız testler</.localized_link>, tespit, karantina ve yeni testlere stres testi uygulanmasının nasıl çalıştığını her araç zinciri için ayrı bir kılavuzla açıklar.
- <.localized_link href="/guides/features/test-insights">Test İçgörüleri</.localized_link>, test sonuçlarının kaydedilmesini temel düzeyde ele alır.
- [Testlerim kararsız](https://tuist.dev/solutions/flaky-tests) Bir ekip olarak kararsız testleri teşhis etmek ve kontrol altına almak için pratik bir kılavuzdur.

İlgili referans: <.localized_link href="/references/concepts/build-cache">Derleme önbelleği nedir?</.localized_link>, önbelleğe alınmış test sonuçlarının kararsızlıkla nasıl etkileşime girdiği dahil.
