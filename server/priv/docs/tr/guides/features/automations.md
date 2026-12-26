---
{
  "title": "Otomasyonlar",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "Kuruluşunuzun projelerinde, ekibinizi hatalar, önizlemeler ve gerilemeler konusunda bilgilendirmek veya kararsız testler iyileşene kadar onları karantinaya almak için kurallar oluşturun."
}
---
# Otomasyonlar {#automations}

Aç **Otomasyonlar** kuruluşunuzun kenar çubuğunda, projeler arası kuralları yönetmek için. Tek bir kural, bir uygulamanın derlemelerini diğeriyle karşılaştırmadan, iki uygulamadan herhangi biri yavaşladığında ekibinizi bilgilendirebilir. Tuist her projeyi kendi temel değeri, iyileşme durumu ve geçmişiyle ayrı ayrı değerlendirir.

## Kural oluşturun {#create-a-rule}

Örneğin, CI derlemeleri yavaşladığında ekibinizi bilgilendirmek için:

1. Seçin **Otomasyon ekle** ve `Slow CI builds` gibi bir ad girin.
2. Altında **Ne zaman**, seçin **Derleme süresi**. Metriği p90, sapmayı %20, kayar pencereyi 100 derleme ve ortamı **CI**. Tuist, son 100 uygun derlemeyi önceki 100 derlemeyle karşılaştırır.
3. Altında **Nerede**, seçin **Seçili projeler** ve bir veya daha fazla proje seçin. Şunu seçin: **Tüm projeler** eğer kuralın daha sonra oluşturduğunuz her projeyi de kapsaması gerekiyorsa.
4. Altında **Ne**, seçin **Eylem ekle → Slack bildirimi gönder**, ardından **Kanal seçin** ve <.localized_link href="/guides/integrations/slack">Slack</.localized_link> kanalını yetkilendirin. Ayrıca şunu seçebilirsiniz: **Webhook gönder** ve `automation.triggered` olayına abone olmuş bir hesap <.localized_link href="/guides/integrations/webhooks#automation-events">webhook uç noktası</.localized_link> seçin.
5. Derlemeler normale döndüğünde ekibi bilgilendirmek için **İyileşme**, bölümünü etkinleştirin ve bir iyileşme eylemi ekleyin. Webhook için `automation.recovered` olayına abone olmuş bir uç nokta seçin.
6. Seçin **Oluştur**. Kullanın **Filtrele → Proje** her uygulama için hangi kuralların geçerli olduğunu kontrol etmek için.

Birini e-postayla bilgilendirmek için **Eylem ekle → E-posta gönder** ve bir üyeyi Tuist kullanıcı adıyla seçin. Her ek alıcı için yeni bir eylem ekleyin. Tuist her eşleşme için ayrı bir e-posta gönderir ve teslimattan önce üyeliği yeniden kontrol eder. Şu seçenek altında e-postayı da seçebilirsiniz **İyileşme** sinyal bunu desteklediğinde.

## Bir sinyal seçin {#choose-a-signal}

Altında seçtiğiniz sinyal **Ne zaman** hangi koşulların, eylemlerin ve kurtarma seçeneklerinin görüneceğini belirler.

### Kurumsal harcama {#organization-spend}

Seçin **Harcama** kuruluş genelindeki tüm ürünleri veya tek bir ürünü izlemek için. Şunu seçin: **Gerçek harcama** şimdiye kadarki kullanım için veya **Tahmini harcama** mevcut faturalandırma döngüsünün sonunda bir tahmin almak için. USD cinsinden bir eşik girin ve şu seçenek altında e-posta, Slack veya bir webhook seçin **Ne**. Finans birimine ulaşmak için **E-posta gönder → Faturalandırma iletişim kişisi**. Tuist, hesabın mevcut faturalandırma adresini kullanır. Kuruluş kullanım kotalarını paylaştığı için proje seçimini atlayabilirsiniz.

Tuist saatlik olarak kontrol eder ve her faturalandırma döngüsü başına kural başına bir bildirim gönderir. Bir bildirimden sonra eşiği düzenlemek, o döngüde başka bir bildirim tetiklemez. Yenilemeden sonraki ilk 24 saat boyunca Tuist, geç kullanım raporları için önceki döngünün gerçek harcamasını da kontrol eder.

Örneğin, erken uyarı için tahmini çalıştırıcı harcamasını 500$ olarak ayarlayın. Tuist, bir projeksiyon yapmak için yeterli veriyi bekler. Uyarı kullanımı durdurmaz. Tahminler, dahil edilen kotalardan sonra ve ön ödemeli kredilerden önce yayınlanan oranları kullanır, bu nedenle faturanız farklı olabilir.

### Proje olayları {#project-events}

Seçin **Derleme başarısız oldu** veya **Test çalıştırması başarısız oldu** her başarısızlık hakkında ekibi bilgilendirmek için veya **Önizleme yayınlandı** test kullanıcılarına yeni bir derlemenin hazır olduğunu bildirmek için. Bu olaylar e-posta, Slack bildirimi veya webhook'u anında gönderir. Bunların bir eşiği veya kurtarma eylemi yoktur: başarılı bir derleme, başarısız bir derleme için kurtarma bildirimi değildir.

