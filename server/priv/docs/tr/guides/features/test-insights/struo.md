---
{
  "title": "Struo Test İçgörüleri",
  "titleTemplate": ":title · Test İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist panosunda Struo test setlerini, tekil sonuçları, hataları ve süreleri inceleyin."
}
---
# Struo test içgörüleri {#struo-test-insights}

<a id="once-test-insights"></a>

Struo, test sonuçlarını Tuist'e raporlayarak test setinizi yerel ve CI çalıştırmalarında takip etmenizi, hataları araştırmanızı ve tek tek çalışanlardan rapor toplamanıza gerek kalmadan yavaş testleri bulmanızı sağlar.

> [ÖNEMLİ]
> **Gereksinimler**
>
> - <.localized_link href="/guides/get-started/struo-project">Struo ile Başlayın</.localized_link> rehberini tamamlayın.
> - Yapılandırılmış sonuçları raporlayan test hedeflerini kullanın. Kullanılabilir ayrıntılar hedef türüne ve test çalıştırıcısına bağlıdır.

## Test çalıştırmalarınızı raporlayın {#report-your-test-runs}

Tüm seti çalıştırın veya bir hedef seçin:

```bash
struo test
struo test MyTests
```

Struo, yerel test olaylarını akış olarak aktarır ve tamamlanan sonuçları Tuist'in paylaşımlı test modeline yayınlar. **Testler** ve **Test Çalıştırmaları** çalıştırmaları gösterir; tekil senaryoların da paylaşımlı bir test geçmişi vardır. Bir <.localized_link href="/guides/features/test-sharding/struo">barındırılan parçalı çalıştırma</.localized_link>, tanılama olay akışını yeniden saymak yerine çalışan başına bir raporu birleştirilmiş bir çalıştırmaya yayınlar.

## Neler takip edilir {#what-is-tracked}

- Raporlanan test hedefleri, setleri ve tekil senaryolar.
- Çalıştırıcı tarafından sağlandığında süreleriyle birlikte geçen, başarısız olan ve atlanan sonuçlar.
- Barındırılan parçalı raporlarda çalıştırıcı tarafından sağlanan hata mesajları.
- Bir test başarısız olduğunda ve daha sonra geçtiğinde sıralı yeniden deneme girişimleri ve kararsız sonuçlar.
- Struo tarafından sağlanan dal, commit ve CI bağlamı.

Test kimliği yerel hedefi, seti ve senaryo adını kullanır. Parçalama toplu iş kimlikleri test adları değil, zamanlama birimleridir.

Sıradan `struo test` raporlaması sonuçları ve yeniden deneme girişlerini korur, ancak şu anda paylaşımlı test geçmişinde hata mesajları içermez. Barındırılan parçalı raporlar hata mesajları içerebilir, ancak hiçbir raporlama yolu kaynak konumlarını sağlamaz. Tuist'te bulunmayan tanılama bilgileri için CI günlüklerinizi saklayın.

Her test hedefi aynı ayrıntıyı sağlamaz. Bazı çalıştırıcılar tekil senaryoları, diğerleri yalnızca özetleri raporlar; tam dosya veya senaryo yürütme ayrı bir yetenektir. Şu kaynağa bakın: [Struo'nun test ekosistemi kapsamı](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-test-insights#understand-current-ecosystem-coverage) senaryo bazlı analizlere veya ayrıntılı zamanlamaya güvenmeden önce.

## Kararsız testler {#flaky-tests}

Tuist, tutarsız sonuçları belirlemek için raporlanan girişimleri ve CI geçmişini kullanır. Bir girişimi raporlamak, yeniden denemeleri etkinleştirmekle aynı şey değildir: yeniden denemeleri destekleyen çalıştırıcıda yapılandırın. Algılama ve mevcut karantina sınırı için <.localized_link href="/guides/features/test-insights/flaky-tests/struo">Struo kararsız testleri</.localized_link> sayfasına bakın.

## Seçim ve kod kapsamı {#selection-and-code-coverage}

Struo, `--changed-path` ile yerel grafiğinden testleri muhafazakar bir yaklaşımla seçer. `coverage_per_test = True` olan test hedefleri, kapsamlarını `struo test --all --coverage-report` ile yükleyebilir ve `--coverage-selection` ile grafiğin seçimini bir değişikliğin etkileyebileceği testlerle daraltabilir. <.localized_link href="/guides/features/test-code-coverage/struo">Struo kod kapsamı</.localized_link> ve <.localized_link href="/guides/features/selective-testing/struo">Struo için seçici test</.localized_link> kılavuzlarına göz atabilirsiniz. Standart bir test raporu veya shard planı Kod Kapsamı panosunu doldurmaz.

## Sorun Giderme {#troubleshooting}

Bir çalıştırma eksikse, etkin önbellek sağlayıcısının Tuist projenizi adlandırdığını kontrol edin ve `struo auth login --provider tuist` ile yeniden kimlik doğrulaması yapın. Canlı raporlama en iyi çaba gösterilir ve raporlama hizmeti kullanılamadığında başka türlü başarılı olacak bir test komutunu başarısızlığa dönüştürmez.

Çalıştırma özetleri ve yapılandırılmış test hataları tam süreç günlükleri değildir. Bu sunucu şu anda Struo'nun ham eylem günlük akışını almaz; yapılandırılmış sonuçlara dahil olmayan çıktılar için CI günlüklerinizi saklayın.
