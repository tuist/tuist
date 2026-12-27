---
{
  "title": "Struo önbelleği",
  "titleTemplate": ":title · Önbellek · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist'in uzak önbelleği ile Struo eylem sonuçlarını geliştirici makineleri ve CI arasında paylaşın."
}
---
# Struo önbelleği {#struo-cache}

<a id="once-cache"></a>

Struo sonuçları yerel olarak yeniden kullanabilir, ancak bir geliştiricinin yerel önbelleği ekip arkadaşlarına veya yeni bir CI çalışanına ulaşmaz. Tuist, eşleşen işlerin yalnızca bir makinede çalıştırılması gerektiğini sağlayan paylaşımlı bir uzak önbellek sunar.

## Kurulum {#setup}

<.localized_link href="/guides/get-started/struo-project#connect-the-project">Struo ile Başlangıç</.localized_link> adımlarını tamamlayın, ardından deponuzun kök dizininde bulunan `struo.star` dosyasındaki önbellek bağlamasını kontrol edin:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(cache = {"provider": "tuist"})
```

Kimlik doğrulaması yapın: `struo auth login --provider tuist`. Herhangi bir Tuist yürütülebilir dosyası veya ek önbellek eklentisi gerekmez. Aynı sağlayıcı şunları destekler: [önbelleğe alınabilir betikler](https://struo.run/docs/guide/scripted/caching?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache) ve [grafik hedefleri](https://struo.run/docs/guide/graph?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache).

Yalnızca Struo tarafından önbelleğe alınabilir olarak bildirilen işler yeniden kullanılabilir. İşin bağımlı olduğu girdileri, çıktıları ve ortamı bildirin; uzak bir önbellek yapılandırmak, rastgele bir komutu yeniden üretilebilir hale getirmez.

## Paylaşımlı yeniden kullanımı doğrulayın {#verify-shared-reuse}

Eşleşen girdilere ve yapılandırmaya sahip iki makinede aynı önbelleğe alınabilir betiği veya grafik hedefini çalıştırın:

```bash
struo build MyApplication
```

İlk makine paylaşımlı önbelleği doldurur. Yerel önbelleği bu sonucu görmemiş ikinci bir makinede, bir isabet ve geri yüklenen çıktılar uzak yeniden kullanımı onaylar. Komutu yalnızca ilk makinede tekrarlamak, Tuist'in sonucu sağladığını değil, yerel bir önbellek isabetini gösterebilir.

## Önbellek etkinliğini inceleyin {#inspect-cache-activity}

Açın **Struo Önbelleği** Tuist projenizde eylem önbelleği isabetlerini, aktarımları, gecikmeyi ve verimi incelemek için. Bir çalıştırmanın **Önbellek** görünümünü açarak bildirilen eylem kararlarını ve içerik nesnesi etkinliğini inceleyin.

Eylem sonuçları ve içerik nesneleri farklı soruları yanıtlar: eksik bir eylem sonucu, Struo'nun işi yapması gerektiği anlamına gelirken, bir içerik nesnesi isteği bir girdi veya çıktıyı aktarır. Bir blob indirmeyi yürütülmüş bir eylem veya bir eylem önbellek isabeti olarak değerlendirmeyin.

Çalıştırmanın eylem grafiği ve yapılandırılmış hataları için bkz. <.localized_link href="/guides/features/build-insights/struo">Struo derleme içgörüleri</.localized_link>.

## Sürekli tümleştirme {#continuous-integration}

Kullanın `TUIST_TOKEN` veya şurada açıklandığı gibi Struo'nun headless OIDC oturum açma işlemini kullanın: <.localized_link href="/guides/integrations/continuous-integration#struo">Sürekli tümleştirmede Struo</.localized_link>. Kimlik bilgilerini `struo.star`.

hesabın <.localized_link href="/guides/features/cache#restrict-uploads-to-ci">önbellek yükleme politikası</.localized_link> kimlerin sonuç yayınlayabileceğini belirler. Salt okunur bir geliştirici, önbellek yazarı olmadan CI tarafından üretilen girdileri tüketebilir.

Bkz. [Struo'nun Tuist tümleştirmesi](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache#connection-recovery) bağlantı yeniden denemeleri ve sorun giderme için. Yeniden denemeler, kesintiye uğramış yüklemeleri devam ettirilebilir hale getirmez.
