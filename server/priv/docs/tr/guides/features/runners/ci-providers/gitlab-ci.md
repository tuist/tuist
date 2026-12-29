---
{
  "title": "GitLab CI",
  "titleTemplate": ":title · CI sağlayıcıları · Runners · Özellikler · Kılavuzlar · Tuist",
  "description": "Pipeline etiketleri üzerinden makine seçimi yaparak GitLab CI işlerini Tuist Runners üzerinde çalıştırın."
}
---
# GitLab CI {#gitlab-ci}

Pipeline'larınız GitLab'da kalır. Tuist, her iş için yalıtılmış bir Linux veya macOS makinesi sağlar ve günlüklerini ve sonucunu GitLab'a ve Tuist panosuna bildirir. GitLab 19.3 veya daha yeni bir sürüm gereklidir. GitLab.com ve genel HTTPS üzerinden erişilebilen kendi yönettiğiniz örnekler desteklenir.

1. **Bir GitLab runner oluşturun.** Projenizin **Ayarlar → CI/CD → Runners**, bölümünden bir proje runner oluşturun. Bir grup runner da kullanabilirsiniz. Runner etiketleri olarak kullanmak istediğiniz tüm Tuist profil etiketlerini, örneğin `tuist-linux` ve `tuist-macos` ekleyin ve şunu devre dışı bırakın: **Etiketsiz işleri çalıştır**. GitLab'ın gösterdiği ve `glrt-` ile başlayan kimlik doğrulama token'ını saklayın. Kendi makinenize bir runner kurmanıza gerek yoktur.
2. **Tuist'te bir kez bağlanın.** Şuraya gidin: **Ayarlar → Entegrasyonlar**, seçin **Bağlan** GitLab CI kartında. GitLab URL'nizi ve runner kimlik doğrulama token'ınızı girin. Bağlantı, farklı profiller kullanan işlere hizmet edebilir. Token'lar şifrelenmiş olarak saklanır ve bir daha asla görüntülenmez. İsteğe bağlı olarak, merge request pipeline'larının önbellek birimlerini kaydedebilmesi için bir API erişim token'ı ekleyin; bkz. [Merge request pipeline'ları](#merge-request-pipelines).
3. **Her işte makineyi seçin.** İşin `tags` alanına tam olarak bir <.localized_link href="/guides/features/runners/profiles">Tuist profil etiketi</.localized_link> ayarlayın. Kayıtlı GitLab runner'ı da bunlara sahipse diğer etiketlere izin verilir:

   ```yaml
   # .gitlab-ci.yml
   linux-check:
     tags: [tuist-linux]
     script:
       - uname -a

   test:
     tags: [tuist-macos]
     script:
       - tuist test
     retry:
       max: 2
       when: runner_system_failure
   ```

4. **Push edin ve izleyin.** Tuist bir dakika içinde yoklamaya başlar. İşler şunun altında görünür: **Runners**, GitLab işine geri bir bağlantı, günlükler ve makine metrikleri ile birlikte. GitLab, iş çalışırken günlükleri alır; Tuist ise bittiğinde maskelenmiş günlüğü alır.

Tuist, her atamadan `CI_JOB_TAGS` değerini okur ve bağlı Tuist hesabı içinde profili çözer. Makineyi `CI_RUNNER_TAGS` değerinden çıkarsamaz veya varsayılan bir profil kullanmaz. Eksik, bilinmeyen veya birden fazla Tuist profil etiketi, edinilen işi GitLab günlüğünde bir açıklama ile başarısız kılar. Pipeline değişkenlerinizde `CI_JOB_TAGS` değerini geçersiz kılmayın.

## Yürütme ortamı {#execution-environment}

İşler, GitLab'ın **shell executor** yalıtılmış bir makine içinde kullanır. Checkout, CI değişkenleri, `before_script`, `script`, `after_script`, artefaktlar ve iptal işlemleri GitLab Runner tarafından yönetilir. Pipeline'ın `image:` ve `services:` ayarları bu shell ortamını yapılandırmaz; <.localized_link href="/guides/features/runners/profiles">runner image</.localized_link> üzerinde kurulu araçları kullanın veya bunları betiğinize kurun.

Yeniden kullanılabilir runner kimlik doğrulama token'ı Tuist sunucusunda kalır. Makineler yalnızca atandıkları iş için kimlik bilgilerini alır. Önbellek imzalama izinleri şu anda GitLab işleri için geri tutulmaktadır. Özel Linux önbellek birimleri, iş kimliğini doğrular ve GitLab API'si üzerinden kaydetme izni alır; geçersiz kılınabilir CI değişkenleri güven oluşturmaz.

GitLab, Tuist bir işi edinir edinmez onu çalışıyor olarak işaretler ve zaman aşımını başlatır. Tuist'in halihazırda edindiği işler hesabınızın eşzamanlılık sınırını tüketirken, sonraki işler GitLab'da beklemede kalır. Edinilen bir iş, iş zaman aşımına kadar, en fazla 12 saat boyunca bir makine bekler. O zamana kadar hiçbir makine kullanıma sunulamazsa, Tuist atamayı `runner_system_failure` ile başarısız kılar ve yukarıdaki yeniden deneme ilkesi GitLab'ın bunu yeniden denemesine olanak tanır. Aynı ilke, kayıp bir runner makinesini de kapsar.

## Token'ları döndürme ve bağlantıyı kesme {#rotating-tokens-and-disconnecting}

Bağlantının token'larını güncelleyin ve **Değişiklikleri kaydet** seçeneğini seçerek bunları döndürün. Bir token'ı boş bırakmak mevcut kimlik bilgisini korur.

**Bağlantıyı kes** edindiği işleri durdurur ve bekleyen atamaları başarısız kılar. Çalışan işler kendi kimlik bilgileriyle devam eder. GitLab'a ulaşılamazsa, Tuist bekleyen atamaların iptalini yeniden denerken devre dışı bırakılmış bağlantıyı saklar. Bu atamalar sonuçlandığında bağlantı kaldırılır.

## Önbellek birimleri {#cache-volumes}

İşler arasında Xcode, modül ve Gradle önbelleklerini ve diğer dizinleri <.localized_link href="/guides/features/runners/cache-volumes">önbellek birimleri</.localized_link> ile koruyun. Bunları checkout'tan sonra ve bunları kullanan komutlardan önce ekleyin. Xcode önbellek birimi derleme çıktılarını runner üzerinde tutar; bunları runner'lar arasında ve geliştirici makineleriyle paylaşmak için ayrıca <.localized_link href="/guides/features/runners/cache-volumes#xcode-remote-cache">uzak Xcode önbelleğini etkinleştirin</.localized_link>.

### Merge request pipeline'ları {#merge-request-pipelines}

Projenin push, zamanlanmış ve web pipeline'ları değişikliklerini önbellek birimlerine kaydeder. Merge request pipeline'ları önbelleği kullanır ve değişikliklerini yalnızca bağlantının bir API erişim token'ı olduğunda kaydeder:

1. GitLab'de, aşağıdaki role sahip bir proje veya grup erişim jetonu oluşturun: **Reporter**  ve `read_api` kapsamı. Bir grup jetonu, Tuist runner'larında çalışan gruptaki her projeyi kapsar.
2. Şuraya gidin: **Ayarlar → Entegrasyonlar**, yapıştırın: **API erişim jetonu**  GitLab CI kartında **Değişiklikleri kaydet**.

Tuist ardından her birleştirme isteği pipeline'ının birleştirme isteğini okur. Projenin kendi dalından açılan birleştirme isteklerinin pipeline'ları, değişikliklerini birleştirme isteğinin kaynak dalı altına kaydeder, bu nedenle runner profilinin <.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">dal ayarları</.localized_link> bu dal için geçerlidir. Fork'lardan gelen birleştirme istekleri hiçbir zaman kayıt yapmaz.

Bir merge train pipeline'ı ayrıca kendisinden önce gelen birleştirme isteklerini de derler, bu nedenle yalnızca hepsi projeden geldiğinde kayıt yapar. 10'dan fazla birleştirme isteği derlediğinde veya fast-forward bir merge train'de, kendisinden önceki veya kendi birleştirme isteği birkaç commit'i squash etmeden eklediğinde hiçbir şey kaydetmez.

Tuist bir birleştirme isteğini okuyamazsa, iş yine de çalışır ve önbelleği kullanır, ancak değişiklikleri atılır.

## Sandbox ön derlemeleri {#sandbox-prebuilds}

Aynı API erişim belirteci, Tuist'in GitLab projeleriniz için <.localized_link href="/guides/features/sandboxes#ready-macs">hazır Mac'leri</.localized_link> hazırlamasını sağlar: projenin varsayılan dalının `tuist.toml` dosyasını okur ve ön derlemeleri çalıştıran Mac'lere klonlar. Bunun için belirtece `read_repository` kapsamını ekleyin. <.localized_link href="/guides/features/sandboxes#gitlab-repositories">GitLab depolarına</.localized_link> bakın..
