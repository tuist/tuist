---
{
  "title": "Grafana",
  "titleTemplate": ":title | Entegrasyonlar | Kılavuzlar | Tuist",
  "description": "Tuist derleme sağlığını, sürelerini ve önbellek tasarruflarını Grafana'da izleyin ve ekibiniz için uyarılar yapılandırın."
}
---

# Grafana entegrasyonu {#grafana}

Tuist veri kaynağı, süreler, hata sayıları ve önbelleğe alma yoluyla bildirilen tasarruf edilen süreler dahil olmak üzere Grafana'da derleme, test ve önbellek ölçümlerini kullanmanıza olanak tanır. Ekibinizin önem verdiği projeler ve ölçümler etrafında panolar oluşturun veya Tuist ölçümlerini şirketinizin mevcut panolarındaki diğer veri kaynaklarıyla birleştirin. Ekibinizin derlemeler yavaşladığında veya hatalar arttığında haberdar olması için Grafana'nın uyarı kurallarını ve bildirim kanallarını kullanın.

## Kullanılabilir ölçümler {#metric-definitions}

Tablolar okunabilir etiketleri ve sorgu tanımlayıcılarını listeler. Derleme sağlığı sorguları `metric` alanındaki tanımlayıcıyı kullanır; derleme ve test süresi sorguları `average`, `p50`, `p90` veya `series` alanındaki `p99`.

### Derleme sayıları ve güvenilirlik

