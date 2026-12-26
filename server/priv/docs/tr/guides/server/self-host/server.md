---
{
  "title": "Sunucu",
  "titleTemplate": ":title | Kendi Sunucunuzda Barındırma | Sunucu | Kılavuzlar | Tuist",
  "description": "Tuist sunucusunu kendi altyapınızda nasıl dağıtacağınızı öğrenin."
}
---
# Sunucu {#server}

Altyapıları üzerinde daha fazla kontrole ihtiyaç duyan organizasyonlar için Tuist sunucusunun kendi sunucunuzda barındırabileceğiniz bir sürümünü sunuyoruz. Bu sürüm, Tuist'i kendi altyapınızda barındırmanıza olanak tanır ve verilerinizin güvenli ve gizli kalmasını sağlar.

> [!UYARI]
> **Lisans gerekli**
>
> Tuist'i kendi sunucunuzda barındırmak, yasal olarak geçerli ücretli bir lisans gerektirir. Tuist'in şirket içi sürümü yalnızca Enterprise planındaki organizasyonlar için kullanılabilir. Bu sürümle ilgileniyorsanız, lütfen şu adresten iletişime geçin [contact@tuist.dev](mailto:contact@tuist.dev).

## Yayın takvimi {#release-cadence}

Tuist sunucusu ve Kura önbellek sunucusu üç GHCR imaj kanalı üzerinden yayınlanır: **canary** (`main`'e yapılan her commit), **release candidate** (her Pazartesi kesilir, bir hafta bekletilir) ve **stable** (ertesi Pazartesi terfi ettirilir). Yalnızca kararlı sürümler `:latest` etiketini taşır ve varsayılan olarak çözümlenir; canary ve release candidate sürümleri, etiketlerini sabitleyerek dahil olduğunuz GitHub ön sürümleridir. Sunucu ve Kura, <.localized_link href="/cli/release/channels">Tuist CLI'nin yayın takvimiyle</.localized_link> tam senkronize olarak aynı haftalık döngüyü takip eder..

Tahmin edilebilir sürüm oluşturma ve uyumluluk sağlamak için [semantik sürümleme](https://semver.org/) kullanıyoruz. Majör bileşen, Tuist sunucusunda kendi sunucusunda barındıran kullanıcılarla koordinasyon gerektirecek geriye dönük uyumsuz değişiklikleri işaretlemek için kullanılır; bunu kullanmamızı beklememelisiniz, ancak gerekmesi durumunda geçişi sorunsuz hale getirmek için sizinle birlikte çalışacağımızdan emin olabilirsiniz.

Her kanalın nasıl kesildiğini, dağıtımınızda birini nasıl sabitleyeceğinizi ve üretim ortamını yavaş ilerleyen kararlı bir hat üzerinde tutarken bir sahneleme ortamının yaklaşan sürümü nasıl bekleteceğini anlatan önerilen strateji için <.localized_link href="/guides/server/self-host/release/channels">Yayın kanalları</.localized_link> sayfasına bakın.

## Tarayıcı oturumu yükseltmesi {#browser-session-upgrade}

Tarayıcı oturumları, kimliği doğrulanmış sayfa istekleri veya LiveView etkileşimi olmadan yedi gün sonra ve kimlik doğrulamadan en geç 30 gün sonra sona erer. Beni hatırla, aynı sunucu tarafı oturumu geri yükler ve bu sürelerin hiçbirini uzatmaz. Etkinlik dakikada bir kontrol noktasına alındığından, boşta kalan bir oturum 59 saniyeye kadar erken sona erebilir. WebSocket kalp atışları, otomatik yeniden bağlanmalar ve arka plan güncellemeleri etkinliği yenilemez. Bu süreler makine kimlik bilgilerini veya API belirteci ömürlerini değiştirmez.

Yükseltilmiş uygulama süreçlerini başlatmadan önce eklemeli `users_tokens` migrasyonunu çalıştırın. Mevcut satırlar geriye dönük doldurulmaz: oluşturma zamanları boşta kalma süresini ve mutlak sona erme tarihini belirler ve SSO uygulanan bir organizasyona erişmeden önce yeniden kimlik doğrulaması yapmaları gerekir. Geri çağırmanın sağlayıcısı, veren kuruluş veya doğrulanmış Workspace ve özel SSO bağlantısı sunucu tarafında saklanır ve organizasyonun mevcut ayarlarıyla karşılaştırılır. Bağlantılı bir hesap, oturum kimlik doğrulama kanıtı değildir.

Politikayı uygulanmış olarak kabul etmeden önce hizmet veren her web kopyasını yükseltin. Eski ikili dosyalar hala eski 60 günlük oturumlarını kabul edebilir ve yeni LiveView sınırını uygulamaz; karma sürümler şema açısından uyumludur ancak politika açısından eşdeğer değildir. Kullanıcıların tekrar oturum açmasını bekleyin. Eski ikili dosyalara geri dönmek bu kontrolleri zayıflatır; şema geri dönüşü gerekirse, yeni alanları okuyan tüm ikili dosyaları onları silmeden önce durdurun. Yeniden kimlik doğrulamayı önlemek için eski oturumları asla uzatmayın veya köken çıkarımı yapmayın.

## Kimlik doğrulayıcı uygulama MFA'sı {#authenticator-app-mfa}

Sunucu, yerleşik kimlik doğrulayıcı uygulama (TOTP) iki faktörlü kimlik doğrulaması içerir. Kontrol paneli henüz buna bağlantı vermiyor; daha sonraki bir sürüm ayarlar giriş noktasını ekleyecek. Herhangi bir etkinleştirme bayrağı, barındırılan hizmet bağımlılığı veya kimlik sağlayıcı kimlik bilgisi gerektirmez: yalnızca PostgreSQL, aşağıdaki migrasyon, bir TOTP kimlik doğrulayıcı ve hizmet veren tüm kopyalar tarafından paylaşılan kararlı bir şifreleme anahtarı (`TUIST_SECRET_KEY_ENCRYPTION`, yoksa `TUIST_SECRET_KEY_BASE`'e düşer). Sunucu ve kimlik doğrulayıcı saatlerini senkronize tutun. MFA doğrulaması ve beş dakika içinde beş başarısız koddan oluşan paylaşılan bütçesi, Redis yerine PostgreSQL satır kilitlerini kullanır.

Kurulum, son beş dakika içinde oturum açmayı, kurulum anahtarını bir TOTP kimlik doğrulama uygulamasına girmeyi ve uygulama tarafından oluşturulan bir kodu onaylamayı gerektirir. Tek kullanımlık on kurtarma kodu bir kez gösterilir; bunları güvenle saklayın. Bu faktörü devre dışı bırakmak da yakın zamanda yapılmış bir oturum açma ve kullanılmamış bir kimlik doğrulama veya kurtarma kodu gerektirir. Faktör değişiklikleri diğer tarayıcı oturumlarını geçersiz kılar. Parola sıfırlamaları MFA'yı kaldırmaz, tek bir istisna hariç: SCIM provisioning'in oluşturduğu veya yeniden adlandırdığı bir hesabın adresini biri ilk kez kanıtladığında, Tuist, organizasyonun kaydetmiş olabileceği gerekçesiyle, daha önce kaydedilmiş bir kimlik doğrulama uygulamasını kaldırır. Uygulama, hesap sahibi hesabı daha önce sahiplendiyse, halihazırda bu hesaba bağlı bir oturum açma ile geri dönüyorsa, organizasyonunun güvenilir oturum açma etki alanında bir adresi varsa veya `TUIST_OPERATOR_EMAIL_DOMAIN` içinde bir adresi varsa korunur. Aksi takdirde, bu implementasyon kaybedilen bir faktör için yalnızca e-postaya dayalı veya yönetici bypass'ı sağlamaz.

Kayıt olduktan sonra, birleşik oturum açma dahil olmak üzere her yeni tarayıcı oturum açması, bir oturum almadan veya tarayıcı tabanlı CLI/cihaz yetkilendirmesini tamamlamadan önce yerel ikinci faktörü gerektirir. Doğrudan parola ve Apple API oturum açmaları kayıtlı kullanıcıları reddeder ve onları tarayıcı oturum açmasını kullanmaya yönlendirir. Kayıtlı kullanıcılar için yeni e-posta aracısı talepleri, MFA ile doğrulanmış bir tarayıcı oturumu gerektirir; yalnızca posta kutusunu içeren eski talepler reddedilir. Mevcut API belirteçleri, makine kimlik bilgileri, iş yükü kimlikleri ve bunların yenileme kuralları değişmez. Bu, isteğe bağlı kullanıcı bazlı bir destektir; organizasyon genelinde bir MFA zorunluluğu veya bir kimlik sağlayıcının kendi MFA politikasının doğrulanması değildir. Organizasyon SSO'su, yerel faktöre ek olarak hala doğru yapılandırılmış sağlayıcı/issuer gerektirir.

E-posta; kayıt, oturum açma, kurtarma kodu kullanımı veya MFA'yı devre dışı bırakma için gerekli değildir. Faktör değişikliği bildirimleri en iyi çaba gösterilir; bir teslimat hatası, tamamlanmış bir değişikliği geri almaz.

Ayrı eklemeli `user_mfa`/`users_tokens.mfa_verified_at` migrasyonunu yeni ikili dosyadan önce çalıştırın. TOTP sırrı mevcut Vault şifreleme anahtarını kullanır; bu anahtarı ve yedeklerini koruyun. Yükseltmeyi tamamlayın: **MFA kaydına izin vermeden önce kimlik doğrulama hizmeti veren tüm kopyaları**. Eski ikili dosyalar yerel MFA'yı atlayabilir, bu nedenle kayıttan sonra politika uyumlu bir geri dönüş hedefi değildirler. MFA şemasını silmek, kayıt ve kurtarma durumunu yok eder; önce okuyucuları durdurun ve şifrelenmiş bir yedek saklayın. Karma sürüm şema uyumluluğu, MFA veya tarayıcı oturumu kontrollerinden herhangi birinin uygulandığına dair kanıt değildir.

## OAuth yükseltme ve geri alma sınırı {#oauth-upgrade-and-rollback-boundary}

Mevcut kurulumlar için OAuth varlık önbelleğinin kaldırılması aşamalı bir yükseltme gerektirir. OAuth önbellek geçersiz kılmalarını durduran bir sürümü dağıtmadan önce, öncelikle [#14040](https://github.com/tuist/tuist/pull/14040) sürümünden **tüm OAuth okuyucu ve yazıcılara**. Bu uyumluluk aşaması ilk olarak **1.355** sürüm satırında görünür: `ghcr.io/tuist/tuist:1.355.0-rc.1` bunu içerir; üretim dağıtımları terfi ettikten sonra kararlı bir `1.355.x` sürümü kullanmalıdır. 1.354 veya daha eski sürümlerdeki kurulumlar, kaldırma işlemini içeren daha sonraki bir sürüme yükseltmeden önce bu aşamayı tamamlamalıdır. 1.355 satırını yalnızca uyumluluk için tutun: geçersiz kılma kaldırmasını buna geri taşımayın.

Orijinal uyumluluk commit'i ayrıca `ghcr.io/tuist/tuist:sha-c8e54471a425` olarak da mevcuttur. Başka bir imaj, yalnızca yetkili okumaları koruyorsa **ve eski geçersiz kılmaları tutuyorsa** ve eski tüketiciler hala mevcutsa uyumluluk aşaması olarak uygundur. Trafiğe hizmet vermeden önce, yenileme belirteci arama dizini de dahil olmak üzere o aşamanın normal veritabanı geçişlerini çalıştırın.

Her ortamdaki tüm web çoğaltmalarını, arka plan çalışanlarını, zamanlanmış işleri ve ayrı ayrı sabitlenmiş işlemci imajlarını kontrol edin. Geçersiz kılmaları kaldırmadan önce uyumluluk dağıtımının bitmesini bekleyin ve hiçbir önbellek okuyan ikili dosyasının kalmadığını doğrulayın. Otomatik bir yükseltme sırasında kayan bir imaj etiketinin bu aşamayı atlamasına izin vermeyin. Eski tüketicisi olmayan yeni kurulumların ara bir dağıtıma ihtiyacı yoktur.

> [!UYARI]
> **Yetkili okumalı bir geri alma hedefi koruyun**
>
> Geçersiz kılmalar kaldırıldıktan sonra, sıradan bir kademeli geri alma #14040'ı veya başka bir yetkili okumalı sürümü hedef almalıdır. Geçersiz kılma olmayan her işlem durduktan sonra bile saklanan OAuth önbellek girdileri eski olabilir ve yeniden başlatılan bir önbellek okuyan çoğaltma bunları eşlerden içe aktarabilir.
>
> Daha geriye almak **tüm** geçersiz kılma yapmayan OAuth tüketicilerini durdurmayı ve boşaltmayı, ardından **her** saklanan Boruta önbellek katılımcısını temizlemeyi veya değiştirmeyi ve ardından herhangi bir önbellek okuyan tüketiciyi başlatmayı gerektirir. Saklanan katılımcıların yeniden katılmasını engelleyin. Yalnızca giriş trafiğini boşaltmak veya yalnızca web çoğaltmalarını yeniden başlatmak yetersizdir; bu kurtarma işlemini Tuist destek ekibinizle koordine edin, önbellekleri otomatik olarak temizlemek veya veritabanı geçişlerini geri almak yerine.

## Çoklu çoğaltma kümeleme {#multi-replica-clustering}

Desteklenen çoklu çoğaltmalı web dağıtımları, kimlik doğrulama için bir otorite olarak değil, çoğaltmalar arası Phoenix PubSub ve Oban PG bildirimleri için Erlang kümelemesi gerektirir. `server.cluster.enabled` false olduğunda, grafik bir otomatik ölçeklendirici de dahil olmak üzere birden fazla çoğaltmayı reddeder. Daha önce kabul edilen kümelenmemiş dağıtımlar, korumayı atlamak yerine bu yükseltmeyi planlamalıdır. Üyelik değiştirmeden önce geçersiz kılma kaldırma da dahil olmak üzere <.localized_link href="/guides/server/self-host/server#oauth-upgrade-and-rollback-boundary">OAuth yükseltme sırasını</.localized_link> tamamlayın.

Gizli yöneticinizi kullanarak release ad alanında özel bir çerez Secret'ı oluşturun, ardından adını ve anahtarını yapılandırın:

```yaml
server:
  replicaCount: 2
  cluster:
    enabled: true
    distributionPort: 9100
    cookieExistingSecret: tuist-server-cluster
    cookieExistingSecretKey: release-cookie
```

Çerez yüksek entropili olmalı ve katılan tüm web çoğaltmaları tarafından paylaşılmalıdır. Yayınlanan bir imaja gömülü çerezi asla kullanmayın: dağıtım çerezine sahip olmak, düğümlerinde uzaktan yürütmeye olanak tanır. Dağıtık sürüm başlatma artık eksik bir özel `RELEASE_COOKIE` veya geçersiz bir bağlantı noktasını, DNS keşfi olmadan açıkça yapılandırılmış `RELEASE_DISTRIBUTION=name` veya `sname` dahil olmak üzere reddeder. Grafik dışı dağıtımlar ayrıca `TUIST_CLUSTER_DNS_SERVICE`, `TUIST_CLUSTER_APP_NAME` ve pod IP/düğüm adını tutarlı bir şekilde yapılandırmalıdır. Keşim şu anda IPv4 A kayıtlarını kullanır.

Sıradan sunucuya bağlı bir `helm upgrade` ile, `cookieExistingSecret` boş bırakıldığında bir çerez Secret'ı oluşturulur ve sonraki yükseltmelerde mevcut değeri yeniden kullanılır. Çevrimdışı `helm template`, Argo CD ve canlı Secret araması olmayan diğer GitOps oluşturucuları bu oluşturulan değeri koruyamaz; ayrı olarak yönetilen, kararlı bir Secret tarafından desteklenen `cookieExistingSecret` kullanmalıdır. Canlı bir kümeyi dolaylı olarak döndürmek için çerez anahtarını değiştirmeyin. Çerez döndürme, her katılımcının koordineli bir geçişini/yeniden başlatılmasını gerektirir; yalnızca bir Secret'ı güncellemek mevcut süreçleri güncellemez.

İmaj içine gömülü çerezlerden yapılan ilk dağıtım, tüm web çoğaltmaları özel Secret'ı kullanana kadar ayrı eski/yeni üyelik adaları oluşturur. Gerçek zamanlı güncellemeler için bir geçiş penceresi planlayın. Sonraki kademeli dağıtımlar karışık sürümlü kümeler oluşturur, bu nedenle gerçek eski/yeni sürümler arasında PubSub, Oban bildirimlerini ve eş değiştirmeyi nitelendirin. Bu bildirimler kalıcı teslimat garantileri değildir. Yetkili okumalı bir geri alma imajı bulundurun ve uyumlu bir sürüme geri dönerken aynı özel çerezi koruyun.

EPMD'ye (TCP 4369) ve yapılandırılmış dağıtım bağlantı noktasına yalnızca güvenilir sunucu eşleri arasında izin verin, asla kiracı iş yüklerinden veya genel ağdan izin vermeyin. Ortamınızdaki gerçek giriş/çıkış yalıtımını doğrulayın; bir NetworkPolicy oluşturmak zorunluluğu veya arka uca erişilebilirliği kanıtlamaz. Sürekli yük altındaki iki çoğaltmalı bir kanarya, terfi etmeden önce katılma, kademeli değiştirme ve hata/kurtarma aşamalarını geçmelidir. DNS, geçici bir başarısız veya kısmi yanıtta sağlıklı düğümlerin bağlantısını kesmek için değil, eşleri keşfetmek için kullanılır; gerçek düğüm kaybı ve OTP bölüm önleme kuralları hala geçerlidir. libcluster, bir bağlantıyı kapatmadan saklama geri çağrısı için başarılı bir "bağlantı kesildi" işlemini günlüğe kaydedebilir; gerçek üyeliği yalnızca o günlük satırından değil, düğüm açma/kapama olaylarından veya `Node.list()` üzerinden belirleyin.

## Sürekli dağıtım {#continuous-deployment}

Üretimi kararlı bir alt sürüm satırına sabitli tutmanızı öneririz (örneğin `ghcr.io/tuist/tuist:1.351`), böylece günlük yükseltmeler yalnızca geriye taşınmış hata düzeltmelerini dağıtır. Kararlı satırlar, aday sürüm kanalında bir haftalık deneme süresinin ardından her Pazartesi 06:00 UTC'de terfi ettirilir; kanarya üzerindeki veya mevcut aday sürüm etiketindeki bir hazırlık ortamı, gerilemeleri kullanıcılarınıza ulaşmadan önce yakalayacaktır. Önerilen sabitleme stratejisi için <.localized_link href="/guides/server/self-host/release/channels">Sürüm kanallarına</.localized_link> bakın.

Manifestlerinize dokunmadan yeni özellikleri kararlı hale geldikçe absorbe etmeyi tercih ederseniz, `:latest` etiketini sabitleyin. Etiket her hafta Pazartesi sabahı bir kez güncellenir, bu nedenle dağıtım pencerenizi buna göre planlayın. İşte bu temposunda en son kararlı imajı kontrol eden ve dağıtan örnek bir GitHub Actions iş akışı:

```yaml
name: Update Tuist Server
on:
  schedule:
    - cron: '0 8 * * 1' # Mondays 08:00 UTC, after the weekly stable promote
  workflow_dispatch: # Allow manual runs

jobs:
  update:
    runs-on: ubuntu-latest
    steps:
      - name: Check and deploy latest version
        run: |
          # Your deployment commands here
          # Example: docker pull ghcr.io/tuist/tuist:latest
          # Deploy to your infrastructure
```

<span id="network-trusted-report-publishing"></span>
<span id="network-trusted-cache-access"></span>

## Ağ güvenilen erişim {#network-trusted-access}

Kendi sunucunuzda barındırdığınız kurulumlar, güvenilen bir ağdaki geliştiricilerin oturum açmadan içgörüler göndermesine, önbelleği kullanmasına veya her ikisini de yapmasına olanak tanıyabilir. Kontrol paneli ve yönetim için kimlik doğrulama hala gereklidir.

Yalnızca ihtiyaç duyduğunuz özellikleri etkinleştirin:

| Sunucu ortam değişkeni | Oturum açmadan izin verir |
| --- | --- |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` | Derleme ve test içgörülerini gönder |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS=true` | Önbelleğe alınmış derleme çıktılarını oku ve yaz |

Her iki ayar da **varsayılan olarak kapalıdır**, birbirinden bağımsızdır ve özel projeler dahil olmak üzere tüm hesaplar ve projeler genelinde örnek çapında geçerlidir. Barındırılan Tuist'te kullanılamazlar ve kendi sunucunuzda barındırma lisasının yerini almazlar.

Eski `TUIST_NETWORK_TRUSTED_REPORT_PUBLISHING` adı, `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS` ayarlanmadığında uyumluluk için geri dönüş değeri olarak kalır.

> [!UYARI]
> Bu ayarları yalnızca zorunlu bir ofis ağı veya VPN sınırı arkasında etkinleştirin. Etkinleştirilmiş bir uç noktaya erişebilen herkes rapor gönderebilir veya önbellek erişimi etkinleştirilmişse önbelleğe alınmış çıktıları okuyabilir ve üzerine yazabilir. Bu durum sahte telemetriye, önbellek zehirlenmesine ve kapasite tükenmesine olanak tanır. Raporlama yanıtları ayrıca özel proje tanıtıcılarını ve derleme sistemlerini de açığa çıkarabilir. Tuist, VPN üyeliğini doğrulamaz veya yönlendirilen IP üstbilgilerini üyelik kanıtı olarak güvenmez.

### Örneği yapılandır {#network-trusted-instance-configuration}

1. Tuist sunucusunu, her Kura HTTP/gRPC dinleyicisini ve herhangi bir Bazel BES girişini bir güvenlik duvarı veya özel giriş kullanarak güvenilen ağınıza kısıtlayın.
2. İstemcileri yükseltmeden önce her sunucuyu ve Kura çoğaltmasını yükseltin. Kura kimlik doğrulamasını `KURA_AUTH_TUIST_URL` ve kontrol düzlemi kimlik bilgileriyle etkin tutun; devre dışı bırakmak bu kısıtlamaları atlar. Önbellek uç noktanızı <.localized_link href="/guides/features/cache/self-hosting">kendi sunucunuzda barındırılan önbellek kılavuzunu</.localized_link> kullanarak yapılandırın.
3. Yukarıdaki istenen değişkenleri ilgili her Tuist sunucu çoğaltmasında ayarlayın, ardından bunları yeniden başlatın veya yeniden dağıtın. Yalnızca tam `true` değeri bir ayarı etkinleştirir. Kontrol panelinde geçiş anahtarı veya ayrı bir Kura bayrağı yoktur.

### İstemcileri yapılandır {#network-trusted-client-configuration}

Her uyumlu istemcide nihai kendi sunucunuzda barındırılan sunucu URL'sini ve projesini yapılandırın. İstemciler, kimlik bilgileri olmadığında hangi özelliklerin etkin olduğunu otomatik olarak keşfeder; istemci tarafında herhangi bir katılım gerekmez. Keşif, yönlendirmeleri takip etmez. Mevcut kimlik bilgileri kullanımda kalır ve geçersiz veya yenilenmesi başarısız olan kimlik bilgileri, anonim geri dönüş yerine bir hataya neden olur. Kurtarmak için tekrar oturum açın veya açıkça oturumu kapatın.

İçgörülere erişimi etkinleştirmeden önce, kimlik bilgilerini paylaşan tüm araçları, bozuk veya reddedilmiş kimlik bilgilerini koruyan, okunamayan kimlik bilgileri dizinlerini reddeden ve imzasız raporlardan Git kaynaklarını çıkaran sürümlere yükseltin. Eski araçlar kimlik bilgilerini silebilir ve istemeden anonim geri dönüşe izin verebilir; yalnızca sunucu tarafında yapılan bir yükseltme bunu düzeltemez. Sunucu keşif desteğinden yoksunsa veya daha eski bir sürüme geri alınırsa, istemcilerin kimlik doğrulaması yapması gerekir. Eski `TUIST_NETWORK_TRUSTED_PUBLISHING` istemci ayarı artık geçerli değildir.

- **İçgörüler:** Yalnızca arşiv, ek, kapsam, parça planlama veya mevcut rapora erişim olmadan tamamlanmış Xcode, Gradle, Elixir/Mix ve Bazel raporlarını gönderin. Aktör iddiaları doğrulanmamıştır; imzasız telemetri güvenilir test kanıtını veya otomasyonu yönlendirmez. <.localized_link href="/guides/features/build-insights/xcode#network-trusted-publishing">Xcode</.localized_link>, <.localized_link href="/guides/features/build-insights/gradle#network-trusted-publishing">Gradle</.localized_link> ve <.localized_link href="/guides/features/build-insights/elixir#network-trusted-publishing">Elixir</.localized_link> kılavuzlarına istemci kurulumu ve gizlilik ayrıntıları için bakın.
- **Önbellek:** Desteklenen CLI derleme/modül önbelleğe alma, Bazel önbelleğe alma ve Gradle görev önbelleğe alma. Önbellek temizlemeleri ve Uzak Varlık indirmeleri hala kimlik bilgileri gerektirir. Desteği olmayan istemcilerin kimlik doğrulamaya devam etmesi gerekir.
- **Bazel:** Raporlama, açık bir `TUIST_BAZEL_BES_BACKEND` ve uyumlu Kura gerektirir. Önbellek ve raporlama seçenekleri bağımsız olarak etkinleştirilir. Kimlik bilgilerini veya herhangi bir ayarı değiştirdikten sonra `tuist bazel setup` komutunu yeniden çalıştırın; derleme önbelleği yapılandırma değişiklikleri için `tuist cache config` komutunu yeniden çalıştırın.

Rapor istekleri proje başına 8 MB, dakikada 60 istek ve günde 10.000 istek ile sınırlıdır. Raporlar ayrıca barındırdıkları öğe sayısı (örneğin 20.000 görev veya test senaryosu) ve genel JSON yapıları açısından da sınırlıdır. Büyük depolar, sunucunun 50 MB istek sınırına kadar `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES` ve her öğe ile yapı sınırını çarpan `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER` ile bu sınırları yükseltebilir. Sınırı aşan bir rapor HTTP 413 ile yanıtlanır. Sınırları yükseltmek, güvenilen ağdaki herhangi bir kişinin orantılı olarak daha büyük istekler göndermesine olanak tanır, bu nedenle giriş gövde sınırlarını buna göre ayarlayın. Birden fazla çoğaltma ile dağıtım genelinde kotalar için paylaşımlı Valkey yapılandırın; aksi takdirde sınırlar işlem başınadır. Yapılandırılmış paylaşımlı kota arka ucu kullanılamıyorsa, imzasız raporlama reddedilir. Ayrıca giriş bağlantı, gövde ve hız sınırları ekleyin.

### Ağ güvenliğine dayalı erişimi devre dışı bırak {#disable-network-trusted-publishing}

İlgili değişkeni `false` olarak ayarlayın, ardından yeniden başlatın **ilgili her sunucu çoğaltmasını**. Eski çoğaltmalar, değiştirilene kadar kimlik bilgisi gerektirmeyen istekleri kabul etmeye devam edebilir. Son çoğaltmanın geçişinden itibaren 60 saniye içinde yeni istekler için önbellek erişimi durur; devam eden aktarımlar iptal edilmez. Acil iptal gerekiyorsa trafiği önce girişte engelleyin. Mevcut raporlar olağan görünürlüklerini ve saklama sürelerini korur ve kimliği doğrulanmış istemciler çalışmaya devam eder.

## Çalışma zamanı gereksinimleri {#runtime-requirements}

Bu bölüm, Tuist sunucusunu kendi altyapınızda barındırmak için gerekli gereksinimleri özetlemektedir.

### Uyumluluk matrisi {#compatibility-matrix}

Tuist sunucusu test edilmiştir ve aşağıdaki minimum sürümlerle uyumludur:

| Bileşen | Minimum Sürüm | Notlar |
| --- | --- | --- |
| PostgreSQL | 15 | |
| ClickHouse | {{minimum_supported_clickhouse_version}} | Analitik için gerekli |

### Docker'da sanallaştırılmış imajları çalıştırma {#running-dockervirtualized-images}

Sunucuyu bir [Docker](https://www.docker.com/) imajı üzerinden [GitHub Container Registry](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry).

Çalıştırmak için altyapınızın Docker imajlarını çalıştırmayı desteklemesi gerekir. Çoğu altyapı sağlayıcısının bunu desteklediğini unutmayın, çünkü üretim ortamlarında yazılım dağıtımı ve çalıştırma için standart konteyner haline gelmiştir.

### Postgres veritabanına {#postgres-database}

Docker imajlarını çalıştırmanın yanı sıra, bir [Postgres veritabanına](https://www.postgresql.org/) ilişkisel verileri depolamanız gerekir. Çoğu altyapı sağlayıcısı tekliflerine Postgres veritabanlarını dahil eder (örneğin, [AWS](https://aws.amazon.com/rds/postgresql/) & [Google Cloud](https://cloud.google.com/sql/docs/postgres)).

> [!NOTE]
> **Geçişler**
>
> Docker imajının giriş noktası, hizmeti başlatmadan önce bekleyen tüm şema geçişlerini otomatik olarak çalıştırır.


### ClickHouse veritabanı {#clickhouse-database}

Tuist, [ClickHouse](https://clickhouse.com/) analitik verisini depolamak ve sorgulamak için kullanır. ClickHouse, **gereklidir** derleme içgörüleri gibi özellikler için. ClickHouse'u kendiniz barındırmayı veya barındırılan hizmetini kullanmayı seçebilirsiniz.

> [!NOTE]
> **Geçişler**
>
> Docker imajının giriş noktası, hizmeti başlatmadan önce bekleyen tüm ClickHouse şema geçişlerini otomatik olarak çalıştırır.

Birlikte gelen Docker Compose ve Helm'e gömülü ClickHouse yapılandırmaları, ClickHouse metin günlük düzeyini imajın `trace` varsayılanından, `system.text_log` hacminin çoğunun geldiği `information` düzeyine düşürür. Her ikisi de aksi takdirde sınırsız olan ClickHouse'un kendi `system.*` operasyonel günlük tablolarını da sınırlayabilir, ancak bu varsayılan olarak kapalıdır - aşağıya bakın. Harici ClickHouse kurulumları bu operasyonel günlükleri doğrudan ClickHouse hizmetlerinde yapılandırmalıdır.

#### ClickHouse çoğaltma topolojisi {#clickhouse-replication-topology}

Tuist arkasındaki çok kopyalı ClickHouse yalnızca ClickHouse Cloud'da desteklenir. Kendi yönettiğiniz ClickHouse tek kopyalıdır.

İçeri aktarma geçişleri düz bir `MergeTree` motoru oluşturur. Cloud'da bu şeffaf bir şekilde `SharedMergeTree` olur, böylece yazmalar paylaşımlı nesne depolama alanına düşer ve herhangi bir kopya sayısı çalışır. Kendi yönettiğiniz ClickHouse'ta `MergeTree` yalnızca bir kopyada yerel diske yazar; çok kopyalı bir kurulum, bağlanan kullanıcıda `database_replicated_allow_only_replicated_engine` ayarına bağlı olarak ya içeri aktarmayı kopyalar arasında sessizce böler ya da CREATE'ı `UNKNOWN_STORAGE: Only tables with a Replicated engine or tables which do not store data on disk are allowed in a Replicated database.` hatasıyla reddeder.

Kendi yönettiğiniz ClickHouse'ta bir kopyaya sahip tek bir shard çalıştırın ve ClickHouse veri dizininin düzenli yedeklerini alın. Düğüm kaybedilirse geri dönülecek ikinci bir kopya yoktur.

#### Operasyonel günlük saklama süresini sınırlama {#capping-operational-log-retention}

Saklama süresi `system.text_log`, `system.query_log`, `system.query_thread_log`, `system.query_views_log`, `system.trace_log`, `system.metric_log`, `system.asynchronous_metric_log` ve `system.part_log`.

Bunu açmak, zaten verisi olan bir örnekte tek seferlik ve tek yönlü bir adımdır, bu nedenle hiçbir paket bunu sizin için yapmaz. Herhangi bir saklama penceresi, bu tablo tanımlarının yapılandırmalarıyla eşleşmesini durdurur, bu nedenle ClickHouse her birini kenara ayırarak yeniden adlandırır ve aşağıda açıklandığı gibi yeni bir tablo başlatır: [kullanımdan kaldırılan günlük tabloları](#superseded-log-tables). Geride bırakılan nesil o ana kadar biriken her şeyi tutar ve kendi saklama süresine sahip değildir, bu nedenle aynı adımda geri almazsanız kalıcı olarak diskte kalır ve yeni pencere yalnızca o andan itibaren yazılan satırları sınırlar. İkisini birlikte etkinleştirin:

```yaml
clickhouse:
  embedded:
    systemLogs:
      ttlDays: 14
      supersededTables: delete
```

Bu tek `helm upgrade` kendi içinde tamamdır, çünkü `ttlDays` değerini boşluktan ayarlı duruma getirmek, tak-çalıştır bağlamayı ekler ve ClickHouse podunu yeniden başlatır: pod yeniden başlar, tabloların yerine yenilerini oluşturur ve yükseltme sonrası Job ardından eskilerini siler. Job çalışmadan önce podun yeniden başlatılması için `helm upgrade --wait` ile dağıtın; aksi takdirde nesiller Job kontrol ettikten sonra görünür ve bir sonraki `helm upgrade` bunları geri kazanır.

Docker Compose ile, `docker-compose.yml` dosyasındaki `clickhouse` servisinde `clickhouse-log-ttl.xml` hacminin yorum satırını kaldırın ve `.env` dosyasındaki her iki değişkeni ayarlayın:

```bash
CLICKHOUSE_SYSTEM_LOG_TTL_DAYS=14
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

Alan geri kazanıldıktan sonra `supersededTables` tablosunu silebilirsiniz/`CLICKHOUSE_SUPERSEDED_LOG_TABLES` değerini tekrar `ignore` olarak ayarlayın, böylece sonraki bir ClickHouse yükseltmesi geçmişi kendi kendine silmez.

#### Değiştirilmiş log tabloları {#superseded-log-tables}

ClickHouse, başlangıçta her sistem log tablosunun hala yapılandırmasıyla eşleşip eşleşmediğini kontrol eder. Eşleşmediğinde, mevcut tabloyu `system.<name>_0`, ardından `_1` olarak yeniden adlandırır, `_2` ve benzeri şekilde adlandırır ve yeni bir tablo oluşturur. Bu, saklama penceresini değiştirdiğinizde ve bir sistem log şemasını değiştiren herhangi bir ClickHouse yükseltmesinde gerçekleşir.

Bir tabloyu yeniden adlandırmak verilerini kopyalamaz, bu nedenle ek disk alanı tüketmez. Bundan sonra değiştirilmiş tabloya ne olduğu, geldiği tabloya bağlıdır, çünkü değiştirildiği anda canlı tablonun sahip olduğu saklama süresini korur. Saklama özelliğini ilk etkinleştirdiğinizde, değiştirilmekte olan tablonun böyle bir özelliği yoktur, bu nedenle o ana kadar biriken tüm geçmişi tutar ve süresiz olarak saklar. Pencerede yapılan daha sonraki bir değişiklik, zaten bir TTL'ye sahip olan bir tabloyu değiştirir, bu nedenle bunlar kendi kendilerinin süresi dolar ve geride boş bir tablo bırakır. ClickHouse tabloların kendisini asla silmez, bu nedenle uzun süre çalışan bir sunucuda her iki durumda da birikirler.

Değiştirilmiş tablolar varsayılan olarak saklanır, böylece bir yükseltme asla operasyonel geçmişi kendi kendine silmez. Bunun yerine bunları silmek için politikayı `delete` olarak ayarlayın; bu işlem `docker compose up` ve her `helm upgrade` sırasında gerçekleşir:

```bash
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

Helm chart ile, aynı politikayı bir değer olarak yapılandırın:

```yaml
clickhouse:
  embedded:
    systemLogs:
      supersededTables: delete
```

Değiştirilmiş bir tabloyu silmek disk alanını geri kazandırır. Canlı tabloya ve onun değiştirilmesinden sonra yazılan satırlara asla dokunulmaz.

Politikayı değiştirmeden alanı bir kez geri kazanmak için tabloları manuel olarak silin:

```sql
SELECT name FROM system.tables WHERE database = 'system' AND match(name, '_log_[0-9]+$');
DROP TABLE IF EXISTS system.text_log_0 SYNC;
```

`system` veritabanı, düz bir `DROP TABLE` işlemini `database_atomic_delay_before_drop_table_sec` (varsayılan olarak sekiz dakika) kadar geciktiren `Atomic` motorunu kullanır. `SYNC` verileri hemen kaldırır; disk dolduğu için bunları siliyorsanız isteyeceğiniz şey de budur.


### Depolama {#storage}

Ayrıca dosyaları (ör. framework ve kütüphane ikili dosyaları) depolamak için bir çözüme ihtiyacınız olacak. Tuist sunucusu, sunucuya ait yapılar için S3 uyumlu depolama ve Azure Blob Storage'ı destekler.

> [!TIP]
> **Optimize edilmiş önbellekleme**
>
> Amacınız öncelikle önbellek gecikmesini azaltmaksa, tüm sunucuyu kendi altyapınızda barındırmanız gerekmeyebilir. CI veya geliştirici ağınıza yakın konumlara kendi altyapınızda barındırdığınız Kura düğümleri dağıtabilir ve bunları barındırılan Tuist sunucusuna veya kendi altyapınızda barındırdığınız sunucuya bağlayabilirsiniz.
>
> <.localized_link href="/guides/cache/self-host">kendi altyapınızda barındırılan önbellek kılavuzuna</.localized_link> bakın.


### Kendi altyapınızda barındırılan Kura düğümleri {#self-hosted-cache-nodes}

Kendi altyapınızda barındırılan Kura düğümlerini kendi altyapınızda barındırılan bir Tuist sunucusuyla kullanmak için:

1. Tuist sunucusunda `KURA_CONTROL_PLANE_CLIENT_ID` ve `KURA_CONTROL_PLANE_CLIENT_SECRET` değişkenlerini yapılandırın. İstemci kimliği **bir UUID olmalıdır**. <.localized_link href="/guides/cache/self-host#control-plane-client">kendi altyapınızda barındırılan önbellek kılavuzundaki</.localized_link> komutları kullanarak UUID'yi ve rastgele bir gizli anahtarı oluşturun ve bunları dağıtım gizli anahtarlarınızda saklayın.
2. Kura düğümlerini <.localized_link href="/guides/cache/self-host">kendi altyapınızda barındırılan önbellek kılavuzunu</.localized_link> takip ederek ve aynı kontrol düzlemi kimlik bilgilerini kullanarak dağıtın.
3. Her Kura düğümünü `KURA_REGISTRATION_URL` ve `KURA_ADVERTISED_HTTP_URL` ile yapılandırın. Kayıt heartbeat sinyalleri, sunucuya CLI'ya duyurabileceği hazır, istemciye yönelik Kura uç noktalarını bildirir.

## Yapılandırma {#configuration}

Servisin yapılandırması, çalışma zamanında ortam değişkenleri aracılığıyla yapılır. Bu değişkenlerin hassas doğası göz önüne alındığında, bunları şifreleyip güvenli parola yönetimi çözümlerinde saklamanızı öneririz. İçiniz rahat olsun, Tuist bu değişkenleri azami özenle ele alır ve loglarda asla görüntülenmemelerini sağlar.

> [!NOTE]
> **Başlangıç kontrolleri**
>
> Gerekli değişkenler başlangıçta doğrulanır. Herhangi biri eksikse, başlatma başarısız olur ve hata mesajı eksik değişkenleri detaylandırır.


### Kurum analitiği {#organization-context}

Kendi altyapısında barındırılan sunucular, kurum analitiğini varsayılan olarak devre dışı bırakır. Günlük sayıları yerel olarak hesaplamak için `TUIST_ORGANIZATION_CONTEXT_ENABLED=1` değerini ayarlayın ve sunucu ile işçileri yeniden başlatın. Yetkili aracılar, sayıları şu aracı kullanarak [`get_organization_context` MCP aracı](/guides/features/agentic-coding/mcp).

Her gün saat 04:17 UTC'de bir arka plan işi, ClickHouse'tan son yedi güne ait CI test ve Xcode derleme etkinliğini okur ve PostgreSQL'deki bir anlık görüntüyü değiştirir. Bağlam, ilk yenilemeden sonra kullanılabilir hale gelir. Tuist, 48 saatten eski anlık görüntüleri yok sayar.

### Lisans yapılandırması {#license-configuration}

Kendi altyapısında barındıran bir kullanıcı olarak, bir ortam değişkeni olarak açığa çıkarmanız gereken bir lisans alacaksınız. Lisans, dağıtımı doğrulamak ve hizmetin sözleşme koşulları çerçevesinde çalıştığından emin olmak için kullanılır.

| Ortam değişkeni | Açıklama | Gerekli | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_LICENSE` | Hizmet seviyesi sözleşmesi imzalandıktan sonra sağlanan lisans. Standart lisans anahtarını veya sunucunun harici hizmetlerle iletişim kuramadığı dış ağdan izole edilmiş ortamlarda kullanılan base64 ile kodlanmış sertifikayı kabul eder. | Evet | | `******` |

> [!UYARI]
> **Son kullanma tarihi**
>
> Lisansların bir son kullanma tarihi vardır. Lisansın sona ermesine 30 günden az bir süre kala, sunucuyla etkileşime giren Tuist komutlarını kullanırken kullanıcılar bir uyarı alır. Lisansınızı yenilemek isterseniz lütfen iletişime geçin: [contact@tuist.dev](mailto:contact@tuist.dev).


### Temel ortam yapılandırması {#base-environment-configuration}

| Ortam değişkeni | Açıklama | Gerekli | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_APP_URL` | Örneğe İnternet üzerinden erişmek için temel URL | Evet | | <https://tuist.dev> |
| `TUIST_SECRET_KEY_BASE` | Bilgileri şifrelemek için kullanılacak anahtar (ör. bir çerezdeki oturumlar) | Evet | | `c5786d9f869239cbddeca645575349a570ffebb332b64400c37256e1c9cb7ec831345d03dc0188edd129d09580d8cbf3ceaf17768e2048c037d9c31da5dcacfa` |
| `TUIST_SECRET_KEY_PASSWORD` | Hash'lenmiş parolalar oluşturmak için pepper | Hayır | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS` | Rastgele belirteçler oluşturmak için gizli anahtar | Hayır | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS` | Döndürme öncesi verilmiş belirteçleri hala doğrulayan önceki `TUIST_SECRET_KEY_TOKENS`. Süreleri dolduğunda (30 gün) kaldırın | Hayır | | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS_ACCESS_UNTIL` | Önceki anahtar, yenileme belirteçleri dışında hiçbir şeyi doğrulamayı bıraktığında. Önceki anahtar sızdıysa, bu süreyi eski yapılandırmaya sahip son sunucu durduktan 24 saat sonrasına ayarlayın. | Hayır | | `2026-12-31T12:00:00Z` |
| `TUIST_SECRET_KEY_ENCRYPTION` | Hassas verilerin AES-GCM şifrelemesi için anahtar. 32 bayttan uzun değerler ilk 32 baytlarına kırpılır; `TUIST_SECRET_KEY_ENCRYPTION_KEYS` tercih edin | Hayır | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_ENCRYPTION_KEYS` | Virgülle ayrılmış `id:base64` şifreleme anahtarları, her biri 32 bayt (`openssl rand -base64 32`). İlki yeni verileri şifreler; diğerleri ve `TUIST_SECRET_KEY_ENCRYPTION` (id `V1`) mevcut verilerin şifresini çözmeye devam eder. Mevcut verileri geçerli anahtara taşımak için `bin/tuist eval 'Tuist.Release.reencrypt_vault("<id>")'` komutunu kullanın | Hayır | | `k2:3q2+7w...` |
| `TUIST_SECRET_KEY_ENCRYPTION_CURRENT_KEY` | `TUIST_SECRET_KEY_ENCRYPTION_KEYS` içindeki ilk anahtar olmaması gerektiğinde, yeni verileri şifreleyen anahtarın kimliği | Hayır | | `V1` |
| `TUIST_SSO_CLIENT_ASSERTION_PRIVATE_KEYS` | Kuruluşların, bir istemci gizli anahtarı yerine `private_key_jwt` kullanarak Tuist'i OAuth2 SSO sağlayıcılarına doğrulamasını sağlayan, PEM olarak birleştirilmiş bir veya daha fazla RSA özel anahtarı (2048 bit veya daha fazla). İlk anahtar imzalar; her anahtar `/.well-known/sso-client-jwks.json` adresinde yayınlanır ve her biri için `/.well-known/sso-client-certificates/<kid>.pem` adresinde bir sertifika bulunur. Döndürmek için yeni anahtarı ekleyin, kuruluşların onu kaydetmesine izin verin ve ardından onu en başa taşıyın. Bu olmadan, kuruluşlar yalnızca bir istemci gizli anahtarı kullanabilir. | Hayır | | |
| `TUIST_USE_IPV6` | `1` olduğunda uygulamayı IPv6 adreslerini kullanacak şekilde yapılandırır | Hayır | `0` | `1`|
| `TUIST_LOG_LEVEL` | Uygulama için kullanılacak günlük düzeyi | Hayır | `info` | [Günlük düzeyleri](https://hexdocs.pm/logger/1.12.3/Logger.html#module-levels) |
| `TUIST_GITHUB_APP_NAME` | GitHub uygulamanızın `https://github.com/apps/<slug>` adresinden alınan slug'ı. Uygulamayı yüklemek için gereklidir. Bkz. <.localized_link href="/guides/server/self-host/server#platform-github">GitHub</.localized_link> | Hayır | | `my-app` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | Otomatik PR yorumları gönderme gibi ek işlevlerin kilidini açmak için GitHub uygulamasında kullanılan base64 kodlu özel anahtar | Hayır | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` | |
| `TUIST_GITHUB_APP_PRIVATE_KEY` | Otomatik PR yorumları gönderme gibi ek işlevlerin kilidini açmak için GitHub uygulamasında kullanılan özel anahtar. **Özel karakterlerle ilgili sorunları önlemek için bunun yerine base64 kodlu sürümü kullanmanızı öneririz** | Hayır | `-----BEGIN RSA...` | |
| `TUIST_OPERATOR_EMAIL_DOMAIN` | E-posta adresi `@<this-domain>` ile biten ve bu adresin kontrolüne sahip olduğunu kanıtlayan kullanıcılar, işlemler URL'lerine (`/ops/*`) erişebilir. Ayarlanmadığında, kimse bunlara erişemez. Bkz. [İşlemler](#operations) | Hayır | | `example.com` |
| `TUIST_SERVER_VERSION_IDENTIFIER` | Sunucu örneğini tanımlamak için gösterge paneli gezinme çubuğunda rozet olarak görüntülenen bir etiket (örn. bir sürüm numarası veya dal adı) | Hayır | Geliştirme ortamında Git dalı | `v1.2.3` |
| `TUIST_WEB` | Web sunucusu uç noktasını etkinleştir | Hayır | `1` | `1` veya `0` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS` | Oturum açmadan derleme ve test içgörülerinin gönderilmesine izin ver. Bkz. [Ağ güvenilen erişim](#network-trusted-access) , kurulum ve güvenlik gereksinimleri için. | Hayır | `false` | `true` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES` | Oturum açmadan gönderilen bir raporun sıkıştırılmış veya sıkıştırılmamış en büyük gövdesi. Sunucunun 50 MB'lık istek sınırı hala geçerlidir. Bkz. [Ağ güvenilen erişim](#network-trusted-access). | Hayır | `8000000` | `20000000` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER` | Oturum açmadan gönderilen raporların öğe ve yapı sınırlarını çarpar. Bkz. [Ağ güvenilen erişim](#network-trusted-access). | Hayır | `1` | `3` |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS` | Oturum açmadan önbellek okumalarına ve yazmalarına izin ver. Bkz. [Ağ güvenilen erişim](#network-trusted-access) , kurulum ve güvenlik gereksinimleri için. | Hayır | `false` | `true` |
| `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` | İzlemelerin gönderileceği OpenTelemetry Collector gRPC uç noktası | Hayır | | `http://localhost:4317` |
| `TUIST_LOKI_URL` | Günlüklerin gönderileceği Loki uyumlu bir uç noktanın temel URL'si (örn. Grafana Alloy veya Loki) | Hayır | | `http://localhost:3100` |

> [!UYARI]
> **Uygulamayı HTTPS üzerinden sunun**
>
> Oturum çerezleri `Secure` olarak işaretlenir, bu nedenle tarayıcılar bunları düz `http://` üzerinden bırakır ve kullanıcılar oturum açamaz. Sunucunun önünde TLS'i sonlandırın (dahili CA'nızdan bir sertifikaya sahip bir ters proxy yeterlidir) ve `TUIST_APP_URL`'yi `https://` URL'sine ayarlayın; bu, dahili veya yalnızca VPN'li dağıtımlar için bile geçerlidir.

#### Ters proxy arkasındaki istemci adresleri {#client-addresses-behind-a-reverse-proxy}

Sunucu, oturum açma ve API hız sınırlarını istemci adresine göre anahtarlar ve istekleri bu adrese göre günlüğe kaydeder. Bir ters proxy arkasında, bu adresi `X-Forwarded-For`'dan okur ve yalnızca özel bir ağdaki (RFC 1918, taşıyıcı sınıfı NAT, geri döngü, bağlantı-yerel veya IPv6 benzersiz yerel adresler) bir proxy'nin yazdığına inanır: başlıktaki en sağdaki genel adresi alır, böylece bir istemci başlığı göndererek kendi adresini seçemez. `203.0.113.7:51234` gibi bağlantı noktası içeren girişler de okunur.

Proxy sunucuya genel bir adresten bağlanırsa, sunucu başlığı yok sayar ve her istek proxy'den geliyormuş gibi sayılır, bu nedenle tüm istemciler tek bir hız sınırı bütçesini paylaşır. İstemci başına sınırları korumak için proxy'yi sunucuya özel bir ağ üzerinden bağlayın. Önceki sürümler, herhangi bir bağlantıdan en soldaki `X-Forwarded-For` girişini alıyordu.

Güvenilmez bir şey, örneğin bir Kubernetes kümesindeki diğer iş yükleri, o özel ağ üzerinden sunucuya ulaşabiliyorsa, bu başlıkları kendisi gönderebilir ve adresini seçebilir. `TUIST_TRUSTED_PROXIES`'yi proxy'lere, adreslerin, CIDR aralıklarının ve DNS adlarının virgülle ayrılmış bir listesi olarak ayarlayın; sunucu yalnızca bunlardan gelen yönlendirme başlıklarına inanır. DNS adları her beş saniyede bir çözümlenir, bu nedenle ingress controller Pod'larınızı seçen başsız bir Service, Pod'lar değiştirildikçe listeyi güncel tutar, örneğin `TUIST_TRUSTED_PROXIES=ingress-nginx-controller-peers.ingress-nginx.svc.cluster.local`. Başka bir eşten gelen herhangi bir istek, o eşten geliyormuş gibi sayılır.

`TUIST_TRUSTED_PROXIES` ayarlandıktan sonra, hiçbir adrese çözümlenmeyen bir ad hiçbir proxy'ye güvenmez. Her özel eşe güvenmeye geri dönmez, bu nedenle proxy üzerinden gelen her istek proxy'den geliyormuş gibi sayılır ve tüm istemciler tek bir hız sınırı bütçesini paylaşır. Sunucu, bu durum devam ettiği sürece her dakika bir hata günlüğe kaydeder. DNS sunucusuna ulaşılamazsa, sunucu bir adın son adreslerini beş dakikaya kadar saklar; adın mevcut olmadığını bildirirse, sunucu bunları hemen bırakır. Başlangıçta sunucu, adların çözümlenmesi için üç saniyeye kadar bekler, ardından onlara güvenmeden başlar ve yeniden denemeye devam eder. Değişkeni ayarlamadan önce Service'i oluşturun.

### Veritabanı yapılandırması {#database-configuration}

Veritabanı bağlantısını yapılandırmak için aşağıdaki ortam değişkenleri kullanılır:

| Ortam değişkeni | Açıklama | Gerekli | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `DATABASE_URL` | Postgres veritabanına erişmek için URL. URL'nin kimlik doğrulama bilgilerini içermesi gerektiğini unutmayın. | Evet | | `postgres://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_SCHEMA` | Tuist'in uygulama tabloları tarafından kullanılan PostgreSQL şeması. Veritabanı politikanız `public` şemasının kullanılmasına izin vermiyorsa bunu ayarlayın. Şema adı, tırnak içine alınmamış bir PostgreSQL tanımlayıcısı olmalıdır. | Hayır | `public` | `tuist` |
| `TUIST_MIGRATION_DATABASE_URL` | Yalnızca `Tuist.Release.migrate` tarafından kullanılan isteğe bağlı Postgres URL'si. `DATABASE_URL` daha kısıtlı bir çalışma zamanı rolünü işaret ettiğinde bunu bir sahip rolü URL'si olarak ayarlayın. | Hayır | `DATABASE_URL` | `postgres://owner:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_RUNTIME_ROLE` | Migration'ların tamamlandıktan sonra uygulama tablosu ayrıcalıklarını vermesi gereken çalışma zamanı Postgres rolü. Web sunucusu şema sahibi olarak bağlanmamalıysa bunu `TUIST_MIGRATION_DATABASE_URL` ile kullanın. | Hayır | | `tuist_web` |
| `TUIST_CLICKHOUSE_URL` | ClickHouse veritabanına erişmek için URL. URL'nin kimlik doğrulama bilgilerini içermesi gerektiğini unutmayın. | Hayır | | `http://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_USE_SSL_FOR_DATABASE` | Değer true olduğunda, [SSL](https://en.wikipedia.org/wiki/Transport_Layer_Security) kullanarak veritabanına bağlanır. `TUIST_DATABASE_SSL_VERIFY` etkinleştirilmediği sürece sunucu sertifikası doğrulanmaz. | Hayır | `1` | `1` |
| `TUIST_DATABASE_SSL_VERIFY` | Değer true olduğunda, veritabanı sunucu sertifikası güvenilir bir CA'ya zincirlenmeli ve `DATABASE_URL` ana bilgisayarıyla eşleşmelidir. `TUIST_USE_SSL_FOR_DATABASE` gerektirir. Etkinleştirmenizi öneririz. | Hayır | `0` | `1` |
| `TUIST_DATABASE_SSL_CA_CERT_FILE` | Veritabanı sunucusunu doğrulamak için kullanılan CA sertifikalarını içeren PEM dosyasının yolu. Ayarlanmadığında, işletim sisteminin güven deposu kullanılır. | Hayır | | `/etc/tuist/rds-global-bundle.pem` |
| `TUIST_DATABASE_POOL_SIZE` | Bağlantı havuzunda açık tutulacak bağlantı sayısı | Hayır | `10` | `10` |
| `TUIST_DATABASE_QUEUE_TARGET` | Havuzdan çekilen tüm bağlantıların kuyruk aralığından daha uzun sürüp sürmediğini kontrol etme aralığı (milisaniye cinsinden) [(Daha fazla bilgi)](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | Hayır | `300` | `300` |
| `TUIST_DATABASE_QUEUE_INTERVAL` | Havuzun yeni bağlantıları bırakmaya başlaması gerekip gerekmediğini belirlemek için kuyruktaki eşik süresi (milisaniye cinsinden) [(Daha fazla bilgi)](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | Hayır | `1000` | `1000` |
| `TUIST_CLICKHOUSE_FLUSH_INTERVAL_MS` | ClickHouse arabellek temizlemeleri arasındaki milisaniye cinsinden zaman aralığı | Hayır | `5000` | `5000` |
| `TUIST_CLICKHOUSE_MAX_BUFFER_SIZE` | Zorla temizleme öncesi maksimum ClickHouse arabellek boyutu (bayt cinsinden) | Hayır | `1000000` | `1000000` |
| `TUIST_CLICKHOUSE_BUFFER_POOL_SIZE` | Çalıştırılacak ClickHouse arabellek işlemi sayısı | Hayır | `5` | `5` |

Varsayılan olarak Tuist, veritabanı bağlantısını şifreler ancak sunucu sertifikasını doğrulamaz; bu nedenle ağ yolundaki bir saldırgan veritabanı kimliğine bürünebilir. Doğrulamak için `TUIST_DATABASE_SSL_VERIFY=1` ayarlayın. Sağlayıcınız Amazon RDS ve Google Cloud SQL'de olduğu gibi sertifikaları kendi CA'sıyla imzalıyorsa, CA paketini indirin, konteynere bağlayın ve `TUIST_DATABASE_SSL_CA_CERT_FILE` değişkenini buna yönlendirin. `DATABASE_URL` içindeki ana bilgisayar, sertifikadaki bir ad veya IP adresiyle eşleşmelidir. Doğrulama etkinleştirildiğinde, bu kontrolleri geçemeyen bir sertifika tüm veritabanı bağlantılarının başarısız olmasına neden olur; bu nedenle etkinleştirdikten sonra sunucu günlüklerinde `Bad Certificate` veya `Unknown CA` hatalarını kontrol edin.

`TUIST_DATABASE_SCHEMA` `public` olmadığında, release migration'ları Ecto migration zincirini çalıştırmadan önce şema mevcut değilse onu oluşturur. Migration rolü şema oluşturamıyorsa, şemayı önceden oluşturun ve migration rolünü onun sahibi yapın.

Tuist, oturum `search_path` değerini ayarlayarak bağlantıyı özel şemaya yönlendirir. Bazı havuzlu veya proxy'li Postgres kurulumları (örneğin PgBouncer veya başlangıç parametrelerini kısıtlayan yönetilen veritabanları) bunu uygulamaz ve oturum `public` şemasına geri döner; bu durum migration'lar sırasında `permission denied for schema public` hatası olarak ortaya çıkar. Böyle bir kurulum üzerinden bağlanırken, proxy'den bağımsız olarak her oturumun bu şemada başlaması için şemayı rolün kendisine sabitleyin:

```sql
CREATE SCHEMA IF NOT EXISTS tuist AUTHORIZATION <migration_role>;
ALTER ROLE <migration_role> IN DATABASE <database> SET search_path = tuist;
-- If the web server connects as a separate runtime role (TUIST_DATABASE_RUNTIME_ROLE):
ALTER ROLE <runtime_role> IN DATABASE <database> SET search_path = tuist;
```

### Kimlik doğrulama ortamı yapılandırması {#authentication-environment-configuration}

Kimlik doğrulama işlemini şu aracılığıyla kolaylaştırırız: [kimlik sağlayıcıları (IdP)](https://en.wikipedia.org/wiki/Identity_provider). Bunu kullanmak için, seçilen sağlayıcı için gerekli tüm ortam değişkenlerinin sunucu ortamında bulunduğundan emin olun. **Eksik değişkenler** Tuist'in bu sağlayıcıyı atlamasına neden olur.

#### E-posta ve şifre {#email-and-password}

E-posta ve şifre ile oturum açma ve kendi kendine kayıt özellikleri yerleşiktir ve varsayılan olarak etkindir. Bir kimlik sağlayıcı gerektirmek istediğiniz bir örnekte (örneğin, SSO'yu zorlarken), bunları tamamen kapatabilirsiniz. Bu işlem, e-posta/şifre formunu, kayıt bağlantısını ve şifre sıfırlama akışını oturum açma deneyiminden kaldırır ve CLI'nin kullandığı e-posta/şifre uç noktası da dahil olmak üzere eşleşen tüm sunucu tarafı uç noktalarını kapatır (`tuist auth`).

| Ortam değişkeni | Açıklama | Gerekli | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_EMAIL_AUTH_ENABLED` | E-posta ve şifre ile oturum açıp kayıt olunup olunamayacağını belirler. E-posta/şifre formunu, kayıt bağlantısını ve şifre sıfırlama akışını oturum açma sayfasından kaldırmak ve eşleşen sunucu tarafı uç noktalarını kapatmak için `0` olarak ayarlayın | Hayır | `1` | `0` |

#### Yapılandırılmış bir kimlik sağlayıcıyı devre dışı bırakma {#disabling-a-configured-identity-provider}

Varsayılan olarak, bir sağlayıcı yapılandırıldığında oturum açma seçeneği olarak görünür. Bir sağlayıcıyı yapılandırılmış halde tutarken (kimlik bilgileri ayarlanmış kalır) onu oturum açma ve kayıt sayfalarından kaldırmak için ilgili anahtarı `0` olarak ayarlayın. GitHub, Google ve Apple için bu işlem oturum açma geri çağrısını da kapatır, böylece yöntem uçtan uca kullanılamaz hale gelir.

| Ortam değişkeni | Açıklama | Gerekli | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_AUTH_ENABLED` | GitHub ile oturum açılıp açılamayacağını belirler (bkz. [GitHub](#github) bölümü, Uygulamanın kimlik bilgilerini neden oturum açma ile paylaştığını açıklar) | Hayır | `1` | `0` |
| `TUIST_GOOGLE_AUTH_ENABLED` | Google ile oturum açılıp açılamayacağını belirler | Hayır | `1` | `0` |
| `TUIST_OKTA_AUTH_ENABLED` | Yapılandırılmış Okta sağlayıcısının bir oturum açma seçeneği olarak görünüp görünmeyeceğini belirler | Hayır | `1` | `0` |
| `TUIST_APPLE_AUTH_ENABLED` | Apple ile oturum açılıp açılamayacağını belirler | Hayır | `1` | `0` |

#### GitHub {#github}

Bir [GitHub Uygulaması](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) kullanarak kimlik doğrulama yapmanızı öneririz, ancak [OAuth Uygulaması](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/creating-an-oauth-app)da kullanabilirsiniz. Sunucu ortamında GitHub tarafından belirtilen tüm temel ortam değişkenlerini eklediğinizden emin olun. Eksik değişkenler, Tuist'in GitHub kimlik doğrulamasını atlamasına neden olur. GitHub uygulamasını doğru şekilde kurmak için:
- GitHub uygulamasının genel ayarlarında:
    - `Client ID` değerini kopyalayın ve `TUIST_GITHUB_APP_CLIENT_ID` olarak ayarlayın
    - Yeni bir `client secret` oluşturun, kopyalayın ve `TUIST_GITHUB_APP_CLIENT_SECRET` olarak ayarlayın
    - `Callback URL` değerini `http://YOUR_APP_URL/users/auth/github/callback` olarak ayarlayın. `YOUR_APP_URL` yerine sunucunuzun IP adresini de kullanabilirsiniz.
- Aşağıdaki izinler gereklidir:
  - Depolar:
    - Çekme istekleri: Okuma ve yazma
  - Hesaplar:
    - E-posta adresleri: Yalnızca okuma

`Permissions and events` bölümünün `Account permissions` kısmında, `Email addresses` iznini `Read-only` olarak ayarlayın.

Ardından, Tuist sunucusunun çalıştığı ortamda aşağıdaki ortam değişkenlerini kullanıma açmanız gerekir:

| Ortam değişkeni | Açıklama | Gerekli | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_CLIENT_ID` | GitHub uygulamasının istemci kimliği | Evet | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | Uygulamanın istemci gizli anahtarı | Evet | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_AUTH_ENABLED` | GitHub'ın oturum açmak için kullanılıp kullanılamayacağı. Platform entegrasyonları (PR yorumları vb.) için yapılandırdığınız GitHub Uygulaması, istemci kimlik bilgilerini oturum açma ile paylaştığından, aksi takdirde bir oturum açma seçeneği olarak görünür. Uygulamayı korurken GitHub'ı oturum açma sayfasından kaldırmak için `0` olarak ayarlayın | Hayır | `1` | `0` |

#### Google {#google}

Google kullanarak kimlik doğrulama ayarlayabilirsiniz [OAuth 2](https://developers.google.com/identity/protocols/oauth2). Bunun için, OAuth istemci kimliği türünde yeni bir kimlik bilgisi oluşturmanız gerekecektir. Kimlik bilgilerini oluştururken, uygulama türü olarak "Web Uygulaması"nı seçin, adını `Tuist` verin ve yönlendirme URI'sini `{base_url}/users/auth/google/callback` olarak ayarlayın; burada `base_url`, barındırılan hizmetinizin çalıştığı URL'dir. Uygulamayı oluşturduktan sonra, istemci kimliğini ve gizli anahtarını kopyalayın ve bunları sırasıyla `GOOGLE_CLIENT_ID` ve `GOOGLE_CLIENT_SECRET` ortam değişkenleri olarak ayarlayın.

> [!NOTE]
> **Onay ekranı kapsamları**
>
> Bir onay ekranı oluşturmanız gerekebilir. Bunu yaparken, `userinfo.email` ve `openid` kapsamlarını eklediğinizden ve uygulamayı dahili olarak işaretlediğinizden emin olun.


#### Okta {#okta}

Okta ile kimlik doğrulamayı [OAuth 2.0](https://oauth.net/2/)  protokolü üzerinden etkinleştirebilirsiniz.  [bir uygulama oluşturmanız](https://developer.okta.com/docs/en/guides/implement-oauth-for-okta/main/#create-an-oauth-2-0-app-in-okta) gerekecektir. Okta üzerinde <.localized_link href="/guides/integrations/authentication/sso#okta">bu talimatları</.localized_link> izleyerek.

Okta uygulamasının kurulumu sırasında istemci kimliğini ve gizli anahtarını aldıktan sonra aşağıdaki ortam değişkenlerini ayarlamanız gerekecektir:

| Ortam değişkeni | Açıklama | Gerekli | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_OKTA_1_CLIENT_ID` | Okta'da kimlik doğrulamak için istemci kimliği. Bu değer kuruluş kimliğiniz olmalıdır | Evet | | |
| `TUIST_OKTA_1_CLIENT_SECRET` | Okta'da kimlik doğrulamak için istemci gizli anahtarı | Evet | | |

`1` sayısı kuruluş kimliğinizle değiştirilmelidir. Bu genellikle 1 olur, ancak veritabanınızdan kontrol edin.

### Depolama ortamı yapılandırması {#storage-environment-configuration}

 Tuist, API aracılığıyla yüklenen artefaktları barındırmak için depolama alanına ihtiyaç duyar. Etkili bir şekilde **çalışması için desteklenen depolama çözümlerinden birini yapılandırmak** gerekir.

Sunucu artefakt arka ucunu seçmek için `TUIST_OBJECT_STORAGE_PROVIDER` değişkenini ayarlayın:

| Ortam değişkeni | Açıklama | Gerekli | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_OBJECT_STORAGE_PROVIDER` | Sunucu artefakt depolama arka ucu. S3 uyumlu depolama için `s3` veya Azure Blob Storage için `azure_blob` kullanın | Hayır | `s3` | `azure_blob` |

#### S3 uyumlu depolama alanları {#s3compliant-storages}

Artefaktları depolamak için S3 uyumlu herhangi bir depolama sağlayıcısı kullanabilirsiniz. Depolama sağlayıcısıyla entegrasyonu doğrulamak ve yapılandırmak için aşağıdaki ortam değişkenleri gereklidir:

| Ortam değişkeni | Açıklama | Gerekli | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_S3_ACCESS_KEY_ID` veya `AWS_ACCESS_KEY_ID` | Depolama sağlayıcısında kimlik doğrulaması yapmak için erişim anahtarı kimliği | Evet | | `AKIAIOSFOD` |
| `TUIST_S3_SECRET_ACCESS_KEY` veya `AWS_SECRET_ACCESS_KEY` | Depolama sağlayıcısında kimlik doğrulaması yapmak için gizli erişim anahtarı | Evet | | `wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY` |
| `TUIST_S3_REGION` veya `AWS_REGION` | Kovanın bulunduğu bölge | Hayır | `auto` | `us-west-2` |
| `TUIST_S3_ENDPOINT` veya `AWS_ENDPOINT` | Depolama sağlayıcısının uç noktası | Evet | | `https://s3.us-west-2.amazonaws.com` |
| `TUIST_S3_BUCKET_NAME` | Artefaktların depolanacağı kovanın adı | Evet | | `tuist-artifacts` |
| `TUIST_S3_CA_CERT_PEM` | S3 HTTPS bağlantılarını doğrulamak için PEM kodlu CA sertifikası. Kendinden imzalı sertifikalara veya dahili Sertifika Yetkililerine sahip yalıtılmış ortamlar için kullanışlıdır. | Hayır | Sistem CA paketi | `-----BEGIN CERTIFICATE-----\n...\n-----END CERTIFICATE-----` |
| `TUIST_S3_CONNECT_TIMEOUT` | Depolama sağlayıcısına bağlantı kurmak için zaman aşımı (milisaniye cinsinden) | Hayır | `3000` | `3000` |
| `TUIST_S3_RECEIVE_TIMEOUT` | Depolama sağlayıcısından veri almak için zaman aşımı (milisaniye cinsinden) | Hayır | `5000` | `5000` |
| `TUIST_S3_POOL_TIMEOUT` | Depolama sağlayıcısına bağlantı havuzu için zaman aşımı (milisaniye cinsinden). Zaman aşımı olmaması için `infinity` kullanın | Hayır | `5000` | `5000` |
| `TUIST_S3_POOL_MAX_IDLE_TIME` | Havuzdaki bağlantılar için maksimum boşta kalma süresi (milisaniye cinsinden). Bağlantıları süresiz olarak canlı tutmak için `infinity` kullanın | Hayır | `infinity` | `60000` |
| `TUIST_S3_POOL_SIZE` | Havuz başına maksimum bağlantı sayısı | Hayır | `500` | `500` |
| `TUIST_S3_POOL_COUNT` | Kullanılacak bağlantı havuzu sayısı | Hayır | Sistem zamanlayıcılarının sayısı | `4` |
| `TUIST_S3_PROTOCOL` | Depolama sağlayıcısına bağlanırken kullanılacak protokol (`http1` veya `http2`) | Hayır | `http1` | `http1` |
| `TUIST_S3_VIRTUAL_HOST` | URL'nin bucket adı bir alt alan ad (sanal ana makine) olarak kullanılarak oluşturulup oluşturulmayacağı | Hayır | `false` | `1` |

> [!NOTE]
> **Ortam değişkenlerinden AWS web kimlik doğrulaması**
>
> Depolama sağlayıcınız AWS ise ve bir web kimlik belirteci kullanarak kimlik doğrulaması yapmak istiyorsanız, `TUIST_S3_AUTHENTICATION_METHOD` ortam değişkenini `aws_web_identity_token_from_env_vars` olarak ayarlayabilirsiniz; Tuist, geleneksel AWS ortam değişkenlerini kullanarak bu yöntemi kullanacaktır.


#### Google Cloud Storage {#google-cloud-storage}
Google Cloud Storage için [bu belgeleri](https://cloud.google.com/storage/docs/authentication/managing-hmackeys) `AWS_ACCESS_KEY_ID` ve `AWS_SECRET_ACCESS_KEY` çiftini almak için izleyin. `AWS_ENDPOINT`, `https://storage.googleapis.com` olarak ayarlanmalıdır. Diğer ortam değişkenleri, S3 uyumlu diğer tüm depolama alanlarıyla aynıdır.

#### Azure Blob Storage {#azure-blob-storage}

Azure Blob Storage için `TUIST_OBJECT_STORAGE_PROVIDER=azure_blob` değerini ayarlayın ve Azure depolama hesabı kimlik bilgilerini yapılandırın:

| Ortam değişkeni | Açıklama | Gerekli | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_AZURE_STORAGE_ACCOUNT_NAME` | Azure Storage hesap adı | Evet | | `tuiststorage` |
| `TUIST_AZURE_STORAGE_ACCOUNT_KEY` | Azure Blob REST isteklerini ve SAS URL'lerini imzalamak için kullanılan depolama hesabı erişim anahtarı | Evet | | `******` |
| `TUIST_AZURE_BLOB_CONTAINER_NAME` | Sunucu yapıtlarının depolandığı konteyner | Evet | | `tuist-artifacts` |
| `TUIST_AZURE_BLOB_ENDPOINT` | Blob hizmeti uç noktası. `https://<account>.blob.core.windows.net` adresini kullanmak için belirtmeyin | Hayır | Hesap adından türetilir | `https://tuiststorage.blob.core.windows.net` |
| `TUIST_AZURE_BLOB_SERVICE_VERSION` | İmzalı istekler ve SAS URL'leri için kullanılan Azure Blob REST API sürümü | Hayır | `2020-12-06` | `2020-12-06` |

Helm chart kullanırken `server.storage.provider=azure_blob` ayarlayın ve `server.azureBlob.*` alanlarını doldurun. Chart'ın üst düzey `objectStorage` ayarları S3 uyumlu kalır çünkü isteğe bağlı önbellek ve registry-mirror iş yükleri hala S3 uyumlu depolama bekler. Bu iş yükleri devre dışı bırakılmışsa ve sunucu Azure Blob kullanıyorsa, gömülü MinIO hizmetini dağıtmaktan kaçınmak için `objectStorage.mode=external` ayarlayın ve harici nesne depolama uç noktasını ile kimlik bilgilerini boş bırakın.

#### Yapıt saklama {#artifact-retention}

Kendi sunucularınızda barındırdığınız örneklerde yapıt temizliği varsayılan olarak devre dışıdır. Desteklenen her yapıt türünün kendi ortam değişkeni vardır. İlgili yapıt türü için temizliği etkinleştirmek üzere bir değişkeni pozitif bir tam sayı gün değerine ayarlayın. Bir değişkeni ayarlanmamış veya boş bırakmak, temizliği yalnızca o yapıt türü için devre dışı bırakır.

```bash
TUIST_CACHE_ARTIFACT_RETENTION_DAYS=30
TUIST_APP_PREVIEW_RETENTION_DAYS=30
TUIST_BUILD_ARCHIVE_RETENTION_DAYS=60
TUIST_RUN_ARTIFACT_RETENTION_DAYS=30
TUIST_TEST_ATTACHMENT_RETENTION_DAYS=30
TUIST_SHARD_BUNDLE_RETENTION_DAYS=14
```

Helm chart ile aynı pencereleri bir map olarak yapılandırın:

```yaml
server:
  artifactRetentionDays:
    cacheArtifacts: 30
    appPreviews: 30
    buildArchives: 60
    runArtifacts: 30
    testAttachments: 30
    shardBundles: 14
```

Altı anahtarın da isteğe bağlıdır. Bu örnek, bağımsız bir saklama penceresiyle desteklenen her yapıt türünü etkinleştirir. İlgili yapıt türü için temizliği devre dışı bırakmak üzere bir anahtarı atlayın veya değerini boş bırakın. Kendi sunucularınızda barındırdığınız saklama pencerelerinin 30 günlük bir üst sınırı yoktur. Pozitif tam sayı olmayan yapılandırılmış değerler, sunucunun başlangıçta hata vermesine neden olur.

Bir saklama değişkenini değiştirdikten sonra sunucuyu yeniden başlatın. Kuyruğa alınmış her kendi sunucularınızda barındırılan temizlik yığını, dosyaları silmeden önce geçerli yapılandırmayı kontrol eder; bu nedenle bir değişkenin ayarını kaldırmak veya boş bırakmak ya da penceresini artırmak, yeniden başlatmadan sonra dosyaları bekleyen işlerden de korur.

| Ortam değişkeni | Nesne depolamadan kaldırılan yapıt dosyaları |
| --- | --- |
| `TUIST_CACHE_ARTIFACT_RETENTION_DAYS` | Xcode önbelleği, eski içerik adresli depolama önbelleği, modül önbelleği ve Gradle önbellek dosyaları |
| `TUIST_APP_PREVIEW_RETENTION_DAYS` | Uygulama önizleme derlemeleri ve simgeleri |
| `TUIST_BUILD_ARCHIVE_RETENTION_DAYS` | Güncel ve eski derleme arşivleri |
| `TUIST_RUN_ARTIFACT_RETENTION_DAYS` | Sonuç paketleri, çağrı kayıtları ve oturum arşivleri dahil olmak üzere süresi dolmuş bir çalıştırmanın yapıt öneki altında depolanan tüm nesneler |
| `TUIST_TEST_ATTACHMENT_RETENTION_DAYS` | Test çalıştırması ekleri |
| `TUIST_SHARD_BUNDLE_RETENTION_DAYS` | Test parça paketleri |

Zamanlanmış temizlik yalnızca yapıt blob'larını kaldırır. İlgili PostgreSQL ve ClickHouse satırlarını korur, böylece derleme, test, çalıştırma, önizleme ve parça meta verileri, indirmelerinin süresi dolduktan sonra da panolarda görünür kalabilir. Bu yapılandırma ClickHouse tablosu saklama kurallarını değiştirmez.

### E-posta yapılandırması {#email-configuration}

Tuist, kullanıcı kimlik doğrulaması ve işlem bildirimleri (örn. parola sıfırlama, hesap bildirimleri) için e-posta işlevi gerektirir. Şu anda, **yalnızca Mailgun desteklenmektedir** e-posta sağlayıcısı olarak.

| Ortam değişkeni | Açıklama | Gerekli | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_MAILGUN_API_KEY` | Mailgun ile kimlik doğrulama için API anahtarı | Evet* | | `key-1234567890abcdef` |
| `TUIST_MAILING_DOMAIN` | E-postaların gönderileceği alan adı | Evet* | | `mg.tuist.io` |
| `TUIST_MAILING_FROM_ADDRESS` | "Kimden" alanında görünecek e-posta adresi | Evet* | | `noreply@tuist.io` |
| `TUIST_MAILING_REPLY_TO_ADDRESS` | Kullanıcı yanıtları için isteğe bağlı yanıt adresi | Hayır | | `support@tuist.dev` |
| `TUIST_SKIP_EMAIL_CONFIRMATION` | Yeni kullanıcı kayıtları için e-posta doğrulamasını atla. Etkinleştirildiğinde, kullanıcılar otomatik olarak doğrulanır ve kayıt olduktan hemen sonra oturum açabilir | Hayır | E-posta yapılandırılmamışsa `true`, yapılandırılmışsa `false` | `true`, `false`, `1`, `0` |

\* E-posta yapılandırma değişkenleri yalnızca e-posta göndermek istiyorsanız gereklidir. Yapılandırılmazsa, e-posta doğrulaması otomatik olarak atlanır

> [!NOTE]
> **SMTP desteği**
>
> Genel SMTP desteği şu anda kullanılamamaktadır. Şirket içi dağıtımınız için SMTP desteğine ihtiyacınız varsa lütfen şu adres üzerinden iletişime geçin [contact@tuist.dev](mailto:contact@tuist.dev) gereksinimlerinizi görüşmek için.


> [!NOTE]
> **Ağdan yalıtılmış dağıtımlar**
>
> İnternet erişimi veya e-posta sağlayıcı yapılandırması olmayan şirket içi kurulumlarda, e-posta onayı varsayılan olarak otomatik olarak atlanır. Kullanıcılar kayıt olduktan hemen sonra oturum açabilir. E-posta yapılandırdıysanız ancak yine de onayı atlamak istiyorsanız, `TUIST_SKIP_EMAIL_CONFIRMATION=true` olarak ayarlayın. E-posta yapılandırıldığında e-posta onayını zorunlu kılmak için `TUIST_SKIP_EMAIL_CONFIRMATION=false` olarak ayarlayın..

> [!NOTE]
> **E-posta kotaları ve parola sıfırlama bağlantıları**
>
> E-posta yapılandırıldığında, davet e-postaları (oluşturulan, toplu veya yeniden gönderilen) alıcı başına her beş dakikada bir ile sınırlıdır ve organizasyon ile davet eden kişi başına saatte 50'lik bir yenileme hızıyla 50'lik patlamalarla sınırlandırılır. Bir daveti iptal etmek bütçeyi geri yüklemez ve davetler API'si tükenmiş bir bütçeyi `429` ve `Retry-After` ile yanıtlar. Birden fazla çoğaltma ile, dağıtım genelinde kotalar için paylaşımlı Valkey yapılandırın; yapılandırılmış ancak kullanılamaz durumdaysa, davet e-postaları reddedilir. Parola sıfırlama bağlantıları 15 dakika sonra sona erer.


### Git platformu yapılandırması {#git-platform-configuration}

Tuist, pull request'lerinize otomatik olarak yorum gönderme gibi ek özellikler sağlamak için <.localized_link href="/guides/server/authentication">Git platformlarıyla tümleşebilir</.localized_link>.

#### GitHub {#platform-github}

Kendiniz barındırdığınız bir Tuist sunucusu, `https://tuist.dev` üzerinde çalışan GitHub Uygulamasını kuramaz. GitHub Uygulamaları onları kaydeden sunucuya bağlıdır, bu nedenle dağıtımınızın github.com üzerinde kendi Uygulamasına ihtiyacı vardır.

##### Uygulamayı Kaydetme {#platform-github-registering-the-app}

[Bir GitHub Uygulaması oluşturun](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) GitHub organizasyonunuza ait. Kimlik doğrulama için oluşturduğunuz Uygulamayı, bir OAuth Uygulaması oluşturmadıysanız yeniden kullanabilirsiniz. `YOUR_APP_URL` yerine `TUIST_APP_URL` değerini yazarak aşağıdakilerle yapılandırın:

| Ayar | Değer |
| --- | --- |
| Geri Çağırma URL'leri | `YOUR_APP_URL/users/auth/github/callback`, `YOUR_APP_URL/integrations/github/authorize` ve `YOUR_APP_URL/integrations/github/connect/callback` |
| Kurulum URL'si | `YOUR_APP_URL/integrations/github/setup` |
| Güncellemede yönlendir | Etkin |
| Webhook URL'si | `YOUR_APP_URL/webhooks/github` |
| Webhook sırrı | Herhangi bir rastgele dize. Bunu `TUIST_GITHUB_APP_WEBHOOK_SECRET` olarak ayarlayacaksınız |

Aşağıdaki depo izinlerini verin:

| İzin | Erişim |
| --- | --- |
| İçerikler | Yalnızca okuma |
| Meta veriler | Yalnızca okuma |
| Sorunlar | Okuma ve yazma |
| Pull request'ler | Okuma ve yazma |
| Checks | Okuma ve yazma |

Aşağıdaki **Üyeler: salt okunur** organizasyon iznini de verin. github.com kurulumu sırasında Tuist, bir organizasyon kurulumunu bağlayan kişinin etkin bir GitHub organizasyonu sahibi olduğunu kontrol eder; bu kişi yalnızca depolarından birine erişimi olan biri olmamalıdır.

Uygulamayı `Check run`, `Pull request` ve `Issue comment` olaylarına abone edin.

Aşağıdaki seçeneği **Kurulum sırasında kullanıcı yetkilendirmesi (OAuth) iste** devre dışı bırakın, böylece GitHub yükleyicileri Kurulum URL'sine gönderir. Tuist, kurulum sahipliğini doğrulamak için ek `/integrations/github/authorize` geri çağrısını kullanarak ayrı bir yetkilendirme adımı başlatır. Luft'tan bir GitHub hesabı bağlamak, oturum açmış Tuist kullanıcısının hangi GitHub kullanıcısı olduğunu öğrenmek için `/integrations/github/connect/callback` geri çağrısını kullanır; Tuist yalnızca GitHub kullanıcı kimliğini ve giriş adını saklar, asla belirteci saklamaz. GitHub'da kurulum başladığında, yükleyici bir Tuist kuruluşu seçer. Bir GitHub kuruluşundaki kurulumlar her zaman bu seçeneği gösterir; Tuist'te başlatılan kurulumlar kuruluşlarını korur.

##### Sunucuyu yapılandırma {#platform-github-configuring-the-server}

Aşağıdaki ortam değişkenlerini ayarlayın ve ardından sunucuyu yeniden başlatın:

| Ortam değişkeni | Açıklama | Gerekli | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_NAME` | Uygulamanın slug'ı, yani herkese açık sayfa URL'sinin `https://github.com/apps/<slug>` son yol bileşeni | Evet | | `my-company-tuist` |
| `TUIST_GITHUB_APP_ID` | Kurulum sahipliğini doğrulamak için kullanılan sayısal Uygulama kimliği | Evet | | `123456` |
| `TUIST_GITHUB_APP_CLIENT_ID` | GitHub uygulamasının istemci kimliği | Evet | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | Uygulamanın istemci gizli anahtarı | Evet | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | GitHub uygulamasının base64 ile kodlanmış özel anahtarı. Platformunuzun yeni satırları nasıl işlediğine duyarlı olan `TUIST_GITHUB_APP_PRIVATE_KEY` yerine tercih edilir | Evet | | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` |
| `TUIST_GITHUB_APP_WEBHOOK_SECRET` | GitHub uygulamasında yapılandırılan webhook gizli anahtarı | Hayır | | `a4c1e0f2b8d6...` |

> [!ÖNEMLİ]
> **Tüm zorunlu Uygulama kimlik bilgilerini yapılandırın**
>
> Kuruluştaki **GitHub Uygulamasını Yükle** entegrasyonlar sayfasındaki düğmesi, `TUIST_GITHUB_APP_NAME`, `TUIST_GITHUB_APP_CLIENT_ID`, `TUIST_GITHUB_APP_CLIENT_SECRET` ve özel anahtarın tamamı ayarlanana kadar devre dışı kalır. Sayısal `TUIST_GITHUB_APP_ID` de kurulum sahipliğini doğrulamak için gereklidir. Kurulum URL'si Uygulama slug'ını gömer, bu nedenle özellikle eksik bir `TUIST_GITHUB_APP_NAME`, GitHub'ın 404 ile yanıt verdiği bir bağlantı oluşturur.

Sunucu yeniden başlatıldıktan sonra, kuruluş yöneticileri <.localized_link href="/guides/integrations/gitforge/github">GitHub entegrasyon kılavuzunu</.localized_link> takip ederek Uygulamayı yükler ve depoları projelere bağlar.

##### Uygulama Kimlik Bilgilerini Döndürme {#platform-github-rotating-credentials}

Sunucu, her kullanımda Uygulama kimlik bilgilerini bu ortam değişkenlerinden okur; bu nedenle bir döndürme işlemi, tüm sunucu ve işlemci kopyaları yeni değerlerle yeniden başlatıldığında etkili olur.

- **Özel anahtar:** GitHub'daki Uygulama ayarlarında yeni bir özel anahtar oluşturun. GitHub Uygulamaları birden fazla etkin anahtara sahip olabilir, bu nedenle eski anahtar çalışmaya devam eder. `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` (veya `TUIST_GITHUB_APP_PRIVATE_KEY`) değerini güncelleyin ve her kopyayı yeniden başlatın. Eski anahtarla çalışmaya devam eden kopyalar, kademeli yeniden başlatma sırasında çalışmaya devam eder ve eski anahtarla oluşturulan kurulum belirteçleri, bir kopya yeni anahtarla çalışmaya başladığında artık yeniden kullanılmaz. Tüm kopyalar yeniden başlatıldığında, GitHub'daki eski anahtarı silin.
- **Webhook gizli anahtarı:** GitHub, teslimatları her seferinde tek bir gizli anahtarla imzalar. GitHub'daki gizli anahtarı ve `TUIST_GITHUB_APP_WEBHOOK_SECRET` değerini aynı anda güncelleyin, ardından yeniden başlatın. Bu arada reddedilen teslimatlar, Uygulamanın **Gelişmiş** ayarlarında başarısız olarak görünür; buradan bunları yeniden teslim edebilirsiniz.
- **İstemci gizli anahtarı:** GitHub'da ikinci bir istemci gizli anahtarı oluşturun, `TUIST_GITHUB_APP_CLIENT_SECRET` değerini güncelleyin, her kopyayı yeniden başlatın ve ardından GitHub'daki eski istemci gizli anahtarını silin. GitHub, her ikisi de varken ikisini de kabul eder.

Manifest akışı üzerinden kaydedilen GitHub Enterprise Server Uygulamaları bunun yerine entegrasyonlar sayfasından döndürülür; <.localized_link href="/guides/integrations/gitforge/github#rotating-credentials">GitHub entegrasyon kılavuzuna</.localized_link> bakın..

##### OIDC kimlik doğrulaması buna bağlıdır {#platform-github-oidc}

<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC kimlik doğrulaması</.localized_link>, CI belirtecindeki depo talebini projelerinize bağlı depolarla çözer ve bir bağlantı yalnızca yüklenmiş bir GitHub Uygulaması aracılığıyla oluşturulabilir. CI iş akışlarınız OIDC ile kimlik doğrulaması yapmadan önce yukarıdaki kurulumu tamamlayın.

Tuist sunucunuzun ayrıca imzalama anahtarlarını getirmek için CI sağlayıcınızın OIDC yayınlayıcısına giden erişime ihtiyacı vardır:

| CI sağlayıcısı | Sunucu |
| --- | --- |
| GitHub Actions | `token.actions.githubusercontent.com` |
| CircleCI | `oidc.circleci.com` |
| Bitrise ([güven politikası](/guides/server/authentication#bitrise)) | `token.builds.bitrise.io` |

##### GitHub Enterprise Server {#platform-github-enterprise-server}

Yukarıdaki ortam değişkenleri yalnızca Tuist'in github.com Uygulamasını yapılandırır. Tuist'i bunun yerine bir GitHub Enterprise Server (GHES) örneğiyle entegre etmek için, kuruluş yöneticileri **Enterprise sunucusu** sekmesine geçip GHES temel URL'sini girer. Tuist, onları GitHub'ın [App manifest akışı](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest) kullanarak GHES örneklerine yeni bir Tuist Uygulaması kaydeder. Yeni Uygulamanın kimlik bilgileri kurulum başına şifrelenmiş olarak saklanır; ek `TUIST_GITHUB_APP_*` ortam değişkenine gerek yoktur.

#### Origin {#platform-origin}

Kendi kendine barındırılan bir Tuist sunucusunun, dağıtımınızın URL'leri ve imzalama anahtarı ile yapılandırılmış kendi Origin uygulamasına ihtiyacı vardır. Kurulumların ve kimlik bilgilerinin bağımsız kalması için her Tuist ortamı için ayrı bir uygulama kaydedin.

##### Uygulamayı Kaydetme {#platform-origin-registering-the-app}

1. Ed25519 desteğine sahip OpenSSL kullanarak bir Ed25519 imzalama anahtar çifti oluşturun:

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out origin-app-private.pem
   openssl pkey -in origin-app-private.pem -pubout -out origin-app-public.pem
   ```

2. Şurada bir uygulama oluşturun [Origin uygulama ayarları](https://cursor.com/codebase/settings/apps). `origin-app-public.pem` dosyasının içeriğini genel imzalama anahtarı olarak kaydedin. `origin-app-private.pem` dosyasını gizli tutun; bunu Tuist sunucusuna sağlayacaksınız, Cursor'a yüklemeyeceksiniz.
3. Aşağıdaki ayarları yapılandırın ve `YOUR_APP_URL` yerine Tuist dağıtımınızın HTTPS temel URL'sini yazın:

   | Ayar | Değer |
   | --- | --- |
   | Ana Sayfa URL'si | `YOUR_APP_URL` |
   | Yönlendirme URI'si | `YOUR_APP_URL/integrations/origin/setup` |
   | Webhook URL'si | `YOUR_APP_URL/webhooks/origin` |

4. `app_` ile başlayan kayıtlı Uygulama Kimliğini kopyalayın.

Tuist kurulum sırasında aşağıdaki izinleri ister:

| Kapsam | Kullanım amacı |
| --- | --- |
| `repository:pull_requests:read` | Pull request'leri ve mevcut head commit'lerini bulmak için. |
| `repository:pull_requests:reviews:write` | Rapor yorumlarını okuma, yayınlama ve güncelleme. Origin, ilgili review-read iznini içerir. |
| `repository:metadata:read` | Depoları keşfetme ve varsayılan dallarını okuma. Origin tarafından otomatik olarak verilir. |

İsteğe bağlı depo webhook olaylarını seçili bırakmayın. Kurulum yaşam döngüsü bildirimleri yeterlidir; kaynak kodu erişimi, birleştirme izinleri ve check-run izinleri gerekli değildir.

##### Sunucuyu yapılandırma {#platform-origin-configuring-the-server}

Aşağıdaki ortam değişkenlerini ayarlayın ve ardından sunucuyu yeniden başlatın:

| Ortam değişkeni | Açıklama | Gerekli | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_ORIGIN_APP_ID` | Origin uygulama ayarlarından kopyalanan Uygulama Kimliği. | Evet | | `app_...` |
| `TUIST_ORIGIN_APP_PRIVATE_KEY` | `BEGIN PRIVATE KEY` ve `END PRIVATE KEY` satırları ve tüm satır sonları dahil olmak üzere `origin-app-private.pem` dosyasının tam içeriği. | Evet | | `-----BEGIN PRIVATE KEY-----...` |

Özel anahtarı dağıtımınızın gizli yöneticisinde saklayın. Çok satırlı PEM biçimini koruyun; bu ayar base64 ile kodlanmış bir değiştirmeyi kabul etmez. Anahtarı asla kaynak kontrolüne commit etmeyin veya günlüklerde açığa çıkarmayın. Her iki değişken de aynı kayıtlı uygulamaya ait olmalıdır.

Tuist sunucunuzun `api.cursor.com` adresine giden HTTPS erişimine ihtiyacı vardır. Cursor, webhook URL'sine istek teslim edebilmelidir ve yöneticilerin tarayıcılarında yönlendirme URI'sine dönebilmeleri gerekir. Kayıtlı her iki URL de dağıtımınızın HTTPS temel URL'siyle eşleşmelidir.

##### Uygulamayı Kurma {#platform-origin-installing-the-app}

Sunucu yeniden başlatıldıktan sonra, bir yönetici **Ayarlar → Entegrasyonlar**, seçer **Bağlan** Origin altında seçer ve uygulamanın uygun Origin hesabına ve depolara erişimini onaylar. Bu akış boyunca Tuist organizasyonu korunur. Doğrudan Origin'den başlatılan kurulumlar ise yöneticiden oturum açmasını ve bağlanmak için Tuist organizasyonunu seçmesini ister. Ardından **Yeni proje bağlantısı ekle** bir Tuist projesini yerel bir depoya bağlamak için.

Proje bağlantıları ve sonuç yükleme gereksinimleri için <.localized_link href="/guides/integrations/gitforge/origin">Origin entegrasyon kılavuzunu</.localized_link> izleyin. Uygulamayı yüklemek derleme veya test iş akışlarını başlatmaz; bu iş akışları sonuçları Tuist sunucunuza bildirmeye devam eder.

#### Entire {#platform-entire}

Kendi barındırdığınız bir Tuist sunucusunun, dağıtımınızın URL'leri ve imzalama anahtarı ile yapılandırılmış kendi Entire eklentisine ihtiyacı vardır. Entire eklentileri iş ortağı kaydı gerektirir, bu nedenle başlamadan önce Entire ile iletişime geçin. Kurulumların ve kimlik bilgilerinin bağımsız kalması için her Tuist ortamı için ayrı bir eklenti veya en azından ayrı bir imzalama anahtarı kaydedin.

##### Eklentiyi kaydetme {#platform-entire-registering-the-plugin}

1. Ed25519 desteğine sahip OpenSSL kullanarak bir Ed25519 imzalama anahtar çifti oluşturun:

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out entire-plugin-private.pem
   openssl pkey -in entire-plugin-private.pem -pubout -out entire-plugin-public.pem
   ```

2. Eklentiyi Entire'ın [eklenti kayıt kılavuzuna göre](https://docs.entire.com/guides/api/plugins/register). Eklentinin imzalama anahtarı olarak `entire-plugin-public.pem` dosyasının içeriğini veya bunu yayınlayan bir JWKS URL'sini paylaşın. `entire-plugin-private.pem` dosyasını gizli tutun; bunu Entire'a değil, Tuist sunucusuna sağlayacaksınız.
3. Aşağıdaki URL'leri yapılandırın ve `YOUR_APP_URL` yerine Tuist dağıtımınızın HTTPS temel URL'sini yazın:

   | Ayar | Değer |
   | --- | --- |
   | Kurulum sonrası URL'si | `YOUR_APP_URL/integrations/entire/callback` |
   | Webhook URL'si | `YOUR_APP_URL/webhooks/entire` |

4. Entire'ın onayladığı eklenti slug'ını ve sağladığı webhook imzalama anahtarı URL'sini not edin.

Aşağıdaki izinleri talep edin:

| İzin | Kullanım amacı |
| --- | --- |
| `contents:read` | Trail olaylarını alın ve açık ve taslak Trail'leri head commit'leri ile birlikte bulun. |
| `checks:write` | Tuist gate'ini yayınlayın. |
| `findings:write` | Başarısız ve kararsız test bulgularını yayınlayın ve çözün. |
| `discussions:write` | Özet yorumunu gönderin ve güncelleyin. Bu izni vermeyen kurulumlar yine de gate'i ve bulguları alır. |

Depo yazma erişimi gerekli değildir. Mevcut bir kayda izin eklerseniz, Entire'dan bunu güncellemesini ve kurulumların yeni izinleri verdiğini onaylamasını isteyin. Entire'ın [Checks](https://docs.entire.com/guides/api/plugins/report-checks), [Findings](https://docs.entire.com/guides/api/plugins/trail-findings), ve [Trail yorumları](https://docs.entire.com/guides/api/plugins/trail-comments.md) sözleşmeleri.

##### Sunucuyu yapılandırma {#platform-entire-configuring-the-server}

Aşağıdaki ortam değişkenlerini ayarlayın ve ardından sunucuyu yeniden başlatın:

| Ortam değişkeni | Açıklama | Gerekli | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_ENTIRE_PLUGIN_SLUG` | Entire tarafından doğrulanan eklenti slug'ı. | Evet | | `tuist` |
| `TUIST_ENTIRE_PLUGIN_PRIVATE_KEY` | `entire-plugin-private.pem` dosyasının, `BEGIN PRIVATE KEY` ve `END PRIVATE KEY` satırları ve tüm satır sonları dahil olmak üzere tam içeriği. | Evet | | `-----BEGIN PRIVATE KEY-----...` |
| `TUIST_ENTIRE_DELIVERY_JWKS_URL` | Kayıt sırasında Entire tarafından sağlanan webhook imzalama anahtarı URL'si. | Evet | | |
| `TUIST_ENTIRE_PLUGIN_KEY_ID` | İmzalama anahtarını bir JWKS üzerinden kaydettiğinizdeki anahtar kimliği. | Hayır | | |
| `TUIST_ENTIRE_CORE_URL` | Kurulum istekleri için kullanılan Entire Core URL'si. | Hayır | `https://eu.auth.entire.io` | |

Özel anahtarı dağıtımınızın gizli anahtar yöneticisinde saklayın ve çok satırlı PEM biçimini koruyun. Anahtarı asla kaynak kontrolüne göndermeyin veya günlüklerde açığa çıkarmayın. Tuist Helm chart ile, bunun yerine PEM'i 1Password kasanızda `ENTIRE_PLUGIN/private_key` olarak saklayabilir ve `server.config.managedSecrets` ile birlikte `server.config.entirePluginKey.enabled` özelliğini etkinleştirebilirsiniz; öğe ve alan adları `server.config.entirePluginKey.item` ve `.field` üzerinden yapılandırılabilir. Bu eşleştirme slug'ı veya webhook imzalama anahtarı URL'sini ayarlamaz.

Tuist sunucunuzun, `entire.io` veya `entire.com` altındaki depolarınıza hizmet veren bölgesel Entire API ana bilgisayarlarına ve Entire Core'a giden HTTPS erişimine ihtiyacı vardır. Tuist, kurulum makbuzlarını ve webhook imzalarını doğrular, kısa ömürlü depo kapsamlı belirteçler üretir ve belirteçleri rapor bağlantılarına asla gömmez.

##### Entegrasyonu etkinleştirme {#platform-entire-enabling-the-integration}

Uygulamayı dağıtmadan önce sunucu geçişlerini uygulayın, ardından entegrasyonu tüm hesaplara veya seçili hesaplara sunmak için `entire_trails` özellik bayrağını genel olarak etkinleştirin. Bayrağı etkinleştirmek, Entire'de eklentiyi kimin kurabileceğini değiştirmez; eklentinin sahibi olan Entire projesi dışında sunmak için Entire iletişim kişinizden buna izin vermesini isteyin. Entegrasyon, Tuist'in CI yürütme yapılandırmasından bağımsızdır.

Uygulamayı geri alırsanız, daha sonraki bir yükseltmenin devam eden yayınları kurtarabilmesi için `entire_trail_reports` tablosunu koruyun.

Yöneticiler daha sonra <.localized_link href="/guides/integrations/gitforge/entire">Entire entegrasyon kılavuzunu</.localized_link> takip ederek eklentiyi kurar ve depoları projelere bağlar. Eklentiyi kurmak derleme veya test iş akışlarını başlatmaz; bu iş akışları sonuçları Tuist sunucunuza bildirmeye devam eder.

## Yerel Olarak Test Etme {#testing-locally}

Tuist sunucusunu altyapınıza dağıtmadan önce yerel makinenizde test etmek için gereken tüm bağımlılıkları içeren kapsamlı bir Docker Compose yapılandırması sağlıyoruz:

- PostgreSQL 15
- Analitik için ClickHouse 26.5
- Koordinasyon için ClickHouse Keeper
- S3 uyumlu depolama için MinIO
- Yerel kendi sunucusunda barındırılan önbellek testi için Kura
- Veritabanı yönetimi için pgweb

> [!DİKKAT]
> **Lisans gerekli**
>
> Yerel geliştirme örnekleri dahil olmak üzere Tuist sunucusunu çalıştırmak için yasal olarak geçerli bir `TUIST_LICENSE` ortam değişkeni gereklidir. Bir lisansa ihtiyacınız varsa, lütfen şu adresle iletişime geçin: [contact@tuist.dev](mailto:contact@tuist.dev).


**Hızlı Başlangıç:**

1. Yapılandırma dosyalarını indirin:
   ```bash
   curl -O https://tuist.dev/server/self-host/docker-compose.yml
   curl -O https://tuist.dev/server/self-host/clickhouse-config.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-log-level.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-log-ttl.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-keeper-config.xml
   curl -O https://tuist.dev/server/self-host/.env.example
   ```

2. Ortam değişkenlerini yapılandırın:
   ```bash
   cp .env.example .env
   # Edit .env and add your TUIST_LICENSE, TUIST_SECRET_KEY_BASE, and authentication credentials
   ```

   Birlikte gelen ClickHouse hizmeti, aşağıdaki isteğe bağlı operasyonel günlük kontrollerini kabul eder:

   | Ortam değişkeni | Açıklama | Varsayılan | Örnek |
   | --- | --- | --- | --- |
   | `CLICKHOUSE_SYSTEM_LOG_TTL_DAYS` | `text_log` gibi ClickHouse `system.*` günlük tabloları için gün cinsinden saklama penceresi, `query_log`, `trace_log`, `metric_log` ve `part_log` | `14` | `7` |
   | `CLICKHOUSE_TEXT_LOG_LEVEL` | ClickHouse sunucu günlükcüsü ve `system.text_log` düzeyi | `information` | `warning` |
   | `CLICKHOUSE_SUPERSEDED_LOG_TABLES` | ClickHouse bir sistem günlüğü tablosunun yerini aldığında geride bıraktığı `<name>_N` tablolarıyla ne yapılacağı. `ignore` bunları saklar, `delete` ise siler | `ignore` | `delete` |

3. Tüm hizmetleri başlatın:
   ```bash
   docker compose up -d
   # or with podman:
   podman compose up -d
   ```

   Apple Silicon'da Docker Desktop, Tuist ve bağımlılık görüntülerinin `linux/arm64` varyantlarını otomatik olarak çeker. Hata ayıklama için amd64 emülasyonunu zorlamak üzere Compose'u `DOCKER_DEFAULT_PLATFORM=linux/amd64` ile çalıştırın.

   Birlikte gelen compose dosyası, kalıcı veriler için adlandırılmış Docker birimleri kullanır. Bunları ana bilgisayar bağlama noktalarıyla değiştirirseniz,
   önce ana bilgisayar dizinlerini oluşturun ve bunları kapsayıcı kullanıcıları tarafından yazılabilir hale getirin, özellikle ClickHouse ve
   ClickHouse Keeper veri dizinleri için.

4. Sunucuya <http://localhost:8080> adresinden erişin

**Hizmet Uç Noktaları:**
- Tuist Server: <http://localhost:8080>
- Kura önbelleği (tek bağlantı noktasında HTTP + REAPI gRPC): <http://localhost:4000>
- MinIO Konsolu: <http://localhost:9003> (kimlik bilgileri: `tuist` / `tuist_dev_password`)
- MinIO API: <http://localhost:9002>
- pgweb (PostgreSQL UI): <http://localhost:8081>
- Prometheus Metrikleri: <http://localhost:9091/metrics>
- ClickHouse HTTP: <http://localhost:8124>

**Yaygın Komutlar:**

Hizmet durumunu kontrol edin:
```bash
docker compose ps
# or: podman compose ps
```

Günlükleri görüntüleyin:
```bash
docker compose logs -f tuist
```

Hizmetleri durdurun:
```bash
docker compose down
```

Her şeyi sıfırlayın (tüm verileri siler):
```bash
docker compose down -v
```

**Yapılandırma Dosyaları:**
- [docker-compose.yml](/server/self-host/docker-compose.yml) - Tam Docker Compose yapılandırması
- [clickhouse-config.xml](/server/self-host/clickhouse-config.xml) - ClickHouse yapılandırması
- [clickhouse-keeper-config.xml](/server/self-host/clickhouse-keeper-config.xml) - ClickHouse Keeper yapılandırması
- [.env.example](/server/self-host/.env.example) - Örnek ortam değişkenleri dosyası

## Helm ile Kubernetes {#kubernetes-with-helm}

Tuist, Kubernetes üzerine dağıtım için resmi bir Helm chart'ı sunar. Bu chart, Tuist sunucusunu gerektiğinde harici sağlayıcılarla değiştirebileceğiniz gömülü altyapı bağımlılıklarıyla birlikte paketler. Önbellekleme için, Kura düğümlerini kendi chart'larıyla dağıtın ve sunucuyu `server.cacheEndpointUrl` ile bunlara yönlendirin. Bu işlem <.localized_link href="/guides/features/cache/self-hosting">kendi sunucunuzda barındırılan önbellek kılavuzunda</.localized_link> açıklanmıştır. Chart artık eski önbellek hizmetini dağıtmıyor; yükseltme yaparken değerlerinizden `cache:` bloğunu kaldırın.

### Chart'ı yükleme {#installing-the-chart}

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY"
```

Belirli bir chart sürümünü sabitlemek için:

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY" \
  --version 0.1.0
```

### Lisans {#helm-license}

`server.license.key` değeri hem standart lisans anahtarını hem de ağdan yalıtılmış kurulumlar için Base64 ile kodlanmış lisans sertifikasını kabul eder; sunucu hangisi olduğunu otomatik olarak algılar.

Lisansı `--set` ile geçirmek hızlı bir kurulum için işe yarar. Değerlerinizi sürüm kontrolünde tutuyorsanız, lisansı Helm dışında yönettiğiniz bir Kubernetes Secret içinde saklayın (örneğin Vault, Sealed Secrets veya SOPS ile) ve chart'ı buna yönlendirin:

```yaml
# values.yaml
server:
  license:
    existingSecret: tuist-license
    existingSecretKeys:
      key: TUIST_LICENSE
      certificateBase64: ""
```

`existingSecretKeys.key` altındaki girdi, Secret'ınızdaki lisans değerini tutan alanı adlandırır; bu değer lisans anahtarı veya ağdan yalıtılmış kurulumlar için Base64 ile kodlanmış lisans sertifikası olabilir. `existingSecretKeys` altındaki her girdi varsayılan olarak chart'ın kendi anahtar adını alır, bu nedenle Secret'ınızın içermediği girdileri yukarıdaki `certificateBase64` gibi boş bir dizeye ayarlayın. Aksi takdirde pod'lar var olmayan anahtarlara başvurur ve başlatılamaz. Chart'ı yüklemeden veya yükseltmeden önce Secret'ı release namespace içinde oluşturun.

Lisansı yalnızca tek bir kaynak üzerinden yapılandırın: `server.license.key` veya `server.license.existingSecret`. Hiçbiri ayarlanmadığında veya kaynaklar birleştirildiğinde chart oluşturulamaz. `server.extraEnv` üzerinden iletilen bir lisans kaynak olarak sayılmaz, bu nedenle bunun yerine `existingSecret` kullanın.

### Altyapı bağımlılıkları {#helm-infrastructure-dependencies}

Chart üç altyapı bağımlılığını yönetir: `postgresql`, `clickhouse` ve `objectStorage`. Her birinin varsayılan değeri **gömülü** modundadır, yani chart bunları küme içinde dağıtır. Bunun yerine kendi harici örneklerinizi işaret etmek için, bağımlılığın `mode` değerini `external` olarak ayarlayın ve `values.yaml` dosyanıza bağlantı ayrıntılarını girin. Örneğin, harici bir PostgreSQL veritabanı kullanmak için:

```yaml
# values.yaml
postgresql:
  mode: external
  external:
    host: your-db-host
    port: 5432
    database: tuist
    username: tuist
    password: your-password
```

PostgreSQL kimlik bilgilerini Helm dışında yönetiyorsanız, chart'ı bir
mevcut Kubernetes Secret'ına işaret edin:

```yaml
# values.yaml
postgresql:
  mode: external
  external:
    port: 5432
    database: tuist
    existingSecret: tuist-postgresql
    existingSecretKeys:
      host: host
      username: username
      password: password
```

Chart, ana bilgisayar adını, kullanıcı adını ve parolayı Secret'tan okur ve
Kubernetes env-var ikamesi aracılığıyla `DATABASE_URL` değerini oluşturur, böylece parola
Helm manifestosuna işlenmez. Secret'taki parola değeri URL için güvenli olmalıdır
çünkü bir veritabanı URL'sine enterpole edilir.

Aynı kalıp `clickhouse` ve `objectStorage` için de geçerlidir. Yapılandırılabilir alanların tam seti için chart'ın `values.yaml` dosyasındaki her bölümün altındaki `external` bloğuna bakın.

### Paylaşımlı zamanlama ve etiketler {#helm-shared-scheduling-and-labels}

Chart, `global` altında küçük bir paylaşımlı pod ayarı kümesi sunar, böylece operatörler her iş yükü için aynı değerleri tekrarlamadan dağıtımı kümelerine uyarlayabilirler:

```yaml
global:
  podLabels:
    environment: production
  imagePullSecrets:
    - name: ghcr-pull-secret
  nodeSelector:
    nodepool: apps
  tolerations:
    - key: dedicated
      operator: Equal
      value: apps
      effect: NoSchedule
```

Bu ayarları şu durumlarda kullanın:

- her pod'a kümeye özgü etiketler eklemek
- özel bir kayıt defterinden yansıtılmış imajları çekmek
- özel bir düğüm havuzunu hedeflemek
- Tuist iş yükleri için ayrılmış taint'li düğümlere pod kabul edilmesini sağlamak

### İş yükü kimliği ve hizmet hesapları {#helm-workload-identity}

Chart, hizmet hesaplarını uygulama iş yükü başına kapsamlandırır, böylece kimliği yalnızca ihtiyaç duyulan yerlerde verebilirsiniz:

- `server.serviceAccount`, Tuist sunucu dağıtımı ve migration job için geçerlidir

Örneğin, sunucu EKS üzerinde harici bir S3 bucket'ı kullandığında, aynı IAM rolünü gömülü veritabanlarına da eklemeden sunucu iş yükü için IRSA'yı etkinleştirebilirsiniz:

```yaml
server:
  serviceAccount:
    create: true
    annotations:
      eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/tuist-server
```

### Uyumluluk geçersiz kılmaları {#helm-compatibility-overrides}

Chart, depolama ve mesh'e özgü ince ayarları isteğe bağlı tutar, böylece varsayılanlar taşınabilir kalır:

```yaml
clickhouse:
  embedded:
    service:
      nativePort: 9100
    systemLogs:
      ttlDays: 7
      supersededTables: delete
      level: warning
```

Bu geçersiz kılmaları yalnızca kümeniz bunları gerektirdiğinde kullanın:

- `clickhouse.embedded.service.nativePort`, ClickHouse'un standart `9000` yerel hizmet bağlantı noktası olarak varsayılan değere sahiptir ve bir hizmet mesh'i veya platform rezervasyonu bu bağlantı noktasıyla çakıştığında değiştirilebilir.
- `clickhouse.embedded.systemLogs.ttlDays` varsayılan olarak boştur ve `system.text_log` gibi gömülü dahili günlük tablolarında ClickHouse'un sınırsız saklama süresini korur, `system.query_log`, `system.trace_log`, `system.metric_log` ve `system.part_log`. Bunu ayarlamak bu tabloları bir kez geçersiz kılar, bu nedenle `supersededTables: delete` ile birlikte kullanın — <.localized_link href="/guides/server/self-host/server#capping-operational-log-retention">operasyonel günlük saklama süresini sınırlama</.localized_link> bölümüne bakın.
- `clickhouse.embedded.systemLogs.level`, gömülü ClickHouse sunucu günlükçüsü ve `system.text_log` için varsayılan olarak `information` değerine sahiptir. `ttlDays`'in aksine, herhangi bir tablo tanımının parçası değildir, bu nedenle değiştirilmesi hiçbir zaman bir tabloyu geçersiz kılmaz.
- `clickhouse.embedded.systemLogs.supersededTables` varsayılan olarak `ignore` değerine sahiptir ve ClickHouse bir sistem günlük tablosunu geçersiz kıldığında geride bıraktığı `<name>_N` tablolarına ne olacağına karar verir. Her `helm upgrade` işleminde bunları silmek için `delete` olarak ayarlayın.
- `ttlDays` ve `level` üzerindeki değişiklikler, her ikisi de `subPath` bağlaması olduğundan ve chart ConfigMap değiştiğinde StatefulSet'i yeniden başlatmadığından, ClickHouse pod'una bir sonraki yeniden başlatmada yansır.

### Gözlemlenebilirlik {#helm-observability}

Chart isteğe bağlı bir gözlemlenebilirlik yığını (OpenTelemetry Collector, Prometheus, Grafana, Loki ve Tempo) içerir. Bu yığın **varsayılan olarak devre dışıdır**. `values.yaml` dosyanızda etkinleştirmek için:

```yaml
# values.yaml
observability:
  enabled: true
```

Etkinleştirildiğinde, Grafana önceden yapılandırılmış Günlükler, İzler ve Metrikler ayrıntılı incelemeleriyle kullanılabilir olur. Harici gözlemlenebilirlik için bunu devre dışı bırakın ve uç noktaları `server.extraEnv` aracılığıyla yapılandırın:

```yaml
# values.yaml
server:
  extraEnv:
    - name: TUIST_OTEL_EXPORTER_OTLP_ENDPOINT
      value: "http://your-otel-collector:4317"
    - name: TUIST_LOKI_URL
      value: "http://your-loki:3100"
```

### Değerler referansı {#helm-values-reference}

Yapılandırılabilir değerlerin tam listesi için chart'ın [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml).

## Dağıtım {#deployment}

Resmi Tuist Docker imajı şu adreste mevcuttur:
```
ghcr.io/tuist/tuist
```

Yayınlanan imaj, `.xcactivitylog` arşivleri için gömülü Linux derleme işlemi içerir, böylece kendi sunucunuzda barındırdığınız dağıtımlar ek bir hizmet çalıştırmadan derlemeleri işleyebilir - `ProcessBuildWorker` Oban işi her sunucu pod'unda süreç içinde çalışır. Derleme işlemeyi özel bir replica set'e aktarmak isterseniz (örneğin, web katmanından bağımsız olarak ayrıştırma verimini artırmak için), Helm chart'ında `processor.enabled: true` değerini ayarlayın: chart, aynı imajı yalnızca kuyruk tüketen olarak dağıtır (`TUIST_PROCESSOR_MODE=true`). Bakınız [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml) tüm ayar parametreleri için.

> [!NOTE]
> `.xcresult` ayrıştırma işlemi Xcode'daki `xcresulttool` aracına dayandığı için yalnızca macOS üzerinde çalışabilir. CLI, kendi sunucunuzda barındırdığınız dağıtımlar için bunu şeffaf bir şekilde yönetir: `tuist test` varsayılan olarak **yerel** işlem modunu `tuist.dev` dışındaki herhangi bir sunucuya karşı kullanır, xcresult'ı geliştirici makinesinde (ki zaten derlemenin kendisi için Xcode'a sahiptir) ayrıştırır ve yapılandırılmış sonuçları yükler. Test sonuçları herhangi bir ek altyapı olmadan alınır.

### Docker imajını çekme {#pulling-the-docker-image}

Aşağıdaki komutu çalıştırarak imajı çekebilirsiniz:

```bash
docker pull ghcr.io/tuist/tuist:latest
```

İmaj hem `linux/amd64` hem de `linux/arm64` için yayınlanır, böylece Docker ana bilgisayar için yerel Linux mimarisini otomatik olarak seçer.

Veya belirli bir sürümü çekin:
```bash
docker pull ghcr.io/tuist/tuist:0.1.0
```

### Docker imajını dağıtma {#deploying-the-docker-image}

Docker imajı için dağıtım süreci, seçtiğiniz bulut sağlayıcısına ve kuruluşunuzun sürekli dağıtım yaklaşımına göre farklılık gösterecektir. Çoğu bulut çözümü ve [Kubernetes](https://kubernetes.io/)gibi araçlar, Docker imajlarını temel birimler olarak kullandığından, bu bölümdeki örnekler mevcut kurulumunuzla iyi bir şekilde uyum sağlamalıdır.

> [!UYARI]
> Dağıtım hattınızın sunucunun çalışıp çalışmadığını doğrulaması gerekiyorsa, `/ready` adresine bir `GET` HTTP isteği gönderebilir ve yanıtta `200` durum kodunu doğrulayabilirsiniz.


#### Fly {#fly}

Uygulamayı [Fly](https://fly.io/)üzerinde dağıtmak için bir `fly.toml` yapılandırma dosyasına ihtiyacınız olacak. Bu dosyayı Sürekli Dağıtım (CD) hattınızda dinamik olarak oluşturmayı düşünün. Aşağıda kullanımınız için bir referans örnek bulunmaktadır:

```toml
app = "tuist"
primary_region = "fra"
kill_signal = "SIGINT"
kill_timeout = "5s"

[experimental]
  auto_rollback = true

[env]
  # Your environment configuration goes here
  # Or exposed through Fly secrets

[processes]
  app = "/usr/local/bin/hivemind /app/Procfile"

[[services]]
  protocol = "tcp"
  internal_port = 8080
  auto_stop_machines = false
  auto_start_machines = false
  processes = ["app"]
  http_options = { h2_backend = true }

  [[services.ports]]
    port = 80
    handlers = ["http"]
    force_https = true

  [[services.ports]]
    port = 443
    handlers = ["tls", "http"]
  [services.concurrency]
    type = "connections"
    hard_limit = 100
    soft_limit = 80

  [[services.http_checks]]
    interval = 10000
    grace_period = "10s"
    method = "get"
    path = "/ready"
    protocol = "http"
    timeout = 2000
    tls_skip_verify = false
    [services.http_checks.headers]

[[statics]]
  guest_path = "/app/public"
  url_prefix = "/"
```

Ardından uygulamayı başlatmak için `fly launch --local-only --no-deploy` komutunu çalıştırabilirsiniz. Sonraki dağıtımlarda, `fly launch --local-only` çalıştırmak yerine `fly deploy --local-only` komutunu çalıştırmanız gerekecektir. Fly.io özel Docker imajlarının çekilmesine izin vermez, bu nedenle `--local-only` bayrağını kullanmamız gerekir.


## Prometheus metrikleri {#prometheus-metrics}

Tuist, kendi sunucunuzda barındırdığınız örneği izlemenize yardımcı olmak için `/metrics` uç noktasında Prometheus metriklerini kullanıma sunar. Bu metrikler şunları içerir:

### Finch HTTP istemcisi metrikleri {#finch-metrics}

Tuist, [Finch](https://github.com/sneako/finch) HTTP istemcisi olarak kullanır ve HTTP istekleri hakkında ayrıntılı metrikler sunar:

#### İstek metrikleri
- `tuist_prom_ex_finch_request_count_total` - Toplam Finch istek sayısı (sayaç)
  - Etiketler: `finch_name`, `method`, `scheme`, `host`, `port`, `status`
- `tuist_prom_ex_finch_request_duration_milliseconds` - HTTP isteklerinin süresi (histogram)
  - Etiketler: `finch_name`, `method`, `scheme`, `host`, `port`, `status`
  - Kovalar: 10ms, 50ms, 100ms, 250ms, 500ms, 1s, 2.5s, 5s, 10s
- `tuist_prom_ex_finch_request_exception_count_total` - Toplam Finch istek istisna sayısı (sayaç)
  - Etiketler: `finch_name`, `method`, `scheme`, `host`, `port`, `kind`, `reason`

#### Bağlantı havuzu kuyruğu metrikleri
- `tuist_prom_ex_finch_queue_duration_milliseconds` - Bağlantı havuzu kuyruğunda beklenen süre (histogram)
  - Etiketler: `finch_name`, `scheme`, `host`, `port`, `pool`
  - Kovalar: 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms, 1s
- `tuist_prom_ex_finch_queue_idle_time_milliseconds` - Bağlantının kullanılmadan önce boşta geçirdiği süre (histogram)
  - Etiketler: `finch_name`, `scheme`, `host`, `port`, `pool`
  - Kovalar: 10ms, 50ms, 100ms, 250ms, 500ms, 1s, 5s
- `tuist_prom_ex_finch_queue_exception_count_total` - Toplam Finch kuyruk istisna sayısı (sayaç)
  - Etiketler: `finch_name`, `scheme`, `host`, `port`, `kind`, `reason`

#### Bağlantı metrikleri
- `tuist_prom_ex_finch_connect_duration_milliseconds` - Bağlantı kurmak için harcanan süre (histogram)
  - Etiketler: `finch_name`, `scheme`, `host`, `port`, `error`
  - Kovalar: 10ms, 50ms, 100ms, 250ms, 500ms, 1s, 2.5s, 5s
- `tuist_prom_ex_finch_connect_count_total` - Toplam bağlantı denemesi sayısı (sayaç)
  - Etiketler: `finch_name`, `scheme`, `host`, `port`

#### Gönderme metrikleri
- `tuist_prom_ex_finch_send_duration_milliseconds` - İsteği göndermek için harcanan süre (histogram)
  - Etiketler: `finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - Kovalar: 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms, 1s
- `tuist_prom_ex_finch_send_idle_time_milliseconds` - Bağlantının gönderim öncesi boşta geçirdiği süre (histogram)
  - Etiketler: `finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - Kovalar: 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms

Tüm histogram metrikleri `_bucket`, `_sum` ve `_count` varyantlarını ayrıntılı analiz için sunar.

### Diğer metrikler

Finch metriklerine ek olarak, Tuist şu metrikleri sunar:
- BEAM sanal makinesi performansı
- Özel iş mantığı metrikleri (depolama, hesaplar, projeler vb.)
- Veritabanı performansı (Tuist tarafından barındırılan altyapı kullanılırken)

## İşlemler {#operations}

Tuist, instansınızı yönetmek için kullanabileceğiniz bir dizi yardımcı programı `/ops/` altında sunar.

> [!UYARI]
> **Yetkilendirme**
>
> Yalnızca e-posta etki alanı `TUIST_OPERATOR_EMAIL_DOMAIN` ile eşleşen kullanıcılar `/ops/` uç noktalarına erişebilir. Değişken ayarlanmamışsa kimse bunlara erişemez. Posta kutularını kontrol ettiğiniz bir etki alanına ayarlayın.
>
> Kullanıcıların aynı zamanda adreslerinin kontrolünü kanıtlamış olması gerekir: bir onay veya şifre sıfırlama e-postasındaki bağlantıyı takip ederek, Google, GitHub veya Apple ile oturum açarak veya tek kullanımlık kodu girerek ya da bir ajan oturum açmasının doğrulanmış e-postasını sunarak. Otomatik olarak onaylanan hesaplar, bir posta sağlayıcısı olmadığında varsayılan davranış budur, bunu yapana kadar uygunluk kazanmaz. Hesap oluşturulduktan sonra, bir kanıt yalnızca adres `TUIST_OPERATOR_EMAIL_DOMAIN` içindeyken kaydedilir; bu nedenle değişkeni ayarladıktan veya değiştirdikten sonra, adresini bu etki alanı altında kanıtlamamış operatörler bunu yeniden yapmalıdır. Bu sağlayıcılardan biriyle veya bir ajan oturum açması aracılığıyla oluşturulan hesaplar, kanıtı oluşturma anından itibaren taşır. Posta sağlayıcısı olmadan, şifre ile kaydedilen bir hesap bu sağlayıcılardan birini bağlayamaz; bu nedenle operatör hesaplarını Google, GitHub veya Apple ile oturum açarak oluşturun veya bir posta sağlayıcısı yapılandırın.
>
> Bu kontrol mevcut olmadan önce oluşturulan hesaplar henüz bu kanıtı kaydetmemiştir, bu nedenle mevcut bir operatör şifresini sıfırladıktan veya bu sağlayıcılardan biriyle bir kez oturum açtıktan sonra erişimi yeniden kazanır.
>
> Operatör etki alanındaki kanıtsız bir hesap adresini bu şekilde ilk kez kanıtladığında, Tuist şifresini, erişim anahtarlarını ve kuruluş tek oturum açma sağlayıcılarına olan bağlantılarını kaldırır ve adresi kaydettiren kişi onun sahibi olmayabileceğinden hesabı tarayıcıdan ve CLI'den çıkarır. Böyle bir hesapta şifre sıfırlama işlemi de yeni şifreyi belirlemek dışında aynı şeyi yapar. Hesapta kurulu bir kimlik doğrulayıcı uygulaması kalır; bu sahibi değilse onun için kaldırın. Operatör etki alanı dışındaki onaylanmış hesaplar kimlik bilgilerini korur. Sahip sağlayıcı ile oturum açmaya devam eder veya sıfırlama yoluyla yeni bir şifre belirler.
>
> SCIM provisionlaması ile oluşturulan veya yeniden adlandırılan hesapların, sahipleri bu kanıtı sağlayana kadar hiçbir kanıtı yoktur.


- **Hatalar (`/ops/errors`):** Uygulamada oluşan beklenmeyen hataları görüntüleyebilirsiniz. Bu, hata ayıklama ve neyin yanlış gittiğini anlama açısından faydalıdır ve sorun yaşıyorsanız bu bilgileri bizimle paylaşmanızı isteyebiliriz.
- **Pano (`/ops/dashboard`):** Uygulamanın performansına ve sağlığına ilişkin içgörüler sunan (örn. bellek tüketimi, çalışan süreçler, istek sayısı) bir panoyu görüntüleyebilirsiniz. Bu pano, kullandığınız donanımın yükü kaldırmaya yetip yetmediğini anlamak açısından oldukça faydalı olabilir.
