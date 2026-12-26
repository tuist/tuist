---
{
  "title": "Elixir",
  "titleTemplate": ":title · Seçici test · Özellikler · Kılavuzlar · Tuist",
  "description": "Elixir projesinde, her testin önceki mix test --cover çalıştırmalarında yürüttüğü kodu kullanarak, değişikliğinizin etkileyemeyeceği testleri atlayın."
}
---
# Elixir için seçici test {#selective-testing-for-elixir}

Hex paketi, değişikliğinizin etkileyemeyeceği testleri atlayabilir. `mix test` çalışmadan önce, Tuist'e son tam çalıştırmadan bu yana yapılan değişikliğin, her testin önceki çalıştırmalarda yürüttüğü koda göre hangi testlere ulaşabileceğini sorar ve yalnızca bunları çalıştırır.

## Gereksinimler {#requirements}

- Paket aracılığıyla `mix test` komutunu yönlendiren <.localized_link href="/guides/get-started/elixir-project">paylaşımlı Elixir kurulumu</.localized_link>
- <.localized_link href="/guides/features/test-code-coverage/elixir">Kod kapsamı</.localized_link> CI çalıştırmalarınızda, `--cover` veya `coverage: [enabled: true]` ile: her testi çalıştıran çalıştırmalar aynı zamanda her testin hangi kodu yürüttüğünü de kaydeder ve her çalıştırma bunu temel alarak seçim yapar
- Git deposundaki projeniz
- **Yeterli sıklıkta tam test çalıştırmaları.** Her testin bir çalıştırması bir temel oluşturur ve seçici bir çalıştırma, commit geçmişindeki yakın bir temel ile karşılaştırma yapar. Hex paketi 1.8.0 veya daha yeni bir sürümle, projenizin <.localized_link href="/guides/features/selective-testing#branch-rules">dal kuralları</.localized_link> bu CI çalıştırmalarının hangileri olduğunu belirler: varsayılan olarak, varsayılan dalınızdaki her çalıştırma. Daha eski bir sürümle, bunları kendiniz şu şekilde ayarlayın: [Tüm testleri kendiniz çalıştırmak](#running-every-test-yourself) açıklar.

## Kurulum {#setup}

Kapsam stratejisini ayarlayın ve `mix.exs` dosyanızdaki `tuist` seçeneklerinde kapsamı açın:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true]
    ]
  ]
end
```

Ardından testlerinizi çalıştırın:

```sh
mix test
```

Yerel bir `mix test` komutu, Tuist yokmuş gibi tüm testleri çalıştırır. Yerel ortamda da seçici test kullanmak için `local: true` seçeneğini ayarlayın.:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage, local: true],
      coverage: [enabled: true]
    ]
  ]
end
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL=1` tek bir çalıştırma için yerel seçimi etkinleştirir, `TUIST_TEST_SELECTIVE_TESTING_LOCAL=0` ise proje yapılandırmasından bağımsız olarak devre dışı bırakır. Testleri atlayan bir çalıştırma, çıktısında kaç testin atlandığını gösterir.

### CI'da dal kuralları {#branch-rules-on-ci}

CI'da, projenizin <.localized_link href="/guides/features/selective-testing#branch-rules">dal kuralları</.localized_link> her çalıştırmanın seçici mi yoksa tüm testleri mi çalıştıracağına ve her testin neyi yürüttüğünü kaydedip kaydetmeyeceğine karar verir, böylece aynı `mix test` her dalda çalışır. Varsayılan olarak, varsayılan dalınızdaki çalıştırmalar tüm testleri çalıştırır ve bu kanıtların yenilenmesi gerektiğinde her birinin ne yürüttüğünü kaydeder, diğer tüm dallar ise seçici çalışır. Kuralları şuradan değiştirin: **Proje ayarları → Test seçimi** panosunda. <.localized_link href="/guides/features/selective-testing#branch-rules">Dal kuralları</.localized_link>, doğrudan varsayılan dala push yapan bir ekip, yayım dalları ve birleştirme kuyrukları için örnekler içerir.

Kurallar Hex paketi 1.8.0 veya daha yeni bir sürüm gerektirir. Daha eski bir sürümle, CI'daki her çalıştırma seçici olur, bu nedenle tüm testleri kendiniz şu şekilde çalıştırın: [Tüm testleri kendiniz çalıştırmak](#running-every-test-yourself) açıklar.

### İzlenen dosyalar {#tracked-files}

Bazı dosyalar, kapsamda görünmeden testleri etkiler; örneğin bir testin okuduğu fixture'lar. İzlenen bir dosyadaki değişiklik tüm testleri çalıştırır. Tuist bunları varsayılan olarak, deponun herhangi bir derinliğinde izler:

