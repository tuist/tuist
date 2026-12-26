---
{
  "title": "Oluşturulan Xcode projesi",
  "titleTemplate": ":title · Seçici test · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Seçici Test ile yalnızca en son değişikliklerinizden etkilenen Xcode ve oluşturulan proje testlerini çalıştırın, böylece sürekli entegrasyon geri bildirimi saniyeler içinde sunar."
}
---
# Oluşturulan Xcode projesi {#generated-xcode-project}

Proje büyüdükçe, her push'ta her testi çalıştırmak ölçeklenemez hale gelir. Tuist'in seçici testi, Tuist'in <.localized_link href="/guides/features/projects/hashing">hashing algoritmasına</.localized_link> dayanarak yalnızca son başarılı test çalıştırmasından bu yana hedefleri değişen testleri çalıştırır..

<.localized_link href="/guides/features/projects">Oluşturulan projenizle</.localized_link> seçici test çalıştırmak için `tuist test` komutunu kullanın. Komut, projenizi <.localized_link href="/guides/features/projects/hashing">hash'ler</.localized_link> ve tıpkı <.localized_link href="/guides/features/cache/module-cache">modül önbelleği</.localized_link> için yaptığı gibi, başarılı olduğunda gelecekteki çalıştırmalarda nelerin değiştiğini belirlemek için hash değerlerini saklar. Gelecekteki çalıştırmalarda `tuist test`, testleri filtrelemek ve yalnızca son başarılı test çalıştırmasından bu yana değişmiş olanları çalıştırmak için hash değerlerini şeffaf bir şekilde kullanır.

`tuist test`, test paketinizi çalıştırırken derleme süresini iyileştirmek için yerel veya uzak depolama alanınızdaki mümkün olduğunca çok ikili dosyayı kullanmak üzere <.localized_link href="/guides/features/cache/module-cache">modül önbelleği</.localized_link> ile doğrudan entegre olur. Seçici test ile modül önbelleğe almanın kombinasyonu, CI üzerinde testleri çalıştırmanın aldığı süreyi önemli ölçüde azaltabilir.

Test çalıştırmalarınız yalnızca simülatörleri hedefliyorsa, `tuist test`'in önbelleğe alınmış ikili dosyaların yalnızca simülatör dilimlerini kullanması ve indirmesi için `--destination simulator` parametresini iletin. <.localized_link href="/guides/features/cache/module-cache#destination-selection">Hedef seçimine</.localized_link> bakın. Seçici test hash'leri her `--destination` değeri için aynıdır.

## Ayrı derleme ve test işleri {#separate-build-and-test-jobs}

Seçici test, ayrı derleme ve test işlerini destekler. Tuist'in derlemenin yaydığı ürünlerin yanına bir `selective-testing-graph.json` dosyası kalıcı hale getirebilmesi için derleme işinde `tuist test --build-only` komutunu çalıştırın. Bu grafik, seçici testin ihtiyaç duyduğu hash'leri taşır, böylece test işinin hangi hedefleri çalıştıracağını belirlemek için projeyi yeniden oluşturması veya Swift Package bağımlılıklarını çözmesi gerekmez.

Tuist, `--build-only` sırasında grafiği iki yere yazar:

- `-testProductsPath` ilettiğinizde `.xctestproducts` paketinin içine.
- Türetilmiş verilerin `Build/Products/` dizini altındaki her `.xctestrun` dosyasının yanına.

Herhangi bir çıktıyı derlenen ürünlerin yanına önbelleğe alın ve test işinde aynı yolu `--without-building` parametresine iletin. Her iki biçim de çalışır:

```sh
# Build job — writes an .xctestproducts bundle with the graph inside it.
tuist test MyScheme \
  --build-only \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'

# Test job — restores the same bundle.
tuist test MyScheme \
  --without-building \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'
```

```sh
# Build job — writes the graph as a sibling of each xctestrun in derived data.
tuist test MyScheme \
  --build-only \
  -- \
  -derivedDataPath artifacts/derived-data

# Test job — points --without-building at any of those xctestrun files.
tuist test MyScheme \
  --without-building \
  -- \
  -derivedDataPath artifacts/derived-data \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER' \
  -xctestrun artifacts/derived-data/Build/Products/MyScheme_iphonesimulator.xctestrun
```

