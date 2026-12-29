---
{
  "title": "Kimlik Doğrulama",
  "titleTemplate": ":title | Sunucu | Kılavuzlar | Tuist",
  "description": "CLI'dan Tuist sunucusuyla kimlik doğrulama yapmayı öğrenin."
}
---
# Kimlik Doğrulama {#authentication}

Sunucuyla etkileşim kurmak için CLI'ın istekleri şu yöntemle doğrulaması gerekir [bearer kimlik doğrulama](https://swagger.io/docs/specification/authentication/bearer-authentication/). CLI; bir kullanıcı, bir hesap veya bir OIDC belirteci ile kimlik doğrulamayı destekler.

## Kullanıcı olarak {#as-a-user}

CLI'ı makinenizde yerel olarak kullanırken bir kullanıcı olarak kimlik doğrulamanızı öneririz. Bir kullanıcı olarak kimlik doğrulamak için şu komutu çalıştırmanız gerekir:

```bash
tuist auth login
```

Komut sizi web tabanlı bir kimlik doğrulama akışından geçirecektir. Kimlik doğrulamanızın ardından CLI, `~/.config/tuist/credentials` altına uzun ömürlü bir yenileme belirteci ve kısa ömürlü bir erişim belirteci depolayacaktır. Dizindeki her dosya, kimlik doğrulaması yaptığınız etki alanını temsil eder ve bu varsayılan olarak `tuist.dev.json` olmalıdır. Bu dizinde depolanan bilgiler hassastır, bu nedenle **güvende tuttuğunuzdan emin olun**.

CLI, sunucuya istek yaparken kimlik bilgilerini otomatik olarak arayacaktır. Erişim belirtecinin süresi dolmuşsa, CLI yeni bir erişim belirteci almak için yenileme belirtecini kullanacaktır.

> [!NOTE]
> Kuruluşunuz tek oturum açma kullanıyorsa, tarayıcıda kurumsal oturum açma seçeneğini belirleyin ve iş e-posta adresinizi girin. Tuist, sağlayıcıyı mevcut kuruluş üyeliğinizden veya <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">doğrulanmış bir oturum açma e-posta etki alanından</.localized_link> bulabilir..

## OIDC belirteçleri {#oidc-tokens}

OpenID Connect (OIDC) destekleyen CI ortamları için Tuist, uzun ömürlü gizli anahtarları yönetmenizi gerektirmeden otomatik olarak kimlik doğrulaması yapabilir. Desteklenen bir CI ortamında çalışırken, CLI OIDC belirteç sağlayıcısını otomatik olarak algılar ve CI tarafından sağlanan belirteci bir Tuist erişim belirteciyle değiştirir.

### Desteklenen sağlayıcılar {#supported-ci-providers}

Tuist bu CI sağlayıcılarını tanır ve depo bağlantınız aracılığıyla belirteçlerini projelere eşler:

- GitHub Actions
- CircleCI

