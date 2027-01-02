---
{
  "title": "Veri saklama",
  "titleTemplate": ":title | Server | Guides | Tuist",
  "description": "Tuist'in indirilebilir artefaktları ve gösterge paneli etkinlik verilerini ne kadar süre sakladığını öğrenin."
}
---
# Veri saklama {#data-retention}

Tuist, yüklenen artefakt dosyaları ile gösterge panelleri ve içgörüler için kullanılan kayıtlar için ayrı saklama politikaları uygular. Süresi dolmuş bir artefakt dosyasını silmek, ilişkili içgörü kayıtlarını silmez.

Xcode, Gradle, Cargo, Mix ve Bazel istemcilerinden gelen bağımlılık anlık görüntülerinin zamana dayalı bir son kullanma süresi yoktur. Proje silindiğinde bunlar da kaldırılır.

Artefakt dosyaları için, barındırılan Tuist sunucusu 30 günle sınırlı, plana dayalı pencereler kullanır. Kendi sunucunuzda barındırılan örneklerde artefakt temizliği varsayılan olarak devre dışıdır; burada operatörler isteğe bağlı olarak etkinleştirebilir ve desteklenen her artefakt türü için ayrı bir pencere yapılandırabilir.

## Artefakt dosyaları {#artifact-files}

### Barındırılan Tuist sunucusu {#hosted-artifact-files}

Bu pencereler, artefakt dosyalarının barındırılan Tuist sunucusunda ne kadar süreyle kullanılabilir kalacağını tanımlar.

| Artefakt | Air ve Open Source | Pro | Enterprise |
| --- | --- | --- | --- |
| Tuist Runners'dan Xcode önbelleği, modül önbelleği, Gradle önbelleği, Bazel remote-cache dosyaları ve GitLab CI önbellek arşivleri dahil olmak üzere önbellek artefaktları | 14 gün | 30 gün | 30 gün |
| Uygulama önizleme derlemeleri ve simgeleri | 30 gün | 30 gün | 30 gün |
| Derleme arşivleri | 7 gün | 30 gün | 30 gün |
| Sonuç paketleri, oturum arşivleri ve Bazel uzak işlem günlükleri dahil olmak üzere çalıştırma artefaktları | 7 gün | 30 gün | 30 gün |
| Test çalıştırması ekleri | 30 gün | 30 gün | 30 gün |
| Parça paketleri | 7 gün | 14 gün | 30 gün |

Etkin hesap planı, barındırılan saklama penceresini belirler. Bir hesabın etkin bir aboneliği yoksa, Tuist Air saklama penceresini kullanır. Bazı artefakt türleri, yeniden oluşturulmaları beklendiğinden daha kısa pencereler kullanır.

Tuist bir test çalıştırması tanımlayıcısını kaydetmeden önce oluşturulan test ekleri, otomatik silme işleminin dışında tutulur. Tuist, saklama temizliği sırasında sınırsız bir geçmiş sahiplik aramasından kaçınırken, bu dosyalar kullanılabilir durumda kalır.

### Kendi sunucunuzda barındırılan örnekler {#self-hosted-artifact-files}

Kendi sunucunuzda barındırılan artefakt temizliği isteğe bağlıdır, her artefakt türü için ayrı ayrı yapılandırılabilir ve 30 günle sınırlı değildir. Desteklenen artefakt türleri ve dağıtım seçenekleri için <.localized_link href="/guides/server/self-host/server#artifact-retention">kendi sunucunuzda barındırılan artefakt saklama yapılandırmasına</.localized_link> bakın.

## Gösterge paneli ve etkinlik verileri {#dashboard-and-activity-data}

Pano ve etkinlik kayıtları, yapıt dosyası temizliğinden bağımsız saklama politikalarına sahiptir. Aşağıdaki süreler barındırılan plana göre, Enterprise dahil, değişiklik göstermez.

### Derleme sürümleri {#build-releases}

Tuist, bildirilen sürümleri siz projeyi silene kadar saklar. Sürüm bildirmek, derleme raporunun, günlüklerinin veya artefaktlarının ömrünü uzatmaz.

### Xcode derleme ve test içgörüleri {#xcode-build-and-test-insights}

