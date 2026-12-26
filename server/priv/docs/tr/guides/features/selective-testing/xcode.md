---
{
  "title": "Xcode",
  "titleTemplate": ":title · Seçici test · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist'in oluşturmadığı Xcode projelerinde bir değişikliğin etkileyemeyeceği testleri atlayın; her testin tuist xcodebuild test altında kaydettiği kapsama alanıyla."
}
---
# Xcode için seçici test {#selective-testing-for-xcode}

Tuist'in oluşturmadığı bir Xcode projesinde, `tuist xcodebuild test` her testin önceki çalıştırmalarda hangi dosyaları yürüttüğünü kaydeder ve sonraki çalıştırmalarda, değişikliğinizin dokunmadığı kodlara sahip testleri atlar. XCTest ve XCUITest testleriyle çalışır.

> [!TIP]
> Projenizi Tuist ile oluşturuyorsanız, bunun yerine <.localized_link href="/guides/features/selective-testing/generated-xcode-project">oluşturulan proje kılavuzunu</.localized_link> izleyin: bu kılavuz, herhangi bir şey derlenmeden önce hash değeri zaten geçmiş olan tüm test hedeflerini de atlar.

## Gereksinimler {#requirements}

- <.localized_link href="/guides/features/test-code-coverage/xcode">Kod kapsamı</.localized_link> CI çalıştırmalarınıza yüklenir. Her testi çalıştıran çalıştırmalar, her testin hangi dosyaları yürüttüğünü kaydeder.
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 veya üzeri** test hedefleriniz tarafından bağlanmalıdır. Xcode'da paketi ekleyin ve `TestCoverageAttribution`'ı her test hedefinin *Link Binary With Libraries* aşamasına ekleyin. Bunu asla bir uygulama hedefine bağlamayın. Bu olmadan bir hedef her zaman çalışır.
- **macOS veya bir simülatör.** Tuist, macOS'ta ve iOS, tvOS, watchOS ile visionOS simülatörlerinde çalıştırılan her testin kaydını tutar; fiziksel cihazlarda değil. tvOS, watchOS ve visionOS simülatörleri Tuist CLI 4.221.0-rc.4 veya daha yeni bir sürüm gerektirir.
- **Yeterli sıklıkta tam test çalıştırmaları.** Her testin çalıştırılması bir temel oluşturur ve seçici bir çalıştırma, aynı şema ve platformda, commit geçmişindeki yakın bir temel ile karşılaştırma yapar. Tuist CLI 4.221.0-rc.1 veya üzeri sürümlerde, projenizin <.localized_link href="/guides/features/selective-testing#branch-rules">dal kuralları</.localized_link> bu CI çalıştırmalarının hangileri olduğunu belirler: varsayılan olarak, varsayılan dalınızdaki her çalıştırma. Daha eski bir sürümde, bunları aşağıdaki gibi `--no-selective-testing` kullanarak kendiniz çalıştırın.

## Kurulum {#setup}

Kod kapsamı stratejisini `Tuist.swift` içinde, kapsam yükleme işleminin yanında ayarlayın:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

Ardından testlerinizi bir şema ile `tuist xcodebuild` üzerinden çalıştırın; her dalda aynı komutu kullanın:

