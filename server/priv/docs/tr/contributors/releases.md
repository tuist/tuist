---
{
  "title": "Sürümler",
  "titleTemplate": ":title | Katkıda Bulunanlar | Tuist",
  "description": "Tuist'in sürekli sürüm yayınlama sürecinin nasıl çalıştığını öğrenin"
}
---
# Sürümler

Tuist, değişiklikler main dalıyla birleştirildikçe yeni sürümleri otomatik olarak yayımlar. CLI, sunucu ve Kura önbellek sunucusu sürüm kanalları (canary, release candidate, stable) üzerinden yayımlanır; böylece önerilen kurulum kararlı ve istikrarlı kalır. Release candidate sürümü çıkarmak ve onu stable'a terfi ettirmek kasıtlı, haftalık adımlardır. Uygulama sürekli olarak yayımlanır (iOS uygulaması yalnızca TestFlight'a sürekli olarak dağıtılır, daha fazlası için [buradan](#app-store-release)).

## Genel Bakış

Şu ana bileşenleri yayımlıyoruz:
- **Tuist CLI** - Komut satırı aracı; canary, release candidate ve stable üzerinden yayımlanır [kanalları](#release-channels)
- **Tuist Server** - Arka uç hizmetleri; CLI ile aynı kanal modeli üzerinden yayımlanır
- **Kura** - Önbellek sunucusu; CLI ile aynı kanal modeli üzerinden yayımlanır
- **Tuist Uygulaması** - macOS ve iOS uygulamaları; sürekli olarak yayımlanır (iOS uygulaması yalnızca TestFlight'a sürekli olarak dağıtılır, daha fazlası için [buradan](#app-store-release))

Her push `main` CLI, sunucu ve Kura için bir canary ön sürümü yayımlar. Bu bileşenlerin her biri için bir stable sürüm yalnızca bir maintainer iyice test edilmiş bir release candidate'ı terfi ettirdiğinde yayımlanır ve haftalık zamanlama bu üç akışı senkronize şekilde çalıştırır (bkz. [Sürüm kanalları](#release-channels)). Uygulama her push'ta stable sürümü yayımlar `main`.

## Nasıl çalışır

### 1. Commit kuralları

Kullanıyoruz [Conventional Commits](https://www.conventionalcommits.org/) commit mesajlarımızı yapılandırmak için. Bu, araçlarımızın değişikliklerin doğasını anlamasını, sürüm artışlarını belirlemesini ve uygun değişiklik günlükleri oluşturmasını sağlar.

Biçim: `type(scope): description`

#### Commit türleri ve etkileri

| Tür | Açıklama | Sürüm Etkisi | Örnek |
|------|-------------|----------------|---------|
| `feat` | Yeni özellik veya yetenek | Küçük sürüm artışı (x.Y.z) | `feat(cli): add support for Swift 6` |
| `fix` | Hata düzeltmesi | Yama sürümü artışı (x.y.Z) | `fix(app): resolve crash when opening projects` |
| `docs` | Belge değişiklikleri | Yayın yok | `docs: update installation guide` |
| `style` | Kod stili değişiklikleri | Yayın yok | `style: format code with swiftformat` |
| `refactor` | Kod yeniden düzenlemesi | Yayın yok | `refactor(server): simplify auth logic` |
| `perf` | Performans iyileştirmeleri | Yama sürümü yükseltmesi | `perf(cli): optimize dependency resolution` |
| `test` | Test ekleme/değişiklikleri | Yayın yok | `test: add unit tests for cache` |
| `chore` | Bakım görevleri | Yayın yok | `chore: update dependencies` |
| `ci` | CI/CD değişiklikleri | Yayın yok | `ci: add workflow for releases` |

CLI için bu yükseltmeler canary sürümünü ve değişiklik günlüğü gruplamasını belirler. Kararlı CLI sürümleri, elle belirlenen alt sürüm serileridir (`X.Y.0`) elle belirlenir ve kararlı yamalar (`X.Y.Z`) yalnızca geri taşımalarından gelir, bu nedenle bir `feat` veya `fix` hemen kararlı bir sürüm olarak değil, aşağıdaki kanal akışı aracılığıyla CLI kullanıcılarına ulaşır.

#### Kırıcı değişiklikler

Yıkıcı değişiklikler büyük bir sürüm yükseltmesini (X.0.0) tetikler ve commit gövdesinde belirtilmelidir:

```
feat(cli): change default cache location

BREAKING CHANGE: The cache is now stored in ~/.tuist/cache instead of .tuist-cache.
Users will need to clear their old cache directory.
```

### 2. Değişiklik algılama

Her bileşen [git cliff](https://git-cliff.org/) aracını şunları yapmak için kullanır:
- Son sürümden bu yana commit'leri analiz etmek
- Commit'leri kapsama göre filtrelemek (cli, app, server)
- Yayınlanabilir değişiklikler olup olmadığını belirlemek
- Değişiklik günlüklerini otomatik olarak oluşturmak

### 3. Sürüm oluşturma hattı

Yayınlanabilir değişiklikler algılandığında:

1. **Sürüm hesaplama**: Pipeline bir sonraki sürüm numarasını belirler
2. **Değişiklik günlüğü oluşturma**: git cliff, commit mesajlarından değişiklik günlüğü oluşturur
3. **Derleme süreci**: Bileşen derlenir ve test edilir
4. **Yapı çıktısı oluşturma**: Sürüme özgü varlıklar üretilir; örneğin CLI paketleri, sağlama toplamları ve `tuist.spec.json` şuradan oluşturulan CLI spesifikasyonu `tuist --experimental-dump-help`
5. **Sürüm oluşturma**: Artefaktlarla birlikte bir GitHub sürümü oluşturulur
6. **Dağıtım**: Güncellemeler paket yöneticilerine gönderilir (örneğin, CLI için Homebrew)

Uygulama için bu, her birleştirme işleminde kararlı bir sürüm üretir. CLI, sunucu ve Kura için aynı otomatik iş akışı bir **canary** yalnızca ön sürüm; sürüm adayları ve kararlı sürümler haftalık sürüm döngüsünde yayınlanır (bkz. [Sürüm kanalları](#release-channels)).

### 4. Kapsam filtreleme

Her bileşen yalnızca ilgili değişiklikler olduğunda yayınlanır:

- **CLI**: Commit'ler ile `(cli)` kapsamı olan veya olmayan
- **App**: Commit'ler ile `(app)` kapsam
- **Server**: Commit'ler ile `(server)` kapsam

## Sürüm kanalları

CLI, sunucu ve Kura, her push işleminde kararlı sürüme terfi ettirilmez `main`. Her biri üç kanal üzerinden dağıtılır, böylece önerilen kurulum kararlı ve yavaş ilerlerken erken benimseyenler commit başına derlemeleri kullanmaya devam eder. Kullanıcıya yönelik belgeler şurada bulunur: <.localized_link href="/cli/release/channels">CLI sürüm kanalları</.localized_link> ve <.localized_link href="/guides/server/self-host/release/channels">Server sürüm kanalları</.localized_link>; bu bölüm ise bakım kılavuzudur.

Her bileşen aynı üç kanalı kullanır:

| Kanal | Sürüm | Yayınlanma şekli |
|---------|---------|--------|
| Canary | `X.Y.0-canary.N` | Otomatik olarak, bileşeni etkileyen her push işleminde `main` (`<component>-release.yml`; Kura için, şu tarafından çağrılır `server-production-deployment.yml` değiştiğinde `kura/` yeniden kullanılabilir bir iş akışıdır) |
| Sürüm adayı | `X.Y.0-rc.N` | Her Pazartesi veya manuel olarak, bir `releases/<component>-<major>.<minor>.x` dalında (`<component>-rc.yml`) |
| Kararlı | `X.Y.Z` | Her Pazartesi veya manuel olarak, iyice test edilmiş bir RC'yi terfi ettirerek (`<component>-promote.yml`); yamalar şu aracılığıyla `<component>-backport.yml` |

Canary ve RC derlemeleri GitHub ön sürümleri olarak yayınlanır (asla "Latest" olarak işaretlenmez, asla taşınmaz `:latest` GHCR üzerinde, CLI için Homebrew'a asla gönderilmez), böylece paket yöneticileri ve imaj çözümleyicileri bunları yalnızca açıkça etkinleştirildiğinde kullanır. Canary her zaman bir sonraki yayınlanmamış minör sürümü hedefler: bir RC serisi oluşturulduğunda, `main`'ın canary sürümü bir sonraki minör sürüme geçer.

Hosted Tuist kararlı sürüm döngüsünü beklemez: sunucu her commit'te dağıtım yapar ve hosted canary ile production ortamları en yeni Kura canary sürümünü çalıştırır. Dağıtım kaskadı, dağıtmadan önce canary'nin kendisini yayınlar, bu nedenle `kura-release.yml` kendi tetikleyicisi yoktur. Yalnızca Kura sürüm araçlarındaki değişiklikler (`mise/tasks/kura/**`,  `kura-*.yml` iş akışları) bir canary sürümü oluşturmaz.

Sürüm numaralarını asla elle seçmezsiniz. Her kanalın bir sonraki sürümü, mevcut git etiketlerinden  `mise/tasks/<component>/release/channel-version.sh`tarafından türetilir ve aşağıdaki iş akışları bunu çağırır.

Yayın dalları bileşen başına ad alanına ayrılır (`releases/server-X.Y.x`, `releases/kura-X.Y.x`, `releases/X.Y.x` CLI için) böylece üç bileşenin sürüm hatları asla aynı alt sürümde çakışmaz.

### Haftalık program

Her Pazartesi saat 06:00 UTC'de, üç bileşenin terfi işleri senkronize şekilde çalışır: **CLI Stable Terfi**, **Server Stable Terfi**, ve **Kura Stable Terfi**. Her biri, henüz kararlı olmayan en yeni RC serisini yayınlar; bu genellikle bir önceki Pazartesi kesilen seridir. Böyle bir seri yoksa, bu görev hiçbir şey yayınlamaz.

Bir terfi tamamlandığında, sonuç ne olursa olsun, eşleşen  **Sürüm Adayı** iş akışını (`cli-rc.yml`, `server-rc.yml`, `kura-rc.yml`) şu aracılığıyla tetiklenir `workflow_run` ve bir sonraki sürüm hattını şuradan oluşturur: `main`.

Zamanlanmış çalıştırmalardan biri başarısız olur veya iptal edilirse Slack'e bir mesaj gönderilir. Terfi işlemi, yayın dalının en son RC'sinden sonra yeni commit'ler içerdiğinde başarısız olur. Bu hattı yayınlamak için üzerinde yeni bir RC oluşturun ve manuel olarak terfi ettirin. Aksi takdirde, bir sonraki Pazartesi bunun yerine daha yeni hattı terfi ettirir.

### Sürüm adayı oluşturma

Haftalık program dışında yeni bir hat oluşturmak için (aşağıdaki bileşenin iş akışı adını kullanın):

1. Şunu çalıştırın **&lt;Bileşen&gt; Sürüm Adayı** iş akışını (örneğin `server-rc.yml`) boş bir  `branch` girdisi ile çalıştırın.
2. Bu,  `X.Y.0-rc.1` yayınlar ve bu başarılı olduktan sonra korumalı  `releases/<component>-X.Y.x` dalını derlenen commit'te oluşturur.

Kritik bir düzeltmeyi veya gerilemeyi bir deneme hattına çekmek için onu bir PR üzerinden yayın dalına cherry-pick ile ekleyin (backport'larla aynı akış; CI asla cherry-pick yapmaz), ardından RC'yi yineleyin:

1. Şuradan dal açın `releases/<component>-X.Y.x`, düzeltmeyi cherry-pick ile ekleyin, yayın dalına geri bir PR açın, oradaki çakışmaları çözün ve birleştirin.
2. Şunu çalıştırın **Sürüm Adayı** iş akışını tekrar  `branch=releases/<component>-X.Y.x`ile çalıştırın. Bu,  `X.Y.0-rc.(N+1)` dalının HEAD'inden yayınlar.

Bir deneme hattı özellik açısından dondurulmuştur: üzerine yalnızca kritik düzeltmeler ve gerilemeler eklenir.

### Kararlı sürüme terfi ettirme

Haftalık program dışında bir sürümü terfi ettirmek için, RC'si sorunsuz bir şekilde doğrulandıktan sonra:

1. Şunu çalıştırın **&lt;Bileşen&gt; Kararlı Sürüme Terfi Ettir** iş akışını (örneğin `server-promote.yml`) ile `branch=releases/<component>-X.Y.x`.
2. semver etiketli imajı şununla yayınlar `make_latest=true`, GHCR `:latest` etiketini ve GitHub "Latest" işaretçisini günceller. CLI ayrıca Homebrew formülünü de günceller.

Terfi işlemi, dal HEAD'i tam olarak en son RC'nin işaret ettiği commit olmadığı sürece çalışmayı reddeder. Bu nedenle, son RC'den sonra sürüme herhangi bir düzeltme birleştirildiyse, yeni bir RC oluşturmalı ve kararlı olarak yayınlanmadan önce test edilmesine izin vermelisiniz.

### Düzeltmeleri kararlı bir sürüm satırına backport etme

Bir sürüm kararlı hale geldiğinde, yalnızca CLI'den çalışan **Backport Release** iş akışını (`cli-backport.yml`): düzeltmeyi şu dala cherry-pick ile aktarın `releases/X.Y.x` PR üzerinden geçirin, ardından bu dal ile iş akışını çalıştırarak şunu oluşturun `X.Y.(Z+1)`. Geri aktarımlar hiçbir zaman "Latest" işaretçisini veya Homebrew formülünü hareket ettirmez. Aynı anda iki sürüm desteklenir: mevcut sürüm gerileme ve güvenlik düzeltmelerini alır, önceki sürüm yalnızca kritik ve güvenlik düzeltmelerini alır. Diğer hata düzeltmeleri geri aktarılmaz ve bir sonraki minör sürümle yayınlanır.

Sunucu ve Kura için şunu kullanın: **Server Backport Release** (`server-backport.yml`) veya **Kura Backport Release** (`kura-backport.yml`). Terfi işlemi bir RC'nin `X.Y.0` yalnızca yayınlar; zaten kararlı olan bir sürümü yamalayamaz.

1. Seçili `X.Y` sürümündeki en son yayınlanan kararlı bileşen etiketinden başlayın ve mevcut `releases/server-X.Y.x` veya `releases/kura-X.Y.x` dalına hassas bir düzeltme PR'ı açın. Daha yeni bir minör veya majör sürüm, bakımı yapılan bir sürümün yamalanmasını engellemez. İlgisiz main değişikliklerini dışında tutun.
2. Kaynak PR'ı inceleyin ve birleştirin. Uzak sürüm dalını çekin ve **son birleştirilmiş ucunu**, bileşenin desteklediği platformlar ve TLS pozitif/negatif kontrolleri dahil. Başarılı bir merge öncesi head, farklı bir squash veya merge commit'inin onayı değildir.
3. Ayrı bir yayınlama onayı ile, eşleşen geri aktarım iş akışını **main'den**, ayar `source_sha` tam olarak doğrulanmış birleştirilmiş uca ve `base_tag` şunu mevcut kararlı etikete ayarlayın, örneğin `server@X.Y.Z` veya `kura@X.Y.Z`. İş akışı şunu türetir: `X.Y.(Z+1)`; operatörler bir minör sürüm artışını seçmez veya canary içeriklerini terfi ettirmez.

Planlama, tam uzak dalı ve temel etiketi yeniler, seçilen kaynağın dal ucuna eşit olmasını gerektirir, değişmemiş bir kaynağı veya bileşen dışındaki değişiklikleri, güven politikası girdilerini ve doğrulamasını reddeder ve çözümlenen temel commit'i sabitler. Main kaynaklı kontroller, sürümlü imaj ve GitHub yayınından hemen önce bu kontrolleri tekrar eder. Kaynak dalı, kararlı temel veya mevcut sürüm değişirse, yeni bir kaynak yerine durun ve yeniden doğrulayın.

Geriye dönük düzeltmeler, GitHub'ın "Latest" işaretçisini veya GHCR'yi değiştirmeden mevcut çoklu platform yayıncılarını kullanır `:latest`. Yayınlama, barındırılan dağıtımdan bağımsızdır: bu iş akışları barındırılan bir sunucuyu veya Kura filosunu terfi ettirmez, kanarya kabulünü atlamaz veya kurulu bir çalışma zamanını nitelendirmez. Derleme yardımcıları ve Dockerfile'lar hala seçilen kararlı kaynaktan gelir. Kontroller, kimlik bilgisi gerektirmeyen derleme işleri değil, yayınlama kapılarıdır; derlemeler son kapıdan önce etiketlenmemiş imaj özetlerini yükleyebilir. İmaj ve GitHub yayını atomik değildir: bir imaj etiketi yayınlandıktan sonra sonraki kapı başarısız olursa, kısmi sürümü inceleyin ve orijinal kaynağını ve yapıtlarını koruyun. Mevcut bir sürümün üzerine asla yazmayın veya etiketi altında farklı byte'lar kullanmayın.

## İyi commit mesajları yazmak

Commit mesajları sürüm notlarını doğrudan etkilediğinden, açık ve açıklayıcı mesajlar yazmak önemlidir:

### Yapılması gerekenler:
- Geniş zaman kullanın: "added feature" yerine "add feature"
- Kısa ama açıklayıcı olun
- Değişiklikler bileşene özgü olduğunda kapsamı dahil edin
- Uygun olduğunda issue'lara atıfta bulunun: `fix(cli): resolve build cache issue (#1234)`

### Yapılmaması gerekenler:
- "fix bug" veya "update code" gibi belirsiz mesajlar kullanmayın
- Birbirleriyle ilgisi olmayan birden fazla değişikliği tek bir commit'te birleştirmeyin
- Kırıcı değişiklik bilgilerini eklemeyi unutmayın

### Kırıcı değişiklikler

Kırıcı değişiklikler için `BREAKING CHANGE:` commit gövdesine şunu ekleyin:

```
feat(cli): change cache directory structure

BREAKING CHANGE: Cache files are now stored in a new directory structure.
Users need to clear their cache after updating.
```

## Sürüm iş akışları

CLI, sunucu ve Kura'nın her biri, aynı yapıyı takip eden kendi kanal iş akışları setine sahiptir:

- `<component>-release.yml` - bileşeni değiştiren her push'ta bir kanarya yayınlar `main` (Kura'nın,  `server-production-deployment.yml` değiştiğinde çağırdığı  `kura/` yeniden kullanılabilir bir iş akışıdır)
- `<component>-rc.yml` - her Pazartesi bir sürüm adayı çıkarır ( `workflow_run` terfi işleminden sonra) veya manuel olarak bir tane çıkarır ya da üzerinde çalışır
- `<component>-promote.yml` - her Pazartesi saat 06:00 UTC'de bekleyen RC'yi kararlı sürüme terfi ettirir veya manuel olarak yeterince test edilmiş bir RC'yi terfi ettirir
- `<component>-build-publish.yml` - yukarıdaki üçünün çağırdığı paylaşımlı derleme ve yayınlama hattı

CLI, sunucu ve Kura ayrıca şunlara sahiptir: `<component>-backport.yml` kararlı bir hat üzerinde yama kesmek için. Bir bileşenin tüm iş akışları tek bir  `<component>-publish` eşzamanlılık grubu üzerinden sıralanır, böylece sürüm çözümleme ve etiketleme asla yarışmaz. Kura istisnadır: kanaryası  `kura-canary-publish` kullanır ve RC, terfi ve geriye dönük uyarlaması  `kura-stable-publish`kullanır, böylece uzun bir kararlı derleme hiçbir zaman dağıtım kaskadını geciktirmez. Etiket ad alanları ayrık olduğundan iki grup çakışamaz.

Helm chart ve altyapı imajları (CAPI operatörü, runners controller, xcresult işlemci imajı, linux runner imajı ve benzerleri) hala şu üzerinden yayınlanır: `.github/workflows/server-production-deployment.yml`. Şuna yapılan push'larda çalışır: `main` ve barındırılan dağıtım için kanarya → kabul testleri → üretim şeklinde aşamalandırılır ve bu altyapı bileşenlerini değiştikçe yayınlar. Uygulama, önbellek, Gradle eklentisi, skills, Noora ve bağımsız altyapı controller'larının her biri özel bir  `*-release.yml` iş akışına sahiptir. Hepsi değişiklik algılamayı paylaşır: `mise/tasks/release/components.json` her bileşenin etiket önekini ve dahil etme yollarını bildirir ve git cliff eşleşen commit'leri sürüm notlarına dönüştürür.

CLI derlemesi (`cli-build-publish.yml`) ayrıca bir  `tuist.spec.json` yapıtı üretir ve yayınlar ( `tuist --experimental-dump-help` tarafından üretilir), böylece aşağı akış araçları komut arayüzünü tüketebilir.

## Yayınları izleme

Yayınları şu yollarla izleyebilirsiniz:
- [GitHub Releases sayfası](https://github.com/tuist/tuist/releases)
- İş akışı çalıştırmaları için GitHub Actions sekmesi
- Her bileşen dizinindeki değişiklik günlüğü dosyaları

## Faydalar

Bu sürekli yayın yaklaşımı şunları sağlar:

- **Hızlı dağıtım**: Değişiklikler birleştirildikten hemen sonra kullanıcılara ulaşır
- **Darboğazların azaltılması**: Manuel sürümler için bekleme yok
- **Net iletişim**: Commit mesajlarından otomatik değişiklik günlükleri
- **Tutarlı süreç**: Tüm bileşenler için aynı sürüm akışı
- **Kalite güvencesi**: Yalnızca test edilen değişiklikler yayınlanır

## Sorun giderme

Bir yayın başarısız olursa:

1. Başarısız olan iş akışı için GitHub Actions günlüklerini kontrol edin
2. Commit mesajlarınızın standart formatı izlediğinden emin olun
3. Tüm testlerin geçtiğini doğrulayın
4. Bileşenin başarıyla derlendiğini kontrol edin

Acil olarak yayınlanması gereken düzeltmeler için:
1. Commit'inizin net bir kapsamı olduğundan emin olun
2. Birleştirme işleminden sonra yayın iş akışını izleyin
3. Sunucu veya uygulama için düzeltme bir sonraki push'ta yayınlanır; gerekirse manuel bir yayın tetikleyin
4. CLI için düzeltme otomatik olarak canary kanalına düşer. Kararlı kullanıcıların kullanımına sunmak için, bakımı yapılan kararlı sürüm satırlarına backport edin (bkz. [Düzeltmeleri kararlı bir sürüm satırına backport etme](#backporting-fixes-to-a-stable-line))

## App Store yayını

CLI ve Sunucu yukarıda açıklanan sürekli yayın sürecini izlerken, **iOS uygulaması** Apple'ın App Store inceleme süreci nedeniyle bir istisnadır:

- **Manuel yayınlar**: iOS uygulama sürümleri, App Store'a manuel gönderim gerektirir
- **İnceleme gecikmeleri**: Her sürüm, 1-7 gün sürebilen Apple'ın inceleme sürecinden geçmelidir
- **Toplu değişiklikler**: Her iOS sürümünde genellikle birden fazla değişiklik bir araya getirilir
- **TestFlight**: Beta sürümleri, App Store sürümünden önce TestFlight aracılığıyla dağıtılabilir
- **Sürüm notları**: App Store yönergeleri için özel olarak yazılmalıdır

iOS uygulaması hâlâ aynı commit kurallarına uyuyor ve değişiklik günlüğü oluşturmak için git cliff kullanıyor, ancak kullanıcılara yönelik asıl yayımlama daha seyrek ve manuel bir zamanlamayla gerçekleşiyor.
