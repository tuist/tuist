---
{
  "title": "Rust Test Parçalama",
  "titleTemplate": ":title · Test Parçalama · Özellikler · Kılavuzlar · Tuist",
  "description": "Geçmiş test sürelerini kullanarak Cargo test hedeflerini CI çalışanları arasında dağıtın."
}
---
# Rust test parçalama {#rust-test-sharding}

Tuist, geçmiş hedef sürelerini kullanarak Cargo test hedeflerini CI çalışanları arasında dağıtır. Birim test hedefleri, entegrasyon test hedefleri ve her kütüphanenin doctest'leri ayrı modüllerdir. Bir hedef içindeki testler bir arada kalır.

> [!ÖNEMLİ]
> **Gereksinimler**
>
> - <.localized_link href="/guides/features/test-insights/rust">Rust Test Insights</.localized_link> özelliğini yapılandırın ve planlama işi ile çalışanlarda CLI kimlik doğrulamasını yapın.
> - Bir çalışma alanında `-p <package>` kullanarak tek bir paket seçin. Çoklu paket parçalama desteklenmez.
> - Her işte aynı revizyonu, Rust araç zincirini, paket seçimini, özellikleri ve test filtrelerini kullanın.

## Plan oluşturma {#create-a-plan}

Testleri çalıştırmadan hedefleri derlemek ve numaralandırmak için `--no-run` komutuna bir parça sayısı ekleyin:

```sh
TUIST_SHARD_REFERENCE=my-ci-run tuist cargo test -p store --no-run --shard-max 4
```

Komut, `shard_plan_id` ve sıfır tabanlı bir `shards` dizisi içeren JSON çıktısı verir. GitHub Actions'ta, ayrıca `shard-plan-id` ve `shards` değerlerini `GITHUB_OUTPUT` dosyasına yazar. Açık bir referans olmadığında, Tuist bunu desteklenen CI ortamından türetir.

| Seçenek | Açıklama |
| --- | --- |
| `--shard-max N` | Maksimum parça sayısı |
| `--shard-min N` | Minimum parça sayısı |
| `--shard-total N` | Mevcut hedeflere kadar tam sayı |
| `--shard-max-duration N` | Milisaniye cinsinden hedef maksimum parça süresi |

Yalnızca `--shard-total` kullanın veya `--shard-min` ile `--shard-max` seçeneklerini birleştirin. Geçmiş süreler olmadığında, planlayıcı varsayılan hedef tahminlerini kullanır. Parça seçenekleri olmadan normal `--no-run` komutu yalnızca derleme komutu olarak kalır.

## Her parçayı çalıştırma {#execute-each-shard}

Her çalışanda plan kimliğini ve parça indeksini ayarlayın, ardından aynı Cargo test argümanlarını kullanın:

```sh
TUIST_SHARD_PLAN_ID=<plan-id> TUIST_SHARD_INDEX=0 tuist cargo test -p store
```

Alternatif olarak, plan kimliğini iletmek yerine `TUIST_SHARD_REFERENCE` değerini planlama işinin referansına ayarlayın. Tuist atamayı getirir ve Cargo'dan yalnızca bu hedefleri çalıştırmasını ister. Geçersiz veya uyumsuz atamalar, tüm testleri çalıştırmak yerine komutu başarısız kılar. Boş atamalar hiçbir test çalıştırmaz. Çalışanlardan gelen sonuçlar Test Insights içindeki planla bağlantılıdır ve <.localized_link href="/guides/features/test-insights/flaky-tests/rust#quarantining">karantina</.localized_link> her parça içinde geçerlidir.

## Sınırlamalar {#limits}

Bu, hedef düzeyinde parçalama olup, tek seferlik derleme dağıtımı değildir. Her çalışanın kaynak kodunu çekmesi ve kendi hedeflerini derlemesi gerekir; <.localized_link href="/guides/features/cache/rust">Cargo derleme önbelleği</.localized_link> uygun derleme çıktılarını yeniden kullanabilir. Tuist, test yürütülebilir dosyalarını yüklemez veya başka bir Rust test çalıştırıcısı gerektirmez.

Parçalama, seçilmiş tek bir paket gerektirir. Çoklu paketli bir komutun daraltılması, Cargo'nun birleştirilmiş bağımlılık özelliklerini değiştirebileceğinden, Tuist testleri farklı bir özellik grafiğiyle çalıştırmak yerine bunu reddeder. Çoklu paket parçalama desteklenene kadar her paketi ayrı ayrı planlayın.

Parçalama, standart libtest test çatıları ve yakalanan varsayılan çıktı gerektirir. Sessiz, ayrıntılı, alternatif biçimli, yakalanmamış çıktılı ve özel çatılı komutlar reddedilir. Cargo bir hedefi benzersiz olarak tanımlayamazsa, `-p <package>` ile tam bir çalışma alanı paketi seçin. Bağımlılık paketleri, sürüm nitelikli seçiciler, paket/hedef adı globları ve Cargo'nun nightly `-C` seçeneği parçalama için desteklenmez. Planlama ve çalıştırma arasında test seçimini aynı tutun.
