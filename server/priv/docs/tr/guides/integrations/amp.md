---
{
  "title": "Amp",
  "titleTemplate": ":title | Entegrasyonlar | Kılavuzlar | Tuist",
  "description": "Tuist otomasyon olaylarını, örneğin bir testin kararsız hale gelmesini, bunları inceleyen ve harekete geçen uzun ömürlü bir Amp iş parçacığına gönderin."
}
---
# Amp {#amp}

[Amp](https://ampcode.com) iş parçacıkları webhook'ları alabilir. Bir Tuist otomasyonunu birine yönlendirin; otomasyon her tetiklendiğinde, örneğin bir test kararsız hale geldiğinde, elinde test, proje ve gösterge paneli bağlantısıyla uzun ömürlü bir iş parçacığı uyanır. İş parçacığına her olayla ne yapacağını siz söylersiniz: testin geçmişini inceleyin, yeni bir iş parçacığında düzeltme açın, ekibinizin [Space](https://ampcode.com/docs/spaces)  veya Slack'e, ya da sadece sürekli güncellenen bir liste tutun.

Herhangi bir alıcıda olduğu gibi aynı imzalı <.localized_link href="/guides/integrations/webhooks">webhook'ları</.localized_link> kullanır ve imzayı doğrulayıp her olayı iş parçacığında bir mesaja dönüştüren küçük bir Amp eklentisiyle birlikte gelir.

## Kurulum {#setup}

Şunlara sahip bir Amp çalışma alanına ihtiyacınız var: [orbs](https://ampcode.com/docs/orbs) ve Tuist hesabınızda webhook'ları ve <.localized_link href="/guides/features/automations">Otomasyonları</.localized_link> yönetme izni.

1. **Eklentiyi yükleyin.** Tek bir dosya, [`tuist-webhooks.ts`](https://github.com/tuist/tuist/blob/main/.amp/plugins/tuist-webhooks.ts). Bir iş parçacığında Amp'e şunu sorun:

   > <https://raw.githubusercontent.com/tuist/tuist/main/.amp/plugins/tuist-webhooks.ts> dosyasını çalışma alanı eklentilerimize ekle.

   Yalnızca kendiniz için yüklemek isterseniz bunun yerine "my personal plugins" diyerek isteyin veya yalnızca orada kullanmak için dosyayı bir depoda `.amp/plugins/tuist-webhooks.ts` olarak kaydedin. Eklenti, bir iş parçacığı onu dinlemesini isteyene kadar hiçbir şey yapmaz.

2. **Tuist MCP sunucusunu iş parçacığına bağlayın.** Şunu ekleyin: [Tuist MCP sunucusunu](/guides/features/agentic-coding/mcp) Amp'e ekleyin ve Tuist hesabınızı ve projeyi yöneten biri olarak oturum açın. İş parçacığı bunu sizin için Tuist'i kurmak ve daha sonra her testi incelemek için kullanır.

3. **İş parçacığından dinlemesini isteyin.** Bir orb iş parçacığı başlatın (kullanıyorsanız Space'inizde) ve hangi hesabı ve projeyi izleyeceğini ve her olayla ne yapacağını söyleyin, örneğin:

   > acme/app içindeki kararsız testleri dinle. Kararsız hale gelen her test için Tuist MCP sunucusuyla son çalıştırmalarına bak ve eğer neden kodumuzdaysa, düzeltmek için bir iş parçacığı başlat. Her durumda Space'e tek satırlık bir özet gönder.

   İş parçacığı, hesabınızla eklentinin `tuist_webhooks_listen` aracını çağırır. Eklenti, o iş parçacığı için bir webhook URL'si kaydeder, bir imzalama gizli anahtarı oluşturur ve Tuist MCP sunucusu aracılığıyla her ikisiyle de bir Tuist webhook uç noktası oluşturarak şuna abone olur: **automation.triggered** ve **automation.recovered**. URL veya gizli anahtar iş parçacığında görünmez. İş parçacığı ardından şunu içeren bir otomasyon oluşturur: **Webhook gönder** uç noktası için eylemi (`create_automation_alert`) ekler veya sizinle onayladıktan sonra eylemi mevcut bir otomasyona ekler. Testleri sessize alan veya atlayan eylemleri eklemeden önce sorar.

Bunun yerine Tuist'i manuel olarak kurmak için, iş parçacığından bir hesap adlandırmadan dinlemesini isteyin. Şunu gösterir: **Tuist webhook URL'sini kopyala** düğmesini mesaj kutusunun üzerinde gösterir; URL'yi bir parola gibi ele alın. Hesabınızda şunu açın: **Webhook'lar**, tıklayın **Uç nokta ekle**, URL'yi yapıştırın ve **automation.triggered** ve **automation.recovered**. Tuist'in bir kez gösterdiği imzalama gizli anahtarını, `TUIST_WEBHOOK_SECRET` adlı bir Amp gizli anahtarı olarak projenin veya kişisel [ayarlar](https://ampcode.com/docs/orbs/handling-secrets) tartışma dizisinde asla yanıtlamayın. Ardından, Tuist hesabında **Otomasyonlar**, altındaki projeleri kontrol edin **Nerede**, tıklayın **Eylem ekle → Webhook gönder** otomasyonunda açın ve uç noktayı seçin; şunun altına ekleyin: **Kurtarma**  da ekleyin ki bir test iyileştiğinde haberdar olun. Eklenti, imzası doğrulanmayan her isteği reddeder.

Bundan sonra, otomasyon bir test için tetiklendiğinde veya kurtarıldığında, ileti dizisi şu gibi bir mesaj alır:

```text
Tuist automation "Flaky test detection" triggered for AppTests/LoginTests/testRetry in acme/app.
```

ardından olayın JSON biçimindeki ayrıntıları gelir: türü ve `id`, otomasyon, test senaryosu kimliği ve test senaryosunun pano `url`.

Bunun yerine, hesapta kararsız olarak işaretlenen her teste, kimin işaretlediğine bakılmaksızın, tepki vermek için uç noktayı şuna abone yapın: **test_case.updated**. Eklenti yalnızca bir testi kararsız olarak işaretleyen güncellemeleri iletir. Yalnızca birine abone olun: ikisine de abone olursanız, Webhook gönder eylemi olan bir otomasyon tarafından işaretlenen bir test iki kez gelir.

## Bilmeniz gerekenler {#good-to-know}

- **İleti dizisini koruyun.** Dinleyen ileti dizisini arşivlemek iletimini duraklatır ve siz geri yükleyene kadar URL'sinin olayları kabul etmesini engeller. Alan içindeki ileti dizileri ertelenemez, bu nedenle ileti dizisi orada görünür kalır.
- **Her ileti dizisinin kendi URL'si vardır.** Başka bir ileti dizisini dinlemeye ayarlamak ona yeni bir URL verir; olayları oraya taşımak için Tuist uç noktasını güncelleyin. Amp'teki tetikleyici ayarlarından eski ileti dizisinin webhook'unu silin.
- **Hacim.** Bir Amp webhook'u 10 olaylık bir patlamayı, ardından dakikada 10 olayı kabul eder. Meşgul olduğunda `Retry-After` ile `429` yanıtı verir ve Tuist, teslimatın yeniden deneme sayısını tüketmeden yeniden denemeden önce bu süre kadar bekler. **Mevcut eşleşmelere uygula** seçeneğini yoğun bir projede etkinleştirmek aynı anda birçok olayı kuyruğa alabilir; bunlar takip eden dakikalar içinde gelir.
- **Teslimat en az bir kez yapılır.** Tuist yeniden denerken olayın `id`'sini yeniden kullanır ve eklenti zaten işlediği kimlikleri atlar.
- **Olay ayrıntıları.** İleti dizisi test günlüklerini değil, tanımlayıcıları ve bir bağlantıyı alır. Çalıştırmaları, hataları ve geçmişi okuyabilmesi için <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP sunucusunu</.localized_link> ileti dizisine bağlayın.