Tuist bu grafiği girdinin yanında bulamadığında (örneğin, derleme işi `tuist test --build-only` yerine düz `xcodebuild build-for-testing` kullandığında), etkilenen hedefleri hala hesaplayabilmesi için projeyi yeniden oluşturmaya geri döner. Bu geri dönüş, test işinde Swift Package bağımlılıklarının çözümlenmesini gerektirir, bu nedenle önce `tuist install` komutunu çalıştırın veya işler arasında `Tuist/.build` dizinini önbelleğe alın.

Grafik, derleme zamanındaki haliyle kaynak ağacını yansıtır. Test işini, derleme işiyle aynı commit'e karşı çalıştırın; eğer ikisi arasında kaynak kayması olursa, hash'ler artık kaynakla eşleşmez ve seçici test, daha yeni kaynağa karşı aslında başarısız olacak testleri atlayabilir.

### Hangi parametreyi kullanmalıyım? {#which-flag-should-i-use}

`.xctestrun` ve `.xctestproducts` iki farklı Xcode çıktı biçimidir ve taşınabilirlik ile ardışık düzen kolaylığı arasında bir ödünleşim sunarlar:

- **`-testProductsPath` (`.xctestproducts`) — yeni ardışık düzenler için önerilir.** Kendi kendine yeten bir dizindir: derlenen `.xctest` ikili dosyaları ve `.xctestrun` dosyaları, yolları paket köküne göre göreli hale getirilmiş olarak içinde bulunur, böylece nereye giderse gitsin geçerliliğini korur.
- **`-xctestrun` (ham `.xctestrun`) — zaten türetilmiş veriler etrafında oluşturulmuş bir ardışık düzeniniz varsa bunu kullanın.** `xcodebuild build-for-testing` varsayılan olarak `<derivedData>/Build/Products/` dizininin en üstüne bir `.xctestrun` yazar ve onu o ağaçta başka bir yerde bulunan test paketlerine yönlendirir. Bunu başka bir işte yeniden kullanmak, `Build/Products/` içindeki yolları olduğu gibi korumak anlamına gelir.

Sıfırdan başlıyorsanız `-testProductsPath` tercih edin. Tuist'i zaten türetilmiş verileri önbelleğe alan mevcut bir ardışık düzene entegre ediyorsanız, derleme işi `tuist test --build-only` üzerinden çalıştığı sürece `-xctestrun` aynı hızlı yolu sağlar..

Her iki girdi modu da `-workspace` ile karşılıklı olarak dışlayıcıdır/`-project`/`-scheme`, bu nedenle Tuist, geçiş argümanları `-xctestrun` veya `-testProductsPath` içerdiğinde bu bayrakları atlar ve seçilen hedefleri `-only-testing` üzerinden iletir..

> [!WARNING]
> **Modül ve dosya düzeyi granülaritesi**
>
> Testler ve kaynaklar arasındaki kod içi bağımlılıkları tespit etmenin imkansız olması nedeniyle, varsayılan seçici testin maksimum granülaritesi hedef düzeyindedir. [kapsama stratejisi](#coverage-based-test-selection) onu tekil testlere kadar daraltır. Bu nedenle, seçici testin faydalarını en üst düzeye çıkarmak için hedeflerinizi küçük ve odaklı tutmanızı öneririz.


## Kapsama tabanlı test seçimi {#coverage-based-test-selection}

Varsayılan olarak, seçici test hash'i zaten geçmiş olan tüm test hedeflerini atlar. `.coverage()` stratejisi daha da ileri gider: kalan test hedeflerinde, önceki bir çalıştırmadaki kod kapsamı değişikliğinizin dokunduğu dosyaların hiçbirini içermeyen testleri de atlar. XCTest ve XCUITest testleriyle ve [Swift Testing](#swift-testing) bunun için kurulmuş paketlerdeki testlerle çalışır. `Tuist.swift` dosyasında etkinleştirin.:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

Yerel bir `tuist test`, varsayılan stratejide olduğu gibi kapsamdaki tüm testleri çalıştırır. Yerel ortamda da seçici test kullanmak için `local: true` parametresini iletin.:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(local: true))
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) manifestte ne belirtilmiş olursa olsun, tek bir çalıştırma için yerel seçimi açar veya kapatır.

