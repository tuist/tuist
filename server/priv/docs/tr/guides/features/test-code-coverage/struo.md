---
{
  "title": "Struo Kod Kapsamı",
  "titleTemplate": ":title · Kod Kapsamı · Özellikler · Kılavuzlar · Tuist",
  "description": "Struo test hedeflerinizin satır kapsamını, her testin hangi kodu çalıştırdığını yükleyin ve bunu dosya, hedef ve işleme göre takip edin."
}
---
# Struo kod kapsamı {#struo-code-coverage}

Kod kapsamı, testlerinizin kodunuzun hangi satırlarını çalıştırdığını gösterir. Struo, bir hedeften gelen her testi bağımsız olarak ölçer, çalıştırdığı her hedefin kapsamını yükler ve Tuist, bir işlemenin çalıştırmalarını proje, her hedef ve her dosya için tek bir rakamda birleştirir. Panonun **Kod Kapsamı** sayfası bunu işleme başına ve her dal için bir eğilim olarak gösterir.

> [!IMPORTANT]
> **Gereksinimler**
>
> - <.localized_link href="/guides/get-started/struo-project">Struo ile başlayın</.localized_link> kılavuzunu tamamlayın ve `infrastructure(...)` çağrısında bir Tuist projesi tanımlayın.
> - Struo 4.4.0 veya üzeri
> - Test başına kapsamı destekleyen bir test hedefi türü (bkz. [desteklenen hedefler](#supported-targets))
> - Çalışma alanınız bir `origin` uzak deposuna sahip Git deposunda bulunmalı ve Struo, deponun bir alt dizini olabilen çalışma alanı kökünden çalıştırılmalıdır.

## Kurulum {#setup}

### Bir hedef için kapsamı etkinleştirme {#turn-coverage-on}

`struo.star` dosyasında, ölçmek istediğiniz test hedefleri için `coverage_per_test = True` ayarını yapın ve kapsam sayımlarının dahil edileceği ürün kaynaklarını `coverage_sources` içinde listeleyin.:

```python
cargo_workspace(
    name = "Crates",
    srcs = ["Cargo.toml", "Cargo.lock", "crates/*/Cargo.toml", "crates/*/src/**/*"],
    manifest = "Cargo.toml",
    lockfile = "Cargo.lock",
    coverage_per_test = True,
    coverage_sources = ["crates/*/src/**/*.rs"],
)
```

Cargo, SwiftPM, Xcode, Nx ve Turborepo gibi çalışma alanı türleri, kapsam etkinleştirme tercihini oluşturdukları test hedeflerine iletir. Bir Cargo çalışma alanı, oluşturulan her teste yalnızca test ikili dosyasının derlediği `coverage_sources` listesini iletir; böylece tek bir liste tüm çalışma alanını tanımlayabilir.

 `coverage_sources`, bir hedefin kapsamının ölçüldüğü evrendir: bunun dışındaki dosyalar hiçbir zaman yüklenmez ve seçimin bir testi atlamasına izin vermez. Test kodunu bunun dışında bırakın.

Aynı depodaki diğer ürünlerin dosyalarını depolanan kapsam verilerinin dışında tutmak için, `struo.star` dosyasında bir `coverage(paths = ...)` çağrısı ile bu çalışma alanının dosyalarını listeleyin. Desenler çalışma alanı kök dizinine görelidir ve başındaki `!` işareti hariç tutma anlamına gelir. Tuist dosyaları depo kök dizininden itibaren adlandırır, bu nedenle `luft/` altındaki bir çalışma alanı `luft/crates/core/src/lib.rs` yolunu raporlar.:

```python
coverage(paths = ["crates/**", "!crates/*/tests/fixtures/**"])
```

### Tam bir çalıştırmayı raporlama {#report-a-full-run}

Her testi çalıştırın ve kapsamını raporlayın:

```sh
struo test --all --coverage-report
```

Struo, ölçülen bir hedefin her testini kendi sürecinde çalıştırır, kapsamını hedefin yerel toplayıcısı ile toplar ve her hedef için bir çalıştırmayı kapsamı ve her testin çalıştırdığı kod ile birlikte Tuist'e yayınlar. `--all` ile, diğer derleme sistemleri için `tuist coverage complete` komutunun yaptığı gibi, işlemenin kapsamını tamamlandı olarak işaretler, böylece işlem **Kod Kapsamı** sayfasında görünür. Testlerinizin çıktısı ve çıkış kodu değişmez; bir raporlama sorunu bir uyarı yazdırır ve çalıştırmayı asla başarısız yapmaz.

Bunu varsayılan dalınızın her işleminde çalıştırın. Bu tam çalıştırmalar, aynı zamanda <.localized_link href="/guides/features/selective-testing/struo">kapsam tabanlı test seçiminin</.localized_link> karşılaştırdığı temel çizgilerdir.

## Desteklenen hedefler {#supported-targets}

`coverage_per_test` Go, pytest, RSpec, Minitest, Jest, Vitest, Rust libtest, JVM ve Android ana bilgisayar testleri, ExUnit, CTest, Zig, Bazel, ShellSpec ve Apple ana bilgisayar test paketlerinde kullanılabilir. Her türün [Struo belgelerindeki](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-code-coverage#coverage-assisted-selection) referansı, toplayıcısını ve ön koşullarını listeler. Örneğin Rust testleri, araç zincirinin `llvm-tools` bileşenine ve Linux'ta `strace` aracına ihtiyaç duyar.

## Nasıl çalışır {#how-it-works}

### Tuist'in neler depoladığı {#what-tuist-stores}

- **Hedefler.** Her Struo test hedefi, panoda kendi kapsamına sahip bir hedeftir. Çalıştırmasının şeması, hedefin toplayıcısını ve yapılandırmasını tanımlayan sürümlendirilmiş bir kapsamdır (`struo.coverage.v2.<digest>`), böylece çalıştırmalar yalnızca aynı şekilde ölçülmüş çalıştırmalarla karşılaştırılır.
- **Satırlar.** Ölçülen işlemdeki dosyanın Git blob'u ile birlikte, her dosyanın çalıştırılabilir satırları ve her birinin kaç kez çalıştığı.
- **Fonksiyonlar.** LLVM tabanlı toplayıcılar (Rust) için, her dosyadaki işlevler ilk satırları, çağrı sayıları ve kapsanan satırlarıyla birlikte gösterilir. İsimler çözümlenir ve jenerik bir işlev, `tuist cargo test` örneğinde olduğu gibi, kaç farklı tip ile örneklendirilirse örneklendirilsin yalnızca bir kez sayılır. Hiçbir testin çağırmadığı bir işlev bile %0 kapsama ile görünür.
- **Test başına kanıt.** Her testin hangi dosyaları çalıştırdığı, <.localized_link href="/guides/features/selective-testing/struo">test seçiminin</.localized_link> karar verdiği unsurlardandır. Rust için bu, çalıştırdığı test dosyalarını da içerir (`tests.rs`, `src/**/tests/`, `tests/`, `benches/`, `examples/`). Test kodu olarak, satırlar olmadan depolanırlar ve `tuist cargo test` komutunda olduğu gibi kapsam rakamlarının dışında bırakılırlar.

Büyük raporlar nesne depolamaya gider: sunucunun satır içi eşiğinin üzerindeki kapsam veya kanıt, Tuist'in imzaladığı bir URL'ye sıkıştırılmış olarak yüklenir ve çalıştırma, veriyi taşımak yerine yüklemeyi adlandırır.

### Git geçmişi {#git-history}

Her raporlama çalıştırması, Tuist'in geçmiş penceresindeki commit'leri, checkout edilen dalın head'ini ve commit dosyalarını yükler. Dosyalar, Tuist'in zaten bildiği bir commit'ten alınan Git ham diff'i olarak veya ilk commit için tüm ağaç olarak yüklenir, bu nedenle bir commit yalnızca birkaç kilobayt yer kaplar. Bu işlem, commit'i kendi dalına yerleştirir ve Tuist'in seçim için commit'leri karşılaştırmasını sağlar.

### Kapsam raporlanmadığında {#when-coverage-isnt-reported}

Struo, kapsamı yalnızca temiz bir commit üzerinde tüm target'ları ölçen çalıştırmalardan raporlar:

- **Başarısız testler.** Başarısızlıkları olan bir çalıştırma kapsam yayınlamaz.
- **Commit edilmemiş değişiklikler.** Takip edilen dosyalarda commit edilmemiş değişiklikler içeren bir checkout, commit'e ait olmayan kodu ölçtüğünden hiçbir şey raporlanmaz.
- **Kısmi çalıştırmalar.** Yalnızca belirli testlere daraltılan bir test çalıştırması, daraltılan hedefler için rapor vermez.
- **Seçici çalıştırmalar.** `--coverage-selection` çalıştırmaları testlerini ve kararlarını raporlar, ancak kapsamı raporlamaz: Tuist, atladıkları testlerin kapsamını temel çizgiden ileriye taşır.

Yok sayılan veya Struo'nun takip edemeyeceği süreçler başlatan bir testin kendi kapsamı yoktur. Hedefin geri kalanı yine de raporlanır, ancak yalnızca o testin çalıştırdığı satırlar kapsam dahilinde sayılmaz ve <.localized_link href="/guides/features/selective-testing/struo">test seçimi</.localized_link> her zaman onu çalıştırır. Struo bunun kaç test için geçerli olduğunu bildirir. Hiçbir testin ölçülemediği bir hedef hiçbir şey raporlamaz.

## Kapsamı sorgulama {#querying}

Panonun **Kod Kapsamı** sayfası, her commit'in kapsam oranını, target'larını ve dosyalarını, her dosyanın içerdiği fonksiyonlarla birlikte gösterir. Aynı veriler, ajanlar tarafından <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol sunucusu</.localized_link> aracılığıyla da kullanılabilir..