- `mix.exs` ve `mix.lock`
- `config/**` ve `test_helper.exs`
- `priv/repo/migrations/**`, çünkü bir migration, her veritabanı testinin çalıştığı şemayı değiştirir
- `.tool-versions`, `mise.toml` ve `.mise.toml`

Kendinizinkileri `mix.exs` dosyanıza göre göreceli globlar olarak `tracked_files` içine ekleyin. `!` ile başlayan bir desen, Tuist'in varsayılan olarak izledikleri de dahil olmak üzere dosyaları hariç tutar:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage, tracked_files: ["test/fixtures/**", "!config/dev.exs"]],
      coverage: [enabled: true]
    ]
  ]
end
```

> [!NOTE]
> **Varsayılanlar her yerde eşleşirken, desenleriniz projenizde eşleşir**
>
> - **Tuist'in varsayılanları** deponun herhangi bir derinliğinde eşleşir: `**/mix.lock`, projenizin, onun üzerindeki herhangi bir dizinin ve depodaki diğer tüm projelerin `mix.lock` dosyalarıyla eşleşir.
> - **Sizin desenleriniz**, hariç tutmalar dahil, `mix.exs` dosyanızın dizinine görelidir. `server/` konumundaki bir projede, `test/fixtures/**`, `server/test/fixtures/**` dizinini izler ve `!**/mise.toml` yalnızca `server/` altındaki `mise.toml` dosyalarının izlenmesini durdurur.
>
> Bu nedenle bir hariç tutma, başka bir projenin dosyalarının bir varsayılanla eşleşmesini engelleyemez. Bunun için [kapsam yollarını](#monorepos) kullanın.

### Monorepolar {#monorepos}

Varsayılan izlenen dosyalar herhangi bir derinlikte eşleşir, bu nedenle diğer projeleri barındıran bir depoda, başka bir projenin `mix.lock` veya `mise.toml` dosyasındaki bir değişiklik tüm testlerinizi çalıştırır. Projenize ait dosyaları <.localized_link href="/guides/features/test-code-coverage/elixir#coverage-paths">kapsam yolları</.localized_link> ile adlandırın:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true, paths: ["**", "../shared/**"]]
    ]
  ]
end
```

Tuist bunları iki adımda uygular:

1. **Önce yollar.** Yollarınızın dışındaki değiştirilen dosyalar atılır: hiçbir test seçmezler ve asla tüm testleri çalıştırmazlar.
2. **Kalanlar üzerinde izlenen dosyalar.** Tuist'in varsayılanları da dahil olmak üzere izlenen dosya desenleri, kalan değiştirilen dosyalarla eşleştirilir.

