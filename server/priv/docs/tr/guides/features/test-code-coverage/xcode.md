---
{
  "title": "Xcode Kod Kapsamı",
  "titleTemplate": ":title · Kod Kapsamı · Özellikler · Kılavuzlar · Tuist",
  "description": "Xcode projelerinin kod kapsamını Tuist'e yükleyin ve dosya bazında ve commit bazında takip edin."
}
---
# Xcode kod kapsamı {#xcode-code-coverage}

Kod kapsamı, testlerinizin kodunuzun hangi satırlarını çalıştırdığını gösterir. Tuist, her test çalıştırmasının satır kapsamını yükler ve bir commit'in çalıştırmalarını proje, her hedef ve her dosya için tek bir değerde birleştirir. Panonun **Kod Kapsamı** sayfası bunu commit bazında ve her dal için bir eğilim olarak gösterir.

<!-- @snippet: ./_xcode-requirements -->

> [!TIP]
> Projenizi Tuist ile oluşturuyorsanız, bunun yerine <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">oluşturulan proje kılavuzunu</.localized_link> izleyin: bu kılavuz, ikili önbellekten gelen kodu ölçer ve seçici testin atladığı test hedeflerinin kapsamını ileriye taşır.

## Kurulum {#setup}

### Kapsamı topla {#collect-coverage}

Kapsam yüklemesini `Tuist.swift` dosyanızda açın. Varsayılan olarak kapalıdır:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "my-account/my-project",
    testInsights: .testInsights(coverage: .coverage(upload: true)),
    project: .xcode()
)
```

`TUIST_COVERAGE_UPLOAD` ortam değişkeni (`1` veya `0`), seçeneğe göre önceliklidir; örneğin, çatallardan gelen çekme isteklerini çalıştıran işlerde yüklemeyi kapatmak için kullanılabilir.

Ardından **Kod Kapsamı** şemanızın test eyleminde (**Şemayı Düzenle › Test › Seçenekler**), veya çalıştırmaya `-enableCodeCoverage YES` parametresini geçirin ve testlerinizi `tuist xcodebuild test` üzerinden çalıştırın:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -enableCodeCoverage YES
```

Tuist, çalıştırmanın topladığı kapsamı test sonuçlarıyla birlikte yükler.

### CI'da her commit'i tamamlayın {#complete-each-commit}

Bir commit'in kapsamı genellikle birkaç işten gelir: her şema, her parça veya her platform için bir iş. Tuist, bunların sonuncusunun ne zaman rapor verdiğini bilemez, bu yüzden siz söyleyin. Bir commit için tüm test işleri bittiğinde, bunların hepsine bağımlı bir işte bunu çalıştırın:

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

Varsayılan olarak, bir job, bağlı olduğu başka bir job başarısız olduğunda veya atlandığında atlanır. `!cancelled()` onu yine de çalıştırır: başarısız testler yine de kapsamlarını raporlar. İptal edilen bir iş akışının commit'ini tüm testleri çalışmadan tamamladığı için `always()` yerine bunu tercih edin. Diğer CI sağlayıcılarında, test job'larının sonucundan bağımsız olarak çalışacak şekilde job'ı yapılandırın.

Komut, checkout'un `HEAD`'inden, yani testlerinizin çalıştığı commit'ten okur; başka birini belirtmek için `--commit <sha>` parametresini kullanın. Bir commit tamamlanana kadar, kapsamı **Devam ediyor** olarak görünür ve dalının eğilimine dahil olmaz. <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#commit-status">Oluşturulan proje kılavuzu</.localized_link> her durumu açıklar.

Testlerinizin çalıştığı commit'i tamamlayın. GitHub'ın `pull_request` olayında bu, `actions/checkout`'ın checkout yaptığı merge commit'tir, pull request'in head'i değil; bu nedenle test job'larınız onu da checkout etmediği sürece `--commit` parametresine `github.event.pull_request.head.sha` geçirmeyin.