Strateji şunları gerektirir:

- **Kapsam verileri CI çalıştırmalarınızda yüklenir.** Tuist, her testin yüklediği test bazlı kapsam verilerine göre testleri seçer. Kapsam yüklemeyen çalıştırmalar da dahil olmak üzere her çalıştırma seçim yapar: bkz. [Her testin neyi çalıştırdığını kaydetme](#recording-what-each-test-executed).
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 veya üstü** [test hedefleriniz tarafından bağlanan](#linking-testcoverageattribution). Her testin hangi dosyaları çalıştırdığını kaydeder ve Tuist'in seçmediği testleri atlar. Bu olmadan bir hedef yalnızca tamamen atlanır, tıpkı varsayılan davranışta olduğu gibi.
- **macOS veya bir simülatör.** Tuist, macOS'ta ve iOS, tvOS, watchOS ile visionOS simülatörlerinde yürütülen her testin kaydını tutar; fiziksel cihazlarda değil. tvOS, watchOS ve visionOS simülatörleri için Tuist CLI 4.221.0-rc.4 veya daha yeni bir sürüm gerekir.
- **Tam test çalıştırmaları, yeterince sıklıkla.** Her testin bir çalıştırması temel (baseline) oluşturur ve her testin neleri yürüttüğünü kaydeder. Seçici bir çalıştırma, aynı platformdaki commit geçmişinde yakın bir çalıştırma ile karşılaştırılır ve eğer bir temel yoksa hiçbir kapsam uygulamaz. Tuist CLI 4.221.0-rc.1 veya daha yeni bir sürümde, projenizin <.localized_link href="/guides/features/selective-testing#branch-rules">dal kuralları</.localized_link> hangi CI çalıştırmalarının temel oluşturduğuna karar verir: varsayılan olarak, varsayılan dalınızdaki her çalıştırma. Kuralların belirlediği tam bir çalıştırma, tıpkı `--no-selective-testing` seçeneğinin yaptığı gibi, hash değeri zaten geçmiş olan hedefleri de çalıştırır. Daha eski bir sürüm kullanıyorsanız, bunları kendiniz şu şekilde çalıştırın: [Her testin neyi çalıştırdığını kaydetme](#recording-what-each-test-executed) açıklar.

Strateji açıldığında, `tuist test` hash değeri zaten geçmiş olan hedefleri atlar, ardından Tuist'e kalan hedeflerin hangi testlerini değişikliğinizin etkileyebileceğini sorar. Etkilenen testi olmayan hedefler derlenmez. Yeni testler, en son başarısız olan testler, değiştirilmiş bir test dosyasındaki testler ve kayıtlı kapsamı olmayan testler her zaman çalışır.

Bazen kapsam uygulanmaz ve çıktı nedenini söyler: hash değeri geçmeyen hedeflerin her testi, varsayılan seçici testte olduğu gibi çalışır. Bu durum, aynı platformda yakın bir baz olmadığında, değişiklik 5.000'den fazla dosyaya dokunduğunda veya herhangi bir testi etkileyebilecek bir dosya, örneğin `Package.resolved` değiştiğinde gerçekleşir., , `Project.swift` veya bir `.xcconfig`. Her testi çalıştırmak için `--no-selective-testing` parametresini iletin..

### CI'da dal kuralları {#branch-rules-on-ci}

CI ortamında, projenizin <.localized_link href="/guides/features/selective-testing#branch-rules">dal kuralları</.localized_link> her çalıştırmanın testleri seçip seçmeyeceğini veya tüm testleri çalıştırıp çalıştırmayacağını ve her testin neleri yürüttüğünü kaydedip kaydetmeyeceğini belirler; böylece aynı `tuist test` komutu her dalda çalışır. Varsayılan olarak, varsayılan dalınızdaki çalıştırmalar, bu kanıtların yenilenmesi gerektiğinde tüm testleri çalıştırır ve her birinin neleri yürüttüğünü kaydeder; diğer tüm dallar ise seçim yapar. Kuralları şu bölümden değiştirin: **Proje ayarları → Test seçimi** panosunda. <.localized_link href="/guides/features/selective-testing#branch-rules">Dal kuralları</.localized_link>, doğrudan varsayılan dala push yapan bir ekip, sürüm dalları ve birleştirme kuyrukları için örnekler içerir.

Kurallar Tuist CLI 4.221.0-rc.1 veya daha yeni bir sürüm gerektirir. Daha eski bir sürümde, CI'daki her çalıştırma seçim yapar, bu nedenle tüm testleri kendiniz şu şekilde çalıştırın: [Tüm testleri kendiniz çalıştırma](#recording-what-each-test-executed) açıklar.

### Takip edilen dosyalar {#tracked-files}

Hiçbir testin kapsamına dahil olmayan, örneğin bir README gibi, değiştirilmiş bir dosya hiçbir test seçmez. Bazı dosyalar kapsamlarında görünmeden hala testleri etkileyebilir: bir testin okuduğu bir fixture, çalışma zamanında yüklenen bir kaynak veya oluşturulan bir dosya. Bunları takip edilen dosyalar olarak, `Tuist.swift` dizinine göreli glob desenleri şeklinde listeleyin; bunlardan herhangi birindeki bir değişiklik, hash değeri geçmeyen hedeflerin her testini çalıştırır:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
    "!**/project.pbxproj",
]))
```

Desenleriniz Tuist'in varsayılanlarına eklenir: `Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, , `Cartfile.resolved` ve `.xcode-version`. `!` ile başlayan bir desen, eşleştiği dosyaları, Tuist'in varsayılanları da dahil olmak üzere, hariç tutar.

