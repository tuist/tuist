---
{
  "title": "Webhook'lar",
  "titleTemplate": ":title | Entegrasyonlar | Kılavuzlar | Tuist",
  "description": "HTTPS uç noktalarını Tuist olaylarına abone edin, teslimatları imzalı bir yük ile doğrulayın ve panodan her denemeyi inceleyin."
}
---
# Webhook'lar {#webhooks}

Webhook'lar, sistemlerinizin Tuist içindeki değişikliklere gerçekleştiği anda tepki vermesini sağlar. İlgili bir olay oluştuğunda, örneğin yeni bir test senaryosu gözlemlendiğinde, bir önizleme yüklemesi tamamlandığında veya kararsız bir test düzeltildiğinde, Tuist o olay türüne abone olduğunuz her uç noktaya bir HTTP POST isteği gönderir. İstek gövdesi bir JSON zarfıdır ve her teslimat, uç noktanın imzalama sırrıyla doğrulayabileceğiniz bir imza başlığı taşır.

Bir hedef URL kaydedersiniz, istediğiniz olayları seçersiniz ve imzalama, yeniden denemeler ile teslimat denetim günlüğü işlemlerini Tuist üstlenir.

## Webhook'ları almak için adımlar {#steps}

Uygulamanızda bu adımlarla olay bildirimleri almaya başlayabilirsiniz:

1. [Olayları belirleyin](#event-types) uygulamanızın almasını istediğiniz.
2. [Bir webhook uç noktası oluşturun](#create-an-endpoint) yerel sunucunuzda bir HTTP uç noktası (URL) olarak.
3. Tuist'ten gelen istekleri [yükü ayrıştırarak](#payload) ve [bir 2xx durumu döndürerek](#responding) yönetin, böylece Tuist teslimatı başarılı olarak işaretler.
4. [İmzayı doğrulayın](#verify-signature) her istekte, isteğin Tuist'ten geldiğini kanıtlamak için.
5. Kullanın: [olay günlüğünü](#inspect-deliveries) Tuist panosunda, geliştirme sırasında hata ayıklamak için.

## Olay türleri {#event-types}

Tuist, olayları tanımladıkları kaynağa göre gruplandırır. Zarftaki `type` alanı noktalı gösterim kullanır (`{resource}.{action}`) - panoda abone olacağınız değerle aynıdır.

{{webhook_events_table}}

Daha fazla olay türü eklenecektir. Henüz yayınlamadığımız bir türe ihtiyacınız varsa bize bildirin, kataloğa ekleyelim.

## Bir uç nokta oluşturun {#create-an-endpoint}

Uç noktalar hesap bazında yapılandırılır. Açın **Webhook'lar** hesap ayarlarınızdan, ardından **Uç nokta ekle**, düğmesine tıklayın ve şunları girin:

- **Ad** - uç noktanın listede nasıl görüneceği.
- **Uç Nokta URL'si** - `https://` kullanmalıdır.
- **Dinlenecek olaylar** - belirli olayları seçin veya **Tümünü seç** seçeneğini grup düzeyinde kullanın. Tuist, yalnızca abone olunan olaylardan biri tetiklendiğinde uç noktaya POST isteği gönderir.

![Her biri iki olaya abone olmuş iki webhook uç noktası içeren Uç Noktalar listesi](/images/guides/integrations/webhooks/endpoints.png)

Kaydettiğinizde Tuist yeni bir imzalama sırrı oluşturur ve bunu yalnızca bir kez gösterir. Hemen uygulamanızın yapılandırmasına kopyalayın; panodan tekrar alamazsınız. Kaybederseniz şunu kullanın: **Sırrı döndür** yeni bir tane oluşturmak için uç noktanın eylemler menüsünden.

<img src="/images/guides/integrations/webhooks/create-endpoint.png" alt="The Webhook endpoint creation modal with name, URL, and grouped event-type checkboxes" style="max-width: 500px;" />

## Yük {#payload}

Her teslimat tek bir JSON nesnesidir. Kapsayıcı, olaya özgü bir kaynak anlık görüntüsünü, teslimatları tekilleştirmek, yönlendirmek ve denetlemek için kullanabileceğiniz meta verilerle sarar:

| Alan     | Açıklama                                                              |
| --------- | ------------------------------------------------------------------------ |
| `id`      | Bu teslimata özgü benzersiz bir UUID. Yeniden denemeler tetiklendiğinde tekilleştirmek için kullanın. |
| `type`    | Noktalı olay türü, örn. `test_case.updated`.                         |
| `created` | Tuist'in teslimatı kuyruğa aldığı Unix zaman damgası (saniye).           |
| `object`  | Kaynak anlık görüntüsü. Yapı olay türüne bağlıdır.              |

Her olay türü için kesin yük şeması [Tuist API referansı](https://tuist.dev/api/docs#section/Webhook-events) altındaki **Webhook olayları** - her olayın `components.schemas` altında, bir kod oluşturucudan `$ref` ile başvurabileceğiniz eşleşen bir `WebhookXxxEvent` şeması bulunur.

Bir `test_case.updated` yükü ayrıca yazma işlemini tetikleyen geçişleri listeleyen bir `events` dizisi taşır (`marked_flaky`, `muted`, `unskipped`, …). `actor_user_id`, eski hesap kimliği (`actor_id`) null olsa bile manuel düzenlemeyi yapan kişiyi belirtir. Eski sunucular `actor_user_id` değerini atlayabilir.. `alert_id`, değişikliği tetikleyen otomasyon uyarısını belirtir.

Test senaryosu anlık görüntüleri `account_handle`, `project_handle` ve panodaki test senaryosuna ait bir `url` içerir.

### Proje olayları {#project-events}

Otomasyon oluşturmadan, hesaptaki tüm projeler için bildirim almak üzere bu olaylara doğrudan abone olun. Her `object` `project_id` içerir.

- `build.failed` `build_system` içerir, `build_id` (Bazel için çağrı kimliği), `is_ci` ve `git_branch`.
- `test_run.failed` `test_run_id` içerir, `is_ci` ve `git_branch`.
- `preview.published` `preview_id` içerir. Tuist önizleme kaydını oluşturduğunda tetiklenen `preview.created`ın aksine, bu olay yüklemenin bitmesini bekler. Uzak derlemelerden yapılan özel yüklemeler bunu göndermez.

Ağ güveni aracılığıyla kimlik bilgileri olmadan bildirilen derleme ve test hataları webhook göndermez. Bilinmeyen bir dal boş bir dizedir.

### Otomasyon olayları {#automation-events}

Belirli bir kuraldan olay almak için `automation.triggered` veya `automation.recovered` olaylarına abone olun. <.localized_link href="/guides/features/automations">Otomasyonlar</.localized_link>'da, altındaki projeleri işaretleyin **Nerede** ve ekleyin **Webhook gönder** altındaki **Ne** veya **Kurtarma**, sırasıyla. Hesaptaki yalnızca eşleşen olaya abone olan uç noktalar görüntülenir. Gibi tek seferlik olaylar **Önizleme yayınlandı** kurtarma eylemi yoktur.

`automation` alanı otomasyonun `id`, `name` ve `monitor_type` alanlarını içerir. `object` test senaryosu anlık görüntüsünü, yukarıda listelenen proje olayı alanlarını veya izlenen metriğin `project_id`, `category`, `current`, `previous`, `deviation` ve koşul ayarlarını içerir. <.localized_link href="/guides/integrations/amp">Amp</.localized_link>, bir test kararsız hale geldiğinde bir iş parçacığını uyandırmak için bu olayları kullanır.

İçin **Harcama**, `automation.triggered` seçeneğini belirleyin. Kural organizasyonu kapsar ve herhangi bir proje veya kurtarma eylemi içermez. `object` alanı `account_name` bilgisini içerir, `product`, `measure` (`actual` veya `projected`), `amount_cents`, `threshold_cents`, `currency` (USD), `period_start` ve `period_end`.

### Snapshot olayları {#snapshot-events}

`snapshot.changed`, bir projenin varsayılan dalındaki bir commit, bunları içeren önceki varsayılan dal commit'i ile karşılaştırıldığında <.localized_link href="/guides/features/snapshots">snapshot</.localized_link>'ları değiştirdiğinde veya kaldırdığında gönderilir; bu, bir pull request tarafından incelenip incelenmediğine bakılmaksızın geçerlidir. Yalnızca yeni snapshot'lar bu olayı tetiklemez ve CI'ı asla başarısız yapmaz. Tek bir olay, commit'in tüm setlerini, shard'larını ve yeniden çalıştırmalarını kapsar: Tuist bunu, CI'ınız `tuist coverage complete` komutunu çalıştırdığında veya çalıştırmazsa son sonuçlardan beş dakika sonra gönderir. CI'ın saatler sonra yeniden çalıştırılması bunu tekrar gönderebilir, bu nedenle zaten işlediğiniz bir commit'i tanımak için `git_commit_sha` kullanın.

`object`, `account_handle` ve `project_handle`, karşılaştırıldığı `git_commit_sha` ve `previous_commit_sha`, panodaki commit'e ait bir `url` ve değiştirilen ilk 100 `images` alanlarını barındırır. Commit mesajında bir `Amp-Thread-ID` trailer'ı olduğunda ve proje GitHub deposuna bağlı olduğunda, `amp_thread_id` ve `amp_thread_url` değişikliği yapan Amp thread'ini belirtir, böylece alıcınız olayı bu thread'e iletebilir.

### İstek başlıkları {#request-headers}

Her istek ayrıca şu HTTP başlıklarını taşır:

| Başlık              | Açıklama                                                                                   |
| ------------------- | --------------------------------------------------------------------------------------------- |
| `Content-Type`      | Her zaman `application/json`.                                                                    |
| `User-Agent`        | `Tuist-Webhooks/1.0`.                                                                         |
| `Tuist-Event-Id`    | Gövdedeki `id` ile aynı UUID - yükü ayrıştırmadan önce başlıkları günlüğe kaydederseniz kullanışlıdır.     |
| `Tuist-Event-Type`  | Gövdedeki `type` ile aynı dize.                                                            |
| `Tuist-Signature`   | HMAC-SHA256 imzası, `t={timestamp},v1={hex_digest}` olarak biçimlendirilmiştir - aşağıya bakın.          |
| `Idempotency-Key`   | `id` ile aynı UUID. İstekleri kuyruğa alan alıcılar, bunu bir yeniden denemeyi tanımak için kullanabilir.             |

## Webhook'a yanıt verme {#responding}

Bir teslimatı onaylamak için uç noktanız herhangi bir `2xx` durum kodu döndürmelidir. `2xx` aralığının dışındaki herhangi bir şey - bağlantı hataları ve zaman aşımları ile birlikte - teslimat hatası olarak kabul edilir ve yeniden denenir. Tuist `3xx` yanıtlarını takip etmez, bu nedenle yeniden yönlendirmek yerine doğrudan kanonik URL'de yanıt verin.

İşleyicinizi **hızlı**: Tuist en fazla **10 saniye** yanıt için. Eğer yapacak ağır işiniz varsa (başka bir API çağrısı, veritabanı güncelleme, bildirim gönderme), isteği kabul edin ve eşzamansız olarak işleyin. Erken yanıt vermek, aynı zamanda aşağı akış hizmetlerinizdeki geçici yavaşlamalara karşı dayanıklı olmanızı sağlar.

## İmzayı doğrulayın {#verify-signature}

Uç nokta URL'nizi öğrenen herkes oraya POST isteği gönderebilir. İmzalama sırrı, sunucunuzun Tuist'ten gelmeyen her şeyi reddetmesini sağlar.

Tuist her istek için şunları hesaplar:

```
signed_payload = "{timestamp}.{raw_request_body}"
signature      = HMAC-SHA256(signing_secret, signed_payload)
header         = "t={timestamp},v1={hex(signature)}"
```

Kendi tarafınızda doğrulamak için:

1. `Tuist-Signature` başlığını okuyun ve bunu `t=` (zaman damgası) ve `v1=` (onaltılık özet) kısımlarına bölün.
2. Zaman damgası **5 dakika** fazla uzaksa isteği reddedin. Bu *sınırlandırır* yeniden oynatma penceresini ancak tamamen kapatmaz — bunu aşağıdaki idempotentlik ile birleştirin.
3. `HMAC-SHA256(signing_secret, "{timestamp}.{raw_body}")` değerini yeniden hesaplayın ve bunu aşağıdaki özetle **sabit sürede**.
4. Teslimatları, yükün `id` değerine göre tekilleştirin (aynı zamanda `Tuist-Event-Id` başlığı olarak da sunulur). Yeniden denemeler arasında kararlıdır, bu nedenle zaten işlediğiniz kimlikleri kalıcı hale getirmek, yakalanan bir isteğin tolerans penceresi içinde yeniden oynatılmasını engeller ve yeniden denemede çift işlenmeye karşı korur.

> [!IMPORTANT] HAM GÖVDEYİ KULLANIN
> İmza, Tuist'in gönderdiği baytlar üzerinden hesaplanır. Web çerçeveniz doğrulamadan önce JSON'u yeniden ayrıştırır ve yeniden serileştirirse özet eşleşmez. Ham gövdeyi yakalayın (örneğin Rack'te `request.body.read`, Express'te ham `Buffer`) ve bunu doğrulayıcınıza iletin.

Node.js'de bir referans doğrulayıcı — alıcınızın yazıldığı dile göre aynı dört adımı (başlığı ayrıştır, zaman damgası kaymasını kontrol et, HMAC'i yeniden hesapla, sabit sürede karşılaştır) uyarlayın:

```javascript
import crypto from "node:crypto";

function verifyTuistSignature(rawBody, header, secret, toleranceSeconds = 300) {
  const parts = Object.fromEntries(
    header.split(",").map((kv) => kv.split("=", 2))
  );
  const timestamp = Number(parts.t);
  const signature = parts.v1;
  if (!timestamp || !signature) return false;

  const drift = Math.abs(Math.floor(Date.now() / 1000) - timestamp);
  if (drift > toleranceSeconds) return false;

  const expected = crypto
    .createHmac("sha256", secret)
    .update(`${timestamp}.${rawBody}`)
    .digest("hex");

  const a = Buffer.from(expected, "hex");
  const b = Buffer.from(signature, "hex");
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}
```

## Yeniden Denemeler {#retries}

Tuist, `2xx` olmayan bir durum döndüren, zaman aşımına uğrayan veya bağlanamayan her teslimatı yeniden dener. Takvim sabittir:

| Deneme | Göndermeden önceki bekleme |
| ------- | ------------------- |
| 1       | (anında)         |
| 2       | 1 dakika            |
| 3       | 5 dakika           |
| 4       | 30 dakika          |
| 5       | 2 saat             |
| 6       | 8 saat             |
| 7       | 24 saat            |

Uç noktanız saniye cinsinden bir `Retry-After` başlığı ile `429 Too Many Requests` yanıtı verdiğinde, Tuist tekrar denemeden önce o kadar bekler (başlık yoksa 10 dakikaya kadar veya 1 dakika) ve bu bekleme yedi denemeden biri olarak sayılmaz. 30 böyle beklemenin ardından `429` yanıtları yukarıdaki takvimi izler.

Yedinci deneme başarısız olduktan sonra, teslimat kalıcı olarak başarısız olarak işaretlenir. Her deneme gönderildiği zaman damgası ile imzalandığından, yeniden oynatma koruma pencereniz yeniden denemelerde de geçerli olmaya devam eder — pencereyi genişletmenize gerek yoktur.

## Teslimatları inceleyin {#inspect-deliveries}

Şuradan bir uç nokta açın **Webhook'lar** sayfasına giderek teslimat geçmişini görebilirsiniz. Detay sayfasında şunlar yer alır:

- Bir **özet kartı** hedef URL, maskelenmiş imzalama sırrı, abone olunan olaylar ve oluşturulma tarihi ile
- Bir **teslimat grafiği** seçili zaman aralığına göre kümülatif toplamları ve hata sayısını gösteren
- Bir **olay tablosu** durum, olay türü veya olay kimliğine göre filtreleyebileceğiniz

![Özet kartını ve olay teslimatları grafiğini gösteren bir webhook uç noktası detay sayfası](/images/guides/integrations/webhooks/endpoint-detail.png)

Bir olaya tıklayarak o denemeye ait tam isteği ve yanıtı görebilirsiniz - Tuist'in gönderdiği tam payload, başlıklar, upstream durum kodu ve yanıt gövdesi. Bu, sunucunuzun gördüğü verilerin aynısıdır; bu da onu imza doğrulama uyumsuzluğunu veya bir 5xx upstream hatasını ayıklamanın en hızlı yolu yapar.

![Özeti, istek başlıklarını, gövdesini ve upstream yanıtını gösteren bir webhook olayı detay sayfası](/images/guides/integrations/webhooks/event-detail.png)

Teslimat kayıtları, bir entegrasyonda hata ayıklarken geçmişe bakabilmeniz için süresiz olarak saklanır. Downstream sisteminiz kalıcı kopyalara ihtiyaç duyuyorsa (örneğin uyumluluk için), teslimatları gerçekleştiği anda kendi altyapınızda yakalayın.

## Bir uç noktayı döndürme veya silme {#rotate-or-delete}

Her iki işlem de uç nokta satırındaki kebab menüsünde ve uç noktanın detay sayfasında bulunur:

- **Sırrı döndür** - yeni bir imzalama sırrı oluşturur ve bunu yalnızca bir kez gösterir. Mevcut tüketiciler siz onları güncelleyene kadar doğrulamada başarısız olur, bu nedenle döndürme işlemini bir deploy ile birlikte planlayın.
- **Uç noktayı sil** - uç noktayı kaldırır ve teslimatı durdurur. Daha önce kaydedilmiş teslimat denemeleri, standart saklama süresi dolana kadar saklanır.

## Güvenlik notları {#security}

- Uç nokta URL'leri HTTPS olmalıdır. Tuist, düz metin hedeflere teslimat yapmayı reddeder.
- Tuist, her teslimattan önce hedef ana bilgisayar adını çözer ve loopback, RFC1918, link-local, ULA ve cloud-metadata adreslerini (`169.254.169.254`, `fd00::/8`, …). Bu, yanlış yapılandırılmış bir webhook'un Tuist sunucunuzu çalıştıran ana bilgisayarı taramak veya ona saldırmak için kullanılmasını engeller.
- Uç nokta URL'si ve imzalama sırrı saklanırken şifrelenir. Bearer kimlik bilgileri olarak GDPR/CCPA veri dışa aktarımlarından hariç tutulurlar.
- İmzalama sırrı tam olarak yalnızca bir kez gösterilir. Ona bir şifre gibi davranın: onu repoda değil, secret manager'da saklayın.