Hiçbir şey bir commit'i tamamlamazsa, Tuist onu son yüklemesinden iki saat sonra tamamlar. Daha sonra ulaşan kapsamlar yine de sayılır. O zamana kadar, son commit'lerinizin tümünde bulunan bir scheme eksikse, commit **Eksik**.

### Kapsam yolları {#coverage-paths}

Varsayılan olarak, Tuist testlerinizin çalıştırdığı depo dosyalarının her birini ölçer. Depo, monorepo'da olduğu gibi başka projeleri de barındırdığında, kapsamı ve <.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">kapsam tabanlı test seçimini</.localized_link> `paths` ile projenize ait dosyalarla sınırlayın:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**", "!Sources/Generated/**"])
    ),
    project: .xcode()
)
```

- **Kalıplar.** `Tuist.swift` dizinine göre göreli glob'lar; bu nedenle `**` tüm projeyi ifade eder ve `../Shared/**` bir kardeş dizine ulaşır. `*` ve `?` bir dizin içinde kalır ve `**` herhangi bir sayıda dizinle eşleşir.
- **Hariç tutmalar.** `!` ile başlayan bir kalıp, eşleştiği dosyaları hariç tutar ve diğer kalıplara göre önceliklidir. Yalnızca hariç tutmalar içeren bir liste, geri kalan her şeyi korur.
- **Yerel Swift paketleri.** Tuist'in oluşturduğu bir projede, `paths` en az bir hariç tutma olmayan kalıp içerdiğinde, projenin depo içinden derlediği yerel Swift paketlerinin dizinleri sizin için eklenir: `Tuist/Package.swift` içindeki `.package(path:)` bağımlılıkları ve projelerinizin `.local(path:)` paketleri.

`paths` dışındaki dosyalar asla saklanmaz, bu nedenle hiçbir şekilde, dosya listesinde veya seçimin okuduğu test başına kayıtlarda görünmezler. Seçim, izlenen dosyaları kontrol etmeden önce `paths` dışındaki değiştirilmiş bir dosyayı atar, bu nedenle Tuist'in varsayılan izlenen dosyaları yalnızca yollarınızın içinde eşleşir (bkz. <.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">Monorepos</.localized_link>). `paths` parametresini bıraktığınızda hiçbir şey filtrelenmez.

`paths` değerini değiştirmek bir commit'i eksik yapmaz veya tam bir çalıştırmayı zorlamaz. Eklediğiniz dosyalar, onları ölçen bir sonraki çalıştırmadan itibaren sayılmaya başlar.

## Atlanan testler {#skipped-tests}

Bir çalıştırma `-skip-testing` ile testleri atladığında, commit'in testlerinin kapsadığından daha azını ölçer ve Tuist bu testleri daha önceki bir çalıştırmadan ileriye taşıyamaz. Commit'in kapsamı **Eksik**, olur, ta ki commit'teki başka bir çalıştırma bunları çalıştırana kadar. Bir commit'i eksiksiz tutmak için, commit başına en az bir çalıştırmada her testi çalıştırın.

Karantinanın atladığı testler kapsamın hiçbir parçası değildir, bu nedenle bir commit'i asla **Eksik**.

## yapmaz. {#performance-impact}

Performans etkisi

## Kapsamı sorgulama {#querying}

`tuist coverage` komutları, panoda gösterilenleri okur. `--commit` belirtilmediğinde, `--branch` veya varsayılan dalınızın en son tamamlanmış commit'ini okurlar:

```sh
tuist coverage show                          # the project's coverage and its targets
tuist coverage files --commit <sha>          # files, least covered first
tuist coverage file Sources/Cart.swift --lines  # a file's functions, with per-line counts
tuist coverage targets                       # targets, least covered first, then those taken from the binary cache without coverage
tuist coverage commits --branch main         # a branch's commits with their status and change, newest first
tuist coverage runs --commit <sha>           # the test runs behind a commit, marked full, partial or discarded
tuist coverage branches                      # the branches with coverage
```

Bir test çalıştırmasının kapsamı `tuist test show <test-run-id>` ile görüntülenir.

Hepsi betik kullanımı için `--json` seçeneğini kabul eder.
