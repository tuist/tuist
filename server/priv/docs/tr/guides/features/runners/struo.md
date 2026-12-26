---
{
  "title": "Struo uzak yürütme",
  "titleTemplate": ":title · Çalışanlar · Özellikler · Kılavuzlar · Tuist",
  "description": "Uygun Struo grafik komut eylemlerini Tuist'in Linux uzak yürütme çalışanlarında çalıştırın."
}
---
# Struo uzak yürütme {#struo-remote-execution}

<a id="once-remote-execution"></a>

Paylaşılan önbellek, başka bir makinenin zaten tamamladığı işin tekrarlanmasını önler. Uzak yürütme ayrıca uygun önbellek ıskalamalarını bilgisayarınızdan taşır: Struo, grafik komut eylemlerini Tuist'in tek kullanımlık Linux çalışanlarında zamanlar ve çıktılarını aynı proje önbelleği üzerinden alır.

> [!NOTE]
> Uzak yürütme şu anda yalnızca davetliler içindir. [Bize ulaşın](mailto:contact@tuist.dev) hesabınız için erişim talep etmek üzere.

> [!IMPORTANT]
> **Gereksinimler**
>
> - Uzak yürütmenin etkinleştirildiği ve kullanılabilir yürütme kapasitesine sahip bir Tuist hesabı.
> - Struo 4.4.0 veya daha üstü.
> - Çalışan imajını, önbellek uç noktasını, eşzamanlılığı ve mutlak bir yürütme dizinini duyuran uyumlu bir sunucu. Dizini atlayan sunucular mevcut Struo istemcisiyle uyumlu değildir; Struo, işi yüklemeden önce durur.
> - Duyurulan çalışan imajı içinde `linux/amd64` üzerinde çalışabilen komutlar ve araç zincirleri.

Bu, tüm bir CI işini değil, grafik eylemlerini çalıştırır. Struo'yu yapılandırmak GitHub veya GitLab iş akışı orkestrasyonunu yüklemez.

## Kurulum {#setup}

<.localized_link href="/guides/get-started/struo-project">Struo ile başlayın</.localized_link> kılavuzunu tamamlayın. Önbelleğe alma ve yürütme için aynı Tuist sağlayıcısını seçin ve `struo.star` dosyasında hizmet tarafından sunulan worker imajını sabitleyin.:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
    execution_image = "sha-REPLACE_WITH_THE_IMAGE_TAG",
)

use_infrastructure(
    cache = {"provider": "tuist"},
    execution = {"provider": "tuist"},
)
```

Projenin önbelleğini okuyup yazabilen kimlik bilgileriyle kimlik doğrulaması yapın, ardından uzak yürütme talep edin:

```bash
struo build --remote MyTarget
```

Hedefi ve imaj etiketini kendinizinkiyle değiştirin. Struo, işi yüklemeden önce duyurulan imajı, yürütme dizinini, önbellek hedefini ve hesap kapasitesini kontrol eder. Önbellek ve yürütme aynı projeyi göstermelidir.

## Eylemleri çalışanlar için hazırlayın {#prepare-actions-for-workers}

- Girdileri ve çıktıları bildirin. Çıktılar, eylemin çalışma dizininin altında kalmalıdır.
- Araçları, başlatan bilgisayardaki mutlak yollarda değil, çalışan imajının içinde çözümleyin.
- Tekrarlanmasında sakınca olmayan eylemler kullanın: bir çalışan hatası veya hizmetin yeniden başlatılması başka bir yürütmeye neden olabilir.
- Zaman aşımlarını hizmetin on dakikalık eylem sınırının içinde tutun. Ağ reddi gibi desteklenmeyen gereksinimler, sessizce yerel olarak çalışmak yerine başarısız olur.

Struo, hesabın duyurulan eylem eşzamanlılığına saygı duyar ve hizmet kuyruğu dolduğunda geri çekilir. İmajı değiştirmek, derleme yapılandırmasını ve önbelleğe alınan sonuçları ayırarak uyumsuz çalışan imajları arasında yeniden kullanımı önler.

## Uzak yürütmeyi inceleyin {#inspect-remote-execution}

Proje kenar çubuğunda bir **Uzak yürütme** sayfası bulunur. Bu sayfadaki **Analitik** kartı, <.localized_link href="/guides/features/cache/bazel-cache#running-actions-and-usage">Eylemleri çalıştırma ve kullanım</.localized_link> bölümünde açıklandığı gibi, seçilen dönemin yürütmelerini ve toplam yürütme süresini gösterir. 2.19.0'dan sonraki Struo sürümlerinde, her uzak eylem ait olduğu Struo çalıştırmasını adlandırır, bu nedenle sayfa ayrıca kuyruk ve yürütme sürelerini grafiklerle gösterir ve çalıştırmaları uzak eylemleri, sonuçları ve zamanlamalarıyla birlikte listeler; çalışan çalıştırmalar en başta yer alır. Bir çalıştırma, kendi sayfasını **Derleme Çalıştırmaları**. Eski istemcilerden gelen çalıştırmalar ve uzak önbellekten yanıtlanan eylemler burada sayılmaz. Şu anda çalışan ve kuyruğa alınmış uzak eylemler `get_remote_execution_activity` MCP aracından ve onun REST uç noktasından erişilebilir. Her ikisi de çalışan kanallarından değil, yürütme hizmetinden gelir.

İnceleyin: [Struo'nun uzak yürütme kılavuzunu](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-runners#run-actions-on-tuist-workers) kuyruğa alma, kimlik doğrulama yenileme ve önbellek uç noktası geçersiz kılmaları için. Ortaya çıkan çalıştırmaları incelemek üzere <.localized_link href="/guides/features/build-insights/struo">Struo derleme içgörüleri</.localized_link> sayfasını takip edin.