```sh
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

Yerel bir çalıştırma, `.coverage(local: true)` geçirmediğiniz veya `TUIST_TEST_SELECTIVE_TESTING_LOCAL=1` ayarlamadığınız sürece her testi çalıştırır..

Tuist, şemanın test planının (`-testPlan`, yoksa varsayılan olan) test hedefleri arasından veya test planları yoksa test eylemi arasından seçim yapar; bu seçim `-only-testing` ve `-skip-testing` ile daraltılır. Seçili testi olmayan test hedefleri `-skip-testing` ile atlanır, bu nedenle xcodebuild yine de bunları derler; tekil testler test sürecinde TestCoverageAttribution tarafından atlanır. Çıktı, kaç testin seçildiğini veya tüm testlerin neden çalıştırıldığını belirtir. Tüm testler atlandığında, xcodebuild çalışmaz ve Tuist boş, başarılı bir çalıştırma raporu verir.

### CI'da dal kuralları {#branch-rules-on-ci}

CI'da, projenizin <.localized_link href="/guides/features/selective-testing#branch-rules">dal kuralları</.localized_link> her çalıştırmanın test seçip seçmeyeceğini veya her testi çalıştırıp çalıştırmayacağını ve her testin ne yürüttüğünün kaydedilip kaydedilmeyeceğini belirler; böylece aynı `tuist xcodebuild test` komutu her dalda çalışır. Varsayılan olarak, varsayılan dalınızdaki çalıştırmalar her testi çalıştırır ve bu kanıtların yenilenmesi gerektiğinde her birinin ne yürüttüğünü kaydeder, diğer tüm dallar ise seçim yapar. Kuralları şuradan değiştirin: **Proje ayarları → Test seçimi** panosunda. <.localized_link href="/guides/features/selective-testing#branch-rules">Dal kuralları</.localized_link>, doğrudan varsayılan dala push yapan bir ekip, sürüm dalları ve birleştirme kuyrukları için örnekler içerir.

Kurallar Tuist CLI 4.221.0-rc.1 veya üzeri sürümü gerektirir. Daha eski bir sürümde, CI'daki her çalıştırma seçim yapar, bu nedenle her testi kendiniz çalıştırın; [Her testi kendiniz çalıştırma](#running-every-test-yourself) açıklar.

### Takip edilen dosyalar {#tracked-files}

Hiçbir testin kapsamına dahil olmayan, örneğin bir README gibi, değiştirilmiş bir dosya hiçbir test seçmez. Bazı dosyalar, kapsamlarında görünmeden testleri etkileyebilir: bir testin okuduğu bir fixture, çalışma zamanında yüklenen bir kaynak veya oluşturulmuş bir dosya. Bunları takip edilen dosyalar olarak, `Tuist.swift` dizinine göre glob desenleri şeklinde listeleyin; bunlardan herhangi birindeki değişiklik her testi çalıştırır:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
]))
```

Desenleriniz Tuist'in varsayılanlarına eklenir: `Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved` ve `.xcode-version`. `!` ile başlayan bir desen, eşleştiği dosyaları, Tuist'in varsayılanları da dahil olmak üzere hariç tutar.

> [!NOTE]
> **`project.pbxproj` izlenen bir dosyadır**
>
> Bu dosyadaki bir değişiklik tüm testleri çalıştırır, çünkü derleme ayarları burada bulunur. Dosya referanslarına sahip bir projede, bir dosya eklendiğinde, kaldırıldığında veya yeniden adlandırıldığında değişir. Senkronize klasörlere sahip projeler, Xcode 16 ve sonrasının oluşturduğu düzen, bu dosyada çok daha nadiren değişiklik yapar.

> [!NOTE]
> **Varsayılanlar her yerde eşleşir, desenleriniz projenizde eşleşir**
>
> - **Tuist'in varsayılanları** deponun herhangi bir derinliğinde eşleşir, bu nedenle `Package.resolved` projenizde, onun üzerindeki herhangi bir dizinde ve depodaki diğer tüm projelerde takip edilir. İstisna, yalnızca deponun kök dizininde takip edilen `.xcode-version` dosyasıdır.
> - **Sizin desenleriniz**, hariç tutmalar dahil, `Tuist.swift` dizinine göredir. `Tuist.swift` dosyası `ios/` dizininde olduğunda, `Tests/Fixtures/**`, `ios/Tests/Fixtures/**` dosyalarını takip eder ve `!**/project.pbxproj` yalnızca `ios/` altındaki `project.pbxproj` dosyalarının takibini durdurur.

