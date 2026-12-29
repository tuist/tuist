---
{
  "title": "Rust Kod Kapsamı",
  "titleTemplate": ":title · Kod Kapsamı · Özellikler · Kılavuzlar · Tuist",
  "description": "Rust projenizin Cargo testlerinin satır kapsamını yükleyin ve bunu dosya, paket ve commit bazında takip edin."
}
---
# Rust kod kapsamı {#rust-code-coverage}

Kod kapsamı, testlerinizin kodunuzun hangi satırlarını çalıştırdığını gösterir. Tuist, her `cargo test` çalıştırmasının satır kapsamını LLVM'in kaynak tabanlı kapsam ölçümüyle ölçer ve bir commit'in çalıştırmalarını proje, her paket ve her dosya için tek bir değer altında birleştirir. Panodaki **Kod Kapsamı** sayfası bunu commit bazında ve her dal için bir trend olarak gösterir.

> [!IMPORTANT]
> **Gereksinimler**
>
> - <.localized_link href="/guides/get-started/rust-project">Rust proje kurulumunu</.localized_link> takip edin
> - Tuist 4.221.0-rc.1 veya üzeri
> - Rust toolchain'inizin LLVM araçları (`llvm-tools`). Tuist bunları rustup tarafından yönetilen bir toolchain'e kurar.
> - Projenizin bir Git deposunda olması

## Kurulum {#setup}

### Kapsamı etkinleştirme {#turn-coverage-on}

Bunu workspace'in kök `Cargo.toml` dosyasına ekleyin:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
```

Eğer Tuist'i bunun yerine bir `tuist.toml` dosyasında yapılandırıyorsanız, oraya `upload = true` ile birlikte `[test_insights.coverage]` ekleyin.

Ardından testlerinizi her zamanki gibi çalıştırın:

```sh
tuist cargo test --workspace
```

Tuist, deponuzdaki crate'leri `-C instrument-coverage` ile derler, testleri çalıştırır ve kapsamı çalıştırmanın test sonuçlarıyla birlikte yükler. Testlerinizin çıktısı ve çıkış kodu değişmez. Tek bir çalıştırma için ayarı geçersiz kılmak adına `TUIST_COVERAGE_UPLOAD=1` veya `TUIST_COVERAGE_UPLOAD=0` olarak ayarlayın.

Kapsam, Tuist'in onu toplayan her çalıştırmayla yüklediği ve commit'i kendi dalına yerleştirdiği Git geçmişine bağlıdır. Bir Git deposu dışında yapılan bir çalıştırma test sonuçlarını yükler ancak kapsam yüklemez. Bir dal yerine bir commit'in checkout'undan yapılan bir çalıştırmanın bir dalı yoktur ve commit'ini bir dala yerleştirmez; Tuist'in tanımadığı bir CI sisteminde, <.localized_link href="/guides/features/test-insights/rust#continuous-integration">sürekli entegrasyon</.localized_link> sayfasında açıklandığı üzere dalı `TUIST_GIT_BRANCH` ile adlandırın.

### Kapsam yolları {#coverage-paths}

Varsayılan olarak Tuist, testlerinizin çalıştırdığı deponuzdaki her dosyayı ölçer. Depo, bir monorepo'da olduğu gibi başka projeleri de barındırdığında, kapsamı ve <.localized_link href="/guides/features/selective-testing/rust#monorepos">kapsam tabanlı test seçimi</.localized_link> özelliğini `paths` kullanarak projenize ait dosyalarla sınırlayın:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
paths = ["**", "../shared/**", "!crates/generated/**"]
```

Bir `tuist.toml` dosyasında, `[test_insights.coverage]` bölümüne `paths` ekleyin.

