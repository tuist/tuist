---
{
  "title": "Anlık Görüntüler",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "Xcode ve Gradle projelerinde görsel gerilemeleri yakalayın: Tuist anlık görüntü resimlerinizi saklar, her pull request'i taban çizgisiyle karşılaştırır ve değişiklikleri panodan veya pull request'ten onaylamanıza ya da reddetmenize olanak tanır."
}
---
# Anlık Görüntüler {#snapshots}

> [ÖNEMLİ]
> **Yalnızca davetliler**
>
> Anlık Görüntüler şu anda yalnızca davetlilere açıktır. [İletişime geçin](mailto:contact@tuist.dev) veya [Discord topluluğu](https://discord.gg/VDX5Tq8x99) üzerinden hesabınız için erişim talep edin.

Anlık görüntü testleri kullanıcı arayüzünüzü resimlere dönüştürür ve görsel gerilemeleri yakalamak için bunları referans resimlerle karşılaştırır. Bu referans resimleri deponuza commit etmek yerine, her test çalıştırmasının oluşturduğu resimleri Tuist'e yüklersiniz. Tuist bunları bir **taban çizgisiyle**, karşılaştırır, panoda neyin değiştiğini gösterir ve biri değişiklikleri onaylayana kadar çalıştırmayı başarısız sayar.

- Git'te referans resim olmadığından checkout'lar küçük kalır ve kimse PNG dosyalarında çakışmaları çözmez.
- İnceleyiciler değişiklikleri kodun yanında görür: yan yana, diff olarak veya wipe ya da onion skin kaplaması ile.
- Değişiklikler panoda veya pull request üzerinde onaylanır ya da reddedilir ve onay, dal birleştirildiğinde yeni taban çizgisi haline gelir.

## Nasıl çalışır {#how-it-works}

1. Testleriniz, örneğin her SwiftUI veya Compose önizlemesinin resmini oluşturur.
2. Tuist CLI veya Gradle eklentisi bunları bir **anlık görüntü derlemesi** olarak yükler.
3. Tuist taban çizgisini seçer: dalınızın ayrıldığı commit'teki varsayılan dal derlemesi.
4. Her resim taban çizgisiyle karşılaştırılır ve değiştirildi, eklendi, kaldırıldı veya değiştirilmedi olarak işaretlenir.
5. Derleme bir sonuca varır:

| Sonuç | Çalıştırma | Ne zaman |
| --- | --- | --- |
| Taban çizgisi | Başarılı | Derleme varsayılan daldan yapıldığı için sonraki derlemeler onunla karşılaştırılır. İlgili sayfa, bu commit'in bir öncekine göre neleri değiştirdiğini gösterir. |
| Başarılı | Başarılı | Hiçbir resim değişmedi veya kaldırılmadı. Yeni resimler inceleme gerektirmez. |
| İnceleme gerekli | Başarısız | Resimler değişti veya kaldırıldı ve henüz kimse incelemedi. |
| Onaylandı | Başarılı | Birisi değişiklikleri onayladı. |
| Reddedildi | Başarısız | Biri değişiklikleri reddetti. |

Derlemeler bir **küme**, `ios-iphone` veya `android-phone` gibi. Her cihaz yapılandırması için bir küme kullanın, böylece farklı boyutlarda oluşturulan görseller asla birbirleriyle karşılaştırılmaz.

## Kurulum {#set-up}

Projeniz için entegrasyonu seçin:

<.home_cards>
  <.home_card
    title="Xcode"
    details="Snapshot every SwiftUI preview of an Xcode project with tuist xcodebuild test."
    link="/guides/features/snapshots/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Snapshot every SwiftUI preview of a Tuist generated project with tuist test."
    link="/guides/features/snapshots/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Snapshot every Compose preview, or upload what Paparazzi and Roborazzi record, with the Tuist Gradle plugin."
    link="/guides/features/snapshots/gradle"
/>
</.home_cards>

> [!İPUCU]
> **Tuist Runners ile en hızlı**
>
> <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> üzerinde, anlık görüntü dosyaları runner'ların kendi depolama alanında saklanır; böylece yüklemeler ve temel indirmeleri varsayılan depolama alanını beklemez. 5.000 görüntüden oluşan ilk temel, 46 saniye yerine yaklaşık 13 saniye sürer.

## Değişiklikleri panoda inceleyin {#dashboard}

Her snapshot derlemesinin **Testler → Snapshots** projenizin panosunda bir sayfası vardır. Derlemenin sonucunu, dalını, commit'ini, pull request'ini ve temelini gösterir ve görselleri duruma ile gruba göre listeler. İncelemek için **Değişiklikleri onayla** veya **Değişiklikleri reddet** seçeneklerini kullanarak derlemeyi inceleyin. İncelemeyi daha sonra değiştirebilirsiniz.

![İnceleme bekleyen bir snapshot derlemesi, değiştirilen bir görselin temeliyle yan yana gösterimi](/images/guides/features/snapshots/review.png)

Şunlar arasında geçiş yapın **Yan yana**, **Fark**, değişen pikselleri vurgular, **Kaydır**, temel ile yeni görsel arasında kayar ve **Soğan**, birini diğerine soldurur. Her görsel tam ekran açılabilir.

![Temel ile yeni görsel arasında kayan kaydırma modu](/images/guides/features/snapshots/wipe.png)

## Değişiklikleri pull request üzerinde inceleyin {#pull-request}

<.localized_link href="/guides/integrations/gitforge/github">GitHub uygulaması</.localized_link> yüklüyken, bir pull request'in her snapshot derlemesi `tuist/snapshots (<set>)` adında bir kontrol alır. Değişikliklerin incelenmesi gerekirken veya bir inceleyici bunları reddettikten sonra, kontrol başarısız olur ve zorunluysa birleştirmeyi engeller:

![Değişiklikler reddedildiği için snapshot kontrolünün başarısız olduğu pull request birleştirme kutusu](/images/guides/features/snapshots/github-pr-checks.png)

Kontrol, kümenin değiştirilen, eklenen ve kaldırılan görsellerini sayar ve panodaki derlemeye bağlanır. GitHub'dan ayrılmadan kontrolün sayfasından değişiklikleri onaylayın veya reddedin. Kontrol, inceleyicinin adıyla güncellenir ve reddedilen bir derleme daha sonra hala onaylanabilir.

![Değişiklikler reddedildikten sonra GitHub'daki snapshot kontrolü, onaylama düğmesiyle birlikte](/images/guides/features/snapshots/github-check-run.png)

Onaylamak testlerinizi yeniden çalıştırmaz: sadece kontrolü geçer. Aynı dalın sonraki derlemeleri, tam olarak aynı değişikliklere sahip oldukları sürece onayı korur; bu nedenle CI'ı yeniden çalıştırmak veya incelenen görsellere dokunmayan bir commit göndermek de kontrolü geçer. Görsellerde yapılacak başka herhangi bir değişiklik yeni bir inceleme gerektirir. Dal birleştirildiğinde, varsayılan dalın derlemesi yeni temel haline gelir.
