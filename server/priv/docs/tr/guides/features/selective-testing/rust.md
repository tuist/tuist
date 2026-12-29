---
{
  "title": "Rust",
  "titleTemplate": ":title · Seçici test · Özellikler · Kılavuzlar · Tuist",
  "description": "Önceki çalıştırmaların test bazlı kod kapsamını kullanarak, değişikliğinizin etkileyemeyeceği Cargo testlerini atlayın."
}
---
# Rust için seçici test {#selective-testing-for-rust}

`tuist cargo test`, değişikliğinizin etkileyemeyeceği testleri atlayabilir. Tuist'e, son tam çalıştırmadan bu yana yapılan değişikliğin, her testin önceki çalıştırmalarda kaydettiği kod kapsamına göre hangi testlere ulaşabileceğini sorar ve yalnızca onları çalıştırır.

## Gereksinimler {#requirements}

- <.localized_link href="/guides/get-started/rust-project">Rust projesi kurulumu</.localized_link>
- <.localized_link href="/guides/features/test-code-coverage/rust">Kod kapsamı</.localized_link> CI çalıştırmalarınız için açıldığında: tüm testleri çalıştıran çalıştırmalar her bir testin kapsamını da kaydeder ve her çalıştırma seçimini buna göre yapar
- Rust'ın standart test altyapısında (libtest) varsayılan yakalanan çıktıya sahip testler
- Bir Git deposundaki projeniz
- **Yeterince sıklıkta tam test çalıştırmaları.** Her testin çalıştırıldığı bir çalıştırma temel haline gelir ve seçici bir çalıştırma, commit geçmişindeki yakın bir çalıştırmayla karşılaştırma yapar. Tuist CLI 4.221.0-rc.1 veya daha yeni bir sürümle, projenizin <.localized_link href="/guides/features/selective-testing#branch-rules">dal kuralları</.localized_link> bu CI çalıştırmalarının hangileri olduğuna karar verir: varsayılan olarak, varsayılan dalınızdaki her çalıştırma. Daha eski bir sürümle, bunları kendiniz şu şekilde ayarlayın: [Tüm testleri kendiniz çalıştırma](#running-every-test-yourself) açıklar.

## Kurulum {#setup}

Çalışma alanının kök dizinindeki `Cargo.toml` dosyasında, kapsamın yanında kapsam stratejisini ayarlayın:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

Eğer Tuist'i bunun yerine bir `tuist.toml` dosyasında yapılandırıyorsanız, oraya `strategy = "coverage"` içeren `[selective_testing]` bölümünü ekleyin.

Ardından testlerinizi her zamanki gibi çalıştırın:

```sh
tuist cargo test --workspace
```

Yerel bir çalıştırma, Tuist olmadan olduğu gibi tüm testleri çalıştırır. Yerel olarak da seçim yapmak için `local = true` ekleyin:

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
local = true
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) yapılandırmada ne yazarsa yazsın, tek bir çalıştırma için yerel seçimi açar veya kapatır.

### CI'da dal kuralları {#branch-rules-on-ci}

CI'da, projenizin <.localized_link href="/guides/features/selective-testing#branch-rules">dal kuralları</.localized_link> her çalıştırmanın seçim mi yapacağı yoksa tüm testleri mi çalıştıracağına ve her testin ne çalıştırdığını kaydedip kaydetmeyeceğine karar verir, böylece aynı `tuist cargo test` her dalda çalışır. Varsayılan olarak, varsayılan dalınızdaki çalıştırmalar tüm testleri çalıştırır ve bu kanıtın yenilenmesi gerektiğinde her birinin ne çalıştırdığını kaydeder; diğer tüm dallar ise seçim yapar. Kuralları şu adresten değiştirin: **Proje ayarları → Test seçimi** panosunda. <.localized_link href="/guides/features/selective-testing#branch-rules">Dal kuralları</.localized_link>, doğrudan varsayılan dala push yapan bir ekip, sürüm dalları ve birleştirme kuyrukları için örnekler içerir.

Kurallar Tuist CLI 4.221.0-rc.1 veya daha yeni bir sürüm gerektirir. Daha eski bir sürümle, CI'daki her çalıştırma seçim yapar, bu nedenle tüm testleri kendiniz şu şekilde çalıştırın: [Tüm testleri kendiniz çalıştırma](#running-every-test-yourself) açıklar.