- **Kalıplar.** Kök `Cargo.toml` dosyasının dizini olan workspace kökününe göre göreli glob'lar; tıpkı <.localized_link href="/guides/features/selective-testing/rust#tracked-files">takip edilen dosyalar</.localized_link> gibi. Yani `**` tüm workspace'i kapsar ve `../shared/**` kardeş bir dizine ulaşır. `*` ve `?` bir dizin içinde kalırken, `**` herhangi bir sayıda dizinle eşleşir.
- **Hariç tutmalar.** `!` ile başlayan bir kalıp, eşleştiği dosyaları hariç tutar ve diğer kalıplara göre öncelik kazanır. Yalnızca hariç tutmalar içeren bir liste, geri kalan her şeyi korur.
- **Yol bağımlılıkları.** `paths` en az bir hariç tutma olmayan kalıp içerdiğinde, deponun içinde bulunan ve workspace üyesi olmayan workspace crate'lerinin her `path` bağımlılığının `src` dizini sizin için eklenir. Workspace üyeleri eklenmez: bunlar kalıplarınızın tanımladığı projedir.

`paths` dışındaki dosyalar hiçbir zaman yüklenmez veya depolanmaz, bu nedenle herhangi bir değer, dosya listesi veya seçimin okuduğu test bazlı kayıtta görünmezler. Seçim, takip edilen dosyaları kontrol etmeden önce `paths` dışındaki değiştirilmiş bir dosyayı düşürür, bu nedenle Tuist'in varsayılan takip edilen dosyaları yalnızca yollarınızın içinde eşleşir (bkz. <.localized_link href="/guides/features/selective-testing/rust#monorepos">Monorepo'lar</.localized_link>). `paths` değerini belirtmediğinizde hiçbir şey filtrelenmez.

`paths` değerini değiştirmek bir commit'i eksik yapmaz veya tam bir çalıştırma zorlamaz. Eklediğiniz dosyalar, onları ölçen bir sonraki çalıştırmadan itibaren sayılmaya başlar.

### Parçalı çalıştırmalar {#sharded-runs}

Testlerinizi <.localized_link href="/guides/features/test-sharding/rust">parçalara ayırdığınızda</.localized_link>, kapsam açık şekilde çalışan her parça kendi hedeflerinin kapsamını raporlar ve Tuist bir çalıştırmanın parçalarını tek bir değer altında birleştirir. Bir parça, test suite'in bir kısmını bilerek çalıştırır, bu nedenle commit'in kapsamını eksik bırakmaz.

### CI'da her commit'i tamamlama {#complete-each-commit}

Bir commit'in kapsamı genellikle birkaç job'dan gelir: her parça veya özellik seti için bir tane. Tuist bunların sonuncusunun ne zaman rapor verdiğini bilemez, bu yüzden siz söyleyin. Bir commit için tüm test job'ları bittiğinde, hepsine bağımlı bir job'da şunu çalıştırın:

```sh
tuist coverage complete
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
    - run: tuist coverage complete
```

Varsayılan olarak, bir job kendisine bağımlı olduğu bir job başarısız olduğunda veya atlandığında atlanır. `!cancelled()` onu yine de çalıştırır: başarısız testler bile kapsamlarını raporlar. Bunu, iptal edilen bir iş akışının tüm testleri çalışmadan önce commit'ini de tamamlayan `always()`'a tercih edin. Diğer CI sağlayıcılarında, test job'larının sonucundan bağımsız olarak çalışacak şekilde job'ı yapılandırın.

Komut, commit'i checkout'un `HEAD`'inden, yani testlerinizin çalıştığı commit'ten okur; başka bir commit belirtmek için `--commit <sha>` parametresini kullanın. Bir commit tamamlanana kadar, kapsamı şu şekilde görünür: **Devam ediyor** ve dalının trendine dahil olmaz.

Testlerinizin çalıştığı commit'i tamamlayın. GitHub'ın `pull_request` olayında bu, `actions/checkout`'un checkout ettiği merge commit'idir, pull request'in head'i değil; bu nedenle test job'larınız onu da checkout etmediği sürece `--commit`'e `github.event.pull_request.head.sha` geçirmeyin.

