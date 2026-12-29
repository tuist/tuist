---
{
  "title": "Elixir Kod Kapsamı",
  "titleTemplate": ":title · Kod Kapsamı · Özellikler · Kılavuzlar · Tuist",
  "description": "Elixir projenizin satır kapsamını mix test --cover ile yükleyin ve dosya, uygulama ve commit bazında takip edin."
}
---
# Elixir kod kapsamı {#elixir-code-coverage}

Kod kapsamı, testlerinizin kodunuzun hangi satırlarını çalıştırdığını gösterir. Hex paketi, her `mix test --cover` çalıştırmasının satır kapsamını yükler ve Tuist, bir commit'in çalıştırmalarını proje, her OTP uygulaması ve her dosya için tek bir rakamda birleştirir. Panelin **Kod Kapsamı** sayfası bunu commit bazında ve her dal için bir trend olarak gösterir.

> [!IMPORTANT]
> **Gereksinimler**
>
> - Paket üzerinden `mix test` komutunu yönlendiren <.localized_link href="/guides/get-started/elixir-project">paylaşılan Elixir kurulumunu</.localized_link> tamamlayın
> - tuist_ex 1.8.0 veya üstü

## Kurulum {#setup}

### Testlerinizi kapsam ile çalıştırın {#run-your-tests}

Tuist olmadan `mix test` komutuna geçirdiğiniz gibi `--cover` parametresini kullanın:

```sh
mix test --cover
```

Paket, kapsamı çalıştırmanın test sonuçlarıyla birlikte yükler. Test paketi tamamlandığında, Mix'in kapsam aracının yaptığını da yapar ve aynı `test_coverage` seçenekleriyle yapılandırılır:

- **Özet.** Her modülün ve toplamın kapsamını yazdırır. `summary: false` bunu kapatır.
- **Eşik.** Toplam, siz bir değer belirlemediğiniz sürece %90 olan eşiğin altına düştüğünde, çalıştırmayı 3 çıkış durumuyla başarısız yapar:

```elixir
def project do
  [
    test_coverage: [summary: [threshold: 80]]
  ]
end
```

Mix'te olduğu gibi, eşik özete aittir, bu nedenle `summary: false` her ikisini de kapatır. Çalıştırmayı başarısız yapmadan özeti yazdırmak için `threshold: 0` olarak ayarlayın. `test_coverage: [ignore_modules: [...]]` içinde listelenen modüller özete ve yüklemeye dahil edilmez.

Tuist kapsamı commit bazında takip eder, bu nedenle projenizin bir Git deposunda olması gerekir: depo dışındaki bir çalıştırma test sonuçlarını yükler ancak kapsam yüklemez.

Kapsam, paketin yüklediği ve commit'i kendi dalına yerleştiren <.localized_link href="/guides/features/test-insights/elixir#git-history">Git geçmişine</.localized_link> dayanır. Sürekli entegrasyondaki çalıştırmalar bunu her zaman yükler ve `--cover` çalıştırmaları bunu herhangi bir makinede yükler. `--cover` ile paket, bir pull request'in nereden dallandığını da bulur: temel dalı getirir ve sığ klonu ihtiyacı olduğu kadar derinleştirir. Sürekli entegrasyonda, dosya içerikleri olmadan sığ bir checkout da Tuist'in zaten sahip olduğu commit'lere ulaşana kadar derinleştirilir, böylece bir commit hiçbir zaman üzerinde bulunduğu parent commit olmadan yüklenmez. Uzak depoya bağlanmasını engellemek için `TUIST_GIT_UNSHALLOW_ENABLED=false` olarak ayarlayın.

### Kapsam yolları {#coverage-paths}

Varsayılan olarak, Tuist testlerinizin çalıştırdığı deponuzdaki her dosyayı ölçer. Depo, bir monorepo'da olduğu gibi başka projeleri de barındırdığında, kapsamı ve <.localized_link href="/guides/features/selective-testing/elixir#monorepos">kapsam tabanlı test seçimini</.localized_link> `paths` kullanarak projenize ait dosyalarla sınırlayın:

```elixir
def project do
  [
    tuist: [
      coverage: [paths: ["**", "../shared/**", "!lib/generated/**"]]
    ]
  ]
end
```

