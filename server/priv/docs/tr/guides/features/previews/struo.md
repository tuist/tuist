---
{
  "title": "Struo önizlemeleri",
  "titleTemplate": ":title · Önizlemeler · Tuist",
  "description": "Struo'nun yerel Tuist sağlayıcısı aracılığıyla Android, Apple simülatörü ve macOS uygulama önizlemeleri yayınlayın."
}
---
# Struo önizlemeleri {#struo-previews}

<a id="once-previews"></a>

[Struo](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-previews#publish-application-previews) uygulama derlemelerini Tuist'e yayınlayabilir, böylece ekip arkadaşları bir derlemeyi yerel olarak yeniden derlemeden deneyebilir. Kullanın [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) veya daha yeni bir sürümü ve artefakt alıcısına sahip bir Tuist sunucusu.

## Hedefi yapılandırın

<.localized_link href="/guides/get-started/struo-project">Struo ile başlayın</.localized_link> kılavuzunu tamamlayın, ardından çalışma alanının `struo.star` dosyasına artifact bağlamasını ekleyin. Sağlayıcı zaten önbelleğe alma için yapılandırılmışsa onu yeniden kullanın ve mevcut `use_infrastructure` çağrınıza `artifacts` seçeneğini ekleyin; çünkü Struo yalnızca bir tane kabul eder:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo auth login --provider tuist
struo artifact publish MyApplication --track review
```

Alıcı, bilinmeyen arayüzler de dahil olmak üzere tam kümeyi, üye bildirimlerini ve yükleri saklar. Desteklenen yerel arayüzler, projenin varsayılan görünürlüğü, erişimi ve dağıtımı kullanılarak önizlemelere eşzamansız olarak yansıtılır. Genel artefakt içerikleri, herkese açık projelerde bile gizli kalır. Bir makbuz, önizleme işlemenin tamamlandığını değil, artefakt depolamasını onaylar; URL'si projenin önizlemeler listesini açar.

## Uygun uygulamalar

Apple yansıması, macOS'te dışa aktarılan geçici imzalı macOS ve simülatör uygulamaları için `dev.struo.apple-install.v2` meta verilerini kabul eder. Fiziksel cihaz uygulamaları uygun değildir. Android yansıması, doğrulanmış bir imzaya sahip `dev.struo.android-install.v1` meta verilerini kabul eder. Struo, otomatik yayınlamayı yalnızca hata ayıklama imzalı, enstrümantasyon içermeyen APK'lar için onaylar. Bilinmeyen arayüzler, önizleme oluşturmadan artefakt olarak indirilebilir kalır. Android kurulum bağlantıları, yükler içerik özetleri altında saklansa bile bir `.apk` dosya adını korur.

## Derlemelerden sonra yayınlamayı etkinleştirin

Uygulamaları aynı `use_infrastructure` çağrısında listeleyin:

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
    publish_on_build = ["MyApplication"],
)
```

```bash
struo artifact publish MyApplication --allow-on-build
struo build MyApplication
```

Tüm istenen derlemeler başarılı olmalıdır. Otomatik yayınlama ayrıca tüm kapanış için üretici onayı ve bu makine, çalışma alanı, tam uç nokta, hedef ve kararlı Tuist projesi hedefi için yerel yetkilendirme gerektirir. İlke veya yetkilendirme olmadan herhangi bir artefakt yayınlama ağ isteği yapılmaz. Sıradan Struo derlemeleri, örtülü yayınlama yan etkilerinden arınmış kalır.

Aynı saklanan yayınlamanın yeniden oynatılması uzak makbuzu doğrular ve başka bir yüklemeyi önler. Bu, `tuist share` komutunun yinelenen derleme davranışından farklıdır..

## Saklama

Artefakt yayınlamaları barındırılan Tuist'te 30 gün sonra sona erer. Kendi kendine barındırılan örnekler `TUIST_APP_PREVIEW_RETENTION_DAYS` değişkenini kullanır; ayarlanmadan bırakılması bu aile için sona ermeyi devre dışı bırakır. Süresi dolmuş kayıtlar mezar taşı olarak kalır ve aynı niyetin yeniden oynatılmasıyla yeniden etkinleştirilemez. Mevcut `tuist share` imzalama, görünürlük ve dağıtım iş akışları değişmeden kalır.

Bakınız <.localized_link href="/guides/features/previews#run-a-preview">Önizleme çalıştırma</.localized_link> yayımlanan derlemeleri çalıştırma, erişim, izler ve README rozetleri için.

## Apple önizlemeleri

Uygun Apple simülatörü ve macOS önizlemeleri için, bkz. <.localized_link href="/guides/features/previews/run/macos">Tuist macOS yardımcı uygulaması talimatları</.localized_link>. Fiziksel cihaz uygulamaları Struo ile yayınlanmaya uygun değildir.
