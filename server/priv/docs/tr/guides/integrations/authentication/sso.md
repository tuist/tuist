---
{
  "title": "Tek Oturum Açma",
  "titleTemplate": ":title | Kimlik Doğrulama | Entegrasyonlar | Kılavuzlar | Tuist",
  "description": "Tek oturum açmayı nasıl yapılandıracağınızı, oturum açma e-posta etki alanını nasıl doğrulayacağınızı ve kullanıcıların kuruluşunuza nasıl katılacağını seçmeyi öğrenin."
}
---
# Tek Oturum Açma {#single-sign-on}

Tuist, kuruluşunuz için ek hesap güvenliği sağlamak amacıyla bir oturum açma yöntemi olarak Tek Oturum Açmayı sunar.

Tek oturum açma, kuruluş ayarlarınızdaki **Kimlik Doğrulama** sekmesinden yapılandırılır. Google Workspace, Okta, Microsoft Entra ID ve özel [OAuth 2.0](https://oauth.net/2/) sağlayıcıları desteklenir.

Microsoft Entra ID, Tuist'un dizin tanımlayıcınızdan sizin için yapılandırdığı bir OpenID Connect sağlayıcısıdır. Bu kılavuzun oturum açma e-posta etki alanı doğrulama ve kayıt dahil olmak üzere özel sağlayıcılar için açıkladığı her şey bunun için de geçerlidir.

> [!NOTE]
> Tek oturum açma, üyelerin nasıl kimlik doğrulaması yapacağını ve kimliği doğrulanmış kullanıcıların otomatik olarak katılıp katılamayacağını kontrol eder. <.localized_link href="/guides/integrations/authentication/scim">Etki Alanları Arası Kimlik Yönetimi sağlama</.localized_link>, bir kimlik sağlayıcısının kuruluş üyelerini oluşturup oluşturamayacağını, güncelleyip güncelleyemeyeceğini ve sağlamasını kaldırıp kaldıramayacağını kontrol eder. Okta için çoğu kuruluş her ikisini de yapılandırır.

## Erişim nasıl çalışır {#how-access-works}

Sağlayıcı kimliği, oturum açma keşfi ve kuruluş kaydı birbirinden bağımsız kavramlardır:

- **Sağlayıcı issuer:** Kullanıcının kimliğini doğrulayan sağlayıcı kuruluşu veya yetkilendirme sunucusu. Tuist, bağlantılı bir kimliği ararken sağlayıcıyı, issuer'ı ve kararlı sağlayıcı kullanıcı tanımlayıcısını birleştirir. Okta için issuer, Okta etki alanı ile temsil edilir. Microsoft Entra ID için dizin (kiracı) tanımlayıcısından türetilir. Özel bir sağlayıcı için sağlayıcı URL'si ile temsil edilir.
- **Oturum açma e-posta etki alanı:** Tuist'un genel oturum açma sayfasından bir Okta veya özel sağlayıcıyı keşfetmek için kullandığı e-posta etki alanı. Doğrulandıktan sonra, yeni hesap bağlama ve otomatik kayıt için hangi e-posta adreslerine güvenilebileceğini de belirler.
- **Kayıt politikası:** Güvenilen etki alanından bir kullanıcının davete mi ihtiyacı olduğunu yoksa otomatik olarak mı katılabileceğini belirler.
- **Sağlama:** Oturum açma akışından bağımsız olarak kuruluş üyeliğini oluşturur ve yönetir.

Bir kuruluş, halihazırda kayıtlı olandan farklı bir sağlayıcı kaydettiğinde (daha önce kullandığı bir sağlayıcıyı yeniden etkinleştirdiğinde dahil), Tuist, e-posta adresi kuruluşun güvenilir oturum açma e-posta etki alanında değilse, o sağlayıcı altında bağlı olan kimlikleri kaldırır. Kimliği kaldırılan bir üye sağlayıcı üzerinden oturum açtığında, kuruluş hesabı SCIM ile yönetmiyorsa, Tuist üyeden hesabına oturum açmasını ve bağlantıyı onaylamasını ister. Yalnızca tek oturum açma ile giriş yapmış olan üyelerin önce şifrelerini sıfırlaması gerekir.

Sağlayıcı issuer'ı ve oturum açma e-posta etki alanı genellikle farklıdır. Örneğin, bir şirket çalışan e-postası için `example.com` kullanırken, sağlayıcı issuer'ı `https://login.vendor.example.net` olabilir. Yeni Okta ve özel sağlayıcı yapılandırmaları bu değerleri ayrı ayrı saklar.

### Oturum açma e-posta etki alanını doğrulama {#verify-a-login-email-domain}

Okta ve özel sağlayıcı yapılandırmaları, yeni bir Tuist hesabı oluşturmadan veya mevcut bir hesabı e-posta adresiyle bağlamadan önce doğrulanmış bir oturum açma e-posta etki alanı gerektirir. Etki alanı doğrulanmamışken üyeler yine de <.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">mevcut hesaplarını bağlayabilir</.localized_link>.

1. Çalışan e-posta etki alanını, örneğin `example.com`, **Oturum açma e-posta etki alanı**.
2. Tek oturum açma yapılandırmasını kaydedin.
3. Tuist tarafından gösterilen metin kaydını etki alanının [Etki Alanı Adı Sistemi](https://www.cloudflare.com/learning/dns/dns-records/dns-txt-record/) yapılandırmasına ekleyin.
4. Kimlik Doğrulama ayarlarına dönün ve **Etki alanını doğrula**.

Doğrulanmış bir oturum açma e-posta etki alanı yalnızca tek bir Tuist kuruluşuna ait olabilir. Etki alanını değiştirmek doğrulamasını temizler ve yeni metin kaydının yayınlanmasını gerektirir. Etki alanı doğrulanana kadar otomatik kayıt duraklatılmış kalır.

Tuist metin kaydını günlük olarak yeniden kontrol eder. Çözümlenmeyi durduran bir kayıt doğrulamayı hemen temizlemez: etki alanı bunu 14 gün boyunca saklar ve Kimlik Doğrulama ayarları **Doğrulama sona eriyor** kaydı yeniden yayımlamak için. Kaydı yayımlamak ve doğrulamak uyarıyı giderir. 14 gün sonra kaydı hâlâ eksik olan bir alan adı doğrulanmamış durumuna döner ve sağlayıcı keşfi, kimlik bağlama, otomatik kayıt ve SCIM e-posta değişiklikleri, alan adı yeniden doğrulanana kadar durur. Başka bir nedenle başarısız olan bir sorgulama süreyi sıfırlamaz ve doğrulama durumunu kendi kendine kaldırmaz. Günlük yeniden kontroller kullanıma sunulmadan önce doğrulanmış olan alan adları yeniden kontrol edilmez.

Google, doğrulanmış Workspace alan adını doğrulanmış kimliğin bir parçası olarak sağladığı için Google Workspace oturum açma ve kayıt işlemleri bu ayrı Tuist doğrulama adımını gerektirmez. Ayrıca <.localized_link href="/guides/integrations/authentication/scim">SCIM provisioning</.localized_link> kullanıyorsanız alan adını doğrulayın: kimlik sağlayıcınız üyelerin e-postalarını yalnızca doğrulanmış alan adınız dahilinde değiştirebilir.

### Kayıt politikası seçme {#choose-an-enrollment-policy}

Tuist iki kayıt politikasını destekler:

- **Yalnızca davet:** Bir kullanıcının organizasyon davetine ihtiyacı vardır. Okta ve özel sağlayıcılar için, sağlayıcının yepyeni bir Tuist hesabı oluşturabilmesi adına oturum açma e-posta alan adının hala doğrulanmış olması gerekir. Mevcut bir Tuist hesabı olan davet edilmiş bir kullanıcı önce daveti kabul eder, ardından <.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">Mevcut bir Tuist hesabını bağla</.localized_link> yönergelerini izleyerek sağlayıcı kimliğini bağlar..
- **Otomatik:** Kimliği doğrulanmış e-postası güvenilir alan adıyla eşleşen bir kullanıcı, davetiye olmadan bir hesap oluşturabilir veya bir hesabı bağlayarak organizasyona katılabilir. Google yapılandırmaları Workspace alan adını kullanır. Okta ve özel sağlayıcılar, doğrulanmış bir oturum açma e-posta alan adı gerektirir.

Google yapılandırmaları varsayılan olarak otomatik kaydı kullanır. Yeni Okta ve özel sağlayıcı yapılandırmaları varsayılan olarak yalnızca davetle kaydı kullanır.

Bir üyeyi kaldırmak, kuruluşun sağlayıcı kimliği ile Tuist hesabı arasındaki bağlantıyı keser ve hesabı korur. Otomatik kayıt etkinken, sağlayıcı üzerinden tekrar oturum açmak onları yeniden kaydeder; bu nedenle erişimlerini sonlandırmak için onları kimlik sağlayıcınızdan da kaldırın.

" **Tek oturum açmayı zorunlu kıl**  ayarı, kayıttan bağımsızdır. Organizasyonun korumalı tarayıcı sayfalarına erişim, mevcut sağlayıcı ve veren (veya doğrulanmış Google Workspace) üzerinden kimliği doğrulanmış bir oturum gerektirir. Geçmişte bağlanmış bir kimlik veya farklı bir organizasyonun sağlayıcısı üzerinden kimlik doğrulama yeterli değildir. Tuist'e normal oturum açma ve diğer hesaplara erişim kullanılabilir olmaya devam eder; zorunluluk organizasyon üyeliği vermez. Anonim genel panolar ve zaman sınırlı operatör destek izinleri kendi ayrı erişim kurallarını korur. Uygulama önizleme sayfaları zorunluluğu yalnızca organizasyon üyelerine uygular, bu nedenle organizasyon dışında paylaşılan önizleme bağlantıları, ziyaretçilerin zaten açabildiği önizlemeler için çalışmaya devam eder.

Zorunluluk, bir üyenin oturumunun organizasyona ulaştığı her yerde geçerlidir:

- **Pano**: organizasyonun sayfaları ve <.localized_link href="/guides/features/agentic-coding/mcp#webmcp">WebMCP</.localized_link> aracılığıyla tarayıcı ajanlarına sundukları araçlar, organizasyonun sağlayıcısıyla oturum açılmış bir oturum gerektirir.
- **Tuist CLI, Tuist uygulaması, MCP istemcileri ve API referansı**: bunlara oturum açmak, üye adına her organizasyonda işlem yapan bir kimlik bilgisi oluşturur, bu nedenle tek oturum açmayı zorunlu kılan organizasyon üzerinden oturum açılmış bir oturum gerektirir. Tuist, başka bir şekilde oturum açmış bir üyeyi önce sağlayıcıya yönlendirir ve e-posta ile şifre veya Apple ile oturum açmayı reddeder. Bu istemcilerden biri kimlik bilgisini her yenilediğinde Tuist tekrar kontrol eder. Organizasyonun tek oturum açmasıyla elde edilen bir kimlik bilgisi yenilenmeye devam eder ve daha önce organizasyonun sağlayıcısı üzerinden oturum açmış bir üye tarafından başka bir şekilde elde edilen bir kimlik bilgisi de aynı şekilde yenilenir. Organizasyon tek oturum açmayı zorunlu kılmadan önce bir üyenin şifreyle elde ettiği gibi başka bir kimlik bilgisi, zorunluluk altındaki ilk yenilemesinden itibaren dört hafta boyunca yenilenmeye devam eder; bundan sonra istemci üyeden tekrar oturum açmasını ister. Bu süre zarfında sağlayıcı üzerinden, panoda veya `tuist auth login` ile oturum açmak yenilenmeye devam etmesini sağlar.

Tek oturum açmayı zorunlu kılan birden fazla organizasyonun üyesi, tek bir oturum tek bir organizasyon üzerinden oturum açtığı için CLI'ye, uygulamaya veya MCP istemcilerine oturum açamaz.

### Kaydedilen üyelerin alacağı rolü seçin {#choose-the-enrollment-role}

Otomatik olarak katılan üyeler, altında yapılandırılan <.localized_link href="/guides/server/accounts-and-projects#roles">rolü</.localized_link> alır **Kayıtlı üyeler için rol**, bu, bir yönetici değiştirmediği sürece `user` olur. Bunu `viewer` olarak ayarlamak, dizindeki herkesin oturum açmasına olanak tanırken herkese değişiklik yapma yetkisi vermez.

Bu ayar `admin` olarak ayarlanamaz, bir rol olmadan <.localized_link href="/guides/integrations/authentication/scim">SCIM</.localized_link> üzerinden sağlanan üyelere ve oturum açan üyelere uygulanır ve bir yöneticinin manuel olarak ayarladığı bir rolün üzerine asla yazmaz.

### Mevcut bir Tuist hesabını bağla {#link-an-existing-account}

Bağlanmış bir sağlayıcı kimliği, hesabın ait olduğu diğer tüm organizasyonlar da dahil olmak üzere Tuist hesabının tamamına oturum açar. Okta ve özel sağlayıcılar için Tuist, mevcut bir hesabı yalnızca e-posta adresi doğrulanmış oturum açma e-posta alan adında olduğunda veya organizasyonun SCIM sağlaması hesabı oluşturduğunda otomatik olarak bağlar.

Hesabı uygun olmayan üyeler kimliği kendileri bağlar:

1. Hesabın olağan oturum açma yöntemiyle Tuist'e giriş yapın.
2. Kimlik sağlayıcısından, örneğin uygulama kutucuğundan Tuist'i açın veya tek oturum açmayı zorunlu kılıyorsa organizasyonun projelerinden birini açın.
3. Tuist'in gösterdiği organizasyonu ve kimlik sağlayıcı hesabını onaylayın, ardından **Hesabı bağla**.

Oturum kapalıyken tek oturum açma ile başlayan bir üyeden önce giriş yapması istenir ve Tuist ardından onay ekranına geri döner. Bağlama işlemi alan adı doğrulamasına bağlı değildir, bu nedenle üyeler alan adı doğrulanmadan önce tek oturum açmayı kullanabilir.

### Mevcut organizasyonlar {#existing-organizations}

Tüm Okta ve özel sağlayıcı organizasyonları doğrulanmış alan adı modelini kullanır. Geçici uyumluluk modu kaldırılmıştır.

Oturum açma e-posta alan adınız doğrulanmamışsa:

- Mevcut bağlı üyeler oturum açmaya devam edebilir ve mevcut SSO zorunluluğu organizasyon üyeleri için geçerli olmaya devam eder.
- Oturum açma sayfası sağlayıcınızı yalnızca mevcut organizasyon üyeliği üzerinden keşfeder.
- Otomatik kayıt duraklatılır ve sağlayıcı, bir davetiye ile bile olsa yeni Tuist hesapları oluşturamaz.
- Bağlı olmayan üyeler mevcut Tuist hesaplarına oturum açar ve yukarıda açıklandığı gibi bağlantıyı onaylar. Organizasyonun SCIM sağlaması tarafından oluşturulan hesaplar, ilk SSO oturum açmasında hala bağlanabilir.
- Yeni kayıtların, e-posta adresleri alan adınızı kullandığı için yalnızca sağlayıcınızı kullanması gerekmez.

Mevcut etkin kayıt ve zorunluluk ayarları kayıtlı kalır ve kapatılabilir. Yöneticiler alan adı doğrulanmamışken yapılandırmayı düzenleyebilir; her iki ayarı da etkinleştirmek doğrulama gerektirir. Doğrulama, bu ayar etkinleştirildiğinde eşleşen e-posta adresleri için otomatik kaydı devam ettirir. Google Workspace davranışı değişmez.

" **Oturum açma e-posta etki alanı** organizasyonunuzun üyelerinden zaten doldurulmuş olabilir. Değeri onaylayın, metin kaydını yayınlayın ve **Etki alanını doğrula**. Günlük yeniden kontroller için kaydı yayınlanmış tutun.

## Google Workspace {#google}

Google Workspace tek oturum açma, kullanıcıları bir Workspace etki alanına karşı doğrular. Yöneticiler, eşleşen kullanıcıların otomatik olarak katılmasına izin verebilir veya davet zorunlu kılabilir.

> [!NOTE]
> **Ön koşullar**
>
> Doğrulanmış bir etki alanına sahip bir Google Workspace kuruluşuna ihtiyacınız var. Ayrıca, kurulumunu yaptığınız etki alanına bağlı bir e-posta kullanarak Google ile kimlik doğrulamanız gerekir.

### Kurulum {#google-setup}

1. Kuruluşunuzun **Kimlik Doğrulama** ayarlar sekmesine gidin.
2. Tek oturum açmayı etkinleştirin.
3. Seçin **Google** sağlayıcı olarak.
4. Google Workspace etki alanınızı girin, örneğin `example.com`.
5. İsteğe bağlı olarak **Oturum açma e-posta etki alanı** ve <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">doğrulayın</.localized_link>; SCIM sağlamanın üyelerin e-postalarını değiştirebilmesi için bu gereklidir.
6. Seçin **Otomatik kayıt** veya yalnızca davetli kaydı. Otomatik kayıt, Google için varsayılan olarak etkindir.
7. İsteğe bağlı olarak **Tek oturum açmayı zorunlu kıl** oturum açma akışını test ettikten sonra.
8. Tıklayın **Değişiklikleri kaydet**.

## Okta {#okta}

Okta,  [OpenID Connect](https://openid.net/developers/how-connect-works/) kullanarak üyelerin kimliğini doğrular. Okta etki alanı sağlayıcı yayıncısını tanımlar; ayrı olarak doğrulanmış oturum açma e-posta etki alanı ise keşfi, yeni hesap bağlamayı ve kaydı kontrol eder.

Ayrıca Okta'nın üyeleri otomatik olarak oluşturmasını, güncellemesini veya erişimini iptal etmesini istiyorsanız, tek oturum açma çalışır hale geldikten sonra <.localized_link href="/guides/integrations/authentication/scim#okta">Okta Etki Alanları Arası Kimlik Yönetimi Sistemi sağlamasını</.localized_link> yapılandırın.

### Adım 1: Bir Okta uygulaması oluşturun {#okta-step-1}

1. Okta yönetici panonuzda şu adrese gidin: **Uygulamalar > Uygulamalar > Uygulama Entegrasyonu Oluştur**.
2. Seçin **OpenID Connect** ve **Web Uygulaması**.
3. Uygulama adını ayarlayın, örneğin `Tuist`. İsteğe bağlı olarak [Tuist logosunu](https://tuist.dev/images/tuist_dashboard.png).
4. Şunu ayarlayın: **Oturum açma yönlendirme URI'si** Kimlik Doğrulama ayarları sayfasında gösterilen değerle, örneğin `https://tuist.dev/users/auth/okta/callback` olarak.
5. şunun altında: **Atamalar**, istediğiniz erişim kontrolünü seçin ve kaydedin.
6. Kopyalayın **İstemci kimliği** ve **İstemci parolası** uygulamanın genel ayarlarından. Şunları not edin: **Okta alan adı**, örneğin `your-company.okta.com`.
7. İsteğe bağlı olarak, Okta panosundan oturum açmaya izin vermek için **Düzenle** Genel Ayarlar'da, **Oturum açmayı başlatan** olarak **Okta veya Uygulama**, seçin **Uygulama simgesini kullanıcılara göster**, ve **Oturum açma URI'sini başlat** Kimlik doğrulama ayarları sayfasında gösterilen değere.

### Adım 2: Tuist'i Yapılandır {#okta-step-2}

1. Kuruluşunuzun **Kimlik Doğrulama** ayarlar sekmesine gidin.
2. Tek oturum açmayı etkinleştirin.
3. Seçin **Okta** sağlayıcı olarak.
4. Şunları girin: **Okta alan adı**, **İstemci kimliği**, ve **İstemci parolası**.
5. Çalışan e-posta etki alanını şunun altına girin: **Oturum açma e-posta etki alanı**. Örneğin, `your-company.okta.com` Okta alan adı, `example.com` oturum açma e-posta alan adına sahip olabilir.
6. Tıklayın **Değişiklikleri kaydet**.
7. Tuist tarafından gösterilen metin kaydını oturum açma e-posta etki alanına ekleyin, ardından **Etki alanını doğrula**.
8. Kullanıcıların davete mi ihtiyacı olduğunu yoksa otomatik olarak mı kaydolabileceğini seçin, ardından yapılandırmayı tekrar kaydedin.
9. İsteğe bağlı olarak **Tek oturum açmayı zorunlu kıl** oturum açma akışını test ettikten sonra.

### Adım 3: Kullanıcıları Okta uygulamasına atayın {#okta-step-3}

Okta uygulaması üzerinden kimlik doğrulaması yapmasına izin verilecek kullanıcıları veya grupları atayın.

Atama, oturum açma akışına erişim sağlar, ancak kuruluş üyeliği yine de kayıt politikasına tabidir. Aynı kullanıcılar System for Cross-domain Identity Management üzerinden sağlanıyorsa, Tuist, kullanıcı ilk kez oturum açtığında Okta kimliğini SCIM'in oluşturduğu hesapla bağlar. SCIM eklenmeden önce hesabı var olan bir üye, e-posta adresi doğrulanmış oturum açma e-posta etki alanında olduğunda veya oturum açmış hesabından bağlantıyı onayladıktan sonra bağlanır.

## Microsoft Entra ID {#microsoft-entra-id}

Microsoft Entra ID, üyelerin kimliğini [OpenID Connect](https://openid.net/developers/how-connect-works/) üzerinden doğrular. Tuist, yetkilendirme, belirteç ve kullanıcı bilgisi uç noktalarını dizin (kiracı) tanımlayıcınızdan türetir, bu nedenle yalnızca bu değeri uygulama kimlik bilgileriyle birlikte girersiniz.

Ayrıca Entra ID'nin üyeleri otomatik olarak oluşturmasını, güncellemesini veya sağlamasını kaldırmasını istiyorsanız, tek oturum açma çalıştıktan sonra <.localized_link href="/guides/integrations/authentication/scim#microsoft-entra-id">Microsoft Entra ID System for Cross-domain Identity Management sağlama</.localized_link> yapılandırmasını yapın.

### Adım 1: Bir Entra uygulaması kaydedin {#entra-step-1}

1. şurada: [Microsoft Entra yönetim merkezi](https://entra.microsoft.com), şu yola gidin: **Kimlik > Uygulamalar > Uygulama kayıtları > Yeni kayıt**.
2. Uygulama adını `Tuist` gibi bir değerle ayarlayın.
3. şunun altında: **Yönlendirme URI'si**, , şunu seçin: **Web** platformunu ve Kimlik Doğrulama ayarları sayfasında gösterilen değeri girin, örneğin `https://tuist.dev/users/auth/oauth2/callback`.
4. Uygulamayı kaydedin, ardından şunu kopyalayın: **Dizin (kiracı) kimliği** ve **Uygulama (istemci) kimliği** genel bakış sayfasından.
5. Şuraya gidin: **Sertifikalar ve gizli anahtarlar > Yeni istemci gizli anahtarı**, , bir gizli anahtar oluşturun ve şunu kopyalayın: **Değer**. Microsoft bu değeri yalnızca bir kez gösterir ve her istemci gizli anahtarının bir son kullanma tarihi vardır, bu nedenle ne zaman döndürülmesi gerektiğini not edin.
6. Şuraya gidin: **API izinleri** ve temsilci Microsoft Graph izinleri `openid`, `profile` ve `email` verildiğini onaylayın.
7. İsteğe bağlı olarak, üyelerin Uygulamalarım portalından oturum açma akışını başlatmasına izin vermek için şunu ayarlayın: **Ana sayfa URL'si** şunun altında: **Markalama ve özellikler** Kimlik doğrulama ayarları sayfasında gösterilen değere.

### Adım 2: Tuist'i Yapılandır {#entra-step-2}

1. Kuruluşunuzun **Kimlik Doğrulama** ayarlar sekmesine gidin.
2. Tek oturum açmayı etkinleştirin.
3. Seçin **Microsoft Entra ID** sağlayıcı olarak.
4. Şunları girin: **Dizin (kiracı) kimliği**, **İstemci kimliği**, ve **İstemci parolası**.
5. Çalışan e-posta etki alanını şunun altına girin: **Oturum açma e-posta etki alanı**. Örneğin, kullanıcılarının `first.last@example.com` olarak oturum açtığı bir dizinin oturum açma e-posta etki alanı `example.com` olur..
6. Tıklayın **Değişiklikleri kaydet**.
7. Tuist tarafından gösterilen metin kaydını oturum açma e-posta etki alanına ekleyin, ardından **Etki alanını doğrula**.
8. Kullanıcıların davete mi ihtiyacı olduğunu yoksa otomatik olarak mı kaydolabileceğini seçin, ardından yapılandırmayı tekrar kaydedin.
9. İsteğe bağlı olarak **Tek oturum açmayı zorunlu kıl** oturum açma akışını test ettikten sonra.

### Adım 3: Kullanıcıları Entra uygulamasına ata {#entra-step-3}

Kimlik doğrulamasına izin verilmesi gereken kullanıcıları veya grupları atayın. Uygulama atama gerektirecek şekilde yapılandırıldıysa, yalnızca atanan kullanıcılar oturum açabilir.

Atama, oturum açma akışına erişim sağlar ancak kuruluş üyeliği yine de kayıt politikasına tabidir. Aynı kullanıcılar Etki Alanları Arası Kimlik Yönetimi Sistemi üzerinden sağlanıyorsa, Tuist kullanıcı ilk oturum açışında Entra kimliğini SCIM tarafından oluşturulan hesapla eşleştirir. SCIM eklemeden önce hesabı bulunan bir üye, e-posta adresi doğrulanmış oturum açma e-posta etki alanında yer alıyorsa veya oturum açmış hesabından bağlantıyı onayladığında eşleştirir.

### E-posta talebi gereksinimleri {#entra-email-claim}

Tuist, kimliği doğrulanmış kullanıcının profilini Microsoft Graph kullanıcı bilgileri uç noktasından okur; bu uç nokta yalnızca kullanıcının kullanımda bir e-posta adresi varsa bunu döndürür. `mail` özniteliği boş olan bir dizin kullanıcısı oturum açamaz, çünkü Tuist'in oturum açma e-posta etki alanıyla eşleştirecek bir adresi yoktur.

Tek oturum açmayı kullanıma almadan önce atadığınız üyelerin dizinde doldurulmuş bir e-posta adresine sahip olduğunu onaylayın. Posta kutusu olmayan şirket içi Active Directory'den senkronize edilen kullanıcılar, bu özniteliğin eksik olduğu en yaygın durumdur.

### Koşullu Erişim ve çok faktörlü kimlik doğrulama {#entra-conditional-access}

Koşullu Erişim politikaları, çok faktörlü kimlik doğrulama ve oturum açma riski politikaları, yetkilendirme isteği sırasında değerlendirildikleri için Tuist uygulamasına diğer Entra uygulamalarına uygulandıkları şekilde uygulanır. Ek bir Tuist yapılandırması gerekmez.

## Özel OAuth 2.0 sağlayıcısı {#custom-oauth-2-provider}

Özel bir OAuth 2.0 sağlayıcısı, kuruluşun Google Workspace veya Okta dışında bir kimlik hizmeti kullanmasına olanak tanır. Sağlayıcının kullanıcı bilgileri uç noktası kararlı bir kullanıcı tanımlayıcısı ve bir e-posta adresi döndürmelidir.

1. Sağlayıcıda bir OAuth 2.0 web uygulaması oluşturun.
2. Şunu ayarlayın: **Oturum açma yönlendirme URI'si** ve isteğe bağlı **Oturum açma URI'sini başlat** Tuist'in Kimlik Doğrulama ayarlarında gösterilen değerlere.
3. Tuist'te tek oturum açmayı etkinleştirin ve seçin **OAuth2**.
4. Sağlayıcı URL'sini, yetkilendirme uç noktasını, belirteç uç noktasını, kullanıcı bilgileri uç noktasını, istemci tanımlayıcısını ve istemci gizli anahtarını girin.
5. Girin ve kaydedin **Oturum açma e-posta etki alanı**. Bu, çalışan e-posta etki alanıdır, sağlayıcı URL'si değildir.
6. Tuist tarafından gösterilen metin kaydını oturum açma e-posta etki alanına ekleyin, ardından **Etki alanını doğrula**.
7. Yalnızca davetli veya otomatik kayıt seçeneğini belirleyin ve yapılandırmayı kaydedin.
8. İsteğe bağlı olarak etkinleştirmeden önce oturum açmayı test edin **Tek oturum açmayı zorunlu kıl**.

Sağlayıcı URL'si, kimlikleri sağlayan sağlayıcıya göre sınırlandırır. Doğrulanmış oturum açma e-posta etki alanı, kullanıcıları bağlarken veya kaydederken Tuist'in hangi e-posta adreslerine güvenebileceğini belirler.

## Komut satırı yapılandırması {#command-line-configuration}

Komut satırı arayüzü Google Workspace veya Okta'yı yapılandırabilir ve bir kayıt politikası seçebilir. Örneğin:

```bash
tuist organization update sso example \
  --provider okta \
  --organization-id your-company.okta.com \
  --enrollment-policy invitation-only
```

Microsoft Entra ID ve özel sağlayıcılar, komut satırı yerine kuruluşun Kimlik Doğrulama ayarlarından yapılandırılır.

`--organization-id` değeri sağlayıcı kuruluşu tanımlar. Bu, oturum açma e-posta etki alanı değildir. Yeni Okta kullanıcılarını kaydetmeden önce oturum açma e-posta etki alanını kuruluşun Kimlik Doğrulama ayarlarından ekleyin ve doğrulayın.

## Sorun giderme {#troubleshooting}

### Mevcut üyeler oturum açabilir, ancak yeni kullanıcılar açamaz {#existing-members-can-sign-in-but-new-users-cannot}

Okta ve özel sağlayıcı yapılandırmaları için oturum açma e-posta etki alanının doğrulandığını onaylayın. Ardından kullanıcıyı davet edin veya otomatik kaydı etkinleştirin.

### Tek oturum açma önce oturum açmanızı istiyor {#single-sign-on-asks-you-to-log-in-first}

Tuist hesabınızın e-posta adresi kuruluşun doğrulanmış oturum açma e-posta etki alanında değil veya etki alanı henüz doğrulanmamış, bu nedenle Tuist sağlayıcı kimliğini otomatik olarak bağlamaz. Her zamanki oturum açma yönteminizle oturum açın ve <.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">Mevcut bir Tuist hesabını bağlama</.localized_link> bölümünde açıklandığı gibi bağlantıyı onaylayın..
### Tuist bir e-posta adresi için kuruluş bulamıyor {#tuist-cannot-find-an-organization-for-an-email-address}

Kullanıcının beklenen çalışan e-posta adresini girdiğini ve etki alanının doğrulanmış oturum açma e-posta etki alanıyla tam olarak eşleştiğini onaylayın. Mevcut üyeler ayrıca mevcut kuruluş üyelikleri aracılığıyla da bulunabilir.

### Etki alanı doğrulaması beklemede {#domain-verification-remains-pending}

Metin kaydı adının ve değerinin Tuist'te gösterilen değerlerle tam olarak eşleştiğini onaylayın. Etki Alanı Adı Sistemi değişikliklerinin yayılması zaman alabilir, bu nedenle kayıt herkese açık hale geldikten sonra doğrulamayı yeniden deneyin.

### Sağlayıcı değiştirildikten sonra oturum açma durdu {#sign-in-stopped-after-changing-the-provider}

Zorunluluğu etkinleştirmeden önce yeni sağlayıcı yapılandırmasını onaylayın, oturum açma e-posta etki alanını doğrulayın ve oturum açma akışını test edin.

Daha önce kapattığınız bir sağlayıcı da dahil olmak üzere, etkin olmayan bir Okta veya özel sağlayıcıyı kaydettiğinizde, bu sağlayıcı e-posta adresi doğrulanmış oturum açma e-posta alan adınızda yer almayan üyelerle olan bağlantısını keser. Tuist'in onları otomatik olarak bağlayabilmesi için, tekrar oturum açmadan önce alan adını doğrulayın.