Hiçbir şey bir commit'i tamamlamazsa, Tuist onu son yüklemesinden iki saat sonra tamamlar. Daha sonra ulaşan kapsam verileri de dikkate alınır. O zamana kadar, son commit'lerinizin tümünde bulunan bir scheme eksikse, commit **Eksik**.

## Nasıl çalışır {#how-it-works}

### Tuist neyi ölçer {#what-tuist-measures}

- **Paketler.** Her Cargo paketi, panoda kendi kapsamıyla birlikte bir hedef olarak yer alır.
- **Yalnızca ürün kodu.** Entegrasyon testleri, kıyaslamalar ve örnekler (`tests/`, `benches/` ve `examples/` dizinleri ve bu türdeki hedefler) test kodudur. Tuist bunları saklar ancak her hesaplamada bunları hariç tutar. Bir `#[cfg(test)]` modülündeki birim testleri kaynak dosyalarının bir parçasıdır, bu nedenle satırları `cargo llvm-cov`'daki gibi onunla birlikte sayılır..
- **Fonksiyonlar** Her satır, kendisinden hemen yukarıda başlayan fonksiyona aittir. Genel bir fonksiyon, kaç farklı tip ile somutlaştırılmış olursa olsun bir kez sayılır.
- **Doctest'ler** her zamanki gibi çalışır ancak ölçülmezler.

Kapsam testlerle sınırlandırıldığında (`[test_insights.coverage]` altında `scope = "test"` veya `TUIST_TEST_COVERAGE_SCOPE=test`), Tuist her testin hangi kodu çalıştırdığını da kaydederek <.localized_link href="/guides/features/selective-testing/rust">kapsama tabanlı test seçimi</.localized_link> yapılmasını sağlar. Testleri birbirinden ayırt etmek için bu tür bir çalıştırma, tıpkı `cargo test -- --exact <name>` komutunda olduğu gibi, test ikili dosyasındaki her testi kendi sürecinde başlatır ve bir testin paketinizden başlattığı bir programda (`CARGO_BIN_EXE_<name>`) çalıştırdığı kod o teste sayılır. Testler yine de paralel çalışır; CPU başına en fazla bir test veya `--test-threads`.

### Atlanan testler {#skipped-tests}

<.localized_link href="/guides/features/selective-testing/rust">Kapsama alanına dayalı test seçiminin</.localized_link> atladığı testler bir sonraki aşamaya taşınır: Tuist, kapsama alanı onları atlamaya karar veren önceki çalıştırmadan neyi kapsadıklarını doldurur, böylece commit'in hesaplaması eksiksiz kalır.

Bir çalıştırmanın kendi argümanları testleri hariç tuttuğunda, örneğin bir test adı filtresi, `--skip`, `--ignored`, `-p`, `--exclude`, `--lib` veya `--test`, commit'in kapsamı **Eksik**, hariç tutulan bir şey olmayan başka bir commit çalıştırması da çalıştırılmadıysa. Her test ikili dosyası çalışmadan `cargo test`'i durduran bir hata da aynı etkiye sahiptir. Kalan ikili dosyaları çalıştırmaya devam etmek için `--no-fail-fast` ekleyin.

Bazı testler kasıtlı olarak hariç tutulur ve bir commit'i eksik yapmaz:

- **<.localized_link href="/guides/features/test-insights/flaky-tests/rust">karantina</.localized_link> tarafından atlanan testler.** Sanki kaldırılmışlar gibi hariç tutulurlar, bu nedenle yalnızca onların kapsadığı satırlar kapsanmamış sayılır.
- **Diğer shard'ların hedefleri**, testlerinizi shard'lara ayırdığınızda.
- **Yok sayılan testler** (`#[ignore]`), varsayılan olarak çalışmazlar.

### Commitlenmemiş değişiklikler {#uncommitted-changes}

