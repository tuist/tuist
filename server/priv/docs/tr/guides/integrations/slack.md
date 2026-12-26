---
{
  "title": "Slack",
  "titleTemplate": ":title | Entegrasyonlar | Kılavuzlar | Tuist",
  "description": "Slack için Tuist entegrasyonunu nasıl kullanacağınızı öğrenin."
}
---
# Slack için Tuist entegrasyonu {#slack}

Tuist'in Slack entegrasyonu, derleme, test ve paket içgörülerini doğrudan kanallarınıza yansıtır. İzlemeyi ekibinizin hatırlaması gereken bir görev olmaktan çıkarıp kendiliğinden gerçekleşen bir sürece dönüştürür. Örneğin, ekibiniz derleme performansı, önbellek isabet oranları veya paket boyutu trendlerinin günlük özetlerini alabilir ve önemli bir metrik kötüye gittiğinde veya bir test kararsız hale geldiğinde anında uyarılar alabilir.

Bu sayfa, entegrasyonun ne yaptığını, kanal bazında nasıl kurulacağını ve Tuist'in verilerinizi nasıl işlediğini açıklar. Tuist'in üçüncü taraf verilerini nasıl topladığı, yönettiği ve depoladığına ilişkin ayrıntılar için [gizlilik politikamıza](https://tuist.dev/privacy).

## Entegrasyonun çalışma şekli {#how-it-works}

Tuist, Slack'in [Incoming Webhooks](https://docs.slack.dev/messaging/sending-messages-using-incoming-webhooks) aracılığıyla bildirimleri Slack'e gönderir. Entegrasyon yalnızca `incoming-webhook` kapsamını ister. Her bildirim hedefi (proje raporu, uyarı kuralı, kararsız test uyarısı, otomasyon eylemi), kurulum sırasında seçtiğiniz tek bir Slack kanalına karşılık gelir. Slack kanal başına bir webhook URL'si oluşturur ve Tuist mesajları iletmek için bunu depolar.

Tuist, çalışma alanınızdan mesajları, üye listelerini veya başka herhangi bir veriyi asla okumaz. Entegrasyon yalnızca açıkça yetkilendirdiğiniz kanallara bildirim yazar.

## Kurulum {#setup}

### Proje raporları {#project-reports}

Proje raporları, projenizin derleme, test ve önbellek metriklerinin günlük bir özetini seçtiğiniz bir Slack kanalına iletir.

1. Tuist panelinde projenizin bildirim ayarlarını açın.
2. Tıklayın **Slack kanalı seç** ve Tuist'in gönderi yapmasını istediğiniz çalışma alanını ve kanalı seçin. Slack, `incoming-webhook` kapsamını yetkilendirmenizi ve tek bir kanal seçmenizi isteyecektir.
3. Günlük raporun gelmesini istediğiniz haftanın günlerini ve günün saatini seçin.

![Slack rapor yapılandırmasıyla bildirim ayarlarını gösteren bir görsel](/images/guides/integrations/slack/notifications-settings.png)

Yapılandırıldıktan sonra, Tuist seçilen kanala otomatik günlük raporlar gönderir:

<img src="/images/guides/integrations/slack/report.png" alt="An image that shows a Slack report message" style="max-width: 500px;" />

> [!NOTE] ÖZEL KANALLAR
> <!-- -->
> Özel bir kanala gönderi yapmak için önce Slack içinde kanalı açın ve yetkilendirme adımı sırasında entegrasyonun görebildiği kanallar listesine ekleyin.
> <!-- -->

### Uyarı kuralları {#alert-rules}

<.localized_link href="/guides/features/automations#create-a-rule">Otomasyonlar</.localized_link> kullanarak daha yavaş derlemeler veya test çalıştırmaları, daha düşük önbellek isabet oranları veya daha büyük paketler için Slack uyarıları gönderin. Altında **Ne**, ekleyin **Slack bildirimi gönder** ve hedef kanalı yetkilendirin. Altına ayrı bir Slack eylemi ekleyin **Kurtarma** metrik normale döndüğünde bir mesaj almak istiyorsanız.

Yalnızca varsayılan dalınızın önbelleği doldurduğu durumlarda, önbellek isabet oranı uyarısını varsayılan dalınızla sınırlandırmak faydalıdır. Düşük seviyeli bir modülü değiştiren pull request dalları meşru olarak önbelleği ıskalar ve bunları dahil etmek, uyarının beklenen gerilemelerde tetiklenmesine neden olur.

Önbellek isabet oranı uyarısı yalnızca adil bir şekilde karşılaştırabileceği pencereleri karşılaştırır. Her iki pencerenin de kayan pencere boyutu kadar çalıştırma içermesi gerekir ve iki pencereden yalnızca birinde görünen bir önbellek veri kaynağı her ikisinden de çıkarılır. Bu nedenle, henüz kayan pencere boyutunun iki katı kadar çalıştırma biriktirmemiş bir dal veya hiçbir şeyle eşleşmeyen bir dal adı kuralı asla tetiklemez. Bir kuralı düşük trafiğe sahip bir dalla sınırlandırıyorsanız, kayan pencereyi dalın doldurabileceği kadar küçük tutun.

Bir uyarı tetiklendiğinde, Slack kanalınızda buna benzer bir mesaj alırsınız:

<img src="/images/guides/integrations/slack/alert.png" alt="An image that shows a Slack alert message" style="max-width: 500px;" />

> [!NOTE] BEKLEME SÜRESİ
> <!-- -->
> Yeni regresyon otomasyonları bir kez tetiklenir ve yalnızca metrik düzeldikten sonra tekrar tetiklenir. Etkinleştirin **Kurtarma** bu gerçekleştiğinde ayrı bir mesaj göndermek için. Mevcut uyarı kuralları Otomasyonlar'a taşındığında 24 saatlik bekleme sürelerini korur. Kuralları hala şu bölümde düzenleyebilirsiniz **Ayarlar → Bildirimler** taşınana kadar.
> <!-- -->

### Kararsız test uyarıları {#flaky-test-alerts}

Kararsız test uyarıları, Tuist yeni bir kararsız test tespit ettiği anda tetiklenir ve ekibinizi etkilemeden önce test kararsızlığını yakalamanıza yardımcı olur.

Şurada **Otomasyonlar**, bölümüne gidin ve **Otomasyon ekle**. Altında **Ne zaman**, seçin **Kararsız çalıştırmalar** ve bir eşik ile pencere belirleyin. Altındaki projeleri seçin **Nerede**. Altında **Ne**, ekleyin **Slack bildirimi gönder** ve bir kanal seçin. Ekleyin **Kararsız olarak işaretle** testi ayrıca işaretlemek istiyorsanız.

Bir test kararsız hale geldiğinde ve eşiğinizi karşıladığında, test senaryosunu incelemek için doğrudan bir bağlantı içeren bir bildirim alırsınız:

<img src="/images/guides/integrations/slack/flaky-test-alert.png" alt="An image that shows a Slack flaky test alert message" style="max-width: 500px;" />

### Yavaş test uyarıları {#slow-test-alerts}

Yavaş test uyarıları, tek bir test senaryosu belirlediğiniz bir süreden daha yavaş hale geldiğinde sizi bilgilendirir, böylece yavaş testler için Test Senaryoları tablosunu kontrol etmenize gerek kalmaz.

Bir tane oluşturmak için hesabınızın **Otomasyonlar**, bölümüne gidin ve **Otomasyon ekle**, düğmesine tıklayın, **Ne zaman** altından **Test süresi**. seçeneğini seçin.

- **Şunları yapılandırabilirsiniz:**: İstatistik
- **Test senaryosunun çalıştırma sürelerinin ortalaması, p50, p90 veya p99 değeri.** Karşılaştırma **ve**: Saniye
- **Örneğin, 10 saniyeden büyük veya eşit.**: İstatistiğin hesaplandığı takvim penceresi, örneğin `30d`.
- **Eylemler**: A **Slack bildirimi gönder** eylemi varsayılan olarak eklenir. Ayrıca testi susturabilir veya atlayabilirsiniz.

Süreler, Test Senaryoları tablosundakiyle aynı şekilde, her dalda CI ve yerel çalıştırmalar üzerinden hesaplanır. Bir test senaryosunun ölçülebilmesi için pencere içinde en az beş çalıştırmaya ihtiyacı vardır. Her test senaryosu, eşiği aştığında bir kez tetiklenir; şununla **Kurtarma** etkinleştirildiğinde, test kurtarma penceresi boyunca tekrar eşiğin altına düştüğünde otomasyon yeniden silahlanır (ve kurtarma eylemlerini çalıştırır).

### Gruplandırılmış mesajlar {#grouped-messages}

Bireysel test senaryoları için, **Slack bildirimi gönder** varsayılan olarak eşleştiği anda test başına bir mesaj gönderir. Aynı anda birçok test eşleştiğinde, örneğin aynı test çalıştırmasından birkaç kararsız test, eylemin **İletim** ayarını **Gruplandırılmış** bunun yerine ayarlayın. Proje olayları ve regresyonlar her zaman anında bildirim gönderir.

Tuist, otomasyonun ilk eşleşmesinden sonra 5 dakika bekler ve bu süre içinde otomasyonun eşleştiği her test senaryosuyla kanala tek bir mesaj gönderir. Mesajda otomasyon ve proje adlandırılır, ardından test senaryoları modüle göre listelenir; her birinin yanında bir bağlantı ve kararsız olarak algılanma, sessize alınma veya eşiğinden daha yavaş olma gibi durumu bulunur. Toparlanan test senaryoları, modülleri altında diğerleriyle birlikte listelenir. Bunun yerine günde bir mesaj almak için **İletim** ayarını **Günlük**. Tuist ardından aynı mesajı, projenin [Slack raporu](#project-reports) zamanlamasına göre veya projenin bir zamanlaması yoksa UTC'ye göre, otomasyonun bir öncekinden bu yana eşleştiği her test senaryosuyla birlikte gönderir. Gruplandırılmış ve günlük eylemler kendi zamanlamalarını korur: tetikleyicilerini gruplandıran ve toparlananları aynı kanala günlük olarak gönderen bir otomasyon, tetiklenen testleri 5 dakika içinde, toparlananları ise 09:00'da paylaşır. Bir eylemin teslimat şeklini değiştirdiğinizde, hala bekletmekte olduğu test senaryoları düşürülmek yerine yeni teslimat şekliyle gönderilir. Mesaj şablonu yerine, gruplandırılmış veya günlük bir eylem bir **Test satırı şablonu** her testin satırı için bulunur. Aynı değişkenlerin yanı sıra `{{event}}` (teste ne olduğunu) alır ve varsayılan olarak `*<{{test_case.url}}|{{test_case.name}}>*  has been {{event}}` şeklindedir; bu, test senaryosunun adının kalın bir bağlantı olarak ve ardından ona ne olduğunun gelmesi anlamına gelir.

## Entegrasyonun bağlantısını kesme {#disconnect}

Bir bildirimi durdurmak için Tuist panonuzdaki rapordan, uyarı kuralından veya otomasyon eyleminden yapılandırılmış Slack kanalını kaldırın. Tuist'in erişimini tamamen iptal etmek için webhook entegrasyonunu Slack içinden şu yol izlenerek kaldırın: **Ayarlar ve yönetim → Uygulamaları yönet**.
