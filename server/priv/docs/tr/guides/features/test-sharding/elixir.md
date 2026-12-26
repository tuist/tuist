---
{
  "title": "Elixir Test Sharding",
  "titleTemplate": ":title · Test Sharding · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Test Sharding ile Elixir projenizin testlerini birden fazla CI çalıştırıcısına dağıtın."
}
---
# Elixir test sharding {#elixir-test-sharding}

Tuist Hex paketi, bir Elixir projesinin testlerini bölümlendirmek için yerleşik destek içerir. Geçmiş zaman verilerine dayalı dengeli bölümlendirme planları oluşturmak için Tuist sunucusunu kullanır ve her çalıştırıcının doğrudan testleri çalıştırmaya geçebilmesi için projenizi bir kez derler.

> [!IMPORTANT]
> **Gereksinimler**
>
> - CI bölümlendirme işlerinizi yapılandırmadan önce <.localized_link href="/guides/get-started/elixir-project">paylaşılan Elixir kurulumunu</.localized_link> tamamlayın

## Nasıl çalışır {#how-it-works}

Test bölümlendirme iki aşamalı bir iş akışını izler:

1. **Derleme aşaması:** Tuist, projenizi test için derler, test dosyalarınızı numaralandırır ve sunucuda bir **bölümlendirme planı** oluşturur. Sunucu, her bölümün aşağı yukarı aynı sürede tamamlanması için testleri bölümler arasında dağıtmak üzere son 30 güne ait geçmiş test zamanlama verilerini kullanır. Derleme aşaması derlemeyi yükler ve bir **bölümlendirme matrisi** çıktısı verir; CI sisteminiz bu matrisi paralel çalıştırıcılar oluşturmak için kullanır.
2. **Test aşaması:** Her CI çalıştırıcısı bir **bölüm indeksi**, alır, derlemeyi indirir ve yalnızca o bölüme atanan testleri çalıştırır.

> [!NOTE]
> Kayıtlı Tuist Linux çalıştırıcılarında, bölüm derlemeleri yerel artifact depolamayı kullanabilir. Böyle bir derlemeyi tüketen tüm bölümler, aynı sitedeki kayıtlı çalıştırıcılarda çalışmalıdır; iş akışını başka çalıştırıcılara taşırken derlemeyi yerel depolama devre dışı bırakılarak yeniden çalıştırın.

Testler dosyaya göre dağıtılır: bir dosyadaki her test aynı bölümde çalışır. Tuist'in henüz görmediği testler için bir tahmin yapılır, bu nedenle bir projenin ilk planları sonrakilere göre daha az dengelidir.

## Derleme aşaması {#build-phase}

`tuist.test.build` görevini kullanarak test bölümlerini hazırlayın:

```sh
MIX_ENV=test mix compile --warnings-as-errors
MIX_ENV=test mix tuist.test.build --shard-max 5
```

Paylaşılan kurulum tarafından yüklenen takma ad üzerinden derleme yaparak
bölümlendirme görevini çağırmadan önce derlemeyi gerçekleştirin. Soğuk bir checkout'ta, Mix,
`tuist.test.build` görevini keşfederken Tuist'in bağımlılık önbelleği onları geri yükleme fırsatı bulamadan bağımlılıkları derleyebilir.
Açık derleme, bölümlendirme göreviyle aynı test ortamında çalışır.

Bu görev:
1. Projeyi test ortamında derler
2. Geçmiş zaman verilerini kullanarak Tuist sunucusunda bir bölümlendirme planı oluşturur
3. Bölümlerin tekrar derlenmemesi için derlemeyi yükler
4. CI sisteminiz için bir bölümlendirme matrisi çıktısı verir

### Derleme seçenekleri {#build-options}

| Seçenek | Açıklama |
|--------|-------------|
| `--shard-max <N>` | Maksimum bölüm sayısı (varsayılan: 2) |
| `--shard-min <N>` | Minimum bölüm sayısı |
| `--shard-total <N>` | Bir aralık yerine tam bölüm sayısı |
| `--shard-max-duration <MS>` | Bölüm başına hedef maksimum süre (milisaniye cinsinden) |
| `--shard-reference <REF>` | Bölümlerin planı bulmak için kullanacağı ad |
| `--no-upload` | Derlemeyi yüklemeden parçaları planlayın; ardından her parça kendi derlemesini yapar |