### Proje gerilemeleri {#project-regressions}

Bir metrik kötüleştiğinde e-posta, Slack bildirimi veya webhook göndermek için yüzde sapması kullanın. Örneğin:

- **Derleme süresi** veya **Test çalıştırması süresi**: ortalama, p50, p90 veya p99 süresindeki artışları izleyin. Benzer çalıştırmaları karşılaştırmak için şema veya ortama göre filtreleyin. **Test çalıştırması süresi** tek bir testi değil, tüm çalıştırmayı ölçer.
- **Önbellek isabet oranı**: özellik dallarındaki beklenen ıskalamaları hariç tutmak için `main` dalındaki düşüşü izleyin. Dalın karşılaştırılacak iki tam derleme penceresine sahip olması için yeterince küçük bir pencere seçin.
- **Bundle boyutu**: bir dal seçin ve kurulum veya indirme boyutunu önceki bundle ile karşılaştırın. Tek bir uygulamayı izlemek için bir bundle adı belirtin.

Yeni bir kural gerileme başına bir kez tetiklenir. Tuist eşiğin altında bir sapma ölçtükten sonra tekrar tetiklenebilir. Eksik veri kurtarma sayılmaz. Etkinleştirme **İyileşme** bu noktada bir bildirim ekler; bir sonraki gerilemeyi algılamak için gerekli değildir.

### Bireysel testler {#individual-tests}

Bir test metriği için karşılaştırma, eşik ve pencere seçin. E-posta, Slack bildirimi veya webhook gönderebilir ya da testin durumunu şu şekilde değiştirebilirsiniz **Sessiz**, **Atlandı** veya **Etkin**. CI'ın kilidini açmak için bir durum değişikliğine güvenmeden önce çalıştırıcınızın karantina desteğini kontrol edin.

- **Kararsız çalıştırmalar** kararsız çalıştırmaları sayar; **Kararsızlık oranı** yüzdelerini ölçer. Örneğin, bir testi kararsız olarak işaretleyin ve yedi gün içinde iki kararsız çalıştırmadan sonra onu sessize alın. Altında **İyileşme**, seçin **Yeni kararsız çalıştırma yok** 14 gün boyunca bekleyin, ardından testin işaretini kaldırın ve tekrar etkinleştirin. Yalnızca kararsız işaretini kaldırmak, susturulmuş bir testi serbest bırakmaz.
- **Test güvenilirliği** varsayılan daldaki güvenilirliği ölçer. %90'ın altına düşerse ekibi bilgilendirin, ardından belirli bir pencere süresi geçtikten sonra bir kurtarma mesajı göndermek için **Yeni başarısız çalıştırma yok**.
- **Test süresi** bir testin ortalama, p50, p90 veya p99 süresini ölçer. p90 10 saniyeyi aştığında test sahibini bilgilendirin ve kullanmak için **Koşul düzeldiğinde** kurtarma penceresi boyunca sınırın altında kalana kadar beklemek için. Bu sinyal kararsız etiketleri sunmaz.

Varsayılan olarak, koşula zaten uyan testler, iyileşip tekrar uymadıkları sürece hiçbir işlem almaz. Bir **tek proje**, eşleşme sayısını inceleyin ve seçin **Mevcut eşleşmelere uygula** bu testler için de işlemleri bildirimler dahil olmak üzere bir kez çalıştırmak üzere. Bu seçim düzenleme geçmişine kaydedilir ve formu bir sonraki açışınızda sıfırlanır.

Bir metriğe değil bir değişikliğe yanıt vermek için **Test güncellendi** ve izlenecek olayları seçin. Örneğin, biri bir testi kararsız olarak işaretlediğinde bir webhook gönderin. Proje olayları gibi, bu değişikliklerin de kurtarma penceresi yoktur. İşaretin ne zaman kaldırıldığını duymak için **Kararsız işareti kaldırıldı** olay olarak seçin.

## Mevcut kuralları bulun ve düzenleyin {#existing-rules}

Mevcut proje otomasyonları, genişletene kadar orijinal projelerinde kalır **Nerede**. Eski proje ayarları bağlantıları filtrelenmiş listeyi açar ve eski ayrıntı bağlantıları hala o projenin geçmişini açar. Yinelenen bir kural oluşturmadan önce ada göre arayın veya proje, sinyal veya işleme göre filtreleyin.

Şurada: **Projeler** sütununda bir proje adı seçin veya açın **Tüm projeler** ve bir proje seçin. Mevcut yapılandırmasını ve **Düzenleme geçmişi** kuralı kimin değiştirdiğini görmek için inceleyin. Düzenlerken, değiştirmek istediğiniz bölümü genişletin ve seçin **Kaydet**. Listeyi filtrelemek bir düzenlemeyi kısıtlamaz: paylaşılan bir kuralı değiştirmek, devre dışı bırakmak veya silmek tüm projelerini etkiler.

Mevcut regresyon uyarıları, taşındıklarında 24 saatlik bekleme sürelerini korurlar **Otomasyonlar**. Bir kural taşınana kadar, onu projenin **Ayarlar → Bildirimler**. Zamanlanmış <.localized_link href="/guides/integrations/slack#project-reports">Slack raporları</.localized_link> proje bildirim ayarlarında kalır.
