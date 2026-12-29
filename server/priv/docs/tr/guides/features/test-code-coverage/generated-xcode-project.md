---
{
  "title": "Oluşturulan Xcode projesi",
  "titleTemplate": ":title · Kod Kapsamı · Özellikler · Kılavuzlar · Tuist",
  "description": "İkili önbelleğin ve seçici testin atladığı kodlar dahil olmak üzere, Tuist tarafından oluşturulan bir Xcode projesinin kod kapsamını dosya başına ve commit başına ölçün."
}
---
# Oluşturulan Xcode projesi {#generated-xcode-project-code-coverage}

Kod kapsamı, testlerinizin kodunuzun hangi satırlarını çalıştırdığını gösterir. Tuist, her `tuist test` çalıştırmasının satır kapsamını yükler ve bir commit'in çalıştırmalarını proje, her hedef ve her dosya için tek bir değerde birleştirir. Panonun **Kod Kapsamı** sayfası bunu commit başına ve her dal için bir eğilim olarak gösterir.

<!-- @snippet: ./_xcode-requirements -->

Tuist işi atladığında değer doğru kalır. <.localized_link href="/guides/features/cache/module-cache">İkili önbellekten</.localized_link> gelen hedefleriniz kapsam sayaçlarıyla derlenir, böylece kodları kaynaktan derlenen kodlar gibi ölçülür. Ve <.localized_link href="/guides/features/selective-testing/generated-xcode-project">seçici test</.localized_link> bir test hedefini atladığında, hedef daha önceki bir çalıştırmada sahip olduğu kapsamı, [hedef düzeyindeki kapsamı](#target-level-coverage) Tuist'in her çalıştırmada kaydetmesi sayesinde korur.

## Kurulum {#setup}

### Kapsamı açma {#turn-coverage-on}

`Tuist.swift` dosyanızın oluşturma seçeneklerinde kapsamı açın ve varsayılan olarak kapalı olan kapsam yüklemesini açın:

```swift
import ProjectDescription

let tuist = Tuist(
    testInsights: .testInsights(coverage: .coverage(upload: true)),
    project: .tuist(
        generationOptions: .options(
            coverage: .coverage(enabled: true)
        )
    )
)
```

Oluşturma seçeneği açıkken:

- Tuist'in oluşturduğu her şemanın test eylemi kapsamı toplar ve `coverage` ayarlanmamış olarak bıraktığınız, sizin tanımladığınız her şemanın test eylemi de aynı şekilde toplar. `.options(coverage: false)` veya `.options(coverage: true)` içeren bir şema kendi değerini korur. Test planları kendi kapsamlarını belirler: Tuist'in oluşturduğu test planları için `.testPlans(_:coverage:)` yöntemine `coverage: true` parametresini iletin.
- Projenizin kendi hedefleri, Debug yapılandırmalarında kapsam sayaçlarıyla ikili önbellekten okunur ve önbelleğe alınır. Bakınız [Nasıl çalışır](#instrumented-binaries).

`TUIST_COVERAGE_ENABLED` ve `TUIST_COVERAGE_UPLOAD` ortam değişkenleri (`1` veya `0`), `enabled` ve `upload` seçeneklerinden önceliklidir. Bunları tek bir komut için değil, önbelleği hazırlayan ve okuyan komutların uyumlu olması için CI iş akışı gibi tüm bir ortam için ayarlayın.

> [!IMPORTANT] DEĞERİ HER YERDE AYNI TUTUN
> Oluşturma seçeneği, projenizin hedeflerinin önbellek anahtarlarını ve test hedeflerinin seçici test hash'lerini değiştirir. Önbelleği paylaşan her makinede aynı değeri kullanın ve bunu ortamdan türetmeyin (örneğin `Environment.isCI`'den). Kapsamı kapalı bir çalıştırma, kapsamı açık çalıştırmaların ikili dosyalarını veya seçici test sonuçlarını yeniden kullanmaz.

### Şemaları hariç tutma {#leave-schemes-out}

Bazı test paketleri kapsamınıza dahil olmamalı. Örneğin, uygulamanızı veya CLI'ınızı başka bir işlemden yönlendiren kabul veya uçtan uca testler, kapsamın göremediği kodu çalıştırır ve bunları toplamak sadece onları yavaşlatır. Şemalarının test eyleminde kapsamı kapatın:

```swift
.scheme(
    name: "AcceptanceTests",
    testAction: .targets(
        ["AcceptanceTests"],
        options: .options(coverage: false)
    )
)
```

Şema, `Tuist.swift` seçeneği veya `TUIST_COVERAGE_ENABLED` ne derse desin kapsamı kapalı tutar ve çalıştırmaları bir commit'in kapsamına sayılmaz. Kapsam şema başına toplanır, bu nedenle bir test hedefini hariç tutmak için onu kendi şemasına taşıyın.

### Testlerinizi çalıştırma {#run-your-tests}

Testlerinizi her zamanki gibi `tuist test` ile çalıştırın:

```sh
tuist test
```

Tuist, çalıştırmanın topladığı kapsamı test sonuçlarıyla birlikte yükler. Bu, <.localized_link href="/guides/features/test-sharding/generated-xcode-project">parçalı çalıştırmaları</.localized_link> ve başka bir işte `--without-building` ile derlenen ürünleri test eden çalıştırmaları da içerir. Bir çalıştırmanın kapsamını Tuist'e yüklememek için, örneğin fork'lardan gelen pull request'leri çalıştıran işlerde, `TUIST_COVERAGE_UPLOAD=0` ayarlayın.

### CI'da her commit'i tamamlama {#complete-each-commit}

Bir commit'in kapsamı genellikle birkaç işten gelir: her şema, her parça veya her platform için bir iş. Tuist bunların sonuncusunun ne zaman rapor verdiğini bilemez, bu yüzden siz söyleyin. Bir commit için tüm test işleri bittiğinde, hepsine bağımlı bir işte şunu çalıştırın:

```sh
tuist coverage complete
```

Örneğin GitHub Actions'ta:

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: macos-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: tuist coverage complete
```

Varsayılan olarak, bir iş kendisiyle bağımlı olduğu bir iş başarısız olduğunda veya atlandığında atlanır. `!cancelled()` ifadesi onu yine de çalıştırır: başarısız olan testler yine de kapsama alanlarını raporlar. İptal edilen bir iş akışının tüm testleri çalışmadan önce commit'ini tamamlayan `always()` ifadesine tercih edin. Diğer CI sağlayıcılarında, test işlerinin sonucundan bağımsız olarak çalışacak şekilde ayarlayın.

Komut, checkout'un `HEAD`'inden, yani testlerinizin çalıştığı commit'i okur; başka bir commit belirtmek için `--commit <sha>` parametresini iletin. Bir commit tamamlanana kadar, kapsamı **Devam ediyor** olarak görünür ve dalının eğilimine dahil edilmez.

Testlerinizin çalıştığı commit'i tamamlayın. GitHub'ın `pull_request` olayında bu, `actions/checkout`'un checkout ettiği merge commit'tir, pull request'in head'i değil; bu nedenle test işleriniz onu da checkout etmediği sürece `--commit` parametresine `github.event.pull_request.head.sha` geçirmeyin.

Eğer hiçbir şey bir commit'i tamamlamazsa, Tuist onu son yüklemesinden iki saat sonra tamamlar. Daha sonra gelen kapsama verileri hala sayılır. O zamana kadar yakın geçmişteki tüm commit'lerinizin sahip olduğu bir scheme eksikse, commit **Tamamlanmamış**.

### Kapsam yolları {#coverage-paths}

Diğer projeleri de barındıran bir depoda, kapsamı ve kapsama dayalı test seçimini `Tuist.swift` dosyanızın dizinine göreli glob'ler olan `.coverage(upload: true, paths: ["**", "../Shared/**"])` ile projenize ait dosyalarla sınırlayın. En az bir kalıp bir dışlama değilse, projenizin depo içindeki yerel Swift paketleri otomatik olarak eklenir. <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">Xcode kılavuzu</.localized_link> kalıpları açıklar.

### Varsayılan dalınızda tüm paketi çalıştırma {#full-runs}

> [!IMPORTANT] TAM BİR ÇALIŞTIRMA AYARLAYIN
> Seçici test, yalnızca atlanan hedefleri taşıyacak daha önceki bir çalıştırma varsa bir commit'in kapsamını eksiksiz tutar. Varsayılan dalınızda seçici test olmadan her testin bir çalıştırmasını planlayın:
>
> ```sh
> tuist test --no-selective-testing
> ```
>
> Her birleştirmede bir kez olması idealdir. Az değişikliğin olduğu bir depo için günlük veya haftalık yeterli olabilir. Kaydedilen kapsam 31 gün sonra sona erer, bu yüzden bundan daha sık çalıştırın.

Taşınan kapsam tam çalıştırmalara dayanır. Tam çalıştırmalar, her hedefin kaydedilen kapsamını sona ermeden önce yeniler ve seçici bir çalıştırmanın derlemediği dosyaların güncel durumunu Tuist'e sağlar. Bir depo tam çalıştırmalar arasında ne kadar çok değişirse, seçici bir çalıştırma o zamandan beri değişmiş bir dosyayı o kadar sık bulur ve commit'inin kapsamı **Tamamlanmamış**.

## Hedef düzeyindeki kapsam {#target-level-coverage}

Bir çalıştırmanın kapsamı, tüm çalıştırmanın neleri yürüttüğünü gösterir, her test hedefinin neleri yürüttüğünü değil. Seçici test bir hedefi atladığında, Tuist kapsamını ileriye taşımak için o hedefin önceki bir çalıştırmada neleri yürüttüğünü bilmelidir.

Böylece her çalıştırmada Tuist, her test hedefinin hangi dosyaları ve satırları yürüttüğünü de kaydeder. Bu bilgileri Xcode'un her test süreci için oluşturduğu kapsama verilerinden okur; dolayısıyla bağlamanız veya yapılandırmanız gereken bir şey yoktur. Kayıtlar macOS ve simülatörlerde tutulur, cihazlarda tutulmaz. tvOS, watchOS ve visionOS simülatörleri Tuist 4.221.0-rc.4 veya daha yeni bir sürüm gerektirir. UI testleri, kontrol ettikleri uygulama hakkında herhangi bir kayıt tutmaz, çünkü uygulamanın kodu kendi sürecinde çalışır.

## Nasıl çalışır {#how-it-works}

### Enstrümantasyonlu ikili dosyalar {#instrumented-binaries}

İkili önbellekten gelen bir hedef, önceden derlenmiş bir ikili dosyadır ve bir test çalıştırması, ancak ikili dosya kapsam sayaçlarıyla derlendiyse kodunu ölçebilir. Kapsam açıkken, ikili önbellek projenizin kendi hedeflerinin enstrümantasyonlu bir varyantını saklar ve her komut bu varyantı okur ve önbelleğe alır:

- **Hata ayıklama yapılandırmaları** enstrümantasyonlu varyantı kullanır: `tuist cache` bunu önbelleğe alır, `tuist generate` ve `tuist test` ise bunu okur.
- **Release yapılandırmaları** her zaman düz varyantı kullanır, böylece yayınladığınız şey asla kapsam sayaçları içermez.
- **Harici paketler** her zaman düz varyantı kullanır. Tuist yalnızca deponuzun kodunu ölçer.

Önbelleği, test işlerinizle aynı ortamda kapsam açıkken önbelleğe alın ki `tuist test` enstrümantasyonlu ikili dosyaları bulabilsin. Bir çalıştırma kapsam topladığında ancak hedeflerinizi önbellekten düz ikili dosyalar olarak aldığında, Tuist sizi uyarır ve kodları ölçülmez. <.localized_link href="/guides/features/cache/module-cache#code-coverage">Modül önbelleği</.localized_link> varyantları ayrıntılı olarak belgeler.

### Makineler arası yollar {#paths-across-machines}

Enstrümantasyonlu ikili dosyalar, kaynak yollarını derlendikleri checkout'a göre kaydeder, bu nedenle CI'da önbelleğe alınan bir ikili dosya herhangi bir geliştiricinin makinesinde doğru dosyaları ölçer.

<.localized_link href="/guides/features/cache/xcode-cache">Xcode önbelleği</.localized_link>, ön ek eşleştirmesi aracılığıyla aynı şekilde çalışır; Tuist bunu, Xcode'un kendi kapsam raporu eşlenen yolları çözümleyemediği için kapsam toplayan derlemelerde varsayılan olarak kapatır. Xcode 27 ve sonraki sürümlerde, `enableCaching` açıkken `prefixMapping: true` bunu açık tutar, böylece kapsam derlemeleri derleme sonuçlarını checkout'lar arasında da paylaşır:

```swift
.options(coverage: .coverage(enabled: true, prefixMapping: true))
```

Tuist'in yüklemesi eşlenen yolları çözer, ancak Xcode'un kapsam raporu ve `xccov` bu dosyaları dışarıda bırakabilir. Bkz. <.localized_link href="/guides/features/cache/xcode-cache#coverage-with-prefix-mapping">Ön ek eşleştirmesi ile kapsam</.localized_link>.

### Atlanan testler {#skipped-tests}

Seçici test, daha önceki başarılı bir çalıştırma onu aynı hash ile zaten test ettiyse bir test hedefini atlar. Hash, hedefin kaynaklarını, testlerini ve tüm bağımlılıklarını kapsar, bu nedenle aynı hash aynı kod üzerinde aynı testler anlamına gelir. Tuist, [hedef düzeyindeki kapsamı](#target-level-coverage) önceki çalıştırmanın hedef için kaydettiği şekilde yeniden kullanır. Eğer hiçbir şey kaydetmediyse, örneğin o zamanlar kapsam kapalıydıysa veya çalıştırma 31 günden eskiyse, taşınacak bir şey yoktur ve commit **Tamamlanmamış**.

Seçici bir çalıştırma ayrıca her dosyayı derlemez. Derlemediği dosyalar için Tuist, dosyalar o zamandan beri değişmediği sürece en yakın önceki tam çalıştırmadan satırları alır. Bu nedenle [tam çalıştırmalar](#full-runs) varsayılan dalınızda önemlidir.

`--skip-test-targets` veya `-skip-testing` ile kendinizin atladığı testler ileriye taşınmaz: çalıştırmaları bunları dışarıda bırakan bir commit **Tamamlanmamış**, ta ki o commit'te başka bir çalıştırma onları çalıştırana kadar. Karantinanın atladığı testler kapsamın hiçbir parçası değildir: Tuist ne onları taşır ne de commit'i **Tamamlanmamış** onlar için Tamamlanmamış olarak işaretlemez.

### Tamamlanmış ve tamamlanmamış commit'ler {#commit-status}

Panodaki her commit'in bir durumu vardır:

| Durum | Anlamı |
| --- | --- |
| Devam ediyor | Çalıştırmalar kapsama verilerini raporladı, ancak `tuist coverage complete` henüz commit için çalışmadı ve son yükleme iki saatten daha kısa bir süre önce yapıldı. |
| Tamamlandı | Commit şemalarının her testi çalıştırıldı veya ileriye taşındı. |
| Tamamlanmamış | Bazı kapsam verileri belirlenemedi, bu nedenle rakam bir alt sınırdır. |
| Ölçülmedi | Bu commit için kapsama alanı bildiren bir çalıştırma yok. |

Bir dalın trendi yalnızca tamamlanmış commit'leri içerir. Bir commit şu durumlarda tamamlanmamış sayılır:

- Seçici test, ileri taşınamayan bir hedefi atladı: önceki çalıştırma bunun için kapsama alanı kaydetmedi, seçici çalıştırmanın derlemediği bir dosya son tam çalıştırmadan bu yana değişti veya commit her hedefi etkileyen dosyaları (örneğin `Package.resolved`) değiştirdi, `Project.swift` veya bir `.xcconfig`.
- Bir çalıştırma `--skip-test-targets` veya `-skip-testing` ile testleri atladı ve commit'teki başka bir çalıştırma bunları çalıştırmadı.
- Bir çalıştırma hedeflerinizi ikili önbellekten düz ikili dosyalar olarak aldı.
- Bir şemanın her çalıştırması `-only-testing` ile daraltıldı.
- Bir şemanın kapsama alanı yalnızca commitlenmemiş değişikliklere sahip bir checkout'taki CI çalıştırmalarından geldi.

## Performans etkisi {#performance-impact}

Kapsama alanı toplama, çoğunlukla testler bittikten sonra Xcode kapsama raporunu yazarken ve Tuist kapsama alanını dışa aktarırken ek yük getirir. Testleri derlemek ve çalıştırmak, kapsama olmadan geçtiği kadar sürer. Enstrümantasyonlu derlemeler ayrıca DerivedData'da ve Debug ikili önbelleğinde daha fazla disk alanı kaplar. Release derlemeleri ve arşivler etkilenmez.

## Sınırlamalar {#limitations}

### Kapsama alanı toplayan şemaların Release derlemeleri {#release-builds}

Bir şemanın test eylemi kapsama alanı topladığında, Xcode Release dahil herhangi bir konfigürasyonda, o şema için `xcodebuild build` tarafından kaynaktan derlenen hedefleri de enstrümanlar. `xcodebuild archive` bu ayarı yok sayar, bu nedenle arşivler hiçbir zaman enstrümantasyonlu olmaz. Arşivleri dağıtın veya `.options(coverage: false)` seçeneğine sahip bir şemadan Release ürünleri derleyin..

### Diğer kapsama alanı araçları {#other-coverage-tools}

`-enableCodeCoverage YES` yalnızca Xcode'daki gibi bir çalıştırmanın kapsama alanı toplayıp toplamayacağına karar verir. Tuist'in enstrümantasyonlu ikili dosyaları önbellekten okumasını sağlamaz, bu nedenle bunun yerine `Tuist.swift` seçeneğini veya `TUIST_COVERAGE_ENABLED` değişkenini kullanın.

Başka bir kapsama alanı aracını beslemek için `tuist test` komutunun her çalıştırmanın kapsama alanını LCOV olarak yazmasını sağlayın. Bu, Tuist'in yüklediği kapsama alanının aynısıdır; depo göreli yolları ve ikili önbellekten gelen kodu içerir:

```sh
tuist test --coverage-output-path coverage
```

Her çalıştırma `coverage/<result bundle name>.lcov` dosyasını yazar. Parçalanmış bir çalıştırmanın dosyalarını `lcov -a` ile birleştirin. Bu seçenek, kapsama alanı yüklemenin açık olmasını gerektirir.

Xcode'un kendi kapsama raporu ve onu okuyan araçlar, yalnızca Xcode'un o çalıştırmada derlediği hedefleri içerir; ikili önbellekten gelen kodu asla içermez. Tuist'in yüklemesi her ikisini de ölçer. Bir hedefin kapsama alanını Xcode'un raporunda görmek istiyorsanız, projeyi o hedef kaynaktan derlenecek şekilde oluşturun: `tuist generate MyTarget`, `MyTarget` hedefini kaynak olarak tutar ve geri kalanını önbellekten alır.

## Kapsama alanını sorgulama {#querying}

`tuist coverage` komutları, panonun gösterdiklerini okur. `--commit` olmadan, `--branch` veya varsayılan dalınızın en son tamamlanmış commit'ini okurlar:

```sh
tuist coverage show                          # the project's coverage and its targets
tuist coverage files --commit <sha>          # files, least covered first
tuist coverage file Sources/Cart.swift --lines  # a file's functions, with per-line counts
tuist coverage targets                       # targets, least covered first, then those taken from the binary cache without coverage
tuist coverage commits --branch main         # a branch's commits with their status and change, newest first
tuist coverage runs --commit <sha>           # the test runs behind a commit, marked full, partial or discarded
tuist coverage branches                      # the branches with coverage
```

Bir test çalıştırmasının kendi kapsama alanı `tuist test show <test-run-id>` ile gösterilir.

Hepsi betik yazımı için `--json` seçeneğini kabul eder. Aynı verilere ajanlar aracılığıyla <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol sunucusu</.localized_link> üzerinden erişilebilir..
