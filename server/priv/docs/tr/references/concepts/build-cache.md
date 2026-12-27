---
{
  "title": "Derleme önbelleği nedir? Yerel ve uzak derleme önbellekleri açıklandı",
  "titleTemplate": ":title · Tuist",
  "description": "Bir derleme önbelleği, önceki derlemelerin çıktılarını yeniden kullanır. Xcode, Gradle ve Bazel'de yerel ve uzak derleme önbelleklerinin nasıl çalıştığı, Xcode önbelleklerinin ne olduğu ve önbelleklemenin ne zaman avantaj sağladığı."
}
---
# Derleme önbelleği nedir? {#what-is-a-build-cache}

Bir derleme önbelleği, derlenmiş nesne dosyaları, modüller, kütüphaneler veya test sonuçları gibi tek tek derleme adımlarının çıktılarını, bunları üretmek için gereken her şeyden hesaplanan bir anahtar altında depolar: kaynak dosyalar, derleyici bayrakları, bağımlılıklar, ortam ve araç zinciri sürümü. Daha sonraki bir derleme, girdileri aynı anahtarı üreten bir adıma ihtiyaç duyduğunda, derleme sistemi adımı yeniden çalıştırmak yerine depolanan çıktıyı alır. Bir **yerel derleme önbelleği** tek bir makinede bulunur ve o makinedeki sonraki derlemeleri hızlandırır. Bir **uzak derleme önbelleği** birçok makinenin okuyup yazabildiği paylaşımlı bir sunucudur; böylece bir CI işi, bir ekip arkadaşı veya bir kodlama ajanı, başkasının zaten derlediği çıktıları yeniden kullanabilir.

## Derleme önbelleği, artımlı derleme ve CI önbelleği {#build-cache-incremental-build-and-ci-cache}

Üç kavram genellikle "önbellek" olarak adlandırılır ve farklı şekilde davranırlar:

