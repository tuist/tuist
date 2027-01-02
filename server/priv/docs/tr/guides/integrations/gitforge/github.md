---
{
  "title": "GitHub",
  "titleTemplate": ":title | Git forjları | Entegrasyonlar | Kılavuzlar | Tuist",
  "description": "Gelişmiş iş akışları için Tuist'i GitHub ile nasıl entegre edeceğinizi öğrenin."
}
---
# GitHub entegrasyonu {#github}

Git depoları, günümüzdeki yazılım projelerinin büyük çoğunluğunun merkezinde yer alır. Tuist içgörülerini doğrudan pull request'lerinizde sunmak ve varsayılan dalınızı senkronize etmek gibi bazı yapılandırmalardan tasarruf etmenizi sağlamak için GitHub ile entegre oluyoruz.

## Kurulum {#setup}

Tuist GitHub uygulamasını kuruluşunuzun `Integrations` sekmesine yüklemeniz gerekir:
![Entegrasyonlar sekmesini gösteren bir görsel](/images/guides/integrations/gitforge/github/integrations.png)

Uygulamayı doğrudan GitHub üzerinden de kurabilirsiniz. Gerekirse Tuist'e giriş yapın, Tuist'in kurulum erişiminizi doğrulayabilmesi için GitHub Uygulamasını yetkilendirin ve bağlanacak Tuist kuruluşunu seçin. Uygulamanın kurulu olduğu GitHub kuruluşunun (veya kişisel GitHub hesabının) sahibi olmalısınız. Yalnızca yöneticisi olduğunuz Tuist kuruluşları ve kişisel Tuist hesabınız kullanılabilir. Tuist, seçici yalnızca uygulama kişisel GitHub hesabınıza kurulduğunda ve kişisel Tuist hesabınız tek seçenek olduğunda atlar. Bir GitHub kuruluşu için, kişisel hesabınız tek seçenek olsa bile Tuist her zaman sorar. Ekibinizin Tuist kuruluşu listelenmemişse, seçin **Kuruluş oluştur**, veya yöneticilerinden birinden sizi yönetici yapmasını isteyin. Sayfa açıkken liste güncellenir; Tuist'e döndükten sonraki on dakika içinde seçtiğiniz sürece kuruluş baştan başlamanıza gerek kalmadan görünür. Tuist'ten başladığınızda kuruluş zaten seçilmiştir ve bu adım atlanır.

Bundan sonra, GitHub deponuz ile Tuist projeniz arasında bir proje bağlantısı ekleyebilirsiniz:

![Proje bağlantısının eklenmesini gösteren bir görsel](/images/guides/integrations/gitforge/github/add-project-connection.png)

Uygulama kurulduktan sonra, bir projeyi panel olmadan da bağlayabilirsiniz:

- **CLI:** `tuist project repository connect owner/name` ve bağlantıyı kaldırmak için `tuist project repository disconnect`.
- **REST API:** `/api/projects/{account_handle}/{project_handle}/vcs-connection` üzerinde `PUT` ve `DELETE`.
- **Model Context Protocol:** `connect_project_repository` ve `disconnect_project_repository` araçları.

Depo, GitHub Uygulaması kurulumunun erişebildiği bir depo olmalıdır ve proje deponun varsayılan dalını benimser. Hesap belirteçlerinin `project:admin:write` kapsamına ihtiyacı vardır.