[Amp](#amp-orbs) orb'lar, Tuist hesabınıza bağladığınız Amp çalışma alanları aracılığıyla kimlik doğrulaması yapar, [Claude Code oturumları](#claude-code-sessions) Tuist Sandbox'larında çalıştırmak üzere bağladığınız Claude Code ortamları aracılığıyla ve [Devin oturumları](#devin-sessions) onları Tuist Sandbox'larında çalıştıran Devin entegrasyonu aracılığıyla.

OpenID Connect belirteçleri veren diğer tüm kimlik sağlayıcıları, bir [iş yükü kimlik güven politikası](#workload-identity-trust-policies) üzerinden kimlik doğrulaması yapabilir. Bu politikayı hesabınızdaki mevcut ve gelecekteki tüm projeler için bir kez yapılandırırsınız, örneğin [Bitrise](#bitrise) veya [Fly.io Machines](#flyio-machines).

### OIDC kimlik doğrulamasını ayarlama {#setting-up-oidc-authentication}

GitHub Actions ve CircleCI için:

1. **Deponuzu Tuist'e bağlayın**: GitHub deponuzu Tuist projenize bağlamak için <.localized_link href="/guides/integrations/gitforge/github">GitHub entegrasyon kılavuzunu</.localized_link> izleyin.

2. **Kimlik belirtecini verin**: GitHub Actions'ta işe `permissions: id-token: write` iznini verin; CircleCI'da proje için OIDC'yi etkinleştirin. Tuist 4.218.0'dan itibaren, CLI oturum açmamışsa ve `TUIST_TOKEN` ayarlanmamışsa, CI ortamını algılar ve ilk isteğinde kimlik belirtecini değiştirir, böylece oturum açma adımına gerek kalmaz. Daha eski sürümler için önce `tuist auth login` komutunu çalıştırmanız gerekir; ayrıca açıkça oturum açmak ve değiştirme işlemi reddedildiğinde erken hata almak için bunu çalıştırmaya devam edebilirsiniz.

Sağlayıcıya özgü yapılandırma örnekleri için <.localized_link href="/guides/integrations/continuous-integration">Sürekli Entegrasyon kılavuzuna</.localized_link> bakın.

### Amp orbları {#amp-orbs}

[Amp](https://ampcode.com) orbları, Amp çalışma alanlarını tanımlayan OIDC belirteçleri oluşturabilir. Bir çalışma alanını Tuist hesabınıza bir kez bağladığınızda, Tuist CLI'ı ve o çalışma alanındaki herhangi bir orbdaki `tuist_ex` Mix görevleri, depolanmış bir belirteç veya oturum açma adımı olmadan kendi kendilerine oturum açar:

1. Kimlikleri bulun: bir orbdan çalışan çalışma alanı iş parçacığında `echo $AMP_WORKSPACE_ID $AMP_PROJECT_ID` komutunu çalıştırın.
2. Tuist hesabınızda **Ayarlar → Entegrasyonlar**, seçin **Çalışma alanını bağla** Amp kartında, çalışma alanı kimliğini yapıştırın. Yalnızca tek bir Amp projesinin orb'larını kabul etmek için proje kimliğini de yapıştırın. Hesap yöneticisi veya sahibi olmanız gerekir.
3. Çalışma alanının orb'larında Tuist kullanın. Oturum açılmadığında, CLI veya Mix görevi orb'u algılar, `amp orb id-token --audience https://tuist.dev` ile bir belirteç oluşturur ve bunu bir Tuist oturumuyla değiştirir. `tuist auth login` ve `mix tuist.login` aynı değiştirmeyi açıkça yapar.

Güven yapılandırmalarında olduğu gibi [Amp OIDC kılavuzunda](https://ampcode.com/manual/orbs/oidc), Tuist her belirteçte Amp imzasını doğrular ve yalnızca audience değeri `https://tuist.dev` olduğunda, `token_use` değeri `exchanged` olduğunda, `workspace_id` değeri bağlı bir çalışma alanıyla eşleştiğinde ve bir projeyle sınırlı bağlantılarda `project_id` değeri o projeyle eşleştiğinde kabul eder. `sub` değeri, bu taleplerde olduğu gibi aynı çalışma alanını ve proje bağlantısı için aynı projeyi belirtmelidir: `workspace:<workspace-id>:project:<project-id>:…`; bu değer varsayılan olarak `amp orb id-token` tarafından oluşturulur.

Bir bağlantının kabul ettiği her orb, hesap tarafından sahip olunan tüm mevcut ve gelecekteki projelere, önbellek yüklemeleri de dahil olmak üzere CI erişimi kazanır. Ayrıca <.localized_link href="/guides/features/sandboxes">sandbox'lar</.localized_link> oluşturabilmesi ve hesap üyesiymiş gibi bunlarda komutlar çalıştırabilmesi, örneğin bir Linux orb'undan bir macOS sandbox'ında derleme yapabilmesi için `account:sandboxes:write` kapsamını alır. Hesabın projelerinin <.localized_link href="/guides/features/remote-builds">uzaktan derlemelerini</.localized_link> `tuist xcodebuild --remote` veya `tuist gradle --remote` ile başlatabilmesi, bunları takip edip iptal edebilmesi için `account:remote_builds:write` kapsamını da alır; ancak runner profillerini, gizli anahtarlarını veya birimlerini değiştiremez. Yalnızca üyelerine bu erişimi güvenle verebileceğiniz çalışma alanlarını bağlayın. Kimliği dikkatlice kontrol edin: Tuist, bağlandığınız çalışma alanına ait olduğunuzu doğrulayamaz. Bir çalışma alanı birden fazla Tuist hesabına bağlıysa, orb'ların oturum açılacak hesabı belirtmek için `TUIST_OIDC_ACCOUNT` değişkenini ayarlaması gerekir; bunu Amp projesinin ortamında ayarlamak da oturum açmayı hesabınıza sabitler. Bir çalışma alanı dışındaki iş parçacıklarının çalışma alanı kimliği yoktur ve bir bağlantı kullanamazlar. Yeni oturum açmaları durdurmak için bir çalışma alanının Amp kartıyla bağlantısını kesin; halihazırda verilmiş olan oturumlar, bir saat sonra süresi dolana kadar geçerli kalır. Oturumların yenileme belirtecine ihtiyacı yoktur: birinin süresi dolmak üzereyken, orb içindeki CLI yeni bir Amp belirteci oluşturur ve bunu tekrar değiştirir, böylece uzun süre çalışan orb'lar çalışma alanı bağlıyken oturum açmış kalır.

Bir çalışma alanını bağlamadan önce oluşturduğunuz Amp yayıncısı için güven politikaları, `TUIST_OIDC_ACCOUNT` ayarladığınızda çalışmaya devam eder.

### Claude Code oturumları {#claude-code-sessions}

Kendi barındırdığınız ortamdaki her Claude Code bulut oturumu, Anthropic tarafından imzalanan bir kimlik belirteci taşır (`CLAUDE_CODE_SESSION_ACCESS_TOKEN`). <.localized_link href="/guides/features/sandboxes/claude#claude-code">Tuist Sandbox'larında çalıştırmak üzere bağladığınız</.localized_link> ortamlarda, Tuist bunu oturuma `TUIST_OIDC_TOKEN` olarak iletir, böylece Tuist CLI ve `tuist_ex` Mix görevleri kendi kendilerine oturum açar.

Tuist, Anthropic'ın imzasını doğrular ve belirteci yalnızca bir oturum belirteciyse (`ccr:role` değeri `session_worker`) ve hedef kitlesinde adı geçen ortamı bir Tuist hesabına bağlı ve etkinleştirilmişse kabul eder. Bağlı bir ortamın her oturumu, hesap tarafından sahip olunan tüm mevcut ve gelecekteki projelere, önbellek yüklemeleri de dahil olmak üzere CI erişimi kazanır ve hesap üyesiymiş gibi hesabın sandbox'larını oluşturup kullanabilir ve uzaktan derlemelerini başlatabilir. Dolayısıyla, Claude kuruluşunuzun ortamı kullanmasına izin verdiği herkes önbelleğinize yayın yapabilir, derleme yapmak için bir Mac gibi sandbox'lar başlatabilir ve uzaktan derlemeler başlatabilir. Bir oturumun Tuist oturumları, bir saat sonra veya kimlik belirteciyle birlikte, hangisi önce gerçekleşirse sona erer; belirteç, oturumun başladığı belirteçtir ve varsayılan olarak dört saat sürer, bu nedenle daha uzun bir oturum, bir sonraki mesajı yeni bir runner'da devam ettirene kadar Tuist erişimini kaybeder. Yeni oturum açmaları durdurmak için ortamın bağlantısını kesin veya devre dışı bırakın.

### Devin oturumları {#devin-sessions}

Her Devin oturumu, Devin tarafından imzalanan bir kimlik belirtecine sahiptir. Tuist'in <.localized_link href="/guides/features/sandboxes/devin">Devin entegrasyonunuzun</.localized_link> `tuist-linux` ve `tuist-macos` karakollarında çalıştırdığı oturumlarda, Tuist CLI ve Gradle eklentisi oturumun belirtecini bulur, onu Devin ile Tuist'e hitaben bir belirteçle değiştirir ve depolanmış bir belirteç veya oturum açma adımı olmadan kendi kendilerine oturum açar.

Tuist, Devin'in imzasını doğrular ve belirteci yalnızca hedef kitlesi `tuist` olduğunda, Devin kuruluşu bir Tuist hesabına bağlı olan kuruluş olduğunda ve Tuist oturumu için bir sandbox çalıştırdığında kabul eder. Oturum, hesap tarafından sahip olunan tüm mevcut ve gelecekteki projelere, önbellek yüklemeleri de dahil olmak üzere CI erişimi kazanır; ancak Devin kuruluşunuzun oturum başlatmasına izin verdiği herkes buna erişebildiği için sandbox'lara veya uzaktan derlemelere erişimi yoktur. Yeni oturum açmaları durdurmak için Devin bağlantısını kesin; halihazırda verilmiş olan oturumlar, bir saat sonra süresi dolana kadar geçerli kalır.

### İş yükü kimliği güven politikaları {#workload-identity-trust-policies}

Bir güven politikası, dağıtım platformu, Kubernetes kümesi veya kendi yönettiğiniz bir CI sistemi gibi başka bir kimlik sağlayıcısından gelen iş yüklerinin, uzun ömürlü bir Tuist gizli anahtarı olmadan bir projeye erişmesine olanak tanır. Sağlayıcı şunları sağlamalıdır:

- Herkese açık bir adres üzerinden HTTPS ile erişilebilir olmalıdır. Tuist, yönlendirmeleri takip etmez ve kendi barındırdığınız Tuist sunucuları dahil olmak üzere özel veya dahili ağ adreslerine bağlanmaz.
- `RS256` veya `ES256` gibi asimetrik bir anahtarla imzalanmış JWT'ler yayınlamalıdır. İmzasız belirteçler ve paylaşılan bir gizli anahtarla imzalanmış belirteçler (`HS256` ve benzerleri) reddedilir.
- İmzalama anahtarlarını sabit bir HTTPS URL'sinde JSON Web Anahtar Kümesi (JWKS) olarak yayınlamalıdır. Yanıt en fazla 64 KiB olmalı ve en fazla 20 anahtar içermelidir.
- Her belirtece bir son kullanma süresi (`exp`) dahil etmelidir.

GitHub Actions ve CircleCI sağlayıcıları, yukarıdaki depo tabanlı akış için ayrılmıştır ve bir güven politikasında kullanılamaz.

> [!NOTE]
> Kendi barındırdığınız bir kurulum için, iş yükü kimliklerini yapılandırmadan veya işleri bunlara taşımadan önce veritabanı geçişlerini uygulayın ve hizmet veren her Tuist sunucu kopyasını yükseltin. Ardından CLI veya Elixir entegrasyonunu `TUIST_OIDC_TOKEN` ve `TUIST_OIDC_ACCOUNT` destekleyen bir sürüme yükseltin. Mevcut GitHub Actions ve CircleCI işleri, depo tabanlı yetkilendirmeyi kullanmaya devam eder ve bir hesap tanıtıcısı gerektirmez. Üretim işlerini geçirmeden önce, hedef iş yüküyle kısa ömürlü bir belirteç değişimini ve bir önbellek işlemini doğrulayın. Yeni değişimleri durdurmak için politikayı kaldırın; halihazırda verilmiş Tuist erişim belirteçlerinin süresinin dolması için bir saate kadar süre tanıyın. Bir politikayı silmek, bu belirteçleri hemen iptal etmez.

#### Politika oluştur {#create-a-trust-policy}

Tuist panosunda, hesabınızın **Ayarlar** > **Kimlik Doğrulama** ve **İş yükü kimlikleri** bölümünü bulun. Hesap yöneticisi (veya kişisel bir hesabın sahibi) olmalısınız. Her hesap en fazla 20 politikaya sahip olabilir. Hesap genelinde CI erişimi için bir kimliği bir kez yapılandırın; proje seçimi gerekmez.

Yanındaki anahtarı kullanarak **İş yükü kimlikleri** politika formunu açın. Hesapta kayıtlı kimlikler olduğunda anahtar açık konumda başlar ve kaydettikten sonra açık kalır. Kimliği olmayan hesaplar için kapalı başlar. Bölüm, **SCIM sağlama** kuruluşları için aşağıda görünür. Formu gizlemek taslağınızı korur ve iş yükü kimlik doğrulamasını devre dışı bırakmaz: kayıtlı kimlik kartları ve kurulum belgesi bağlantısı görünür kalır. Her kart, kimliğin adını, yayıncı ve JWKS URL'lerini, audience değerini, tam JSON taleplerini, hesap genelindeki kapsamı ve oluşturulma zamanını gösterir. Bir kimliği kartındaki işlemi kullanarak kaldırın.

Seçin **Özel sağlayıcı** aşağıdaki alanları girmek için veya **Fly.io Machines** kuruluşunuzun slug'ı ile sayısal kuruluş ve uygulama kimliklerinden bunları oluşturmak için. Fly şablonu, oluşturulan issuer, JWKS URL ve claims değerlerini şu başlık altında düzenlenebilir tutar: **Gelişmiş yapılandırma**. Şablonları veya yardımcı değerleri değiştirmek, manuel olarak düzenlediğiniz alanları korur. Eğer issuer, JWKS URL veya claims değerleriniz şablonu geçersiz kılarsa, Tuist **Gelişmiş yapılandırma** bölümünü genişletir ve kaydedilecek politikayı gözden geçirebilmeniz için bir uyarı gösterir. Fly yardımcıları olmadan devam etmek için **Özel sağlayıcı** seçeneğine geri dönün. Şablonlar yalnızca yapılandırmayı doldurur ve Tuist'in tokenleri doğrulama şeklini değiştirmez.

| Alan | Açıklama |
| --- | --- |
| Ad | Politikayı tanımlamak için bir etiket; hesap içinde benzersiz olmalıdır. |
| Issuer URL | Token'ın `iss` claim'i. Sondaki eğik çizgi de dahil olmak üzere tam olarak eşleşmelidir. |
| JWKS URL | Sağlayıcının imzalama anahtarlarının HTTPS URL'si. Tuist bu URL'yi doğrudan kullanır ve sağlayıcının OpenID Connect keşif belgesini okumaz, bu nedenle `jwks_uri` değerini sağlayıcının belgelerinden veya `<issuer>/.well-known/openid-configuration` adresinden kopyalayın.. |
| Audience | Token'ın verilmesi gereken audience, varsayılan olarak `tuist`'tir. Token'ın `aud` değeri buna eşit olmalı veya `aud` bir liste ise bunu içermelidir. Yalnızca Tuist'in kabul ettiği bir değer kullanın, böylece diğer hizmetler için basılan token'lar burada yeniden oynatılamaz. |
| Claims | Token'ın içermesi gereken 1 ila 10 claim içeren bir JSON nesnesi, örneğin `{"sub": "system:serviceaccount:ci:builder"}`. JSON girdisi 8 KiB ile sınırlıdır. Değerler string, işaretli 64 bit tamsayı veya boolean olmalıdır ve türleri de dahil olmak üzere tam olarak eşleşmelidir: `"123"`, `123` ile eşleşmez. İç içe geçmiş nesnelere, listelere ve `iss`, `aud`, `exp`, `nbf`, , `iat` ve `jti` gibi zaman veya token claim'lerine izin verilmez. |

Her politika, CI erişimini **hesap tarafından sahip olunan tüm mevcut ve gelecekteki projelere**, tek tek projeleri seçmeden verir. İlk projeyi oluşturmadan önce bir kimlik yapılandırabilirsiniz. Bu, hesap yönetimi veya başka bir hesaba erişim izni vermez.

Eşleşen claim'lere sahip bir token alabilen her iş yükü bu projelerin tümüne erişebilir, bu nedenle sağlayıcının garanti ettiği ve kimsenin yeniden kullanamayacağı claim'ler seçin. Yeniden adlandırılabilen veya silindikten sonra tekrar kaydedilebilen isimler yerine kararlı sayısal kimlikleri tercih edin.

> [!WARNING]
> Paylaşılan bir kimlik sağlayıcısında, politikayı kuruluşunuza veya kiracınıza **ve** hedeflenen uygulama, proje veya hizmet hesabına bağlayın. `main` gibi bir dal adı, `production` gibi bir ortam veya yalnızca genel bir rol bir kimlik sınırı değildir: başka bir kiracı aynı değerlere sahip bir token alabilir. Örneğin, bir GitLab.com politikası yalnızca `ref`'i değil, hedeflenen projenin kararlı `project_id` değerini de içermelidir. Eşleşen bir token, önbellek yazmaları da dahil olmak üzere hesap genelinde CI erişimi sağlar, bu nedenle ilgisiz iş yüklerine güvenen bir politika önbellek zehirlemesine izin verebilir.

Tuist, issuer, audience, son kullanma tarihi, not-before zamanı (60 saniyeye kadar saat sapması ile) ve her claim'i kontrol ettikten sonra, yalnızca kendi JWKS URL'sinde token'ı imzalayan anahtarı bulunduran politikalar için erişim verir. Verilen bir saatlik CI token'ı hesap genelindedir, proje kimliklerinin bir anlık görüntüsü değildir: verildikten sonra hesapta oluşturulan veya hesaba aktarılan projeleri de içerir. Proje yetkilendirmesi yine de mevcut hesap sahipliği gerektirir, bu nedenle bir projenin dışarı aktarılması, o hesabın token'ı altındaki erişimini kaldırır.

#### Bir iş yükünü doğrulayın {#authenticate-a-workload}

1. Politikanın audience değeriyle sağlayıcınızdan bir kimlik token'ı isteyin.
2. `TUIST_OIDC_TOKEN` değerini bu token'a ve `TUIST_OIDC_ACCOUNT` değerini projeye sahip olan Tuist hesabının tanıtıcısına ayarlayın. Hesap, her güven politikası değişimi için gereklidir. Yalnızca nereye bakılacağını seçer ve tek başına hiçbir şey vermez.
3. Tuist'i çalıştırın. `TUIST_TOKEN` veya geçerli kayıtlı kimlik bilgileri mevcut olmadığında, CLI ve Elixir entegrasyonu token'ı otomatik olarak değiştirir. `tuist auth login` ve `mix tuist.login` aynı değişimi açıkça gerçekleştirir.

Elde edilen Tuist erişim token'ı yalnızca `ci` kapsam grubuna sahiptir ve seçilen hesaba ait tüm mevcut ve gelecekteki projeleri kapsar. Hesaptaki 20'den fazla politika aynı token'la eşleşirse veya ikiden fazla farklı JWKS URL'si kullanılırsa değişimler başarısız olur.

Tuist bu oturumları yenilemez. Erişim token'ları bir saat sonra sona erer ve yenileme token'ı yoktur. Sağlayıcı kimlik token'ları genellikle yalnızca birkaç dakika geçerlidir, bu nedenle eski bir `TUIST_OIDC_TOKEN`'ı saklamak bir yenileme stratejisi değildir: bir saatten uzun süren işler için, Tuist oturumu sona ermeden önce yeni bir kimlik token'ı isteyin ve tekrar oturum açın. Bir politikayı kaldırmak yeni değişimleri durdurur, ancak halihazırda verilmiş olan erişim token'ları süresi dolana kadar geçerli kalır.

Tuist, başarılı bir getirme işleminden sonra bir sağlayıcının imzalama anahtarlarını özel, boyutla sınırlı bir önbellekte 15 dakikaya kadar önbelleğe alır. Girdiler daha önce tahliye edilebilir ve tekrar getirilebilir. Başarısız getirmeler önbelleğe alınmaz. Sağlayıcınız anahtarları döndürüyorsa, token'ları imzalamadan en az 15 dakika önce yeni anahtarı JWKS'sinde yayınlamalıdır, çünkü önbelleğe alınan kümede bulunmayan bir anahtarla imzalanan token'lar önbelleğin süresi dolana kadar reddedilir. Anahtar kimliği (`kid`) olmayan token'lar yalnızca JWKS tek bir uygun imzalama anahtarı içerdiğinde kabul edilir. JWKS'de bir anahtar kimliği bulunduğunda, bu en fazla 256 baytlık bir string olmalıdır.

> [!NOTE]
> `TUIST_OIDC_TOKEN` genel bir jeton girdisidir, sunucu güvenini atlatmanın bir yolu değildir. CI sağlayıcı algılamasına göre önceliklidir ve sunucu yalnızca yerleşik sağlayıcıları ve eşleşen bir güven ilkesine sahip kimlikleri kabul eder. Tuist kimlik bilgisi bekleyen `TUIST_TOKEN` içine bir kimlik jetonu koymayın.

Değişim başarısız olursa, veren (issuer), hedef kitle (audience) ve ilkedeki her claim'in jetonla tam olarak eşleştiğini, JWKS URL'sinin jetonu imzalayan anahtarı sağladığını, ilkenin kaldırılmadığını ve `TUIST_OIDC_ACCOUNT`'un projenin sahibi olan hesabı belirttiğini kontrol edin. Hangi kimliklerin güvenildiğini açığa çıkarmamak için Tuist bu durumların tümünde aynı hatayı döndürür.

### Yapay zeka ajan platformları {#ai-agent-platforms}

Bu **Yapay zeka ajan platformu (Workload Authorization Grant)** şablon, farklı bir politika türü oluşturur. Claude Managed Agents gibi bir ajan platformuna güvenir; bu platformun ajanları, CI erişimi için değil, MCP sunucusu aracılığıyla hesaba salt okunur erişim sağlamak için İş Yükü Yetkilendirme İzinlerini takas eder. Bir issuer URL'si ve platformun imzaladığı `tenant` gibi en az bir claim alır: Tuist, issuer anahtarlarını keşfeder ve bu örneğe hitaben düzenlenen, `aud_tenant` alanı hesabı belirten izinleri şart koşar. Bkz. [Yapay zeka ajan platformlarındaki ajanlar](/en/docs/guides/features/agentic-coding/mcp#workload-authorization-grants).

### Bitrise {#bitrise}

Bitrise derlemeleri bir güven politikası aracılığıyla kimlik doğrular. Bir Bitrise kimlik belirtecinin adlandırdığı depo, Bitrise uygulamasının ayarlarından gelir ve herhangi bir uygulama yöneticisi bunu herhangi bir depoya ayarlayabilir, bu nedenle Tuist, Bitrise için depoya göre erişim izni vermez. Bunun yerine, kendi Bitrise çalışma alanınıza veya uygulamanıza güvenin:

1. Bitrise'ta çalışma alanı slug'ınızı şu menü altında bulun: **Çalışma alanı ayarları**, veya uygulama slug'ınızı projenin URL'sinde bulun.
2. Sağlayıcı `https://token.builds.bitrise.io`, JWKS URL'si `https://token.builds.bitrise.io/.well-known/jwks`, hedef kitle `tuist` ve çalışma alanınızı veya uygulamanızı adlandıran taleplerle bir güven politikası oluşturun; örneğin `{"workspace_slug": "<workspace-slug>"}`, `{"app_slug": "<app-slug>"}` veya `{"sub": "app:<app-slug>:workflow:<workflow>"}`. Tuist, bunların hiçbirini belirtmeyen Bitrise politikalarını reddeder.
3. Bitrise iş akışında, **OIDC Kimlik Belirteci Al** adımını `tuist` hedef kitlesiyle ekleyin ve `TUIST_OIDC_ACCOUNT` değerini Tuist hesap tanıtıcınıza ayarlayın.

> [!IMPORTANT]
> 31 Aralık 2026 tarihine kadar, iletişime geçtiğimiz sınırlı sayıdaki hesabın Bitrise derlemeleri, `TUIST_OIDC_ACCOUNT` değerini ayarlamadıkları sürece, Bitrise uygulama adlarıyla eşleşen GitHub depolarına bağlı projelere erişmeye devam edebilir. Diğer tüm Bitrise derlemeleri ise bir güven politikası gerektirir ve 1 Ocak 2027'den itibaren bu hesapların derlemeleri de aynı şekilde güven politikasına ihtiyaç duyacaktır.

Diğer güven politikalarında olduğu gibi, eşleşen bir Bitrise derlemesi, önbellek yazmaları da dahil olmak üzere hesaptaki mevcut ve gelecekteki tüm projelere CI erişimi kazanır. `repository_*`, `branch` veya `workflow` taleplerine tek başına güvenmeyin, çünkü Bitrise kullanıcıları bu değerleri kendileri seçer. Uygulama çatalardan gelen pull request'leri derliyorsa, başkalarının kodlarının derlemelerinin eşleşmemesi için `from_fork` talebini de kendi derlemelerinizden birinin taşıdığı belirtecin tam değeriyle ekleyin. `TUIST_OIDC_ACCOUNT` ayarlamak için Tuist 4.215.0 veya sonrası, `tuist_ex` ya da Gradle eklentisi gerekir; bunu tüm iş akışı için ayarlayın, örneğin `bitrise.yml` dosyasında `app: envs:` altında.

### Fly.io Machines {#flyio-machines}

[Fly.io, OIDC iş yükü kimliğini destekler](https://docs.fly.io/reference/openid-connect/). Bir Machine, bir Fly API jetonuna veya uzun ömürlü bir Tuist sırrına ihtiyaç duymadan, yerel `/.fly/api` Unix soketinden kısa ömürlü, imzalı bir kimlik jetonu isteyebilir. Fly jetonları bir kaynak deposunu değil, bir organizasyonu ve uygulamayı tanımlar; bu nedenle bir GitHub deposu bağlamak yerine bir güven ilkesi kullanın:

1. Fly Machine'ınızın içinde verilen bir kimlik jetonundan veren (`iss`), organizasyon kimliği (`org_id`) ve uygulama kimliğini (`app_id`) alın. Veren `https://oidc.fly.io/<organization-slug>` şeklindedir. Organizasyon veya uygulama adları yerine sayısal kimlikleri kullanın.
2. [Bir güven ilkesi oluşturun](#create-a-trust-policy) şunu kullanarak: **Fly.io Machines** şablonunu seçin ve organizasyon slug'ı ile her iki sayısal kimliği girin. Bu işlem aşağıdaki değerleri doldurur ve kimlikleri dize olarak tutar. Şunu kullanarak manuel olarak da girebilirsiniz: **Özel sağlayıcı**; claim'lerdeki kimliklerin etrafındaki tırnak işaretlerini koruyun.

   | Alan | Değer |
   | --- | --- |
   | Issuer URL | `https://oidc.fly.io/<organization-slug>` |
   | JWKS URL | `https://oidc.fly.io/<organization-slug>/.well-known/jwks` |
   | Audience | `tuist` |
   | Claims | `{"org_id": "<organization-id>", "app_id": "<application-id>"}` |

3. Machine içinde, `TUIST_OIDC_ACCOUNT`'u projeye sahip olan Tuist hesabının tanıtıcısına (Fly organizasyon slug'ına değil) ayarlayın, `tuist` audience'ına sahip bir jeton isteyin ve bunu `TUIST_OIDC_TOKEN` kullanarak `tuist auth login` komutuna iletin:

```bash
set -euo pipefail
export TUIST_OIDC_ACCOUNT="my-tuist-account"

TUIST_OIDC_TOKEN="$(curl --fail --silent --show-error \
  --unix-socket /.fly/api \
  -X POST http://localhost/v1/tokens/oidc \
  -H 'Content-Type: application/json' \
  --data '{"aud":"tuist"}')"
export TUIST_OIDC_TOKEN

tuist auth login
unset TUIST_OIDC_TOKEN
```

İlk kurulum için, jetonu dışa aktardıktan sonra ve kaldırmadan önce yalnızca kimlik alanlarını yerel olarak inceleyebilirsiniz. Bu, yapılandırma için claim'lerin kodunu çözer; Tuist, kimlik doğrulama sırasında imzayı ayrı olarak doğrular:

```bash
python3 - <<'PY'
import base64, json, os
payload = os.environ["TUIST_OIDC_TOKEN"].split(".")[1]
claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
print(json.dumps({key: claims[key] for key in ("iss", "org_id", "app_id")}, indent=2))
PY
```

Jetonun kendisini yazdırmayın veya commit etmeyin. Yetkili Fly uygulamasındaki her Machine, Tuist hesabındaki tüm mevcut ve gelecekteki projelere kimlik doğrulaması yapabilir. Her ek uygulama için ayrı bir ilke oluşturun. Fly kimlik jetonları yaklaşık on dakika sonra sona erer, bu nedenle uzun süre çalışan Machine'larda yeni bir tane isteyin ve bir saatlik Tuist oturumu sona ermeden önce `tuist auth login` komutunu tekrar çalıştırın.

### OIDC jeton kapsamları {#oidc-token-scopes}

OIDC belirteçlerine `ci` kapsam grubu verilir. GitHub Actions ve CircleCI için bu, depoya bağlı tüm projelere erişim sağlar. Bağlı Amp çalışma alanları, bağlı Claude Code ortamları, Devin oturumları ve Bitrise'ınki de dahil olmak üzere iş yükü kimliği güven politikaları için bu, proje oluşturma, proje yönetimi, runner yönetimi veya hesap üyesi yönetimi izni vermeden seçilen hesabın sahip olduğu tüm mevcut ve gelecekteki projelere erişim sağlar. Bakınız [Kapsam grupları](#scope-groups) `ci` kapsamının neleri içerdiği hakkında ayrıntılar için.

> [İPUCU]
> **Güvenlik avantajları**
>
> OIDC kimlik doğrulaması uzun ömürlü jetonlardan daha güvenlidir çünkü:
> - Döndürülecek veya yönetilecek sır yok
> - Jetonlar kısa ömürlüdür
> - Kimlik doğrulama, depo kimliğinize veya açıkça yetkilendirilmiş bir iş yükü kimliğine bağlıdır


## Gradle eklenti kimlik doğrulaması {#gradle-plugin-authentication}

Gradle eklentisi, Tuist CLI kimlik doğrulama durumunu kullanır ve ayrı bir oturum açma akışı tanımlamaz. CLI ile bir kez kimlik doğrulaması yapın; eklenti bu kimlik bilgilerini yeniden kullanacaktır. CI üzerinde, aşağıda açıklandığı gibi CLI olmadan OIDC ile de kimlik doğrulaması yapabilir.

`project` ve `url` dahil olmak üzere proje ve sunucu yapılandırması için standart <.localized_link href="/references/tuist-toml">tuist.toml referansını</.localized_link> kullanın.

Yerel kullanım için şunu çalıştırın:

```bash
tuist auth login
```

CI için şunlardan birini kullanın:

- <.localized_link href="/guides/server/authentication#setting-up-oidc-authentication">OIDC kimlik doğrulaması</.localized_link> (kullanılabilir olduğunda önerilir)
- <.localized_link href="/guides/server/authentication#continuous-integration">Hesap belirteci kimlik doğrulaması</.localized_link> `TUIST_TOKEN` aracılığıyla

OIDC ile eklentinin bir oturum açma adımına veya çalıştırıcıda Tuist CLI'ına ihtiyacı yoktur. GitHub Actions'ta (`permissions: id-token: write` ile) ve CircleCI'da bir [Bitrise güven politikası](#bitrise), bir [Devin oturumu](#devin-sessions), veya bir <.localized_link href="/guides/server/authentication#workload-identity-trust-policies">iş yükü kimliği güven politikasından</.localized_link> alınan bir `TUIST_OIDC_TOKEN` ve `TUIST_OIDC_ACCOUNT` ile eklenti, ne `TUIST_TOKEN` ne de kayıtlı kimlik bilgileri mevcut olmadığında kimlik belirtecini kendisi değiştirir. Oturumu derleme için bellekte tutar ve kimlik bilgileri dosyasına asla yazmaz. `TUIST_TOKEN` kayıtlı kimlik bilgilerine göre önceliklidir ve her ikisi de OIDC'ye göre önceliklidir.

Kendinden barındırılan Tuist sunucuları için, sunucu URL'sini `tuist.toml` dosyasında tanımlayın (örneğin `url = "https://tuist.your-company.com"`) ve standart oturum açma akışını çalıştırın. URL, eklenti tarafından kullanılan aynı yapılandırma dosyasından çözümlenir.

Kimlik doğrulama yapılandırıldıktan sonra, Gradle önbelleğe alma komutlarını ve görevlerini normal şekilde çalıştırın.

## Hesap belirteçleri {#account-tokens}

OIDC'yi desteklemeyen CI ortamları için veya izinler üzerinde ayrıntılı kontrole ihtiyaç duyduğunuzda hesap belirteçlerini kullanabilirsiniz. Hesap belirteçleri, belirtecin tam olarak hangi kapsamlara ve projelere erişebileceğini belirlemenizi sağlar.

### Hesap belirteci oluşturma {#creating-an-account-token}

Hesap belirteci oluşturmanın en kolay yolu panelden geçmektedir:

1. Tuist panelinde kurumu açın.
2. Şuraya gidin **Ayarlar** > **Belirteçler**.
3. Seçin **Belirteç oluştur**.
4. Bir ad, isteğe bağlı son kullanma tarihi, proje erişimi ve belirtecin ihtiyaç duyduğu kapsamları seçin.
5. İletişim kutusunu kapatmadan önce oluşturulan belirteç değerini kopyalayın. Belirteç değerleri yalnızca bir kez gösterilir.

Hesap belirteçlerini komut satırından da oluşturabilirsiniz; bu, betik oluşturma veya otomasyon için kullanışlıdır:

```bash
tuist account tokens create account-handle \
  --scopes account:cache:write project:cache:read project:cache:write \
  --name ci-cache-token \
  --expires 1y
```

> [!IMPORTANT]
> `account-handle` yerine, belirtecin erişmesini istediğiniz projelerin sahibi olan hesabın tanıtıcısını yazın. Bu bir kurum hesabı olabilir, kişisel hesabınız olmak zorunda değildir.

Komut aşağıdaki seçenekleri kabul eder:

| Seçenek | Açıklama |
| --- | --- |
| `--scopes` | Zorunlu. Belirteçe verilecek kapsamların boşlukla ayrılmış listesi. |
| `--name` | Zorunlu. Belirteç için benzersiz bir tanımlayıcı (1-32 karakter, yalnızca alfasayısal karakterler, tireler ve alt çizgiler). |
| `--expires` | İsteğe bağlı. Belirtecin ne zaman sona ereceği. `30d` (gün), `6m` (ay) veya `1y` (yıl) gibi bir biçim kullanın. Belirtilmezse belirteç hiçbir zaman sona ermez. |
| `--projects` | Belirteci belirli proje tanıtıcılarıyla sınırlayın. Belirtilmezse belirteç tüm projelere erişebilir. |

### Kullanılabilir kapsamlar {#available-scopes}

| Kapsam | Açıklama |
| --- | --- |
| `account:audit_log:read` | Hesabın <.localized_link href="/guides/server/accounts-and-projects#audit-log">denetim günlüğünü</.localized_link> okuyun. Token'ın tüm projelere erişmesi gerekir. |
| `account:cache:read` | Hesap kapsamındaki önbelleğe alınmış ikili dosyaları indir |
| `account:cache:write` | Hesap kapsamındaki önbelleğe alınmış ikili dosyaları yükle |
| `account:members:read` | Hesap üyelerini oku |
| `account:members:write` | Hesap üyelerini yönet |
| `account:pulse:write` | Belirteci DSN anahtarı olarak kullanarak hataları Sentry SDK'dan hesabın Pulse'una gönder |
| `account:registry:read` | Swift paket kayıt defterinden oku |
| `account:registry:write` | Swift paket kayıt defterine yayımla |
| `account:remote_builds:write` | Hesabın projelerinin <.localized_link href="/guides/features/remote-builds">uzaktan derlemelerini</.localized_link> başlatın, takip edin ve iptal edin; runner profillerini, gizli anahtarlarını veya birimlerini yönetmeden |
| `account:runners:read` | Çalıştırıcı işlerini, iş akışlarını, profilleri ve birimleri oku |
| `account:runners:write` | Çalıştırıcı profillerini yönet ve çalıştırıcı birimlerini sil |
| `account:sandboxes:write` | Hesap üyesi gibi korumalı alanlar oluştur ve bunlarda komutlar çalıştır |
| `account:secrets:read` | Hesabın <.localized_link href="/guides/features/remote-builds#secrets">kasalarını</.localized_link>, gizli anahtarlarını, bunları hangi hedeflerin aldığını ve günlüklerini listeler. Değerleri asla göstermez |
| `account:secrets:write` | Hesabın kasalarını oluşturun ve silin, gizli anahtarlarının değerlerini değiştirin, gizli anahtarları silin ve kasaların bağlantısını kesin. Yalnızca oturum açmış bir kullanıcı gizli anahtar ekleyebilir veya bir kasa bağlayabilir |
| `project:previews:read` | Önizlemeleri indir |
| `project:previews:write` | Önizlemeleri yükle |
| `project:admin:read` | Projeleri ve ayarlarını oku |
| `project:admin:write` | Projeleri oluşturun, güncelleyin ve silin. Proje oluşturmak, tüm projelere erişimi olan bir belirteç gerektirir |
| `project:cache:read` | Önbelleğe alınmış ikili dosyaları indir |
| `project:cache:write` | Önbelleğe alınmış ikili dosyaları yükleyin ve uzak önbelleği temizleyin |
| `project:bundles:read` | Paketleri görüntüle |
| `project:bundles:write` | Paketleri yükle |
| `project:tests:read` | Test sonuçlarını oku |
| `project:tests:write` | Test sonuçlarını yükle |
| `project:builds:read` | Derleme analizlerini oku |
| `project:builds:write` | Derleme analizlerini yükle |
| `project:runs:read` | Komut çalıştırmalarını okuyun, oturum arşivleri hariç |
| `project:runs:write` | Komut çalıştırmalarını oluşturun, güncelleyin ve oturum arşivlerini indirin |

### Kapsam grupları {#scope-groups}

Kapsam grupları, tek bir tanımlayıcıyla birden fazla ilgili kapsama erişim izni vermenin kullanışlı bir yolunu sunar. Bir kapsam grubu kullandığınızda, içerdiği tüm bireysel kapsamları kapsayacak şekilde otomatik olarak genişler.

`ci` grubu ve CI OIDC kimlik doğrulaması uzak önbelleği okuyabilir ve yazabilir. 4 Ocak 2027 tarihinden itibaren bu önbelleği temizleyemeyecekleri için CI pipeline'larından `tuist clean --remote` komutunu kaldırın: `tuist cache` yalnızca eksik olanları yükler. Kasıtlı olarak temizlemek için bir proje token'ı veya doğrudan `project:cache:write` kapsamıyla oluşturulmuş bir hesap token'ı kullanın.

| Kapsam Grubu | Dahil Edilen Kapsamlar |
| --- | --- |
| `ci` | `account:cache:write`, `project:cache:write`, `project:previews:write`, `project:bundles:write`, `project:tests:write`, `project:builds:write`, `project:runs:write` |
| `mcp` | `project:cache:read`, `project:previews:read`, `project:bundles:read`, `project:tests:read`, `project:builds:read`, `project:runs:read` |

### Sürekli Entegrasyon {#continuous-integration}

OIDC'yi desteklemeyen CI ortamları için, CI iş akışlarınızın kimliğini doğrulamak üzere `ci` kapsam grubuna sahip bir hesap belirteci oluşturun. Panoda, **CI** belirteci oluştururken ön ayarını seçin.

Aynı belirteci CLI'dan da oluşturabilirsiniz:

```bash
tuist account tokens create account-handle --scopes ci --name ci
```

Bu, tipik CI işlemleri için gereken tüm kapsamlara (önbellek, önizlemeler, paketler, testler, derlemeler ve çalıştırmalar) sahip bir belirteç oluşturur. Oluşturulan belirteci CI ortamınızda bir sır olarak saklayın ve `TUIST_TOKEN` ortam değişkeni olarak ayarlayın.

### Hesap belirteçlerini yönetme {#managing-account-tokens}

Açın **Ayarlar** > **Belirteçler** hesap panosunda hesap belirteçlerini görüntülemek, bir belirtecin kapsamlarını ve proje erişimini incelemek ve döndürme sırasında belirteçleri iptal etmek için.

Bir hesaba ait tüm belirteçleri listelemek için:

```bash
tuist account tokens list account-handle
```

Bir belirteci ada göre iptal etmek için:

```bash
tuist account tokens revoke account-handle ci-cache-token
```

### Hesap belirteçlerini kullanma {#using-account-tokens}

Hesap belirteçlerinin `TUIST_TOKEN` ortam değişkeni olarak tanımlanması beklenir:

```bash
export TUIST_TOKEN=your-account-token
```

> [İPUCU]
> **Hesap belirteçleri ne zaman kullanılmalı**
>
> Hesap belirteçlerini şu durumlarda kullanın:
> - OIDC'yi desteklemeyen CI ortamlarında kimlik doğrulama
> - Belirtecin hangi işlemleri gerçekleştirebileceği üzerinde ayrıntılı denetim
> - Bir hesap içindeki birden fazla projeye erişebilen bir belirteç
> - Süresi otomatik olarak dolan zaman sınırlı belirteçler