Diğer tüm argümanlar `mix compile` komutuna iletilir.

Parça referansı, CI ortam değişkenlerinden (`GITHUB_RUN_ID`, `CI_PIPELINE_ID`, `CIRCLE_WORKFLOW_ID`, `BUILDKITE_BUILD_ID`) veya `TUIST_SHARD_REFERENCE` ortam değişkeni üzerinden açıkça ayarlanabilir. Bu sağlayıcılar dışında, derleme aşaması ile aynı ardışık düzen çalıştırmasının parçalarının paylaşacağı bir değere ayarlamanız gerekir. GitHub Actions'ta referanslar çalıştırma denemesini de içerir: yalnızca başarısız olan işleri yeniden çalıştırırken, parça işlerinde yeni bir referans türetmek yerine orijinal derleme işinin referansını iletin.

## Test aşaması {#test-phase}

`TUIST_SHARD_INDEX` ayarlandığında, paket sunucudan parça atamasını çeker, derlemeyi indirir ve derleme yapmadan yalnızca atanan test dosyalarını çalıştırır. Soğuk bir çalıştırıcıda, görevi çağırmadan önce SDK'yı önyükleyin ve yollarını yükleyin:

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix do deps.compile tuist_ex --include-children + deps.loadpaths --no-compile --no-deps-check + tuist.test
```

SDK'yı Mix'in çalışan süreçlerinde derlemek, onu ana süreçte yüklemez. Açık `deps.loadpaths` adımı, derleme indirilmeden önce görev keşfinin kalan bağımlılıkları derlemesini engeller. Bu tek komutlu biçim, projenizin test hazırlık takma adını korur. Kurulum komutları derlemeyi tetikliyorsa, aşağıdaki ayrı kurulum sırasını kullanın.

İlettiğiniz tüm test dosyaları veya dizinler parçayı daha da daraltır: yalnızca hem parçada hem de seçiminizde bulunan dosyalar çalışır. Testi kalmayan bir parça başarılı bir şekilde sonlanır.

Tüm parçaların sonuçları panoya tek bir test çalıştırması olarak gelir ve **Parçalar** bölümü her birinin ne kadar sürdüğünü gösterir.

Kurulumun testlerden önce çalışması gerekiyorsa, uygulamayı başlatmadan önce derlemeyi indirin:

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix do deps.compile tuist_ex --include-children + deps.loadpaths --no-compile --no-deps-check + tuist.test --prepare-only
```

Kurulumunuzu derleme devre dışı bırakılmış ayrı bir süreçte çalıştırın. Örneğin, bir Ecto projesi veritabanlarını şu şekilde oluşturup migrasyonlarını uygulayabilir:

```sh
MIX_ENV=test mix run --no-start --no-compile --no-deps-check -e 'Mix.Tasks.Ecto.Create.run([]); Mix.Tasks.Ecto.Migrate.run([])'
```

Diğer tüm projeye özgü hazırlıkları bu aşamada tutun. Derleme takma adınız, önyükleme işini yapmadan önce `--no-compile` seçeneğine de uymalıdır: Mix yalnızca bir liste takma adının son görevine bayrakları iletir, bu nedenle daha önceki koşulsuz bir `deps.compile` yine de çalışır. <.localized_link href="/guides/features/cache/elixir-advanced#manual-compile-integration">manuel derleme entegrasyonundaki</.localized_link> korumalı takma ada bakın..