`paths` hiçbir varsayılanı kapatmaz; varsayılanların hangi dosyaları göreceğine karar verir. `server/` içindeki ve `paths: ["**"]` yapılandırmasına sahip bir proje için, `atlas/mise.toml` dosyasındaki bir değişiklik ilk adımda elenirken, `server/mise.toml` dosyasındaki bir değişiklik hala varsayılan `**/mise.toml` deseniyle eşleşir ve her testi çalıştırır. Kendi dosyalarınızdan birini izlemeyi durdurmak için bir `!` deseni ekleyin [`tracked_files`](#tracked-files).

Depo içindeki yol bağımlılıklarınızın `lib` ve `priv` dizinleri sizin için yollarınıza eklenir. Yollarınızın dışındaki kodu çalıştıran bir test, o kod değiştiğinde seçilmez, bu nedenle testlerinizin çalıştırdığı paylaşılan kodu listeleyin. `paths` olmadan, tüm depo sayılır.

### Tüm testleri kendiniz çalıştırmak {#running-every-test-yourself}

> [!WARNING]
> **Bu ayarlar dal kurallarını geçersiz kılar**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE` ve `coverage` içindeki bir `scope`, projenizin dal kurallarının karar verdiği şeyi geçersiz kılar. Bunları, kuralları yok sayan 1.8.0'dan eski bir Hex paketiyle veya bir işin amaçlı olarak farklı davranmasını sağlamak için kullanın.

Varsayılan dalınızın CI görevi gibi tüm testleri çalıştırması gereken çalıştırmalar için seçimi devre dışı bırakmak üzere `TUIST_TEST_SELECTIVE_TESTING=0` kullanın..

#### Her testin çalıştırdıklarının kaydedilmesi {#recording-what-each-test-executed}

Tuist, her testin hangi kodu yürüttüğüne göre seçim yapar ve bunu yalnızca testlere göre kapsamlandırılmış çalıştırmalar kaydeder. Kendi kapsamınız yoksa, dal kuralları bunu belirler. Daha eski bir Hex paketiyle, kapsam stratejisi ayarlandığında, seçimi kapatan çalıştırmalarda bile kapsam varsayılan olarak testlere göre belirlenir. Yalnızca çalıştırmanın kapsamını raporlamak için onu çalıştırmaya göre kapsamlandırın:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true, scope: :run]
    ]
  ]
end
```

Kayıt, test modüllerinizi tek tek çalıştırır, bu nedenle parçalamazsanız kayıt yapan bir çalıştırma daha uzun sürer; çalıştırmaya göre kapsamlandırılmış bir çalıştırma ise test takımınızın eşzamanlılığını korur. `TUIST_TEST_COVERAGE` (`1`/`0`) kapsamı açar veya kapatır ve `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) yapılandırma ne derse desin tek bir çalıştırma için kapsamını ayarlar, böylece CI'nız yalnızca varsayılan dalda kayıt yapabilir:

| Çalıştırmanın yaptıkları | Komut |
| --- | --- |
| Her testi çalıştırır ve her birinin çalıştırdıklarını kaydeder (varsayılan dal) | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| Her testi çalıştırır ve kapsamı raporlar | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| Seçim yapar, kapsamı raporlar ve her testin çalıştırdıklarını kaydeder | `TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| Seçim yapar ve kapsamı raporlar | `TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| Kapsam olmadan seçim yapar | `TUIST_TEST_COVERAGE=0 mix test` |

Komutlar, yapılandırmanızda kapsamın açık olduğunu varsayar (`coverage: [enabled: true]` veya `--cover` iletilir); açık bir `--cover` her zaman kapsamı toplar.

Kayıt yapmadan seçim yapan bir çalıştırma, çıktısında bunu belirtir. Tuist'in seçim yapma temelini yenilemez: geçtiği bir test bir sonraki sefer aynı kayıtlardan tekrar kararlaştırılır ve son kayıt çalıştırmasından bu yana eklenen bir test her zaman çalışır. Kapsam olmayan bir çalıştırma ayrıca bir test başarısız olduğunda sonraki seçimler için hiçbir iz bırakmaz. Kayıt yapan çalıştırmaları varsayılan dalınızda tutun: kayıtları yenilerler ve bir seçimin kaçırdıklarını yakalarlar.

## Nasıl çalışır {#how-it-works}

Her `mix test` çalıştırması, testleri çalıştırmadan önce Tuist'e değişikliğinizin hangi testleri etkileyebileceğini sorar ve neye karar verdiğini yazdırır:

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 modules: MyApp.BillingTest, MyApp.MailerTest
```

- Seçili test senaryosu içermeyen test modülleri çalıştırmaya dahil edilmez. Diğer modüllerin içinde, Tuist'in seçmediği testler filtrelerle dışarıda bırakılır.
- Yeni testler, en son başarısız olan testler, değişen bir test dosyasındaki testler ve kaydedilmiş kapsama alanı olmayan testler her zaman çalıştırılır.
- <.localized_link href="/guides/features/test-sharding/elixir">Test parçalama</.localized_link> ile, `mix tuist.test.build` bir kez seçim yapar ve yalnızca seçilen testleri planlar; her parça yalnızca bunları çalıştırır.
- Karantinaya alınan testler daha önce olduğu gibi atlanmaya devam eder.
- Umbrella kökleri seçilmez: seçimi her uygulama içinde çalıştırın.

Bazen kapsama alanı uygulanmaz ve çıktı nedenini belirtir: her test çalıştırılır. Bu, yakın bir taban çizgisi olmadığında veya [izlenen dosyalar](#tracked-files) değiştiğinde veya Tuist'te check-out edilen commit dosyaları veya bunları karşılaştırmak için taban çizgisi yoksa (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: coverage-based test selection not applied: tracked_file_changed (mix.lock), so every test runs.
```

Hiçbir testin kapsama alanına dahil olmayan ve hiçbir desenin izlemediği değişen bir dosya, hiçbir test seçmez. Seçim, çalıştırmanızı asla başarısız yapmaz: Tuist'e ulaşılamazsa, bir uyarı ile birlikte her test çalıştırılır.

Bir test çalıştırmasının **Seçici Test** sekmesi, panoda her testin kararını ve nedenini, değişen dosyaları gösterir ve **Yapılandırma** sekmesinde çalıştırmanın kullandığı her izlenen dosya deseni gösterilir.

> [!NOTE]
> **Sınırlamalar**
>
> Kapsama alanı yalnızca bir testin yürüttüğü kodu görür: gerçek girdileri fixture'lar, veritabanı, ağ veya ortam olan bir test, kapsanan koddan hiçbir şey değişmeden bozulabilir; bu nedenle varsayılan dalınızda tam çalıştırmalar yapmak önemlidir.

> [!TIP]
> **Test kapsama alanı**
>
> Seçici bir çalıştırma, atladığı testleri dışarıda bırakır. Tuist'in <.localized_link href="/guides/features/test-code-coverage/elixir">kod kapsama alanı</.localized_link>, bunun yerine onların kapsama alanını önceki bir çalıştırmadan ileri taşır, böylece commit için kapsama oranı eksiksiz kalır.
