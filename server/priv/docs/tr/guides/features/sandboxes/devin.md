---
{
  "title": "Devin",
  "titleTemplate": ":title · Sandbox'lar · Özellikler · Kılavuzlar · Tuist",
  "description": "Devin'in Xcode ile Apple uygulamalarını derleyip test edebilmesi için Tuist macOS ve Linux sandbox ortamlarında Devin oturumları çalıştırın."
}
---
# Entegrasyon {#devin}

Çalıştır [Entegrasyon](https://devin.ai) Tuist <.localized_link href="/guides/features/sandboxes">sandbox'larında</.localized_link> oturumlar çalıştırın. Devin ajan döngüsünü çalıştırmaya devam eder: planlama, bağlam ve çıkarım Devin'in bulutunda kalır. Her oturumun shell komutları, dosya düzenlemeleri, depo erişimi, derlemeleri ve test çalıştırmaları kendi Tuist sandbox'ında, macOS veya Linux üzerinde gerçekleşir. macOS üzerinde Devin, Apple uygulamalarınızı Xcode ve iOS Simulator ile derler ve test eder.

. Devin'i Tuist hesabınıza bir kez bağlarsınız ve gerisini Tuist halleder: biri outpost'larınızdan birinde bir oturum başlattığında, Tuist onun için bir sandbox oluşturur ve içinde Devin'in kendi worker'ını çalıştırır; böylece editörü de dahil olmak üzere Devin'in araçları sandbox'taki dosyalar üzerinde çalışır. Oturum uyku moduna geçtiğinde sandbox dosyalarıyla birlikte duraklatılır; oturum sona erdiğinde sandbox silinir, böylece her oturum temiz bir ortamdan başlar ve sonrasında hiçbir şey çalışmaya devam etmez. Sizin barındırmanız gereken hiçbir şey yok. [Gereksinimler](https://docs.devin.ai/cloud/outposts/overview)Outposts özellikli bir Devin hesabı: Pro, Max ve Teams hesaplarında bulunur. Dedicated Tenant dağıtımında Devin hesap ekibiniz bunu etkinleştirir.

## Sandbox'ları olan bir Tuist hesabı ve Devin'i bağlamak için o hesabın bir yöneticisi. {#requirements}

- Outpost'lar: Pro, Max ve Teams hesaplarında mevcuttur. Dedicated Tenant dağıtımında, Devin hesap ekibiniz bunu etkinleştirir.
- Devin'de,

## Ayarlar → Devin API → Hizmet kullanıcıları {#service-user}

rolünde **Outposts write** ve rolü şu izne sahip bir servis kullanıcısı oluşturun: **2. Devin'i Tuist'e bağlayın** izni. `cog_` ile başlayan belirtecini kopyalayın. Kişisel API anahtarları çalışmaz.

## Ayarlar → Entegrasyonlar {#connect}

bölümünden **Bağlan**, Devin kartındaki düğmesine tıklayın ve token'ı yapıştırın. **Tuist, herhangi bir şeyi kaydetmeden önce token'ı Devin ile doğrular, bu nedenle yanlış bir token burada hata verir. Token'ı şifreli olarak saklar ve bir daha göstermez. Ardından Devin hesabınızda iki outpost oluşturur veya varsa mevcut olanları yeniden kullanır:** Outpost

Oturumları şurada çalıştırır:

| Xcode'lu macOS, 8 vCPU, 8 GiB RAM, 30 GB çalışma alanı | Linux, 4 GiB RAM, 10 GB çalışma alanı |
| --- | --- |
| `tuist-macos` | Tuist bunları sunmaya başladığında kart her iki outpost'u da listeler. Bir Tuist hesabı bir Devin hesabına, bir Devin hesabı da bir Tuist hesabına hizmet eder. Bu Devin hesabında oturum başlatabilen herkes, oturumları bağlı Tuist hesabı üzerinden çalıştırır ve ücretlendirilir. Durdurmak için |
| `tuist-linux` | Bağlantıyı Kes |

kartındaki düğmesine tıklayın: Tuist, çalışan ve uyku modundaki oturumların sandbox'larını siler. Başka bir Devin hesabına geçmek için önce bağlantıyı kesin. **Bağlantıyı Kes** 3. Bir oturum çalıştırın

API üzerinden de bağlanabilirsiniz. Tuist hesabının yöneticisi olarak `tuist auth login` ile kimlik doğrulaması yapın, ardından belirteci gönderin:

```bash
export TUIST_TOKEN=$(tuist auth token)
curl -X PUT "https://tuist.dev/api/accounts/my-org/sandboxes/devin-integration" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "api_token": "<service user token>" }'
```

## Ayarlar {#run}

bölümünü genişletin, **Sanal ortamlar**, ve **tuist-macos** veya **veya** veya **tuist-linux**. Görevi göndermeden önce bunu seçin: bir oturum daha sonra başka bir ortama taşınamaz. Devin'e bir görev verin, örneğin:

```text
Build the app for the iOS Simulator and run its unit tests.
```

Slack'ten, outpost'u `!outpost` ile adlandırın:

```text
@Devin !outpost tuist-macos run the snapshot tests and fix the ones that fail
```

Yeni oturumları varsayılan olarak Tuist'te çalıştırmak için bir Devin yöneticisi şuradan outpost seçer: **Ayarlar → Devin → Varsayılan platform**.

## Ajanlar bunu bağlayabilir {#agents}

<.localized_link href="/guides/features/agentic-coding/mcp#devin">Tuist MCP sunucusuna</.localized_link> bağlı bir ajan, sizin için `connect_devin` ile Devin'i bağlayabilir, `get_devin_integration` ile bağlantıyı kontrol edebilir ve `disconnect_devin` ile bağlantısını kesebilir. Yine de sizden servis kullanıcısı belirtecini ister, çünkü yalnızca bir Devin yöneticisi bunu oluşturabilir.

## Tuist girişi {#tuist-login}

Oturumlar bağlı Tuist hesabına kendi kendilerine giriş yapar, böylece hesabınızın <.localized_link href="/guides/features/cache">önbelleğini</.localized_link> kullanır ve derlemeleri ile test çalıştırmalarını CI gibi raporlar. Tuist CLI veya Gradle eklentisi oturum açmamış olduğunda, oturumun Devin kimliğini bir Tuist oturumu ile değiştirir. Oturum, hesabın projelerine CI erişimi alır, ancak sandbox oluşturamaz veya uzak derlemeleri başlatamaz. <.localized_link href="/guides/server/authentication#devin-sessions">Devin oturumlarına</.localized_link> bakın.

## Ağ politikası {#network-policy}

Bir Devin [güvenlik profili](https://docs.devin.ai/product-guides/security-profiles) oturumun ağını kısıtladığında, Tuist izin verilenler listesini oturumun Linux sandbox'ında uygular. İzin verilenler listesi, Tuist hesabınızın Devin için seçtiği <.localized_link href="/guides/features/sandboxes#egress-agents">çıkış politikasının</.localized_link> yerini alır; herhangi bir politikası olmayan bir oturum bu politikayı veya hesabın varsayılanını alır. Sandbox, Devin'in worker'ının ihtiyaç duyduğu `*.devin.ai` ve Tuist'e de her zaman erişebilir.

- **Oturum başladığında ve her uyandığında uygulanır.** Oturum çalışırken onayladığınız hedef, oturum bir sonraki uyandığında erişime açılır. Kısıtlama olmadan uyanan bir oturum, mevcut izin verilenler listesini korur.
- **İsimler tam olarak eşleşir veya `*.` ile başlar..** `*.example.com` aynı zamanda `example.com` için de izin verir. Başka bir yerde `*` içeren girdiler, örneğin `api-*.example.com`, engelli kalır ve oturum hangilerinin engellendiğini gösterir.
- **macOS oturumları henüz kısıtlanmıyor.** Açık internet erişimiyle başlarlar ve oturum bunu belirtir.

## Seçenekler {#options}

API üzerinden bağlanırken bunları belirteçle birlikte gönderin:

| Alan | Açıklama |
| --- | --- |
| `xcode_version` | `tuist-macos` oturumlarının <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> sürümü. |
| `max_sessions` | Aynı anda çalışan oturum sayısı, 1 ile 100 arası; varsayılan olarak 10. |

`GET /api/accounts/my-org/sandboxes/devin-integration` bağlantıyı gösterir. Tuist Devin'e ulaşamadığında veya Devin belirteci reddettiğinde, örneğin servis kullanıcısı silindikten sonra `last_error` değerini gösterir. `DELETE /api/accounts/my-org/sandboxes/devin-integration` Devin'in bağlantısını keser ve oturumlarının sandbox'larını siler.

## Nasıl çalışır {#how-it-works}

Devin orkestrasyonu çalıştırır: ajan döngüsü, planlama, bağlam yönetimi ve çıkarım. Tuist yürütmeyi çalıştırır: shell komutları, dosya düzenlemeleri, depo erişimi, derlemeler ve test çalıştırmaları sandbox'ta gerçekleşir. Tuist, Devin'in [orkestrasyon sözleşmesini](https://docs.devin.ai/cloud/outposts/orchestration):

1. Tuist outpost'larınızı izler ve birkaç saniye içinde her yeni oturumu talep eder.
2. Her talep için Tuist, outpost platformunda bir sandbox oluşturur veya devam eden bir oturuma dosyalarıyla birlikte kendi sandbox'ını geri verir.
3. Tuist, sandbox içinde Devin'in çalışanını, `devin-remote`'u indirir, sağlama toplamını kontrol eder ve Devin'in oturumun depolarını klonladığı `~/devin` dizininden başlatır. Çalışan, Devin'e giden bir bağlantı açar, böylece sandbox'ın genel bir adrese ihtiyacı yoktur. Sandbox yalnızca kendi oturumuna hizmet veren bir belirteç alır, asla servis kullanıcısının belirtecini almaz.
4. Oturum çalışırken Tuist sandbox'ı canlı tutar. Devin oturumu uyku moduna aldığında Tuist sandbox'ı duraklatır; oturum sona erdiğinde Tuist onu siler.
5. Tuist bir sandbox oluşturamazsa, örneğin boşta Mac yoksa, oturumu Devin'in kuyruğuna geri verir, nedeni oturum içinde bir banner olarak gösterir ve yaklaşık bir dakika sonra tekrar dener.

Yalnızca Tuist hesabının yöneticileri bu sandbox'ların içine erişebilir, çünkü sandbox'lar oturumun belirtecini barındırır.

## Sınırlar {#limits}

- Aynı anda en fazla `max_sessions` oturum çalışır. Sonraki oturumlar, biri sona erene kadar Devin'in kuyruğunda bekler.
- Devin'in tarayıcı ve bilgisayar kullanımı araçları sandbox'ta kurulu değildir. Devin, shell ve editörü üzerinden çalışır ve `xcrun simctl` ile iOS Simulator'ü kullanabilir.
- Her oturumun sandbox'ı, diğer tüm sandbox'lar gibi Tuist hesabınıza yansır. <.localized_link href="/guides/features/sandboxes#pricing">Fiyatlandırma</.localized_link> sayfasına bakın.