Takip edilen dosyalarında commitlenmemiş değişiklikler bulunan bir checkout'tan yapılan bir çalıştırma, commit'e ait olmayan kodu ölçer, bu nedenle kapsamı commit'e sayılmaz. Çalıştırma uyarı verir ve değiştirilen dosyaları listeler. CI işinizin kaynakların yanına yazdığı, derleme çıktıları veya kapsam raporları gibi dosyalar, Git onları takip etmediği sürece değişiklik sayılmaz. Yalnızca bu tür çalıştırmalar bir commit'i ölçtüğünde, kapsamı **Eksik**, olur ve `tuist coverage complete` nedenini belirtir.

### Eksiksiz ve eksik commit'ler {#commit-status}

Panodaki her commit'in bir durumu vardır:

| Durum | Anlamı |
| --- | --- |
| Devam ediyor | Çalıştırmalar kapsamlarını raporladı, ancak `tuist coverage complete` henüz bu commit için çalışmadı ve son yükleme iki saatten kısa bir süre önce yapıldı. |
| Eksiksiz | Commit'in çalıştırmalarındaki her test çalıştırıldı veya kasıtlı olarak hariç tutuldu. |
| Eksik | Bazı kapsamlar belirlenemedi, bu nedenle hesaplaması alt sınırdır. |
| Ölçülmedi | Hiçbir çalıştırma commit için kapsam bildirmedi. |

Bir dalın trendi yalnızca eksiksiz commit'leri içerir.

## Performans etkisi {#performance-impact}

Enstrümantasyonlu kod biraz daha yavaş çalışır ve test başına bir süreç başlatmak her teste biraz zaman ekler. Tuist yalnızca deponuzdaki crate'leri enstrümente eder: bağımlılıklar normal derlemelerinizdeki gibi derlenir ve önbellekten gelmeye devam eder. Tuist, kendi crate'lerinizin her iki varyantını da hedef dizinde tutar, bu nedenle kapsamlı ve kapsamsız çalıştırmalar arasında geçiş yapmak, kodları değişmediği sürece onları yeniden derlemez.

## Sınırlamalar {#limitations}

- **Hedefe özgü `rustflags` içeren özel `rustc-wrapper`.** Projeniz kendi `rustc-wrapper` değerini ayarladığında, Tuist bunun yerine `-C instrument-coverage` bayrağını Cargo'nun `build.rustflags` değerine ekler. Bir Cargo yapılandırma dosyasındaki `target.<triple>.rustflags` girdisi bunların yerine geçer, bu nedenle bayrağı oraya kendiniz ekleyin. Testleri kapsama verisi oluşturmayan bir çalıştırma bunu belirtir.
- **Yapılandırılmış hedef çalıştırıcıları.** Tuist, test ikili dosyalarını kendi çalıştırıcısı üzerinden başlatır. Bir Cargo yapılandırma dosyasındaki `target.<triple>.runner` bunun yerini alır: çalıştırmanın kapsama verisi yine de yüklenir, ancak Tuist hangi test ikili dosyasının neyi yürüttüğünü ayırt edemez. `CARGO_TARGET_<TRIPLE>_RUNNER` ortam değişkeni aracılığıyla ayarlanan bir çalıştırıcı, her test ikili dosyasının kapsama verisini korur, ancak her testin değil; bu nedenle böyle bir çalıştırma test seçimi için hiçbir şey kaydetmez.
- **Fork'lardan gelen pull request'lerden kapsama verisi alınamaz.** Kapsama verisi yalnızca Tuist ile kimlik doğrulaması yapan çalıştırmalar tarafından yüklenir ve CI genellikle fork'lardan açılan pull request'ler için gizli anahtarları ve kimlik belirteçlerini gizli tutar.

## Kapsama verisini sorgulama {#querying}

Panonun **Kod Kapsamı** sayfası her commit'in kapsama oranını, paketlerini ve dosyalarını, ayrıca her dosyanın içerdiği fonksiyonları gösterir. Aynı verilere ajanlar <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol sunucusu</.localized_link> aracılığıyla erişebilir..