> [!NOTE]
> **Varsayılanlar her yerde eşleşir, desenleriniz projenizde eşleşir**
>
> - **Tuist'in varsayılanları** deponun herhangi bir derinliğinde eşleşir, bu nedenle `Package.resolved` projenizde, onun üzerindeki herhangi bir dizinde ve depodaki diğer her projede takip edilir. İstisna, yalnızca deponun kök dizininde takip edilen `.xcode-version` dosyasıdır.
> - **Desenleriniz**, hariç tutmalar dahil, `Tuist.swift` dizinine görelidir. `Tuist.swift` dosyası `ios/` içindeyken, `Tests/Fixtures/**`, `ios/Tests/Fixtures/**` yolunu takip eder ve `!**/project.pbxproj` yalnızca `ios/` altındaki `project.pbxproj` dosyalarının takip edilmesini durdurur.

Bir çalıştırmanın Seçici Test sekmesindeki Yapılandırma sekmesi, çalıştırmanın kullandığı, Tuist'in varsayılanları da dahil olmak üzere her deseni listeler ve değiştirilmiş bir dosyanın eşleştiği deseni işaretler.

> [!NOTE]
> **Test kapsamı**
>
> Tek bir çalıştırmanın raporunu okuyan kapsam araçları, Xcode'unki de dahil olmak üzere, tüm test paketinin çalıştığını varsayar, bu nedenle seçici bir çalıştırmanın raporu atladığı testleri hariç tutar. Tuist'in <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">test kapsamı</.localized_link>, bunun yerine her çalıştırmada kaydettiği <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#target-level-coverage">hedef düzeyindeki kapsamı</.localized_link> kullanarak, atlanan test hedeflerinin kapsamını önceki bir çalıştırmadan ileriye taşır.

### Monorepo'lar {#monorepos}

Varsayılan takip edilen dosyalar herhangi bir derinlikte eşleşir, bu nedenle diğer projeleri barındıran bir depoda, başka bir projenin `Package.resolved` veya `.xcconfig` dosyasındaki bir değişiklik tüm testlerinizi çalıştırır. Projenize ait dosyaları <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">kapsam yolları</.localized_link> ile adlandırın.:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

Tuist bunları iki adımda uygular:

1. **Önce yollar.** Yollarınızın dışındaki değiştirilmiş dosyalar elenir: hiçbir test seçmezler ve asla her testi çalıştırmazlar.
2. **Geriye kalanlar üzerinde takip edilen dosyalar.** Takip edilen dosya desenleri, Tuist'in varsayılanları da dahil olmak üzere, geriye kalan değiştirilmiş dosyalarla eşleştirilir.