### İzlenen dosyalar {#tracked-files}

Bazı dosyalar, kapsamda görünmeden testleri etkiler; örneğin bir testin okuduğu fixture'lar ve kaynaklar. Bunları çalışma alanı köküne göre glob olarak `tracked_files` içinde listeleyin: bunlardan birindeki bir değişiklik tüm testleri çalıştırır. `!` ile başlayan bir desen, Tuist'in varsayılan olarak izledikleri de dahil olmak üzere dosyaları hariç tutar.

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
tracked_files = ["tests/fixtures/**", "!**/*.md"]
```

> [!NOTE]
> **Varsayılanlar her yerde eşleşir, desenleriniz çalışma alanınızda eşleşir**
>
> - **Tuist'in varsayılanları** deponun herhangi bir derinliğinde eşleşir: `Cargo.toml`, `Cargo.lock`, derleme betikleri (`build.rs`), Cargo yapılandırma dosyaları (`.cargo/config`, `.cargo/config.toml`) ve araç zinciri sabitlemeleri (`rust-toolchain`, `rust-toolchain.toml`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/Cargo.lock`, çalışma alanınızın, üzerindeki herhangi bir dizinin ve depodaki diğer tüm projelerin kilit dosyasıyla eşleşir.
> - **Desenleriniz**, hariç tutmalar dahil, çalışma alanı kökünüze göre görelidir. Çalışma alanı `cli/` dizinindeyken, `tests/fixtures/**`, `cli/tests/fixtures/**` dizinini izler ve `!**/*.md` yalnızca `cli/` altındaki Markdown dosyalarının izlenmesini durdurur.
>
> Bu nedenle bir hariç tutma, başka bir projenin dosyalarının bir varsayılanla eşleşmesini engelleyemez. Bunun için [kapsam yollarını](#monorepos) kullanın.

### Monorepo'lar {#monorepos}

Varsayılan izlenen dosyalar herhangi bir derinlikte eşleştiğinden, başka projeleri de barındıran bir depoda, başka bir projenin `Cargo.lock` veya `mise.toml` dosyasındaki bir değişiklik tüm testlerinizi çalıştırır. Projenize ait dosyaları <.localized_link href="/guides/features/test-code-coverage/rust#coverage-paths">kapsam yollarıyla</.localized_link> adlandırın.:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
paths = ["**", "../shared/**"]

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

`tracked_files` gibi, desenler de çalışma alanı kökünüze göre görelidir. Tuist bunları iki adımda uygular:

1. **Önce yollar.** Yollarınızın dışındaki değiştirilmiş dosyalar elenir: hiçbir test seçmezler ve asla tüm testleri çalıştırmazlar.
2. **Geriye kalanlar üzerinde izlenen dosyalar.** Tuist'in varsayılanları da dahil olmak üzere izlenen dosya desenleri, geriye kalan değiştirilmiş dosyalarla eşleştirilir.

`paths` hiçbir varsayılanı devre dışı bırakmaz; varsayılanların hangi dosyaları göreceğine karar verir. `cli/` içindeki bir çalışma alanı için `paths = ["**"]` ile, `server/mise.toml` dosyasındaki bir değişiklik ilk adımda elenirken, `cli/Cargo.lock` dosyasındaki bir değişiklik hala varsayılan `**/Cargo.lock` deseniyle eşleşir ve tüm testleri çalıştırır. Kendi dosyalarınızdan birinin izlenmesini durdurmak için bir `!` deseni ekleyin [`tracked_files`](#tracked-files).

Çalışma alanınızın depo içindeki `path` bağımlılıklarının `src` dizinleri yollarınıza otomatik olarak eklenir. Yollarınızın dışındaki kodu çalıştıran bir test, o kod değiştiğinde seçilmez, bu nedenle testlerinizin çalıştırdığı paylaşılan kodu listeleyin. `paths` olmadan tüm depo dikkate alınır.

### Tüm testleri kendiniz çalıştırma {#running-every-test-yourself}

> [!WARNING]
> **Bu ayarlar dal kurallarını geçersiz kılar**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE` ve kapsam yapılandırmanızdaki `scope`, projenizin dal kurallarının karar verdiğini geçersiz kılar. Bunları, kuralları yok sayan 4.221.0-rc.1'den daha eski bir Tuist CLI ile veya bir işin amaçlı olarak farklı davranmasını sağlamak için kullanın.

Varsayılan dalınızın CI işi gibi tüm testleri çalıştırması gereken çalıştırmalar için `--no-selective-testing` (veya `TUIST_TEST_SELECTIVE_TESTING=0` ile seçimi kapatın).

#### Her testin neyi çalıştırdığını kaydetme {#recording-what-each-test-executed}

Tuist, her testin hangi kodu çalıştırdığına göre seçim yapar; bu da yalnızca testlere göre kapsamı belirlenmiş çalıştırmalar tarafından kaydedilir. Kendi kapsamınız yoksa, dal kuralları bunu seçer. Daha eski bir CLI ile, seçim kapatılan çalıştırmalarda bile, kapsam stratejisi ayarlandığında kapsam varsayılan olarak testlere göre belirlenir. Yalnızca çalıştırmanın kapsamını raporlamak için kapsamı çalıştırmaya göre belirleyin:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
scope = "run"
```

Her iki kapsam da her testi kendi sürecinde çalıştırır; çalıştırma kapsamı yalnızca her testin ne yürüttüğünü kaydetmeyi durdurur. `TUIST_TEST_COVERAGE` (`1`/`0`) kapsamı açar veya kapatır ve `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) yapılandırma ne derse desin tek bir çalıştırma için kapsamını ayarlar, böylece CI'ınız yalnızca varsayılan dalda kayıt yapabilir:

| Çalıştırmanın yaptıkları | Komut |
| --- | --- |
| Her testi çalıştırır ve her birinin neyi çalıştırdığını kaydeder (varsayılan dal) | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --no-selective-testing --workspace` |
| Her testi çalıştırır ve kapsamı raporlar | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --no-selective-testing --workspace` |
| Seçim yapar, kapsamı raporlar ve her testin neyi çalıştırdığını kaydeder | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --workspace` |
| Seçim yapar ve kapsamı raporlar | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --workspace` |
| Kapsam olmadan seçim yapar | `TUIST_TEST_COVERAGE=0 tuist cargo test --workspace` |

Komutlar, yapılandırmanızda kapsamın açık olduğunu varsayar (`upload = true`); `TUIST_TEST_COVERAGE=1` kapalı olduğunda bir çalıştırma için onu açar.

Kayıt yapmadan seçim yapan bir çalıştırma, çıktısında bunu belirtir. Tuist'in seçimlerini şu şekilde yenilemez: geçtiği bir test bir sonraki sefer aynı kayıtlardan yeniden değerlendirilir ve son kayıt çalıştırmasından bu yana eklenen bir test her zaman çalışır. Kapsam olmadan yapılan bir çalıştırma da bir test başarısız olduğunda sonraki seçimler için iz bırakmaz. Varsayılan dalınızda kayıt yapan çalıştırmaları sürdürün: bunlar kayıtları yeniler ve bir seçimin kaçırdıklarını yakalar.

## Nasıl çalışır {#how-it-works}

`tuist cargo test`, test binary'lerini kendi test çalıştırıcısı üzerinden çalıştırır. Kapsama açıkken veya seçim bir binary'nin testlerinden bazılarını atladığında, o binary'nin her testini kendi sürecinde çalıştırır; böylece kaydettiği kapsama yalnızca o tek teste aittir. Çalıştırmadan önce Tuist'e değişikliğinizin hangi testleri etkileyebileceğini sorar ve verdiği kararı ekrana yazdırır:

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 test binaries: store, store::integration
```

- Tuist'in seçmediği testler, Cargo'nun bir isim filtresinin dışarıda bıraktığı testleri raporladığı şekilde filtrelenmiş olarak raporlanır. Atlanılan testlerin listesi, ne kadar uzun olursa olsun hiçbir zaman Cargo'nun komut satırına eklenmez.
- Yeni testler, son çalıştırmada başarısız olan testler, değişmiş bir test dosyasındaki testler ve kaydedilmiş kapsamı olmayan testler her zaman çalıştırılır.
- Belge testleri her zaman çalışır: herhangi bir kapsam kaydetmezler, bu nedenle Tuist neye bağımlı olduklarını anlayamaz.
- Test adı filtreleriniz, `--skip`, `--ignored` ve `--include-ignored` Cargo'daki gibi önce uygulanır. Çıkış kodları, çıktı sırası ve fail-fast davranışları `cargo test` ile aynıdır.
- Seçim, aynı hedef üçlüsüne sahip çalıştırmalarla karşılaştırılır. `TUIST_SCHEME` ile etiketlenmiş çalıştırmalar, aynı etikete sahip çalıştırmalarla karşılaştırılır.
- <.localized_link href="/guides/features/test-sharding/rust">Test parçalama</.localized_link> ile, planlama komutu (`tuist cargo test --no-run --shard-*`) bir kez seçim yapar ve yalnızca seçimi yapılmış test hedeflerini planlar ve her parça geri kalanı atlar.
- <.localized_link href="/guides/features/test-insights/flaky-tests/rust#quarantining">Karantinaya alınan testler</.localized_link> eskisi gibi sessize alınmaya veya atlanmaya devam eder.

Bazen kapsama uygulanmaz: tüm testler çalışır ve çalıştırmanın sonunda bir uyarı bunun nedenini belirtir. Bu durum, güncel bir temel olmadığında veya herhangi bir testi etkileyebilecek bir dosya, örneğin bir `Cargo.toml` değiştiğinde gerçekleşir, `Cargo.lock`, bir derleme betiği veya izlenen dosyalarınızdan biri [izlenen dosyalar](#tracked-files), veya Tuist'te checkout edilen commit'in dosyaları ya da bunları karşılaştıracak temel bulunmuyorsa (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Coverage-based test selection not applied: tracked_file_changed (Cargo.lock). Every test ran.
```

Checkout'taki commit edilmemiş değişiklikler de değişiklik sayılır ve tüm testlerin çalışmasına neden olduklarında uyarı bunlardan en fazla beşini listeler. Hiçbir testin kapsamasına dahil olmayan ve hiçbir desenin izlemediği değiştirilmiş bir dosya hiçbir test seçmez. Seçim, çalıştırmanızı asla başarısız kılmaz: Tuist'e ulaşılamazsa bir uyarı eşliğinde tüm testler çalışır.

Bir test çalıştırmasının **Seçici Test** sekmesi, her testin kararını ve nedenini, ayrıca değiştirilen dosyaları gösterir.

> [!NOTE]
> **Sınırlamalar**
>
> - Seçim yalnızca Tuist'in test çıktısını okuyabildiği komutlar için geçerlidir: sessiz (`-q`), ayrıntılı (`-v`), alternatif biçimler (`--format json`,, `--message-format`), yakalanmamış çıktı (`--nocapture`,, `--show-output`) ve filtreler, `--skip`, dışındaki test donanımı seçenekleri, `--exact`, `--ignored`, `--include-ignored`, `--test-threads` ve `--color` her testi çalıştırır. Özel bir test donanımına (`harness = false`) sahip bir hedef her zaman tamamını çalıştırır.
> - Bir Cargo yapılandırma dosyasında (`target.<triple>.runner`) veya `CARGO_TARGET_<TRIPLE>_RUNNER` aracılığıyla ayarladığınız kendi hedef çalıştırıcınız, Tuist'in yerine geçer ve her test çalıştırılır.
> - Kapsama açıkken veya seçim binary'nin testlerinden bazılarını atladığında, her test kendi sürecinde çalışır; tıpkı test başına `--exact` kullanıldığında olduğu gibi. Aynı binary'nin başka bir testinin sürecinde bıraktığı bir duruma, örneğin statik bir sayaca bağlı olan bir test, sanki tek başına çalışıyormuş gibi davranır.
> - Kapsam yalnızca bir testin yürüttüğü kodu, paketinizden başlattığı `CARGO_BIN_EXE_<name>` gibi programlar dahil olmak üzere görür. Gerçek girdileri sabit değerler, kaynaklar, ağ veya ortam olan bir test, kapsanan herhangi bir kod değişmeden bozulabilir, bu nedenle varsayılan dalınızda tam çalıştırmalar yapmak önemlidir.

> [!TIP]
> **Test kapsamı**
>
> Seçici bir çalıştırmanın kapsam raporu, atladığı testleri hariç tutar. Tuist'in <.localized_link href="/guides/features/test-code-coverage/rust">kod kapsamı</.localized_link> bunun yerine onların kapsamını önceki bir çalıştırmadan ileri taşır, böylece işleme ait değer bütünlüğünü korur.
