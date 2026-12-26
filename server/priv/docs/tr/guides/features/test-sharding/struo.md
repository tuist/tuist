---
{
  "title": "Struo Test Parçalama",
  "titleTemplate": ":title · Test Parçalama · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist aracılığıyla Struo test gruplarını planlayın, bunları CI çalışanları arasında dağıtın ve birleştirilmiş bir test çalıştırmasını inceleyin."
}
---
# Struo test parçalama {#struo-test-sharding}

<a id="once-test-sharding"></a>

Test paketiniz tek bir makineye sığmadığında, Struo Tuist'ten keşfettiği test gruplarını CI çalışanları arasında dağıtmasını isteyebilir. Çalışanlar atamalarını Struo aracılığıyla yürütür ve Tuist raporlarını tek bir test çalıştırmasında birleştirir.

> [!IMPORTANT]
> **Gereksinimler**
>
> - <.localized_link href="/guides/get-started/struo-project">Struo ile başlayın</.localized_link> rehberini tamamlayın.
> - Kullanın [Struo 1.0.0](https://github.com/tuist/struo/releases/tag/1.0.0) veya daha yeni sürümleri, `struo query test-plan --shards` ve `struo test --shard-plan` ile.
> - Seçili test hedefleri için eksiksiz keşif yapılmış olmalı ve çalışanlarda aynı checkout ve test ortamı mevcut olmalıdır.

Herhangi bir Tuist CLI sarmalayıcısı gerekmez. Struo, yerel Tuist sağlayıcısını ve kimlik bilgilerini kullanır.

## Testlerinizi keşfedin {#discover-your-tests}

Planlama yapmadan önce keşfi başlatmak için seçili testleri çalıştırın:

```bash
struo test MyTests --format json
```

Kullanılabilir grup ayrıntı düzeyi çalıştırıcıya bağlıdır. Bazı test hedefleri dosya veya senaryo gruplarını desteklerken, diğerleri hedef düzeyinde kalır. Şurayı inceleyin: [Struo'nun test kılavuzunu](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-test-sharding) keşif ve gruplama yetenekleri için.

## Barındırılan bir plan oluşturun {#create-a-hosted-plan}

Planlama işinde, bu CI yürütmesi tarafından paylaşılan bir referans kullanın:

```bash
struo query test-plan --shards 4 --reference "$CI_EXECUTION_ID" --format json
```

Yanıt, barındırılan bir plan kimliği ve gerçek çalışan indekslerini içerir:

```json
{"shard_plan_id":"<UUID>","shards":[0,1,2,3]}
```

CI matrisinizi dört giriş içerdiğini varsaymak yerine `shards` değerinden oluşturun. Boş bir plan boş bir kimlik ve dizi döndürür, bu nedenle hiçbir çalışanın başlamasına gerek kalmaz. Planı daraltmak için `--target` parametresini geçirin veya Struo'nun grafik tabanlı seçimini kullanmak için `--changed-path` parametresini tekrarlayın.

Referans varsayılan olarak `TUIST_SHARD_REFERENCE` veya algılanan CI çalıştırmasıdır. Ortamda desteklenen bir CI tanımlayıcısı olmadığında bunu açıkça geçirin.

## Her parçayı yürütün {#execute-each-shard}

Her çalışana döndürülen plan kimliğini ve kendi indeksini verin:

```bash
struo test --shard-plan "$SHARD_PLAN_ID" --shard-index "$SHARD_INDEX" --jobs 4
```

Alternatif olarak, `TUIST_SHARD_PLAN_ID` ve `TUIST_SHARD_INDEX` değişkenlerini ayarlayın. Çalışanlar tam olarak UUID'ye bağlı planı indirir ve yalnızca kendilerine atanan grupları yürütür. Boş bir atama hiçbir şey çalıştırmaz; eksik sonuçlar, başarısız işlemler ve yarıda kesilmiş işler bölümü tamamlayamaz.

Bu işlem bir test planını dağıtır, önceden derlenmiş bir test derlemesi arşivini değil. Çalışanlarda gerekli kaynakları, araçları ve keşfi hazırlayın; paylaşılan önbelleğe alma, uygun derleme işlerinin tekrarlanmasını önleyebilir.

## Yeniden çalıştırmalar ve sonuçlar {#reruns-and-results}

Yeniden çalıştırma için `--shard-attempt` değerini artırın veya `TUIST_SHARD_ATTEMPT` değişkenini ayarlayın. Aksi takdirde Struo GitHub çalıştırma denemesini kullanır, ardından 1'e varsayılar. `--shard-report-revision` 0'a varsayılar ve aynı deneme içinde bir raporu düzeltirken artırılabilir. Bu sayaçlar bir testin yeniden denemelerinden bağımsızdır.

Açın **Testler → Parçalar** planı, dengeyi ve raporlanan çalışanları incelemek için, ardından bireysel sonuçlar için birleştirilmiş test çalıştırmasını açın. Struo'nun zamanlama birimleri şu şekilde etiketlenir: **Gruplar**; test senaryoları yerel hedef, paket ve test adlarını korur.

Raporlama ayrıntıları ve kapsam sınırlamaları için <.localized_link href="/guides/features/test-insights/struo">Struo test içgörüleri</.localized_link> sayfasına bakın.