Ardından parçayı yürütmeden önce geri yüklenen SDK'yı derleme yapmadan yükleyin. Bu aynı zamanda, kaynakları indirilen derlemeden daha yeniyse görev keşfinin bir yol bağımlılığını derlemesini de engeller:

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix do deps.loadpaths --no-compile --no-deps-check + tuist.test --no-download
```

Her iki komut da aynı parça referansına ihtiyaç duyar. `--prepare-only` yüklenmiş bir derleme gerektirir ve hazırlanan uygulama yapısı eksikse `--no-download` başarısız olur. `--no-download`, yeniden denemeler de dahil olmak üzere projenizin test hazırlık takma adını açıkça atlar ve kurulum adımlarını atladığında bir bildirim yazdırır. Normal çalıştırmalar, `--no-compile --no-deps-check` iletseniz bile takma adlarını korur. Veritabanı migrasyonlarını ayrı bir süreçte tutmak, migrasyon regresyon testleri bu modülleri kendileri yüklediğinde modül yeniden tanımlama uyarılarını da önler.

Farklı ortamları test ederken, `--scheme clickhouse-current` veya `--scheme clickhouse-floor` gibi kararlı bir `--scheme` etiketi iletin. Farklı etiketlere sahip sonuçlar, aynı yapılandırmanın kararsız yeniden çalıştırmaları olarak değerlendirilmez.

### Parçaların Gereksinimleri {#what-the-shards-need}

Yüklenen derleme `_build/test` dizinidir. Her parça çalıştırıcısının hala şunlara ihtiyacı vardır:
- Derleme aşamasıyla aynı checkout
- Aynı Elixir ve Erlang/OTP sürümleri
- `mix deps.get` komutundan gelen bağımlılık kaynakları

Bir umbrella projesinin kökünden parçalama henüz desteklenmemektedir. Her iki aşamayı da uygulamalarından birinin içinde çalıştırın.

## Sürekli entegrasyon {#continuous-integration}

### GitHub Actions {#github-actions}

GitHub Actions'ta derleme aşaması, parça dizinlerini adımının `matrix` çıktısına yazar. Parçaları paralel olarak çalıştırmak için bir matris stratejisi kullanın:

```yaml
name: Tests
on: [pull_request]

env:
  MIX_ENV: test
  TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}

jobs:
  build:
    name: Build test shards
    runs-on: ubuntu-latest
    outputs:
      matrix: ${{ steps.build.outputs.matrix }}
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          elixir-version: '1.18'
          otp-version: '27'
      - run: mix deps.get
      - run: mix compile --warnings-as-errors
      - id: build
        run: mix tuist.test.build --shard-max 5

  test:
    name: "Shard #${{ matrix.shard }}"
    needs: build
    runs-on: ubuntu-latest
    strategy:
      fail-fast: false
      matrix:
        shard: ${{ fromJson(needs.build.outputs.matrix).shard }}
    env:
      TUIST_SHARD_INDEX: ${{ matrix.shard }}
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          elixir-version: '1.18'
          otp-version: '27'
      - run: mix deps.get
      - run: mix do deps.compile tuist_ex --include-children + deps.loadpaths --no-compile --no-deps-check + tuist.test --prepare-only
      # Ecto example: keep all project-specific test preparation here.
      # The project's compile alias must honor --no-compile (see above).
      - run: mix run --no-start --no-compile --no-deps-check -e 'Mix.Tasks.Ecto.Create.run([]); Mix.Tasks.Ecto.Migrate.run([])'
      - run: mix do deps.loadpaths --no-compile --no-deps-check + tuist.test --no-download
```

### Diğer sağlayıcılar {#other-providers}

GitHub Actions dışında derleme aşaması planı `.tuist-shard-matrix.json` dosyasına yazar:

```json
{
  "reference": "gitlab-1234",
  "shard_count": 2,
  "shards": [
    {
      "index": 0,
      "test_targets": ["MyApp.AccountsTest", "MyApp.CheckoutTest"],
      "estimated_duration_ms": 41000
    },
    {
      "index": 1,
      "test_targets": ["MyAppWeb.PageControllerTest"],
      "estimated_duration_ms": 39500
    }
  ]
}
```

Paralel işlerinizi kurmak için `shard_count` kullanın ve her işe `0` ile `shard_count - 1` arasında kendi `TUIST_SHARD_INDEX` değerini verin. Tuist'in referansı türetmediği bir sağlayıcıda, ayrıca her işe aynı `TUIST_SHARD_REFERENCE` değerini verin..