- **Kalıplar.** `mix.exs` dizinine göre göreli glob'lar, bu nedenle `**` tüm projedir ve `../shared/**` bir kardeş dizine ulaşır. `*` ve `?` bir dizin içinde kalır ve `**` herhangi bir sayıda dizinle eşleşir.
- **Hariç tutmalar.** `!` ile başlayan bir kalıp, eşleştiği dosyaları hariç tutar ve diğer kalıplara göre önceliklidir. Yalnızca hariç tutmalar içeren bir liste, geri kalan her şeyi korur.
- **Yol bağımlılıkları.** `paths` en az bir hariç tutma olmayan kalıp içerdiğinde, depo içindeki her yol bağımlılığının `lib` ve `priv` dizinleri sizin için eklenir.

`paths` dışındaki dosyalar asla saklanmaz, bu nedenle hiçbir rakamda, dosya listesinde veya seçimin okuduğu test başına kayıtta görünmezler. Seçim, izlenen dosyaları kontrol etmeden önce `paths` dışındaki değiştirilmiş bir dosyayı atar, bu nedenle Tuist'in varsayılan izlenen dosyaları yalnızca yollarınızın içinde eşleşir (bkz. <.localized_link href="/guides/features/selective-testing/elixir#monorepos">Monorepos</.localized_link>). `paths` belirtmediğinizde hiçbir şey filtrelenmez.

`paths` değerini değiştirmek bir commit'i eksik yapmaz veya tam bir çalıştırma zorlamaz. Eklediğiniz dosyalar, onları ölçen bir sonraki çalıştırmadan itibaren sayılmaya başlar.

### Parçalanmış çalıştırmalar {#sharded-runs}

Testlerinizi <.localized_link href="/guides/features/test-sharding/elixir">parçalara ayırdığınızda</.localized_link>, her parçayı `--cover` ile çalıştırın:

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix tuist.test --cover
```

Yeni bir runner'da, parça kendi derlemesini indirmeden önce Mix'in her bağımlılığı derlemesini engelleyen, parçalama kılavuzunun <.localized_link href="/guides/features/test-sharding/elixir#test-phase">test aşamasındaki</.localized_link> bootstrap komutunu kullanın ve buna `--cover` ekleyin.

Bir parça yalnızca kendi kapsamını raporlar ve test paketinin bir kısmını çalıştırdığı için eşiği kontrol etmez. Tuist, bir çalıştırmanın parçalarını tek bir rakamda birleştirir.

Her parça, indirdiği derlemeye kapsam sayaçlarını ekler. Bunun yerine bunu yalnızca bir kez yapmak için derleme aşamasına da `--cover` ekleyin:

```sh
MIX_ENV=test mix tuist.test.build --shard-max 5 --cover
```

Derleme dizinini pipeline çalıştırmaları arasında sakladığınızda ve kapsam toplamayan çalıştırmalarda yeniden kullandığınızda, derlemenin sayaçlar olmadan kalması için bunu kullanmayın.

### CI'da her commit'i tamamlayın {#complete-each-commit}

Bir commit'in kapsamı genellikle birkaç işten gelir: her parça, her veritabanı sürümü veya her uygulama için bir tane. Tuist, bunların sonuncusunun ne zaman rapor verdiğini bilemez, bu yüzden ona siz söyleyin. Bir commit için her test işi bittiğinde, bunların hepsine bağımlı bir işte bunu çalıştırın:

```sh
MIX_ENV=test mix tuist.coverage.complete
```

Örneğin GitHub Actions'ta:

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: ubuntu-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: MIX_ENV=test mix tuist.coverage.complete
```

Varsayılan olarak, bir iş, bağımlı olduğu bir iş başarısız olduğunda veya atlandığında atlanır. `!cancelled()` bunu yine de çalıştırır: başarısız olan testler de kapsama verilerini raporlamış olur. İptal edilen bir iş akışının tüm testleri çalışmadan önce commit'i de tamamladığı için `always()` yerine bunu tercih edin. Diğer CI sağlayıcılarında, test işlerinin sonucundan bağımsız olarak çalışacak şekilde ayarlayın.

Görev, commit'i `GIT_COMMIT` veya checkout'un `HEAD`'inden okur; başka birini adlandırmak için `--commit <sha>` parametresini kullanın. Bir commit tamamlanana kadar, kapsamı şu şekilde görünür: **Devam ediyor** ve dalının trendine dahil olmaz.

Testlerinizin çalıştığı commit'i tamamlayın. GitHub'ın `pull_request` olayında bu, `actions/checkout`'un checkout yaptığı merge commit'idir, pull request'in head'i değil; bu nedenle test işleriniz de onu checkout yapmadığı sürece `--commit` parametresine `github.event.pull_request.head.sha` değerini geçirmeyin.