Bir çalıştırmanın Selective Testing sekmesindeki Config sekmesi, çalıştırmanın kullandığı Tuist'in varsayılanları da dahil tüm desenleri listeler ve değiştirilmiş bir dosyanın eşleştiği deseni işaretler.

### Monorepolar {#monorepos}

Varsayılan takip edilen dosyalar herhangi bir derinlikte eşleştiğinden, diğer projeleri barındıran bir depoda, başka bir projenin `Package.resolved` veya `.xcconfig` dosyasındaki değişiklik testlerinizin her birini çalıştırır. Projenize ait dosyaları <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">kapsam yolları</.localized_link> ile adlandırın:

```swift
let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

Tuist bunları iki adımda uygular:

1. **Önce yollar.** Yollarınızın dışındaki değiştirilmiş dosyalar atılır: hiçbir test seçmezler ve asla her testi çalıştırmazlar.
2. **Geriye kalanlar üzerinde takip edilen dosyalar.** Tuist'in varsayılanları da dahil olmak üzere takip edilen dosya desenleri, kalan değiştirilmiş dosyalarla eşleştirilir.

`paths` hiçbir varsayılanı kapatmaz; varsayılanların hangi dosyaları göreceğine karar verir. `ios/` içindeki ve `paths: ["**"]` ayarına sahip bir proje için, `backend/Package.resolved` dosyasındaki bir değişiklik ilk adımda atılırken, `ios/Package.resolved` dosyasındaki bir değişiklik yine de varsayılanla eşleşir ve her testi çalıştırır. Kendi dosyalarınızdan birinin takibini durdurmak için bir `!` deseni ekleyin [`trackedFiles`](#tracked-files).

Projenizin depo içinden referans verdiği yerel Swift paketleri yollarınıza otomatik olarak eklenir. Yollarınızın dışındaki kodu çalıştıran bir test, o kod değiştiğinde seçilmez, bu nedenle testlerinizin çalıştırdığı paylaşılan kodu listeleyin. `paths` olmadan, tüm depo sayılır.

### Her testi kendiniz çalıştırma {#running-every-test-yourself}

4.221.0-rc.1'den daha eski bir Tuist CLI ile, CI'daki her çalıştırma seçim yapar, bu nedenle temellerin gelmesi gereken yerde, örneğin varsayılan dalınızda her testi kendiniz çalıştırın:

```sh
# Default branch: runs every test and records what each executed
tuist xcodebuild test --no-selective-testing -scheme MyScheme -enableCodeCoverage YES

# Pull requests: runs only the tests the change can affect
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

> [!WARNING]
> **Bu ayarlar dal kurallarını geçersiz kılar**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` ve `Tuist.swift` içindeki bir `scope`, projenizin dal kurallarının karar verdiğini geçersiz kılar. Bunları, kuralları yok sayan 4.221.0-rc.1'den daha eski bir Tuist CLI ile veya bir işin kasıtlı olarak farklı davranmasını sağlamak için kullanın.

`TUIST_TEST_COVERAGE` ve `TUIST_TEST_COVERAGE_SCOPE`, <.localized_link href="/guides/features/selective-testing/generated-xcode-project#recording-what-each-test-executed">oluşturulan proje kılavuzundaki</.localized_link> gibi çalışır..

## Ayrı derleme ve test işleri {#separate-build-and-test-jobs}

`tuist xcodebuild build-for-testing` derlemeden önce karar verir ve seçimi test ürünleriyle birlikte saklar, böylece aynı ürünler üzerinde `tuist xcodebuild test-without-building` bunu uygular:

```sh
tuist xcodebuild build-for-testing -scheme MyScheme -enableCodeCoverage YES -testProductsPath MyScheme.xctestproducts
tuist xcodebuild test-without-building -testProductsPath MyScheme.xctestproducts
```

<.localized_link href="/guides/features/test-sharding">Test parçalama</.localized_link> ile her parça, seçimin kendi payını atlar.
