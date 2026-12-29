---
{
  "title": "Struo Derleme İçgörüleri",
  "titleTemplate": ":title · Derleme İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Struo çalıştırmalarını canlı olarak takip edin ve Tuist panosunda eylemleri, süreleri, hataları ve önbellek kararlarını inceleyin."
}
---
# Struo derleme içgörüleri {#struo-build-insights}

<a id="once-build-insights"></a>

Struo, çalıştırmalar yürütülürken Tuist'e veri akışı sağlar, böylece son CI günlüğünü beklemeden ilerlemeyi takip edebilirsiniz. Bir çalıştırmanın başında yazdırılan pano bağlantısını açarak grafiğini, eylem durumunu ve önbellek kararlarını inceleyebilirsiniz.

> [!IMPORTANT]
> **Gereksinimler**
>
> - Tamamla <.localized_link href="/guides/get-started/struo-project">Struo ile başlayın</.localized_link> ve Struo'yu çalıştıran makinenin kimliğini doğrulayın.

## Derlemelerinizi raporlayın {#report-your-builds}

Struo komutlarınızı kullanmaya devam edin:

```bash
struo build MyApplication
```

Canlı raporlama en iyi çaba esasına dayanır. Kullanılamayan bir raporlama uç noktası veya süresi dolmuş bir oturum derlemeyi başarısız yapmaz. Oturumun süresi dolarsa tekrar giriş yapın: `struo auth login --provider tuist` oturumun süresi dolarsa.

## Panonun gösterdikleri {#what-the-dashboard-shows}

Kullanın **Derlemeler** ve **Derleme Çalıştırmaları** aracılığıyla çalıştırmaları zaman, dal ve yerel veya CI ortamları arasında karşılaştırın. Her çalıştırma şunları içerebilir:

- İstenen komut, durum, başlangıç zamanı ve süre.
- Struo sürümü ve raporlanan ana makine bilgileri.
- Eylemler ve bağımlılıkları, durum, süre ve önbellek sonuçları.
- Raporlanan eylem hataları.
- İstemci tarafından raporlandığında Git dalı, commit ve CI bağlamı.

Başarısız veya yavaş işleri bulmak için eylemleri arayın ve filtreleyin. Raporlanan eylem adları ve kaynak dosyalar, işleri kodla ilişkilendirmenize yardımcı olur; eski istemciler daha az ayrıntı sağlayabilir. Önbelleğe alınmış veya atlanmış eylemler yürütülen işler değildir ve eksik zamanlama sıfır süreli bir yürütme değildir.

Tuist şu anda Struo'nun ham eylem günlüğü akışını almamaktadır. Tam işlem çıktısı için CI günlüklerini saklayın; çalıştırma özetleri ve yapılandırılmış hatalar bu günlüklerin yerini tutmaz.

The **Önbellek** görünümü, eylem kararlarını içerik nesnesi aktarımlarından ayırır. Bakınız: <.localized_link href="/guides/features/cache/struo">Struo önbelleği</.localized_link> önbellek etkinliğini yorumlamak için.

## Testler {#tests}

Test komutları da Struo çalıştırmaları üretir. Raporlanan test paketleri ve senaryolar şu başlık altında görünür: **Testler**; barındırılan shard'lar ek olarak birleştirilmiş bir test çalıştırması yayımlar. Bakınız: <.localized_link href="/guides/features/test-insights/struo">Struo test içgörüleri</.localized_link>.

## Kodlama ajanları ve Grafana {#coding-agents-and-grafana}

The <.localized_link href="/guides/features/agentic-coding/mcp#struo-runs">Model Context Protocol araçları</.localized_link> bir ajanın Struo çalıştırmalarını listelemesine ve bir çalıştırmanın eylem ile önbellek toplamlarını okumasına olanak tanır. Aynı okumalar HTTP API üzerinden de kullanılabilir.

Kullanın <.localized_link href="/guides/integrations/grafana">Grafana entegrasyonu</.localized_link> nihai Struo derleme sağlığı metrikleri için. Struo şu anda önbellek kullanımından sağlanan zaman tasarrufunu raporlamadığı için, bu ölçüm sıfır yerine kullanılamaz durumda kalır.