Eğer hiçbir şey bir commit'i tamamlamazsa, Tuist onu son yüklemesinden iki saat sonra tamamlar. Daha sonra gelen kapsama verileri de sayılır. O zamana kadar, son commit'lerinizin tümünde bulunan bir scheme eksikse, commit **Tamamlanmamış**.

## Nasıl çalışır {#how-it-works}

### Yerel satır sayaçları {#native-line-counters}

Mix'in kapsama aracı, her çalıştırmanın başında her modülü Erlang'ın `cover` aracı için yeniden derler; bu da büyük projelerde yavaşlar. Paket bunun yerine çalışma zamanının yerel satır sayaçlarıyla sayım yapar. Yalnızca son çalıştırmadan bu yana bir derlemenin yazdığı modülleri yeniden derler, çalışma zamanını bu sayaçlara geçirir ve test paketi bittiğinde bunları okur. Mix'in kapsama aracı devre dışı bırakılır, ancak özeti ve eşiği korunur.

Paket, aynı yükleme ile aşağıdaki durumlar için Mix'in kapsama aracına geri döner:

- Bir umbrella projesinin kökü. Yerel olarak sayım yapmak için her uygulamanın içindeki testleri çalıştırın.
- Kendi `test_coverage: [tool: ...]` ayarını yapan bir proje.
- Yerel sayım yapamayan, JIT içermeyen bir çalışma zamanı.

### Tuist'in ölçtükleri {#what-tuist-measures}

- **Uygulamalar.** Her OTP uygulaması, panoda kendi kapsamına sahip bir hedef olarak görünür.
- **Yalnızca ürün kodu.** Test yollarınızdaki dosyalar test kodudur. Tuist bunları depolar ancak hiçbir hesaplamaya dahil etmez.
- **Dosya başına satırlar.** Bir satır, kaç modüle ait olursa olsun dosya başına yalnızca bir kez sayılır.
- **Fonksiyonlar.** Her satır, kendisinden hemen yukarıda başlayan maddeye sahip fonksiyona aittir. Derleyicinin veya bir makronun ürettiği `__info__/1` veya `__schema__/1` gibi fonksiyonlar listelenmez, ancak satırları yine de dosyaları için sayılır.
- **Şablonlar.** Yerel sayımla, bir modüle derlenen şablon, örneğin bir LiveView'ın `.html.heex`, `embed_templates` veya `EEx.function_from_file`, kendi satırları ve fonksiyonları olmayan ayrı bir dosya olarak ölçülür. Mix'in kapsama aracı şablonları ölçmez, bu nedenle özet ve eşik onları dışarıda bırakır.

Bu nedenle Tuist'in rakamları Mix'in kendi kapsama raporundan birkaç şekilde farklıdır: test kodunu dışarıda bırakır ve satırları modül başına değil dosya başına sayar. Yerel sayım ayrıca uygulamanız başlarken çalışan kodu da görür ve derleyicinin asla çalışamayacağını kanıtladığı, Mix'in aracının ise hiç kapsanmadığını raporladığı satırları dışarıda bırakır.

### Atlanan testler {#skipped-tests}

Tuist, bir çalıştırmanın dışarıda bıraktığı testlerin kapsamını ileriye taşıyamaz: paket her testin ne yürüttüğünü değil, tüm çalıştırmanın ne yürüttüğünü kaydeder. Bu nedenle, bir çalıştırmanın kendi argümanları testleri dışarıda bıraktığında, örneğin `--only`, `--exclude`, `--failed`, `--stale`, `--name-pattern`, `--max-failures` veya test dosyaları ya da satırları kullanıldığında, commit'in kapsamı **Tamamlanmamış**, hiçbir şeyi dışarıda bırakmayan aynı varyantın bir çalıştırması da çalıştırılmadığı sürece eksik kalır. `--exclude slow` ve `--only slow` gibi her biri bazı testleri dışarıda bırakan iki çalıştırma, birlikte tüm testleri çalıştırmış olsalar bile commit'i yine de eksik bırakır.

Bazı testler bilerek dışarıda bırakılır ve bir commit'i eksik bırakmaz:

- **Test yardımcınızın dışarıda bıraktıkları.** `ExUnit.start(exclude: [...])` ile varsayılan olarak dışarıda bırakılan testler, projenizin paketinin varsayılan olarak neleri çalıştıracağına dair kendi seçimidir, bu nedenle Tuist bunları eksik olarak saymaz. Kapsamlarını commit'e eklemek için onları başka bir işte `--include` veya `--only` ile çalıştırın.
- **Kodda atlanan testler** `@tag :skip` ile.
- **<.localized_link href="/guides/features/test-insights/flaky-tests/elixir#quarantining">karantina</.localized_link> tarafından atlanan testler.** Sanki kaldırılmışlar gibi dışarıda bırakılırlar, bu nedenle yalnızca onların kapsadığı satırlar kapsanmamış sayılır.

### Tamamlanmış ve eksik commit'ler {#commit-status}

Panodaki her commit'in bir durumu vardır:

| Durum | Anlamı |
| --- | --- |
| Devam ediyor | Çalıştırmalar kapsama verilerini raporladı, ancak `mix tuist.coverage.complete` henüz bu commit için çalışmadı ve son yükleme iki saatten daha kısa bir süre önce yapıldı. |
| Tamamlandı | Commit'in çalıştırmalarındaki her test ya çalıştırıldı ya da bilerek dışarıda bırakıldı. |
| Tamamlanmamış | Bazı kapsam verileri belirlenemediği için bu değer bir alt sınırdır. |
| Ölçülmedi | Hiçbir çalıştırma bu commit için kapsam verisi bildirmedi. |

Bir dalın trendi yalnızca tamamlanmış commit'leri içerir. Bir commit şu durumlarda tamamlanmamış sayılır:

- Bir varyantın her çalıştırması kendi argümanlarıyla bazı testleri hariç tuttu.
- Bir varyantın her çalıştırmasında bazı shard'lar eksikti.
- Bir varyantın kapsam verisi yalnızca commit edilmemiş değişiklikleri içeren bir checkout üzerindeki CI çalıştırmalarından geldi.

Bir varyant, `--scheme` ile ilettiğiniz, örneğin bir veritabanı sürümü gibi bir etikettir. Etiketsiz çalıştırmalar tek bir varyant olarak kabul edilir. Commit değeri her çalıştırmayı birleştirir, ancak Tuist her varyantın eksiksizliğini kendi içinde kontrol eder, bu nedenle her varyantın hiçbir şeyi hariç tutmayan bir çalıştırmaya ihtiyacı vardır.

## Performans etkisi {#performance-impact}

Kapsam verisi toplamak ek yük getirir, bu nedenle `--cover` ile yapılan çalıştırmalar, olmadan yapılanlara göre daha uzun sürer. İlk çalıştırma modüllerinizi satır sayacılarla birlikte yeniden derler; sonraki çalıştırmalar yalnızca değişenleri yeniden derler, bu da maliyeti çok daha aza indirir. Büyük projelerde, yerel sayım Mix'in kapsam aracından çok daha hızlıdır.

## Sınırlamalar {#limitations}

- **HTML raporu yok.** Yerel sayım `test_coverage: [output: ...]` dizinine herhangi bir rapor yazmaz ve bir rapor ayarlandığında çalıştırma uyarı verir. Bunun yerine, panodaki dosya sayfaları kapsanan satırları gösterir.
- **Yeniden denemeler kapsam verisi eklemez.** <.localized_link href="/guides/features/test-insights/flaky-tests/elixir#test-retries">Test yeniden denemeleri</.localized_link> ile kapsam verisi ilk denemenin verisidir. Bu deneme zaten başarısız olan testleri çalıştırdığı için, eksik olan tek satırlar kararsız bir testin yeniden denemede ulaşıp ilk denemede ulaşamadığı satırlardır.
- **Fork'lardan gelen pull request'lerden kapsam verisi bildirilmez.** Kapsam verisi yalnızca Tuist ile kimlik doğrulaması yapan çalıştırmalar tarafından yüklenir ve CI genellikle fork'lardan açılan pull request'lerde gizli anahtarları ve kimlik belirteçlerini gizler, bu nedenle bu çalıştırmalar kapsam verisi bildirmez. Birleştirildikten sonra, commit kimlik bilgileriyle dalınızda çalışır ve kapsam verisini her zamanki gibi bildirir.

## Kapsam verisi sorgulama {#querying}

Panodaki **Kod Kapsamı** sayfası her commit'in değerini, uygulamalarını ve dosyalarını, her çalıştırmanın kapsadığı satırlarla birlikte gösterir. Aynı verilere ajanlar aracılığıyla <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol sunucusu</.localized_link> üzerinden erişilebilir..