| Metrik | Tanımlayıcı | Ne ölçer |
| --- | --- | --- |
| Derleme sayısı | `builds` | Kaydedilen derleme sayısı. |
| Başarılı derlemeler | `successful_builds` | Başarıyla tamamlanan derlemeler. |
| Başarısız derlemeler | `failed_builds` | Başarısız olan derlemeler. |
| İptal edilen derlemeler | `cancelled_builds` | İptal edildi olarak kaydedilen derlemeler. Bakınız [derleme sistemi farklılıkları](#build-systems). |
| Derleme başarı oranı | `success_rate` | Başarılı ÷ (başarılı + başarısız), yüzde olarak. |
| Başarısız veya yavaş derlemeler | `builds_needing_attention` | Derleme başına bir kez sayılan başarısız veya yavaş derlemeler. |

### Derleme ve test süreleri

| Metrik | Tanımlayıcı | Ne ölçer |
| --- | --- | --- |
| Ortalama süre | `average` | Seçilen çalıştırmaların ortalama süresi. |
| Medyan süre | `p50` | Çalıştırma sürelerinin 50. yüzdelik dilimi. |
| 90. persentil süresi | `p90` | Çalıştırmaların %90'ının bu değerde veya altında kaldığı süre. |
| 99. yüzdelik dilim süresi | `p99` | Çalıştırmaların %99'unun bu değerde veya altında kaldığı süre. |
| Yavaş derleme eşiği | `slow_build_threshold` | 90. yüzdelik dilim süresi veya milisaniye cinsinden sabit sınırınız. |

Test süresi ölçümleri, Tuist'te kaydedilen test çalıştırmalarını kullanır. Yavaş derleme eşiği yalnızca derlemeler için geçerlidir: bir derleme, süresi bu eşiği aştığında yavaş kabul edilir. İptal edilen derlemeler ayrı olarak sayılır ve derleme başarı oranından hariç tutulur.

### Önbellek tasarrufları

| Metrik | Tanımlayıcı | Ne ölçer |
| --- | --- | --- |
| Kümülatif görev süresi tasarrufu (Gradle) | `cache_work_avoided` | Önbellek isabetleri sayesinde kaçınılan tahmini görev yürütme süresinin toplamı. |
| Kümülatif görev süresini raporlayan derlemeler | `cache_work_avoided_samples` | Tam bir tahmine sahip derlemeler. |
| Raporlanan önbellek süresi tasarrufu | `cache_time_saved` | Raporlanan geçen süre tasarruflarının toplamı. |
| Önbellek süresi tasarrufunu raporlayan derlemeler | `cache_time_saved_samples` | Geçerli bir tasarruf değerine sahip derlemeler. |

Gradle eklentisi, yerel ve uzak görev önbellek isabetleri için kaçınılan tahmini işi otomatik olarak raporlar. Önbelleğe alınan her görev için, görevin geri yükleme süresini Gradle tarafından saklanan orijinal yürütme süresinden çıkarır (minimum sıfır olacak şekilde). Derleme tahmini bu değerleri toplar. Paralel görevler çakışabilir, bu nedenle bu kümülatif görev süresidir, geçen derleme süresi tasarrufu değil. Güncel ve atlanan görevler hariç tutulur.

Görev önbellek isabeti olmayan bir derleme sıfır raporlar. Önbelleğe alınan herhangi bir görev orijinal zamanlamasına sahip değilse, telemetri eksikse veya özel meta veri haritasında yer yoksa, eklenti tahmini atlar. Eski eklenti sürümleri ve diğer derleme sistemleri bunu raporlamaz. Kapsamı kontrol etmek için raporlama sayısını toplam derleme sayısı ile karşılaştırın.

Raporlanan geçen süre tasarrufları `tuist.cache_time_saved_ms` meta verilerinden gelir. Bu metrik, otomatik tahminden ayrı kalır.

Hiçbir derleme bunları raporlamadığında önbellek tasarruflarının bir değeri yoktur. Struo şu anda bu ölçümü kaydetmemektedir. Önbellek isabet ve ıskalama oranları bu veri kaynağı üzerinden kullanılamaz.

### Tablolar

Bu tanımlayıcılar, sorgunun `queryType` alanının değerleridir.

| Tablo | Sorgu türü | İçerik |
| --- | --- | --- |
| İş yüküne göre sağlık | `buildWorkloads` | Derleme sayısı, başarı oranı, medyan ve 90. yüzdelik dilim süresi. |
| Hata kategorileri | `buildFailureReasons` | Hata kategorisine göre tüm hatalar ve sayıları. |
| Son başarısız derlemeler | `buildRecentFailures` | Tuist bağlantılarıyla birlikte son 100 hata. |

Son hatalar başlangıç zamanını, süreyi, kullanıcıyı, dalı ve istenen görevleri içerir. Hata kategorileri şunlardır: `verification`, `infrastructure_tooling` ve `unknown`.

İş yükü özetleri ve dal/iş yükü değer listeleri en fazla 1000 değer döndürür. Derleme sağlığı değişken sorguları son 90 günü kullanır; eski Gradle değişken sorguları mevcut geçmiş pencerelerini korur. Bazel, araç tarafından raporlanan derleme kullanıcısını gösterir. Diğer entegrasyonlar, raporlama kimlik bilgisiyle ilişkili hesabı gösterir. Kayıtlı bir kullanıcı olmadığında, geçmiş Bazel ve Struo çalıştırmaları ile proje kimlik bilgileriyle raporlanan Struo çalıştırmaları Bilinmiyor olarak görünür.

Eşleşen hataları bulmak için Derleme Çalıştırmalarındaki Hata kategorisi filtresini kullanın. Kategori, derleme ayrıntılarında anlamını açıklayan bir bilgi ipucuyla birlikte görünür; varsayılan genel bakış ve Derleme Çalıştırmaları tabloları mevcut sütunlarını korur. Başarılı, iptal edilmiş ve tamamlanmamış derlemelerin hata kategorisi yoktur. Gradle'ın Önbellek Analizi kartı ve derleme ayrıntıları Kümülatif görev süresi tasarrufunu gösterir; araç ipucu tahmini ve paralel görevlerin etkisini açıklar. Önbellek widget'ı, seçilen aralığı aynı filtreleri kullanarak hemen önceki aynı uzunluktaki dönemle karşılaştırır. Karşılaştırmalar nötrdür: daha büyük bir toplam daha fazla derlemeyi yansıtabilir. Eksik önceki tahminler karşılaştırma göstermez; kayıtlı bir sıfır taban çizgisi, yüzde yerine mutlak artışı gösterir.

## Standart pano {#what-you-can-query}

İçe aktar [derleme sağlığı panosu](https://github.com/tuist/tuist/blob/main/grafana-datasource/src/dashboards/build-health.json), ardından veri kaynağınızı ve projenizi seçin. Derleme sayısını, başarı oranını, medyan ve 90. yüzdelik dilim sürelerini, yavaş derleme eşiğini, nötr bir başarısız veya yavaş derleme sayısını, gruplandırılmış önbellek tasarruflarını ve raporlama kapsamını ve üç hata ile iş yükü tablosunu içerir. Gerekirse diğer kullanılabilir metrikler için paneller ekleyin. Otomatik yavaş eşiği, seçilen dönemin kendi 90. yüzdelik dilimidir; bunun üzerindeki derlemeler mutlaka bir gerilemeyi göstermez. Süre hedefi uyarıları için sabit bir eşik belirleyin. Önbellek panelleri, Gradle'ın otomatik kümülatif görev süresi tahminini kapsamının yanında önceliklendirir, ardından kendi kapsamlarının yanında açıkça raporlanan geçen süre tasarrufları gelir.

## Derleme sistemleri {#build-systems}

Derleme sağlığı sorguları ve standart pano Bazel, Cargo, Struo, Gradle ve Xcode'u destekler. Tuist, derleme sistemini projenizden seçer. Karma projeler şu anda derleme sağlığı sorguları veya standart pano tarafından desteklenmemektedir.

| Derleme sistemi | İş yükü | İptal raporlama | Önbellek tasarrufları |
| --- | --- | --- | --- |
| Bazel | Komut | Çıkış kodu 8, `run` hariç | Özel üst veri gerektirir |
| Cargo | Komut | Ayırt edilmez; sayı sıfırdır | Geçen süre tasarrufları özel üst veri gerektirir; önlenen derleyici işi geçen süre tasarrufu değildir |
| Struo | Komut türü | Kaydedilmiş iptal nedeni | Kaydedilmedi |
| Gradle | Görev grubu | Bildirilen iptaller | Otomatik önlenen iş tahmini; geçen süre tasarrufları özel üst veri gerektirir |
| Xcode | Şema | Ayırt edilmez; sayı sıfırdır | Özel üst veri gerektirir |

İşlem kayıtları ve tamamlanmamış çalıştırmalar hariçtir. Bazel; build, test, run ve coverage komutlarını içerir. Struo; sonlandırılmış build, test ve genel çalıştırmaları içerir. Cargo; `build` gibi build komutlarını içerir, `check` ve `test-build`; eski test çalıştırma raporları build sağlığından hariçtir. Cargo'daki son hatalar, varsa kayıtlı başlangıç zamanını kullanır, yoksa ekleme zamanına döner; eksik süreler sıfır yerine kullanılamaz olarak kalır.

Gradle görevleri; enstrümanlı testler, birim testleri, lint/checks, assemble/package veya Diğer şeklinde, bu öncelik sırasına göre gruplandırır. Her build bir iş yüküne aittir. Özel üst veriler Xcode, Bazel, Cargo ve Gradle için iş yüklerini geçersiz kılabilir.

### Hata kategorileri

| Kategori | Anlam | Kaydedilmiş kanıt |
| --- | --- | --- |
| `verification` | Kod derleme, bağlama, testler veya kontrollerde başarısız oldu. | Gradle doğrulama veya derleme istisnaları ve bilinen başarısız görev türleri; Xcode derleyici ve bağlayıcı sorunları; Bazel yapılandırılmış sıfır olmayan derleyici/test işlemi sonuçları; Cargo kayıtlı başarısız rustc derlemeleri; Struo test hataları veya derleme, bağlama, test, lint veya check olarak açıkça bildirilen başarısız işlemler. |
| `infrastructure_tooling` | Araçları, bağımlılıkları veya ortamı başarısız olduğu için build normal şekilde çalıştırılamadı. | Gradle yapılandırma, bağımlılık çözümleme, giriş/çıkış veya bellek hataları; Bazel yapılandırılmış altyapı hataları ve [belgelenmiş çıkış kodları](https://bazel.build/run/scripts); Struo altyapı işlem hataları. |
| `unknown` | Rapor, hatayı sınıflandırmak için yeterli kanıt içermiyor. | Keyfi komutlar, eksik tanılar ve yapılandırılmış kanıtı olmayan eski raporlar. |

Build betiklerindeki hatalar dahil olmak üzere Gradle yapılandırma aşaması hataları, görev yürütmesi devam edemediği için altyapı/araçlar altında gruplandırılır.

Açık kategori üst verisi veya kaydedilmiş başarısız bir rustc derlemesi olmayan Cargo hataları `unknown` olarak kalır; yalnızca başarısız bir `check` veya `test-build` komutu bir doğrulama hatası olduğunu kanıtlamaz. Cargo görev yeniden kullanım sayaçları ve tahmini önlenen derleyici işi, hiçbir zaman geçen süre önbellek tasarrufu veya Gradle'ın kümülatif görev süresi ölçütünü sağlamaz.

Açık `tuist.failure_category` üst verisi otomatik sınıflandırmayı geçersiz kılar. Aksi takdirde, bir build'de her ikisi de oluştuğunda altyapı kanıtı doğrulamaya göre önceliklidir. Başarısız bir keyfi betik, bir derleyici veya test hatası olarak varsayılmaz. Geçmiş raporlar Tuist'in zaten depoladığı kanıtları kullanabilir, ancak yeni raporlayıcı alanları eksik bilgileri geri doldurmaz. Otomatik raporlayıcı üst verisi, mevcut 20 girişlik özel üst veri sınırı içindeki kullanılabilir alanı kullanır.

`buildFailureReasons` yanıtı uyumluluk için `all` satırını korur. Standart gösterge panosu bu toplamı Hata kategorileri grafiğinden filtreler ve toplam hataları ayrı gösterir. Eski `gradleFailureReasons` sorgusu orijinal üç kategori satırını korur.

## Sorgu seçenekleri {#query-options}

Sayısal sorgular şu `queryType` değerlerini kullanır:

| Sorgu | Sorgu türü |
| --- | --- |
| Derleme sağlığı | `buildHealth` |
| Xcode derleme süreleri | `buildDuration` |
| Test süreleri | `testDuration` |

`resultMode` alanı, sonuçların nasıl döndürüleceğini kontrol eder:

| Sonuç | Değer | Davranış |
| --- | --- | --- |
| Zaman serisi | `series` | Her aralık için bir değer. |
| değerlendirme penceresi boyunca tek bir değer için veya bir zaman serisini tek bir değere indirgemek için. Tüm dönem modunda süre sorguları için bir seri seçin. | `total` | Aralıktaki tüm çalıştırmalardan hesaplanan tek bir değer. |

Filtre etiketleri şu sorgu alanlarıyla eşleşir:

| Filtre | Sorgu alanı | Geçerli olduğu yer |
| --- | --- | --- |
| Ortam | `environment` | Tüm sorgular |
| Dal | `gitBranch` | Derleme sağlığı sorguları ve tabloları |
| İş yükü | `workload` | Derleme sağlığı sorguları ve tabloları |
| Durum | `status` | Derleme sağlığı sorguları, tabloları ve Xcode süreleri |
| Şema | `scheme` | Xcode derleme ve test süreleri |
| Veri kaynağını ekleyin ve şunları ayarlayın: | `configuration` | Xcode derleme süreleri |
| Derleme türü | `category` | Xcode derleme süreleri |

Ortam değerleri `any`, `ci` (otomatik derlemeler) ve `local` olabilir. Durum değerleri `success`, `failure` ve derleme sağlığı sorguları için `cancelled` olabilir; tüm durumları dahil etmek için değeri boş bırakın. Derleme türü değerleri `clean` ve `incremental` olabilir; her ikisini de dahil etmek için değeri boş bırakın.

Boş derleme sağlığı aralıkları sıfır sayıma sahiptir ve ortalama süre, süre yüzdelik dilimi veya başarı oranı değeri içermez. Yavaş derleme eşiği yine de seçilen tam aralığı kullanır. Ayrı test süresi sorgusu, boş zaman serisi aralıkları için sıfır döndürür. Tüm dönem yüzdelik dilimleri, aralık yüzdelik dilimlerinden ziyade çalıştırmalardan hesaplanır. Derleme sağlığı yüzdelik dilimleri tam toplama kullanır; ayrı Xcode ve test süresi sorguları ise yaklaşık yüzdelik dilimler kullanır.

Derleme sağlığı zaman serileri, görünür kalması için seçilen aralığın başlangıcına kısmi bir ilk kova yerleştirir. Eski Gradle sorguları orijinal kova zaman damgalarını korur.

Tüm sorgular 366 güne kadar olan tarih aralıklarını kabul eder. Sınırları ve zaman damgaları farklıdır:

| Sorgu | Kullanılan zaman damgası | Aralık sınırları |
| --- | --- | --- |
| Derleme sağlığı: Xcode, Bazel, Cargo, Gradle | Kayıt ekleme zamanı | Başlangıcı içerir, bitişi içermez |
| Derleme sağlığı: Struo | Çalıştırma başlangıç zamanı | Başlangıcı içerir, bitişi içermez |
| Xcode derleme süreleri | Kayıt ekleme zamanı | Başlangıcı ve bitişi içermez |
| Test süreleri | Kaydedilen çalışma süresi | Başlangıcı ve bitişi içerir |

### Pano değişkenleri

Projeler ve desteklenen filtreler için pano değişkenlerini kullanın. Dal ve iş yükü değişkenleri şu sorguları kullanır:

| Değişken | Sorgu |
| --- | --- |
| Dal | `buildBranches account/project` |
| İş yükü | `buildWorkloads account/project` |

Filtreler tam olarak bir değer kabul eder. Dal ve iş yükü değişkenleri için Tüm seçeneğinin özel değerini `__tuist_all__` olarak ayarlayın. Diğer filtreler yerleşik Herhangi biri seçeneğini veya boş bir değeri kullanır. Çoklu seçimler ve düzenli ifadeler desteklenmez.

## Özel meta verileri raporlama {#custom-metadata}

Xcode, Bazel, Cargo ve Gradle derlemeleri şu isteğe bağlı meta veri değerlerini kabul eder:

| Anahtar | Kabul edilen değer |
| --- | --- |
| `tuist.workload` | Varsayılan gruplandırmayı değiştiren bir iş yükü adı. |
| `tuist.failure_category` | `verification` veya `infrastructure_tooling`. |
| `tuist.cache_work_avoided_ms` | Yalnızca Gradle. 365 güne kadar tam sayı milisaniye cinsinden otomatik olarak raporlanan işten kaçınma tahmini. |
| `tuist.cache_time_saved_ms` | 0 ile 31.536.000.000 (365 gün) arasında tam sayı milisaniye. |

Bunları derleme entegrasyonunuzun özel meta veri yapılandırması aracılığıyla sağlayın:

```json
{
  "custom_metadata": {
    "values": {
      "tuist.workload": "Release verification",
      "tuist.failure_category": "verification",
      "tuist.cache_time_saved_ms": "12000"
    }
  }
}
```

Önbellek tasarruflarını yalnızca o derleme için geçen süre ölçümünüz veya belgelenmiş bir tahmininiz varsa raporlayın. Görevler eşzamanlı çalışırken yalnızca önbellek isabetleri ve kümülatif görev süreleri geçen tasarrufları belirleyemez. Eksik önbellek tasarrufları bilinmez kalır. Eksik hata kategorisi meta verileri, aşağıda açıklandığı gibi kayıtlı kanıtlara geri döner [Derleme sistemleri](#build-systems). Veri saklama süresi değişmemiştir.

## Uyarılar ve Slack {#alerts-and-slack}

Sayısal bir metrik içeren Grafana tarafından yönetilen bir uyarı kuralı oluşturun. Örneğin:

| Metrik | Tanımlayıcı | Örnek koşul |
| --- | --- | --- |
| Derleme başarı oranı | `success_rate` | %99'un altında |
| Başarısız derlemeler | `failed_builds` | Sıfırın üzerinde |
| 90. persentil süresi | `p90` | Ekibinizin süre sınırının üzerinde |

Kullanın **değerlendirme penceresi boyunca tek bir değer için veya bir zaman serisini tek bir değere indirgemek için. Tüm dönem modunda süre sorguları için bir seri seçin.** Sabit proje ve filtre değerleri kullanın. Arka plan uyarı değerlendirmesi sırasında pano değişkenleri kullanılamaz.

- Uyarılar için sayısal sorgular kullanın. Bir iş yükünü izlemek için bir derleme sağlığı sorgusunu o iş yüküne göre filtreleyin.
- Derleme olmayan veya raporlanan önbellek tasarrufu bulunmayan aralıklar için kuralın veri yok davranışını ayarlayın.
- Şunu yapılandırın:

Slack iletişim noktası [ve kuralı Grafana'nın bildirim politikası aracılığıyla ona yönlendirin. Grafana bildirimleri gönderir ve Slack kimlik bilgilerini saklar.](https://grafana.com/docs/grafana/latest/alerting/configure-notifications/manage-contact-points/integrations/configure-slack/) Mevcut panoları yükseltme

## Mevcut süre panelleri sorgularını, filtrelerini, seri adlarını ve birimlerini korur. Kaydedilen Gradle sağlık panelleri ve değişkenleri de çalışmaya devam eder. {#upgrading}

Paylaşılan derleme sağlığı sorgularını kullanmak için standart panoyu ayrı olarak içe aktarın. Mevcut panolar otomatik olarak geçirilmez. Paylaşılan sorgular, derleme sağlığı uç noktalarını sağlayan bir Tuist sunucusu gerektirir; mevcut süre sorguları eski sunucularla da çalışmaya devam eder.

Gereksinimler

## Grafana 10.4 veya daha yenisi. {#requirements}

- Grafiklerini oluşturmak istediğiniz projeleri ve metrikleri okuma iznine sahip bir Tuist belirteci. Bakınız
- Kimlik doğrulama [Kimlik Doğrulama](#authentication) Kimlik doğrulama

## Kimlik Doğrulama {#authentication}

Panolar ve arka plan uyarı değerlendirmesi için bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> kullanın. Derleme ölçümleri için `project:builds:read` ve test süreleri için `project:tests:read` yetkisi verin ve grafiklerini oluşturmak istediğiniz projelere erişimi kısıtlayın. Yalnızca kullandığınız ölçümlerin kapsamları gereklidir. Bir tane oluşturmak için <.localized_link href="/guides/server/authentication#creating-an-account-token">belirteç oluşturma talimatlarını</.localized_link> izleyin.

Entegrasyon ayrıca kendi projesi için mevcut proje belirteçlerini ve kullanıcının okuma izinlerine sahip <.localized_link href="/guides/server/authentication#as-a-user">kullanıcı erişim belirteçlerini</.localized_link> de kabul eder. Kullanıcı erişim belirteçleri kısa ömürlüdür. Grafana, sağladığınız belirteci saklar ve onu yenilemez veya yerel Tuist oturum açma bilgilerinizi yeniden kullanmaz; süresi dolduğunda onu değiştirin. Hesap belirteçleri, bir kullanıcının oturum açma oturumundan bağımsız olarak proje erişimini, izinleri ve son kullanma tarihini kontrol etmenize olanak tanır.

## Veri kaynağını ekleyin ve şunları ayarlayın: {#configuration}

Alan

| Kaydedilen ayar | Notlar | Sunucu URL'si |
| --- | --- | --- |
| Sunucu URL'si | `jsonData.url` | Varsayılan değer `https://tuist.dev`. |
| Tuist bearer belirteci, şifrelenmiş olarak saklanır. | `secureJsonData.apiToken` | Seçin |

Kaydet ve test et **bağlantıyı kontrol etmek için. Grafana erişilebilir projeleri listeler, ardından ilk projeye karşı derleme ve test okuma izinlerini kontrol eder.** Kurulum

## Grafana kataloğundan {#installation}

### Yayınlandıktan sonra, diğer tüm veri kaynakları gibi şuradan kurun: {#from-the-grafana-catalog}

Bağlantılar → Yeni bağlantı ekle → Tuist **Bağlantılar → Yeni bağlantı ekle → Tuist**, veya `grafana-cli plugins install tuist-metrics-datasource` ile.

### 90. persentil süresi {#before-it-is-published-self-hosted-grafana}

Eklenti, katalogda onaylanana kadar imzasızdır. Kendi barındırdığınız bir örnekte şunlardan birini yapabilirsiniz:

- **İmzasız kullanıma izin ver** — `tuist-metrics-datasource` eklentisini `allow_loading_unsigned_plugins` listesine ekleyin (veya `GF_PLUGINS_ALLOW_LOADING_UNSIGNED_PLUGINS=tuist-metrics-datasource` yapın) ve derlenen eklentiyi eklentiler dizinine kopyalayın.
- **Özel olarak imzalayın** örnekleriniz için — `npm run sign -- --rootUrls https://grafana.example.com` (URL, örneğin `root_url` değeriyle eşleşmelidir), ardından zip dosyasını dağıtın.

[Grafana Cloud, katalogdaki eklentileri gerektirir](https://grafana.com/docs/grafana-cloud/learn-and-build/get-started/learn/find-and-use-plugins/) ve imzasız veya manuel olarak yüklenen eklentileri desteklemez.