`paths` hiçbir varsayılanı kapatmaz; varsayılanların hangi dosyaları göreceğine karar verir. `paths: ["**"]` ile `ios/` içindeki bir proje için, `backend/Package.resolved` dosyasındaki bir değişiklik ilk adımda elenirken, `ios/Package.resolved` dosyasındaki bir değişiklik hala varsayılanla eşleşir ve her testi çalıştırır. Kendi dosyalarınızdan birinin takip edilmesini durdurmak için bir `!` deseni ekleyin. [`trackedFiles`](#tracked-files).

Projenizin depo içinde derlediği yerel Swift paketleri yollarınıza otomatik olarak eklenir. Yollarınızın dışındaki kodu çalıştıran bir test, o kod değiştiğinde seçilmez, bu nedenle testlerinizin çalıştırdığı paylaşılan kodu listeleyin. `paths` olmadan, tüm depo sayılır.

### TestCoverageAttribution'ı Bağlama {#linking-testcoverageattribution}

Paketi `Tuist/Package.swift` dosyasına, küçük sürümüne sabitlenmiş olarak ekleyin, çünkü bir 0.x küçük sürümü kaydettiklerini değiştirebilir:

```swift
import PackageDescription

let package = Package(
    name: "MyApp",
    dependencies: [
        .package(
            url: "https://github.com/tuist/TestCoverageAttribution",
            .upToNextMinor(from: "0.6.0")
        ),
    ]
)
```

Ardından bunu test hedeflerinize ekleyin ve asla bir uygulama hedefine eklemeyin:

```swift
.target(
    name: "CheckoutTests",
    destinations: .iOS,
    product: .unitTests,
    bundleId: "dev.tuist.CheckoutTests",
    sources: ["CheckoutTests/**"],
    dependencies: [
        .target(name: "Checkout"),
        .external(name: "TestCoverageAttribution"),
    ]
)
```

Tuist paketleri varsayılan olarak statik framework'ler olarak bağlar. Yalnızca XCTest içeren bir hedef pakette hiçbir şeye referans vermez, bu nedenle bağlayıcı onu ve bununla birlikte kaydı ve atlamayı bırakır. Ya test hedefinin `OTHER_LDFLAGS` değerine `-ObjC` ekleyin ya da paketi `Tuist/Package.swift` içinde dinamik olarak bağlayın.:

```swift
#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        productTypes: ["TestCoverageAttribution": .framework]
    )
#endif
```

### Swift Testing {#swift-testing}

Swift Testing'in bir kütüphanenin katılabileceği bir gözlem API'si yoktur, bu nedenle testleri suite'lerinde TestCoverageAttribution'ın `.coverageAttribution` özelliğine ihtiyaç duyar. Bu özellik, kendisine sahip olan suite'in içinde yuvalanmış suite'lere uygulanır. Bu özelliğe sahip olmayan suite'lerdeki testler teste özgü kapsam kaydetmez, bu nedenle hedefleri çalıştığında her zaman çalışırlar.

```swift
import TestCoverageAttribution
import Testing

@Suite(.coverageAttribution)
struct DiscountTests {
    @Test func appliesDiscount() { … }
}
```

- **Testler örtüşmemelidir.** Swift Testing bir sürecin testlerini varsayılan olarak paralel çalıştırır ve kapsam sayaçları aynı anda çalışan testleri ayırt edemez, bu nedenle bu testler kendilerine ait bir kapsam kaydetmez ve her zaman çalışırlar. `.serialized` yalnızca bir suite'in kendi testlerini sıralar, bu nedenle yalnızca hedef tek bir suite'e sahip olduğunda yeterlidir. XCTest'in hiçbir şeye ihtiyacı yoktur: paralel test, her test klonunu kendi sürecinde çalıştırır.
- **Her test hedefi için paralelleştirmeyi kapatın.** Xcode bu ayarı her test hedefine uygular, böylece sadece seçilmesini istediğiniz hedefler için test test kapatabilirsiniz ve şemanın diğer hedefleri paralel olarak çalışmaya devam eder. Ayrı bir şemaya gerek yoktur. Bunu test edilebilir hedefe, `.testableTarget(target: "CheckoutTests", parallelization: .disabled)` şeklinde ayarlayın; bu aynı zamanda o hedefin XCTest testlerini klon olmadan çalıştırır. Tuist'in oluşturduğu şemalar bunu projenin `testingOptions` değerinden alır ve `.parallelizable` veya `.swiftTestingOnlyParallelizable` içermedikleri sürece kapalıdır. `tuist test` komutuna `-parallel-testing-enabled YES` veya `NO` parametresini geçirmek, o çalışma için her hedefin ayarını geçersiz kılar.
- **Atlama işlemi Swift 6.3 (Xcode 26.4) veya sonraki bir sürümü gerektirir.** Bu özellik, Tuist'in seçmediği testleri iptal eder ve bunları atlandı olarak raporlar. Daha eski sürümlerde, testler yine de kapsama alanını kaydeder, ancak Tuist'in seçmedikleri yine de çalıştırılır.

### Her zaman çalışan testler {#tests-that-always-run}

Kapsama alanı yalnızca bir testin çalıştırdığı kodu görür. Gerçek girdileri fixture'lar, kaynaklar, ağ veya ortam olan bir test, kapsanan koddaki hiçbir değişiklik olmadan bozulabilir. Bunu atlanamaz olarak işaretlerseniz, Tuist onu seçmese bile çalışır:

```swift
// Swift Testing: on a test or a suite.
// `.skippable` opts a nested test or suite back in.
@Suite(.coverageAttribution, .unskippable)
struct FixtureTests {
    @Test func parsesTheFixtures() { … }
}

// XCTest: list the class's tests, or set `isUnskippable` for all of them.
final class NetworkTests: XCTestCase {
    @objc static let unskippableTests = ["testParsesTheFixtures"]
}
```

Bu yalnızca çalışan test hedeflerinde geçerlidir. Hash'i zaten geçmiş olan veya testlerinden hiçbirini Tuist'in seçmediği bir hedef tamamen atlanır ve hiç başlamaz, bu nedenle atlanamaz testleri de çalışmaz.

Bkz. [TestCoverageAttribution README](https://github.com/tuist/TestCoverageAttribution#unskippable-tests) tüm seçenekler için.

### Bir seçimi inceleme {#inspecting-a-selection}

Test çalıştırmasının Seçici Test sekmesi, kapsama alanının neyi ve neden seçtiğini gösterir. Aynı verilere CLI'den, betik yazımı için `--json` ile ve aracılar aracılığıyla <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol sunucusu</.localized_link> üzerinden erişilebilir.:

```sh
tuist test list --selective-testing coverage           # the runs coverage-based selection decided
tuist test show <test-run-id>                          # a run's strategy, baseline and test counts
tuist test selective-testing list <test-run-id>        # each test selected or skipped, with its reason and the file that matched
tuist test selective-testing changed-files <test-run-id>  # the files that changed since the baseline
tuist test case run show <test-case-run-id>            # why a test ran
```

Kapsama alanı uygulanmadığında, testler yine de kapsama tabanlı bir seçim olarak sayılır: nedenleri, kapsama alanının neden karar veremediğini, örneğin `tracked_file_changed` olduğunu belirtir..

### Her testin neyi çalıştırdığını kaydetme {#recording-what-each-test-executed}

> [!WARNING]
> **Bu ayarlar dal kurallarını geçersiz kılar**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` ve `Tuist.swift` içindeki bir `scope` parametresi, projenizin dal kurallarının belirlediği değerleri geçersiz kılar. Bunları, kuralları yok sayan 4.221.0-rc.1'den daha eski bir Tuist CLI ile veya bir işin (job) kasıtlı olarak farklı davranmasını sağlamak için kullanın.

Tuist, her testin hangi dosyaları yürüttüğüne göre seçim yapar; bu da yalnızca testlere göre kapsamı yükleyen çalıştırmaları kaydeder. Kendi kapsamınız yoksa, dal kuralları bunu belirler. Daha eski bir CLI ile, kapsam stratejisi ayarlandığında, seçimi kapatan çalıştırmalarda bile kapsam varsayılan olarak testlere göre belirlenir. Yalnızca çalıştırmanın kapsamını yüklemek için kapsamı çalıştırmaya göre belirleyin:

```swift
coverage: .coverage(upload: true, scope: .run)
```

Kayıt, test süreçlerinizde TestCoverageAttribution ve Swift Testing için [birbiriyle çakışmayan](#swift-testing). Çalıştırmaya göre kapsamlandırılmış bir çalıştırma bunların hiçbirine ihtiyaç duymaz, böylece Swift Testing'in paralelliğini üzerinde tutabilirsiniz. `TUIST_TEST_COVERAGE` (`1`/`0`) kapsam yüklemesini açar veya kapatır ve `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) `Tuist.swift` ne derse desin bir çalıştırma için kapsamını ayarlar, böylece CI'ınız yalnızca varsayılan dalda kayıt yapabilir:

| Çalıştırmanın yaptığı işlem | Komut |
| --- | --- |
| Tüm testleri çalıştırır ve her birinin neyi çalıştırdığını kaydeder (varsayılan dal) | `TUIST_TEST_COVERAGE_SCOPE=test tuist test --no-selective-testing` |
| Tüm testleri çalıştırır ve kapsamı yükler | `TUIST_TEST_COVERAGE_SCOPE=run tuist test --no-selective-testing` |
| Seçim yapar, kapsamı yükler ve her testin neyi çalıştırdığını kaydeder | `TUIST_TEST_COVERAGE_SCOPE=test tuist test` |
| Seçim yapar ve kapsamı yükler | `TUIST_TEST_COVERAGE_SCOPE=run tuist test` |
| Kapsam olmadan seçim yapar | `TUIST_TEST_COVERAGE=0 tuist test` |

Komutlar `Tuist.swift` içinde `upload: true` olduğunu varsayar. `TUIST_COVERAGE_UPLOAD` hala çalışır ve `TUIST_TEST_COVERAGE` üzerinde öncelik kazanır; `TUIST_TEST_SELECTIVE_TESTING=0` ise `--no-selective-testing` gibi seçimi kapatır.

Kayıt yapmadan seçim yapan bir çalıştırma, çıktısında bunu belirtir. Tuist'in seçim yapma şeklini yenilemez: geçtiği bir test bir sonraki sefer aynı kayıtlardan yeniden karara bağlanır ve son kayıt çalıştırmasından bu yana eklenen bir test her zaman çalışır. Kapsam olmayan bir çalıştırma da bir test başarısız olduğunda sonraki seçimler için hiçbir iz bırakmaz. Kayıt yapan çalıştırmaları varsayılan dalınızda tutun: bunlar kayıtları yeniler ve bir seçimin kaçırdığı şeyleri yakalar.

## Pull/merge request yorumları {#pullmerge-request-comments}

> [!WARNING]
> **Git forge entegrasyonu gerekli**
>
> Otomatik pull/merge request yorumları almak için, <.localized_link href="/guides/server/accounts-and-projects">Tuist projenizi</.localized_link> bir Git forge ile entegre edin: <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link> veya <.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.


Tuist projeniz aşağıdaki gibi bir Git platformuna bağlandığında [GitHub](https://github.com)ve `tuist test` komutunu CI iş akışınızın bir parçası olarak kullanmaya başladığınızda, Tuist hangi testlerin çalıştırıldığını ve hangilerinin atlandığını içeren bir yorumu doğrudan pull/merge requestlerinize ekler:
![Tuist Preview bağlantılı GitHub uygulaması yorumu](/images/guides/features/selective-testing/github-app-comment.png)


## Panodaki ıskalamaları inceleme {#investigating-misses-on-the-dashboard}

Önceden önbelleğe alınmış bir test hedefi ıskalama olarak göründüğünde, **Seçici Test** sekmesi, bir test çalıştırma sayfasında hash'i oluşturan girdileri incelemenizi sağlar. Bir satırı genişletmek, bileşen başına alt hash'leri — kaynaklar, bağımlılıklar, ortam değişkenleri, proje ve hedef ayarları, Info.plist, yetkiler, başlıklar ve benzeri — ortaya çıkarır, böylece çalıştırmalar arasında kayan girdiyi tam olarak belirleyebilirsiniz.

Şunu kullanın: **JSON olarak kopyala** Seçici Test kartının üst kısmındaki düğmesini kullanarak her bir seçici test hedefini hash'i ve alt hash'leriyle birlikte dışa aktarın. İki çalıştırma arasındaki JSON'u karşılaştırmak, test hedefinin hash'i değiştiğinde hangi girdinin değiştiğini doğrulamanın en hızlı yoludur.