Temel Xcode derleme ve test kayıtlarının şu anda sabit bir zamana dayalı silme programı yoktur. Zaman çizelgesi adımları ve makine ölçümleri gibi diğer rapor verileri ayrı ayrı sona erer:

| Veri | Saklama |
| --- | --- |
| Derleme özetleri, dosya başına ve hedef başına derleme kayıtları ve derleme sorunları | Sabit zamana dayalı silme programı yok |
| Test çalıştırmaları, modül ve test paketi sonuçları ve tekil test sonuçları | Sabit zamana dayalı silme programı yok |
| Derleme zaman çizelgesi adımları ve yakalanan günlükleri | 90 gün |
| Derleme makinesi ölçümleri | 90 gün |
| Xcode proje grafiği kayıtları | 30 gün |

Bazel test çalıştırmaları ve bunların test senaryoları, Bazel'in bildirdiği kullanıcı adını veya tanımlayıcıyı içerebilir. Bu doğrulanmamış tanımlayıcı, Bazel çağrısının süresi dolduğunda da test sonuçlarıyla birlikte kalır.

Bu kayıtlar, ... kapsamındaki indirilebilir derleme arşivlerinden, sonuç paketlerinden ve test eklerinden ayrıdır [yapıt dosyası saklama pencereleri](#hosted-artifact-files). Enterprise'da bu dosyalar 30 gün saklanır; dosyaların süresi dolduktan sonra da ilişkili derleme ve test kayıtları kullanılabilir durumda kalır. Sabit zamana dayalı bir silme programına sahip olmamak, kalıcı kullanılabilirlik garantisi değildir.

### Diğer pano ve etkinlik verileri {#other-dashboard-and-activity-data}

Bazel dizinlenmiş profil adımları, bir eylemle güvenle ilişkilendirilebildiklerinde eylem başına boş olabilen uzak kuyruk, girdi çekme, yürütme ve çıktı yükleme zamanlamalarını içerir. Bunlar, önbelleğe alınan yapıtlardan ve faturalandırma kayıtlarından bağımsız olarak profilin 90 günlük saklama süresini paylaşır.

| Veri | Saklama |
| --- | --- |
| Gradle derleme kayıtları, görev kayıtları ile başarısız görevlerin ve yapılandırma adımlarının hata mesajları, önbellek olay kayıtları, Mix derleme kayıtları, derlenmiş dosya kayıtları, derleme adımı kayıtları ve tanılama bilgileri, Cargo derleme kayıtları (toplu derleme önbelleği ölçümleri dahil) ve derleyici gözlemleri, Bazel çağırmaları, Bazel izleme profilleri, dizinlenmiş profil adımları ve eylem tanılama bilgileri, bekleyen Bazel profil ve test alım kayıtları, Bazel çağrı günlükleri, Bazel uzak eylem önbelleği gözlemleri ve uzaktan yürütülen eylemlerin kayıtları (komut, ortam, platform, çıkış kodu ve çıktılarının başlangıcı) | 90 gün |
| Bazel çağırmalarının başlangıçları; bunlar bitene kadar çalışıyor olarak listelenir | 2 gün |
| Aksiyon detaylarını, önbellek olaylarını ve makine örneklerini ClickHouse'ta depola. | Sunucu çalıştırmayı ilk kaydettiği andan itibaren 90 gün. Yeniden oynatmalar bu süreyi sıfırlamaz. Çalıştırma özetleri proje silinene kadar saklanır. |
| Kalıcı modül ayrıntı sayfalarındaki Xcode modül derleme ve önbellek geçmişi | 30 gün |
| Kalıcı ayrıntı sayfalarındaki görev, bildirilen Struo eylemi, Bazel BEP eylemi, derlenmiş dosya ve modül gözlemleri | Yukarıdaki Xcode modülleri hariç 90 gün |
| Kalıcı görev/eylem/modül/dosya kimlik meta verileri | Gözlem olmadan 365 gün |
| Çalıştırıcı iş günlükleri, arşivlenmiş çalıştırıcı günlükleri ve çalıştırıcı iş makinesi ölçümleri | 90 gün |
| Uzak derleme için yüklenen kaynak (`tuist xcodebuild --remote`): commit ve commitlenmemiş değişiklikler | Derleme tamamlanana kadar, derleme kuyruğa alındıktan (veya hiçbir derleme tarafından kullanılmadığı durumlarda yükleme işleminden) sonra en fazla yaklaşık 26 saat saklanır. Proje veya hesap silindiğinde daha erken silinir |
| Kasalar, sırları ve bağlı oldukları öğeler (`tuist secret`) | Silinene kadar. Hesapla birlikte silinir |
| Kasalardaki değişikliklerin ve sırlarını alan işlerin günlüğü | Bir kasa veya sır silindiğinde saklanır. Hesapla birlikte silinir |
| Hesabın kasaları, webhook'ları, güven politikaları, imajları ve Amp bağlantılarındaki değişikliklerin denetim günlüğü | Sabit bir silme takvimi yok. Değişen öğe veya hesabın kendisi silindiğinde saklanır. |
| Kod kapsamı satır ayrıntısı (her test çalıştırmasının satır ve fonksiyon bazlı kapsamı, bir dosyanın kapsam sayfasında gösterilir) | 31 gün |
| Her test çalıştırmasının toplam kod kapsamı | 365 gün |
| Bir commit'in kod kapsamı (toplamları, hedefleri ve dosya bazlı değerleri) | 365 gün |
| Webhook teslimat geçmişi | Sabit silme zamanlaması yok |
| Harici MCP araç listelemeleri ve çağrıları (yalnızca kullanım ölçümleri) | Tekil ölçümler için 30 gün, günlük toplamlar için 12 ay |
| Sandbox komut kayıtları (komut, çalışma dizini, durum ve çıkış kodu) | Komut tamamlandıktan 7 gün sonra |
| <.localized_link href="/guides/features/sandboxes#egress">Sandbox izin listesi veya bir politikada</.localized_link> değişiklik yapan kişinin kaydı, önceki ve sonraki kurallarıyla birlikte | 365 gün |
| tuist.dev üzerinde ücretsiz Amp Orb kotası (hashlenmiş oluşturucu kimliği ve hesap referansı) | UTC ayı sona erdikten sonraki ilk günlük temizliğe kadar. Hesabın silinmesi referansını anında temizler. |
| Bulut simülatörü ekran görüntüleri ve ekran kayıtları | Çekildikten 30 gün sonra, ayrıca simülatör silindikten sonra |
| Bir sandbox'ın diskleri, belleği ve arşivi; komutlarının stdin, stdout ve stderr'ı dahil | Sandbox silinene kadar. Tuist, 14 gün boyunca duraklatılmış veya hata durumunda olan sandbox'ları siler; Amp orbs ve kalıcı sandbox'lar hariç, bunlar silinene kadar saklanır. Saklama süresi belirlenmiş kalıcı sandbox'lar ise, belirlenen gün sayısı kadar uyku modunda kalana kadar saklanır. <.localized_link href="/guides/features/sandboxes#security-retention">sandbox veri saklama</.localized_link> sayfasına bakın. |

Kalıcı ayrıntı URL'leri, belirli bir derlemenin erişilebilir kalmasına bağlı değildir. Kimlik meta verileri tekil gözlemlerden daha uzun süre saklanabilir, bu nedenle bir ayrıntı sayfası seçilen dönemde geçmiş içermeyebilir. Yeni geçmiş verileri, özellik dağıtıldıktan sonra alınan raporlardan indekslenir; mevcut çalıştırma düzeyindeki geçmiş geriye dönük olarak kopyalanmaz.

ClickHouse'un dahili `system.*` operasyonel günlük tabloları, Tuist'in ürün veri saklama politikası yerine ClickHouse katmanında yapılandırılır. Varsayılan olarak sınırsızdır; beraberinde gelen kendi sunucusunda barındırılan Docker Compose ve gömülü Helm ClickHouse yapılandırmaları, <.localized_link href="/guides/server/self-host/server#capping-operational-log-retention">operasyonel günlük saklama süresini sınırlama</.localized_link> bölümünde açıklandığı üzere bunları sınırlandırabilir..