- **Artımlı derlemeler** kendi derleme dizininizde zaten bulunan çıktıları yeniden kullanır ve o dizindeki son derlemeden bu yana yalnızca değişenleri yeniden derler. Genellikle dosya zaman damgalarına veya derleme ürünleriyle birlikte tutulan bir bağımlılık grafiğine güvenirler. Dal değiştirmek, checkout'u taşımak veya temiz bir makineden başlamak bu durumu kaybeder.
- **Bir derleme önbelleği** çıktılara aynı dizinde en son neyin derlendiğine göre değil, girdilerinin içeriğine göre bakar. Bu, girdiler eşleştiği sürece çıktıların dallar, checkout'lar ve makineler arasında yeniden kullanılabilir olmasını sağlar.
- **CI dizin önbelleğe alma** (örneğin GitHub Actions'taki `actions/cache`) bir işin sonunda bir dizini kaydeder ve bir sonrakinin başında, lockfile hash'i gibi sizin seçtiğiniz bir anahtar altında geri yükler. Bu bir dosya aktarımıdır, bir derleme önbelleği değildir: derleme sistemi hala neyi yeniden derleyeceğine karar verir ve geri yüklenen bir dizin kısmen veya tamamen güncelliğini yitirmiş olabilir.

İndirilen paketler veya bir Gradle ya da Swift paket önbelleği gibi bağımlılık önbellekleri yine farklıdır: ağ getirme işlemini kaydederler, derlemeyi değil.

## Bir derleme önbelleğinin çalışması {#how-a-build-cache-works}

Önbelleğe almayı destekleyen derleme sistemleri, derlemeyi adımlara ayırır (Bazel bunlara action, Gradle ise task der) ve her biri için aynı şeyi yapar:

1. **Bir önbellek anahtarı hesapla.** Derleme sistemi, çıktıyı etkileyebilecek her girdiyi hash'ler: girdi dosyalarının içerikleri, komut satırı veya task yapılandırması, ilgili ortam değişkenleri ve araç zinciri.
2. **Anahtarı sorgula.** Önce yerel önbelleği, eğer yapılandırılmışsa uzak önbelleği kontrol eder.
3. **İsabet veya ıskalama.** Bir isabette, depolanan çıktıları indirir veya kopyalar ve adımı atlar. Bir ıskalamada, adımı çalıştırır ve izin veriliyorsa çıktıları o anahtar altında yükler.

Çoğu önbellek çıktıları **içerik adresli depolama** (CAS) içinde depolar; burada her blob, kendi içeriğinin hash'i altında ve ayrıca önbellek anahtarlarından ürettikleri çıktılara giden ayrı bir dizinle saklanır. Özdeş dosyalar yalnızca bir kez depolanır ve bir istemci indirdiğini doğrulayabilir.

Modelin katı bir gereksinimi vardır: anahtar, çıktıyı değiştiren her girdiyi içermelidir. Bir adım, derleme sisteminin bilmediği bir girdiyi, örneğin bildirilmemiş bir dosyayı, bir ortam değişkenini, geçerli saati veya makinede kurulu bir aracı okursa, önbellek mevcut girdilerle eşleşmeyen bir çıktı döndürebilir. Derleme sistemleri, yalnızca bildirilen girdilere bağlı olan adımları **hermetik**. Tersi problem daha yaygındır ve daha az tehlikelidir: mutlak bir yol veya zaman damgası gibi alakasız bir şeyi içeren bir anahtar, her makinede farklı bir anahtar üretir, bu nedenle önbellek asla isabet etmez.

## Derleme sistemlerine göre derleme önbelleklerinin çalışması {#how-it-works-per-build-system}

### derleme önbelleği {#gradle}

Bu [derleme önbelleği](https://docs.gradle.org/current/userguide/build_cache.html) Java ve Kotlin derlemesi ile test yürütme gibi önbelleklenebilir task'ların çıktılarını, task'ın türü, uygulaması, girdi özellikleri ve normalize edilmiş girdi dosyalarına göre anahtarlayarak depolar. Varsayılan olarak kapalıdır. `gradle.properties` içinde `org.gradle.caching=true` ile veya tek bir derleme için `--build-cache` ile etkinleştirin.

- **Yerel.** Yerleşik yerel önbellek, Gradle kullanıcı evindeki bir dizindir (varsayılan olarak `~/.gradle`). Derleme önbelleği açıldığında etkinleşir ve Gradle yakın zamanda kullanılmamış girdileri periyodik olarak kaldırır.
- **Uzak.** Uzak bir önbellek, `settings.gradle(.kts)` içinde, örneğin `HttpBuildCache` ile yapılandırılır. Gradle, yerel bir ıskalamada uzak önbellekten çıktıları indirir ve bir sonraki sefer için yerel olarak depolar. Uzak önbellek varsayılan olarak yüklemeleri kabul etmez; yaygın bir kurulum CI'ın göndermesine (`isPush = true` CI'da çalışırken) ve geliştirici makinelerinin yalnızca okumasına izin verir.

Gradle, önbellekten geri yüklenen bir task'ı `FROM-CACHE` olarak raporlar, bu `UP-TO-DATE`'ten farklıdır: up-to-date, Gradle'ın artımlı derlemesinin task'ın çıktılarını önbelleğe başvurmadan zaten yerinde bulduğu anlamına gelir. Yapılandırma önbelleği, task çıktılarını değil, yapılandırma aşamasının sonucunu önbelleğe alan üçüncü, ayrı bir özelliktir.

### Bazel uzak önbelleği {#bazel}

Bazel her eylemi önbelleğe alır. Eylem önbelleği, bir eylemin anahtarını (komut satırı, ortam ve girdi dosyalarının bir özetini) eylemin çıktılarına eşler ve çıktıların kendileri içerik adresli bir depoda bulunur.

- **Yerel.** Bazel, bir eylem önbelleğini ve derleme çıktılarını çıktı tabanında tutar; bu da tek bir çalışma alanında hızlı artımlı derlemeler sağlar. `--disk_cache=<path>`, aynı makinedeki çalışma alanları ve dallar arasında paylaşılan bir disk önbelleği ekler.
- **Uzak.** `--remote_cache=grpcs://…` (veya `https://…`), Bazel'i şunu uygulayan bir uzak önbelleğe yönlendirir: [Remote Execution API](https://github.com/bazelbuild/remote-apis) veya düz bir HTTP önbelleğine. `--remote_upload_local_results=false`, bir makineyi salt okunur yapar; birçok ekip geliştirici makinelerinin paylaşılan önbelleğe yazmasını bu şekilde engeller. `--remote_download_minimal` veya `--remote_download_toplevel` ("byte'lar olmadan derleme"), yerel derlemenin hiçbir zaman ihtiyaç duymadığı ara çıktıların indirilmesini önler.

Bazel ayrıca test sonuçlarını da önbelleğe alır: girdileri değişmemiş bir test, çalıştırılmadan `(cached) PASSED` olarak raporlanır. Uzak önbellek, eylemlerin uzak makinelerde de çalıştığı uzak yürütme ile aynı şey değildir; önbellek yalnızca sonuçları depolar.

### Xcode önbellekleri nelerdir? {#xcode}

Xcode, karıştırılması kolay birkaç önbellek ve dizin kullanır. Derleme sürelerini etkileyen olanlar şunlardır:

- **DerivedData** (`~/Library/Developer/Xcode/DerivedData/<Project>-<hash>/`) her projenin derleme çıktılarını, ara dosyaları, dizini, günlükleri ve çözümlenmiş Swift paketlerini barındırır. Artımlı derlemelerin yeniden kullandığı durum budur. Silinmesi güvenlidir, ancak o projenin bir sonraki derlemesi tam bir yeniden derleme olur ve dizin oluşturma ile paket çözümleme işlemleri tekrar çalışır.
- **Clang modül önbelleği** (`~/Library/Developer/Xcode/DerivedData/ModuleCache.noindex/`) içe aktarılan C ve Objective-C modülleri ile SDK çerçeveleri için önceden derlenmiş Clang modüllerini (`.pcm` dosyaları) barındırır ve projeler arasında paylaşılır. Açıkça derlenen modüller etkinleştirildiğinde, Xcode bunun yerine modülleri normal derleme görevleri olarak derler ve her projenin ara dosyalarıyla birlikte saklar. Silinmesi güvenlidir; modüller talep üzerine yeniden derlenir.
- **Derleme önbelleği** (Xcode 26 ve sonrası, varsayılan olarak DerivedData içindeki `CompilationCache.noindex`, `COMPILATION_CACHE_CAS_PATH` ile yapılandırılabilir) `COMPILATION_CACHE_ENABLE_CACHING = YES` olduğunda Swift, C ve Objective-C için içerik adresli derleme çıktılarını barındırır. Silinmesi güvenlidir; yeniden oynatılabilecek derlemeler tekrar çalıştırılır.
- **Swift Package Manager önbelleği** (`~/Library/Caches/org.swift.swiftpm/`) projeler arasında paylaşılan indirilmiş paket depolarını ve bildirimlerini barındırır. Silinmesi güvenlidir; paketler yeniden indirilir.

`~/Library/Developer` altındaki diğer büyük dizinler derleme önbellekleri değildir ancak disk alanı temizlerken sıkça karşınıza çıkar: `Xcode/Archives` arşivlenmiş uygulama derlemelerini ve hata ayıklama sembollerini barındırır (çökmeleri sembole dönüştürmek için ihtiyaç duyabileceklerinizi saklayın), `Xcode/iOS DeviceSupport` bağlı cihazların işletim sistemi sürümleri için sembolleri barındırır ve `CoreSimulator/Devices` simülatorleri ve verilerini barındırır (`xcrun simctl delete unavailable`, artık yüklü olmayan çalışma zamanları için simülatorleri kaldırır).

DerivedData, Xcode'un artımlı derleme durumudur, içerik adresli bir önbellek değildir: projenin diskteki konumuna ve dosya zaman damgalarına bağlıdır. DerivedData'yı farklı bir yoldaki bir CI önbelleğinden geri yüklemek veya dosya değişiklik zamanını değiştiren yeni bir checkout'tan sonra geri yüklemek, genellikle yine de tam bir yeniden derlemeye yol açar.

Bu **derleme önbelleği**, Xcode 26'da tanıtılan, bu sayfadaki anlamıyla Xcode'un derleme önbelleğidir. Derleme sonuçlarını girdilerinin içeriğine göre saklar ve bir isabette bunları yeniden oynatır; böylece çıktılar dal geçişlerinden ve temizlenen derleme çıktılarından sağ çıkar. Her derleme adımını değil, derlemeyi önbelleğe alır: bağlama, kaynak işleme ve betik aşamaları çalışmaya devam eder. Varsayılan olarak depo tek bir makineye yereldir ve DerivedData içinde bulunur, bu nedenle DerivedData'nın tamamını silmek onu ortadan kaldırır; yalnızca bir projenin derleme çıktılarını silmek onu korur. Xcode ayrıca derleme önbelleğini bir eklenti aracılığıyla bir uzak önbellek hizmetine bağlayabilir (`COMPILATION_CACHE_ENABLE_PLUGIN` ve `COMPILATION_CACHE_REMOTE_SERVICE_PATH`), bu da onu paylaşılan bir uzak önbelleğe dönüştürür.

Derleme önbelleğinden önce, Xcode projeleri makineler arası işleri çoğunlukla **ikili önbellekleme** yoluyla tüm modülleri: bağımlılıkları önceden derlenmiş çerçeveler veya XCFramework'ler olarak derleyerek ve kaynakları derlemek yerine bunları bağlayarak. Bu, bir derleme yerine modül düzeyinde çalışır ve projenin nasıl derlendiğini değiştirir.

## Gecikme, blob boyutu ve blob sayısı {#latency-blob-size-and-blob-count}

Bir uzak önbellek isabeti ücretsiz değildir. Bir çıktıyı getirmek, öncekini beklemek zorunda olan her istek için sabit bir gecikme ve byte'larını taşımak için gereken süreye mal olur:

**zaman ≈ R × L + S / B**

burada *R* örtüşemeyen gidiş-dönüş sayısıdır, *L* önbelleğe gidiş-dönüş gecikmesidir, *S* aktarılan byte sayısıdır ve *B* bant genişliğidir. Hangi terimin baskın olduğu, derleme sisteminin işini blob'lara nasıl böldüğüne bağlıdır:

- **Az sayıda büyük blob, bant genişliğine bağlıdır.** Kaba çıktıları depolayan önbellekler; bir Gradle görevinin paketlenmiş çıktıları veya bir ikili modül önbelleğindeki önceden derlenmiş bir framework gibi, her biri megabaytlarca veri taşıyan daha az istek yapar. 200 MB'lık bir çıktı kümesi 100 Mbit/s hızla yaklaşık 16 saniye, 1 Gbit/s hızla 2 saniyeden kısa sürer; bu durumda birkaç milisaniyelik ek gecikme neredeyse hiç fark yaratmaz.
- **Çok sayıda küçük blob gecikme süresine bağlıdır.** Bazel'in işlem başına önbelleği ve Xcode'un derleme önbelleği gibi ince taneli önbellekler, birkaç kilobaytlık blob'lar için binlerce istek yapar ve bunların çoğu yalnızca bir anahtarın var olup olmadığını sormak içindir. Aynı anda 8 istek havada olacak şekilde 2.000 arama ve 40 ms gecikme ile bir derleme, blob'ların ne kadar küçük olduğuna bakılmaksızın yalnızca gidiş-dönüşlerde yaklaşık 10 saniye bekler. 2 ms gecikme ile aynı aramalar yaklaşık yarım saniye sürer. Burada daha fazla bant genişliği yardımcı olmaz; daha yakın bir önbellek yardımcı olur.
- **Iskalamalar da bir gidiş-dönüş maliyeti gerektirir.** Iskaalayan her arama, herhangi bir işten tasarruf sağlamadan gecikme ekler. Düşük isabet oranına sahip uzak bir önbellek, derlemeyi hiç uzak önbellek kullanmamaktan daha yavaş hale getirebilir.
- **Hacim her ikisini de katlar.** Blob sayısı projenin yapısıyla birlikte artar: çok sayıda küçük modül veya hedeften oluşan bir grafik, birkaç büyük olandan daha fazla ve daha küçük çıktılar üretir. Bir projeyi bölmek paralelliği ve geçersiz kılmayı iyileştirir, ancak derlemeyi önbellek gecikmesine karşı daha hassas hale getirir.

Bir isabet, yalnızca çıktıyı getirmek onu yeniden hesaplamaktan daha hızlı olduğunda değerlidir ve bu karşılaştırma mesafeye göre değişir. Yerel olarak 50 ms süren bir derleme, aynı ağdaki bir önbellek için iyi bir isabetken, başka bir kıtadaki bir önbellek için kötü bir isabettir. Bu nedenle, uzak önbellekler için kullanılan araçlar çoğunlukla ham bant genişliğinden ziyade gecikme ve istek sayısıyla ilgilidir:

- **Önbelleği derlemelerin çalıştığı yere yakın tutun**, CI koşucularıyla aynı bölgede veya ağda ve geliştiricilere mümkün olduğunca yakın.
- **İstekleri örtüştürün.** Bazel'in Uzak Yürütme API'si varlık kontrollerini (`FindMissingBlobs`) ve küçük okumaları gruplandırır ve `--remote_max_connections` eşzamanlılığı sınırlar. Xcode'un `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` ayarı, derleme önbelleği aramalarını yürütme hatlarında çalıştırmak yerine derlemenin geri kalanıyla birlikte çalıştırır. HTTP/2, birçok isteği tek bir bağlantı üzerinden çoğullar.
- **Daha az indirin.** Bazel'in `--remote_download_minimal` seçeneği ara çıktıları atlar ve Bazel'in `--disk_cache` veya Gradle'ın yerel derleme önbelleği gibi yerel bir önbellek katmanı, ağ isteği olmadan tekrarlanan isabetleri sunar.
- **Büyük blob'ları sıkıştırın.** Bazel'in `--remote_cache_compression` seçeneği, önbellek desteklediğinde zstd kullanır; bu, bant genişliğine bağlı aktarımlara yardımcı olurken gecikmeye bağlı aktarımlar için çok az fayda sağlar.

## Yaygın hatalar {#common-pitfalls}

- **Bildirilmemiş girdiler** Bir adım, anahtarının parçası olmayan bir dosyayı, ortam değişkenini veya aracı okur. Önbellek daha sonra farklı girdilerden oluşturulmuş çıktıları döndürebilir. Gradle'da özel görevlerin her girdisini bildirin; Bazel'de eylemleri yalıtılmış tutun ve ana makine `PATH` değerinin sızmasını önlemek için `--incompatible_strict_action_env` seçeneğini kullanmayı düşünün.
- **Makineye özgü anahtarlar** Girdilere veya çıktılara gömülü mutlak yollar, kullanıcı adları ve derleme zaman damgaları anahtarların makineler arasında farklılaşmasına neden olur, bu nedenle uzak önbellek asla isabet etmez. Gradle'ın yol duyarlılığı, Bazel'in göreli yürütme yolları ve Xcode'daki Clang ve Swift önek eşleme ayarları bu farklılıkları ortadan kaldırmak için vardır.
- **Grafiğin köküne yakın değişken girdiler** Her şeyin bağımlı olduğu bir modüle bir derleme numarası, commit hash'i veya tarih damgası eklemek, her derlemede ona bağlı olan her şeyi geçersiz kılar. Değişken değerleri mümkün olduğunca geç enjekte edin, ideal olarak yalnızca sürüm derlemelerine.
- **Araç zinciri uyuşmazlıkları** Farklı derleyici, JDK veya Xcode sürümleri farklı anahtarlar üretir. Bu doğru bir davranıştır, ancak karışık sürümlere sahip bir filo etkili bir şekilde önbelleği böler.
- **Zehirlenmiş veya güvenilmeyen yazma işlemleri** Commit edilmemiş değişikliklere veya yalıtılmamış bir kuruluma sahip bir geliştirici makinesi, başkalarının yeniden kullanacağı çıktıları yükleyebilir. Birçok ekip, yalnızca güvenilir dallardaki CI'ın uzak önbelleğe yazmasına izin verir ve diğer tüm makineleri salt okunur yapar. Güvenilmeyen pull request'lerin derlemeleri, güvenilir derlemelerin okuduğu bir önbelleğe yazmamalıdır.
- **Aktarım maliyetini göz ardı etmek** Çalıştırılması 50 milisaniye süren bir adımın, uzak bir önbellekten getirilmesi daha uzun sürebilir. Bakınız [Gecikme, blob boyutu ve blob sayısı](#latency-blob-size-and-blob-count).
- **Gizli test çalıştırmaları** Test sonuçlarını önbelleğe almak testler deterministik olduğunda doğrudur, ancak bu aynı zamanda bir kez geçen kararsız bir testin çalıştırılmadan geçmeye devam etmesi anlamına da gelir. Bkz. <.localized_link href="/references/concepts/flaky-test">Kararsız test nedir?</.localized_link>.

## Bir derleme önbelleği nasıl ölçülür {#how-to-measure-a-build-cache}

Bir önbelleğin değeri, yalnızca isabet oranıyla değil, uçtan uca ne kadar tasarruf sağladığıyla ölçülür:

- **İşe göre ağırlıklandırılmış isabet oranı** Adım başına isabetleri ve ıskalamaları sayın, ancak bunları her adımın çalışmasının ne kadar sürdüğüne göre ağırlıklandırın. Ucuz adımlarda %95'lik bir isabet oranı, en yavaş derlemelerde %50'lik bir isabet oranından daha az tasarruf sağlayabilir.
- **Soğuk, sıcak ve tipik derlemeler** Boş bir önbellekle yapılan bir derlemeyi, tamamen ısınmış bir önbellekle yapılan bir derlemeyi ve insanların fiilen çalıştırdığı derlemeleri, örneğin küçük bir değişiklikten sonra bir pull request üzerindeki CI'ı karşılaştırın. Önemli olan sayı sonuncusudur.
- **Önbelleğin kendisinde geçirilen süre** İstek sayısını, gecikmeyi, baytları ve indirmeye ve yüklemeye harcanan süreyi ölçün. Bu sürenin çoğu çok sayıda küçük isteği beklemekle geçiyorsa, daha yakın bir önbellek daha fazla bant genişliğinden daha çok yardımcı olur; eğer birkaç büyük blob taşınıyorsa, bant genişliği ve sıkıştırma daha fazla önem kazanır.
- **Iskalamaların nedenleri** İki makinedeki aynı adım için önbellek anahtarlarını karşılaştırın. Gradle, `-Dorg.gradle.caching.debug=true` ile her anahtarın arkasındaki girdileri yazdırabilir, Bazel iki derleme arasında karşılaştırabileceğiniz yürütme günlükleri (`--execution_log_compact_file`) yazabilir ve Xcode, `COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS = YES` olduğunda derleme günlüğünde derleme önbelleği isabetlerini ve ıskalamalarını raporlar..

## Değmediği durumlar {#when-it-isnt-worth-it}

Bir derleme önbelleği altyapı, bir güvenlik sınırı ve yeni bir hata sınıfı ekler. Her zaman doğru araç değildir:

- **Küçük veya hızlı derlemeler** Temiz bir derleme bir dakika sürüyorsa, uzak bir önbellek çok az zaman kazandırır ve ağ gidiş-dönüşleri onu daha yavaş hale getirebilir.
- **Tasarım gereği ıskalayan derlemeler** Çoğu derleme grafikteki köke yakın bir girdiyi değiştiriyorsa, bu düzeltilene kadar önbellek yardımcı olamaz. Önce geçersiz kılmayı düzeltin; önbellek yalnızca girdileri eşleşen işleri atlar.
- **Kalıcı derleme makineleri** Aynı dal üzerindeki işler arasında derleme dizinini koruyan bir CI makinesi zaten artımlı derlemeler alır. Paylaşılan bir önbellek, makineler geçici olduğunda, çok sayıda dal olduğunda veya geliştiriciler ve CI birbirlerinin işlerini yeniden kullanması gerektiğinde yardımcı olur.
- **Henüz düzeltemediğiniz hermetik olmayan derlemeler** Ara sıra yanlış çıktılar döndüren bir önbellek, kazandırdığı zamandan daha fazla güven kaybına mal olur. Önce önbelleğe aldığınız adımları yeniden üretilebilir hale getirin veya sorunlu olanları önbelleksiz bırakın (örneğin Bazel'in `no-remote-cache` etiketiyle).
- **Yavaş veya uzak ağlar** Önbellek, derlemelerin çalıştığı yerden uzaktaysa, herkes için kullanıma sunmadan önce aktarım süresini ölçün.

## Tuist ile derleme önbellekleme {#build-caching-with-tuist}

[Tuist](https://tuist.dev) , geliştirici makinelerinin, CI'ın ve kodlama ajanlarının birbirlerinin çıktılarını yeniden kullanmasını sağlayacak şekilde her derleme sisteminin kendi önbellekleme mekanizmasına bağlanan bir uzak önbellek sağlar ve etkiyi ölçebilmeniz için isabetleri, ıskalamaları ve aktarım sürelerini kaydeder:

- <.localized_link href="/guides/features/cache/xcode-cache">Xcode önbelleği</.localized_link>, Xcode 26 veya sonraki bir sürümdeki herhangi bir Xcode projesi için Xcode'un derleme önbelleğini paylaşılan bir uzak önbelleğe bağlar.
- <.localized_link href="/guides/features/cache/module-cache">Modül önbelleği</.localized_link>, Tuist ile oluşturulan projelerde tüm modüllerin yerini önceden derlenmiş ikili dosyalarla değiştirir.
- <.localized_link href="/guides/features/cache/gradle-cache">Gradle önbelleği</.localized_link> ve <.localized_link href="/guides/features/cache/bazel-cache">Bazel önbelleği</.localized_link>, Gradle için uzak derleme önbelleği ve Bazel için Uzak Yürütme API'si önbelleği olarak hizmet eder.
- <.localized_link href="/guides/features/cache">Önbellek</.localized_link>, Elixir ve Struo dahil olmak üzere desteklenen tüm derleme sistemlerini listeler.
- [Yavaş derlemeler](https://tuist.dev/solutions/slow-builds) , bir önbellek seçmeden önce kaldırılmaya değer işleri bulmak için pratik bir kılavuzdur.
- [Derleme sistemlerinin fiziği](https://tuist.dev/blog/2026/08/25/the-physics-of-build-systems) ve [Kura](https://tuist.dev/blog/2026/09/14/kura) , Tuist'in önbelleğinden alınan ölçümlerle modül önbelleği, Xcode'un derleme önbelleği, Bazel ve Gradle arasında artefakt boyutunun ve istek hacminin nasıl farklılaştığını açıklar.