> [!İPUCU]
> **IP izin listesi**
>
> GitHub kuruluşunuz [IP izin listeleri](https://docs.github.com/en/organizations/keeping-your-organization-secure/managing-security-settings-for-your-organization/managing-allowed-ip-addresses-for-your-organization) kullanıyorsa veya GitHub örneğiniz bir güvenlik duvarının arkasındaysa, entegrasyonun deponuzla iletişim kurabilmesi için Tuist'in <.localized_link href="/guides/server/network#outbound-ip-addresses">giden IP adreslerini</.localized_link> izin listesine eklediğinizden emin olun.

### GitHub Enterprise Server {#github-enterprise-server}

Tuist ayrıca barındırılan GitHub Enterprise Server (GHES) örnekleriyle de entegre olur. GitHub entegrasyon kartında **Kurumsal sunucu** sekmesine geçin, GHES temel URL'nizi girin (örneğin `https://github.example.com`) ve kurula tıklayın.

GitHub Uygulamaları tek bir GitHub örneğiyle sınırlı olduğundan, Tuist github.com Uygulamasını GHES örneğinizde yeniden kullanamaz; bunun yerine kur düğmesi sizi GitHub'ın [Uygulama manifest akışı](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest): GHES, yöneticinize örnek üzerinde yeni bir Tuist Uygulaması kaydetme sürecinde rehberlik eder, ardından yeni Uygulamanın kimlik bilgilerini Tuist'e geri iletir. Tuist bu kimlik bilgilerini kurulum başına şifrelenmiş olarak saklar ve bundan sonra her API çağrısı, webhook imzası ve depolarınıza yönelik bağlantı için kullanır.

Ek Tuist sunucu yapılandırmasına gerek yoktur; manifest akışı her şeyi otomatik olarak oluşturur ve sağlar.

#### Uygulama izinleri ve webhook olayları {#github-app-permissions}

Tuist, aşağıdaki **depo izinlerini** PR yorumları, paket boyutu kontrolleri ve kapsam kontrolleri için:

| İzin | Erişim | Kullanım amacı |
|---|---|---|
| Meta veriler (`metadata`) | Salt okunur | Temel depo meta verileri; GitHub tarafından her Uygulama için gereklidir |
| Çekme istekleri (`pull_requests`) | Okuma ve yazma | Çekme isteklerini, head commit SHA'ları dahil olmak üzere okuma ve PR yorumlarını listeleme, gönderme ve güncelleme |
| Kontroller (`checks`) | Okuma ve yazma | Paket boyutu ve kapsam kontrolleri dahil olmak üzere kontrol çalıştırmalarını oluşturma ve güncelleme |
| İçerikler (`contents`) | Salt okunur | Kapsam kontrolleri ve özel depolardaki yama kapsamı için commit'leri okuma ve karşılaştırma |

Tuist, paket boyutu ve kapsam kontrollerinin işlemlerini yönetmek için `check_run` webhook olayını kullanır. Manifest akışı bu aboneliği otomatik olarak yapılandırır.

Uygulamanız şu olmadan kaydedildiyse **İçindekiler**, özel depolar kapsam kontrolü veya yama kapsamı almaz ve **Proje ayarları → Kod kapsamı** kapsam geçidi açıkken bunu belirtir. GitHub Enterprise Server örneğinizdeki Uygulama ayarlarından izni ekleyin, ardından Uygulamanın yüklü olduğu yerde kabul edin.

Kasım 2026'dan önce kaydedilen Uygulamalar ayrıca şunları da talep etti **Issues** (okuma ve yazma) ve `Pull request` ile `Issue comment` olayları. Tuist bunları raporlar ve kontroller için kullanmaz. Bunları Uygulama ayarlarından kaldırabilirsiniz; izinleri kaldırmak Uygulamayı yeniden yüklemeye gerek kalmadan etkili olur.

#### Workflows için Uygulama İzinleri {#github-app-workflows}

<.localized_link href="/guides/features/workflows">Workflows</.localized_link>, manifest akışının talep ettiğinden daha fazla izin gerektirir. Bu izinleri örneğinizdeki Uygulama ayarlarından ekleyin, ardından Uygulamanın yüklü olduğu konumda yeni izinleri kabul edin:

- **İçindekiler** (`contents`), henüz Uygulamanızda yoksa push'ları almak ve özel depoları klonlamak için salt okunur olarak,
- Çalıştırmaları başlatan `Push` ve `Pull request` olayları.

#### Kimlik bilgilerini döndürme {#rotating-credentials}

Tuist, örneğiniz için Uygulamanın özel anahtarını ve webhook gizli anahtarını saklar. Bir kuruluş yöneticisi, Uygulamayı yeniden kurmaya gerek kalmadan kuruluşun entegrasyonlar sayfasındaki GitHub kartından her ikisini de değiştirebilir:

- **Özel anahtar:** GitHub örneğinizdeki Uygulama ayarlarında yeni bir özel anahtar oluşturun. Tıklayın **Özel anahtarı değiştir…**, indirdiğiniz PEM dosyasını iletişim kutusuna yapıştırın ve onaylayın. Tuist, anahtarı depolamadan önce GitHub'ın Uygulama için bu anahtarı kabul ettiğini kontrol eder. Ardından Uygulama ayarlarından eski anahtarı silin. GitHub Uygulamaları birden fazla etkin anahtara sahip olabilir, bu nedenle iki adım arasında hiçbir şey çalışmayı durdurmaz.
- **Webhook gizli anahtarı:** Tıklayın **Webhook gizli anahtarını döndür…** ve iletişim kutusunda onaylayın. Tuist yeni bir gizli anahtar oluşturur ve GitHub API'niz üzerinden Uygulamaya ayarlar. Varsayılan olarak, Tuist önceki gizli anahtarla imzalanmış teslimatları bir saat daha kabul eder. GitHub güncellemeyi onaylayamazsa, sayfa şunu gösterir: **Gizli anahtar güncellemesi onaylanamadı**. Tıklayın **Güncellemeyi yeniden dene** API bağlantısını kontrol ettikten sonra. Tuist, sayfa yeniden yüklendikten sonra da dahil olmak üzere kaydedilen yeni değeri yeniden gönderir; belirsiz bir yanıt durumunda eski yapılandırmayı geri yüklemez.
- **Şüpheli webhook gizli anahtarı ihlali:** Seçin **Eski gizli anahtarı hemen iptal et** seçeneğini onaylamadan önce döndürme iletişim kutusunda işaretleyin. Tuist, GitHub yenisini onaylayamasa bile eski gizli anahtarı kabul etmeyi örtüşme olmadan durdurur. Bu, siz yeniden deneyene kadar teslimatları kesintiye uğratabilir. Yeni bir gizli anahtar oluşturmadan mevcut bir örtüşmeyi sonlandırmak için şuraya tıklayın: **İptal et…** içindeki **Önceki gizli anahtar** satırında ve onaylayın. GitHub başarısız webhook'ları otomatik olarak yeniden teslim etmez; kurtarma işleminden sonra etkilenen teslimatları Uygulamanın Gelişmiş ayarlarından yeniden teslim edin.

Tuist, Uygulamanın OAuth istemci gizli anahtarını saklamaz. İstemci gizli anahtarlarını Uygulama ayarlarından silebilirsiniz.

Kendi barındırdığınız bir Tuist sunucusuyla github.com üzerinde manuel Uygulama kurulumu için <.localized_link href="/guides/server/self-host/server#platform-github-registering-the-app">kendi barındırma kılavuzuna</.localized_link> bakın.

#### Ayrı tarayıcı ve API URL'leri {#separate-browser-and-api-urls}

Mühendisler GitHub Enterprise'a dahili bir ana makine adı üzerinden erişirken üçüncü taraf hizmetler harici bir proxy kullanıyorsa, yüklemeye tıklamadan önce her iki adresi de yapılandırın:

| Alan | Örnek | Kullanan |
|---|---|---|
| **Sunucu URL'si** | `https://github.internal.company.com` | Uygulama kaydı ve kurulumu için tarayıcınız ve Tuist'ten GitHub'a giden bağlantılar |
| **API URL'si** | `https://github-proxy.company.com/api/v3` | Manifest-kod değişimi, erişim belirteçleri, depo erişimi, PR yorumları ve kontroller için Tuist'in sunucuları |

API URL'si, proxy'niz tarafından sunulan `/api/v3` veya eşdeğer yol dahil olmak üzere tam REST API temel URL'sidir. Tuist, açık bir API URL'sine `/api/v3` eklemez. Tarayıcınız ve Tuist için tek bir ana makine adı çalışıyorsa boş bırakın; mevcut bağlantılar `<Server URL>/api/v3` kullanmaya devam eder.

Her iki adres de **aynı GitHub Enterprise örneğine yönlendirilmelidir**. Tarayıcınızın yalnızca Sunucu URL'sine erişmesi yeterlidir, API proxy'sine değil. Tuist'in sunucularının yalnızca API URL'sine erişmesi yeterlidir, dahili tarayıcı ana makine adına değil.

Harici proxy için:

- Tuist'in sunucuları tarafından güvenilen bir sertifika ve genel IP adreslerine çözümlenen genel DNS ile HTTPS kullanın. API URL'si geçersiz kılmaları Tuist'in özel IP/SSRF korumalarını atlamaz. Geçersiz kılma, `github.com` veya bir `*.github.com` uç noktası değil, Enterprise örneğinizi hedef almalıdır.
- Her Tuist <.localized_link href="/guides/server/network#outbound-ip-addresses">giden IP adresine</.localized_link> izin verin.
- Tuist'in kullandığı REST API uç noktalarını, `POST /api/v3/app-manifests/{code}/conversions` dahil olmak üzere yönlendirin, `POST /api/v3/app/installations/{installation_id}/access_tokens` ve yorumlar ile kontroller için depo API uç noktaları. Bunlar GitHub'ın yukarı akış yollarıdır; proxy'niz farklı bir önek sunuyorsa bunları yeniden eşleyin.
- İstekleri HTTP yönlendirmeleri veya etkileşimli bir oturum açma sayfası olmadan GitHub'a yönlendirin. Tuist, Enterprise API yönlendirmelerini otomatik olarak takip etmez, bu nedenle genel IP kontrollerini atlayamazlar. Manifest dönüştürme uç noktası, Tuist Uygulamanın kimlik bilgilerine sahip olmadan önce, kurulum sırasında erişilebilir olmalıdır. GitHub Actions günlük indirmeleri bir istisnadır: Tuist, imzalı arşiv yönlendirmelerini yalnızca HTTPS üzerinden takip eder, her hedefi kontrol eder ve genel bir IP'ye sabitler ve kurulum belirtecini iletmez.

GitHub, dahili ana makine adını kullanarak sayfalama bağlantıları döndürebilir. Tuist, yapılandırılan GitHub örneğinden gelen bağlantıları proxy'nizin yol önekini koruyarak API URL'sine yeniden temellendirir; ilgisiz kökenlere yönelik bağlantılar reddedilir.

Ayrıca, GitHub'ın webhook'ları `https://tuist.dev/webhooks/github` adresine (veya kendi barındırdığınız Tuist sunucusunda `/webhooks/github` adresine) teslim edebilmesi gerekir. Mühendislerin tarayıcı geri çağırmalarını tamamlamak için Tuist'e geri dönebilmeleri gerekir. API URL'si bu hedeflerin hiçbirini değiştirmez.

Kuruluş yöneticileri, mevcut bir Enterprise entegrasyonundaki API URL'sini şu düğmeyi kullanarak da değiştirebilir veya temizleyebilir: **API URL'sini Kaydet** entegrasyon kartında. Uygulamanın yeniden kurulmasına veya projenin yeniden bağlanmasına gerek yoktur. Temizlemek `<Server URL>/api/v3` değerini geri yükler. Kaydetmek, proxy bağlantısını değil, URL biçimini doğrular. Kurulum aramaları önbelleğe alındığı için webhook işlemenin değiştirilen adresi kullanması bir dakikaya kadar sürebilir; halihazırda devam eden istekler önceki adresi kullanmaya devam edebilir.

> [!NOTE]
> **Tuist'in barındırılan sunucusunda yalnızca Enterprise planı**
>
> Tuist'in barındırılan sunucusunda (`https://tuist.dev`), GitHub Enterprise Server entegrasyonu yalnızca **Enterprise** planındaki kuruluşlar tarafından kullanılabilir. Kendi barındırılan Tuist kurulumları bunu herhangi bir planda kullanabilir.

## Çekme/birleştirme isteği yorumları {#pull-merge-request-comments}

GitHub uygulaması, PR özeti ile en son <.localized_link href="/guides/features/previews/xcode#pullmerge-request-comments">önizlemelere</.localized_link> veya <.localized_link href="/guides/features/selective-testing/generated-xcode-project#pullmerge-request-comments">testlere</.localized_link> yönelik bağlantıları içeren bir Tuist çalıştırma raporu yayınlar.:

Tuist, sonuçlar geldikçe tek bir yorumu günceller. Gradle derlemeleri her kök proje ve istenen görev kümesi için ayrı ayrı görünür; aynı görevlerin yeniden çalıştırılması, o çağrının önceki sonucunun yerini alır. Derleme geçmişinin tamamı Tuist üzerinde erişilebilir kalır.

Yorumlar varsayılan olarak etkindir ve mevcut entegrasyonlar için raporlamayı korur. Bir proje için bunları kapatmak veya yeniden açmak için **Proje Ayarları → Entegrasyonlar** ve **GitHub → Çalıştırma raporu yorumları**. Her projenin kendi ayarı bulunur; depo bağlantıları kuruluş ayarlarından yönetilmeye devam eder.

Yorumları devre dışı bırakmak; derleme veya test yüklemelerini, GitHub Actions iş özetlerini, depo bağlantılarını veya diğer GitHub entegrasyon özelliklerini devre dışı bırakmaz. Mevcut yorumlar silinmez.

![Pull request yorumunu gösteren bir görsel](/images/guides/integrations/gitforge/github/pull-request-comment.png)

> [!NOTE]
> **Gereksinimler**
>
> Yorum yalnızca CI çalıştırmalarınız <.localized_link href="/guides/server/authentication#continuous-integration">kimliği doğrulandığında</.localized_link> yayınlanır..

> [!NOTE]
> **`GITHUB_REF`**
>
> Bir PR commit'i üzerinde değil de örneğin bir GitHub yorumu üzerinde tetiklenen özel bir iş akışınız varsa, `GITHUB_REF` değişkeninin `refs/pull/<PR_NUMBER>/merge` veya `refs/pull/<PR_NUMBER>/head` olarak ayarlandığından emin olmanız gerekebilir..
>
> İlgili komutu, örneğin `tuist share`, öne eklenmiş `GITHUB_REF` ortam değişkeniyle çalıştırabilirsiniz: <code v-pre>GITHUB_REF="refs/pull/${{ github.event.issue.number }}/head" tuist share</code>

## Pull request artefaktları {#pull-request-artifacts}

GitHub.com'da Tuist, çalıştırma raporunu bir [pull request artefaktı olarak yayımlar](https://docs.github.com/en/pull-requests/reference/pull-request-artifacts). Pull request'in **Artefaktlar** sekmesinde açılır ve dikkatinizi gerektiren konularla başlar:

- **Test hataları**, hatayla birlikte ve her testin son 30 gündeki diğer CI çalıştırmalarında ne sıklıkla başarılı olduğu bilgisiyle.
- **Kararsız testler** aynı commit üzerinde hem başarısız olan hem de başarılı olan testler ve en son ne zaman kararsızlık gösterdikleri.
- **Testi olmayan değiştirilen satırlar**, kodda gösterilir.

Bunları modül ve dosyaya göre önizlemeler, test çalıştırmaları, derlemeler ve kapsama bilgileri takip eder.

![Testlerin, kapsamanın ve derlemelerin bir özetini ve bir kararsız testi içeren, pull request artefaktı olarak Tuist çalıştırma raporu](/images/guides/integrations/gitforge/github/pull-request-artifact.png)

Pull request artefaktları genel önizleme aşamasındadır, bu nedenle raporu görmek isteyen herkes bunları kendi GitHub hesabı için etkinleştirir:

1. GitHub'da profil resminize tıklayın, ardından **Feature preview**.
2. Seçin **Pull Request Artifacts**, ve ardından **Enable**.

Pull request yorumu diğer herkes ve GitHub Enterprise Server için kullanılabilir olmaya devam eder. Kapatmak **Çalıştırma raporu yorumları** içinde **Proje Ayarları → Entegrasyonlar** her ikisini de kapatır.

## GitHub Actions iş özeti {#github-actions-job-summary}

Tuist CLI ve Gradle eklentisi, test ve derleme sonuçlarını [iş özetine](https://github.blog/news-insights/product-news/supercharging-github-actions-with-job-summaries/) GitHub Actions içinde yazar. Özet, Tuist üzerindeki tam rapora bağlantı verir; burada kararsız testler ve paket boyutu farkları gibi daha zengin içgörüler sunulur.

Gradle için, başarıyla yüklenen her derleme veya test raporu, `gradle/actions/setup-gradle` gibi araçlar tarafından yazılan diğer içerikleri koruyarak kendi özetini ekler. Bu, iş özeti desteğini içeren bir eklenti sürümü gerektirir; eski Gradle eklentisi sürümleri yalnızca GitHub Uygulamasının PR yorumu üzerinden raporlama yapar. İş özetleri için GitHub Uygulamasının bağlı olması gerekmez ve **Çalıştırma raporu yorumları** devre dışı bırakmak bunları etkilemez.

Bir GitHub Actions özet hedefi mevcut olduğunda, Gradle `uploadInBackground` etkin olsa bile çıkmadan önce yüklemeleri ve özetleri bekler. GitHub, iş akışı adımı tamamlandığında özeti yakalar.

![GitHub Actions iş özetinde Tuist çalıştırma raporunu gösteren bir görsel](/images/guides/integrations/gitforge/github/github-actions-job-summary.png)

Bu, özellikle [birleştirme kuyrukları](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue)ile kullanışlıdır. Birleştirme kuyruğu çalıştırması bir pull request'e bağlı olmadığından yorum yayınlanmaz, ancak iş özeti sonuçları yine de görüntüler.

> [!NOTE]
> **Gereksinimler**
>
> İş özetleri başarılı bir rapor yüklemesi gerektirir. Barındırılan Tuist sunucusunda, CI çalıştırmalarınızın <.localized_link href="/guides/server/authentication#continuous-integration">kimlik doğrulaması yapması</.localized_link> gerekir. Kendi kendine barındırılan örnekler, ağa güvenilen rapor yayınlama etkinleştirildiğinde kimlik bilgisi gerektirmeyen raporları da kabul edebilir.
