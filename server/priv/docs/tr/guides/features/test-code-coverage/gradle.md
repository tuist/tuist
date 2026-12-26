---
{
  "title": "Gradle Kod Kapsamı",
  "titleTemplate": ":title · Kod Kapsamı · Özellikler · Kılavuzlar · Tuist",
  "description": "JaCoCo ile ölçülen Gradle projenizin testlerinin kod kapsamını yükleyin ve bunu dosya, proje ve işleme bazında takip edin."
}
---
# Gradle kod kapsamı {#gradle-code-coverage}

Kod kapsamı, testlerinizin kodunuzun hangi satırlarını çalıştırdığını gösterir. Tuist Gradle eklentisi, test görevlerinizin kapsamını JaCoCo ile ölçer ve her test çalıştırmasında yükler; Tuist ise bir işlemenin çalıştırmalarını proje, her Gradle projesi ve her dosya için tek bir değerde birleştirir. Panonun **Kod Kapsamı** sayfası bunu işleme bazında ve her dal için bir eğilim olarak gösterir.

> [!IMPORTANT]
> **Gereksinimler**
>
> - <.localized_link href="/guides/get-started/gradle-project">Gradle projesiyle başlayın</.localized_link> kılavuzunda açıklandığı üzere `dev.tuist` Gradle eklentisinin 0.33.0 veya üstü sürümünün uygulanmış olması
> - Projenizin bir Git deposunda olması: depo dışında yapılan bir çalıştırma test sonuçlarını yükler ancak kod kapsamını yüklemez

## Kurulum {#setup}

### Kapsamı etkinleştirme {#turn-coverage-on}

`settings.gradle.kts` dosyanızdaki `tuist` bloğunda kapsamı etkinleştirin:

```kotlin
tuist {
    coverage {
        enabled = true
    }
}
```

Veya bir CI işi gibi tek bir çağrı için, her durumda ayarın üzerine yazan bir ortam değişkeniyle etkinleştirin:

```sh
TUIST_TEST_COVERAGE=1 ./gradlew test
```

Kapsamı açık ve kapalı test görevlerinin ayrı derleme önbelleği girdileri vardır (bkz. [Performans etkisi](#performance-impact)), bu nedenle CI ve yerel derlemeleriniz bir derleme önbelleğini paylaşıyorsa ayarı kullanmayı tercih edin: kapsamı yalnızca CI'da etkinleştirmek, birbirlerinin test sonuçlarını yeniden kullanmalarını engeller.

Kapsam açıkken, eklenti Gradle'ın `jacoco` eklentisini her JVM projesine uygular. JaCoCo'nun ajanı, tıpkı eklentiyi kendiniz uyguladığınızda olacağı gibi projenizin depolarından gelir. JaCoCo'yu zaten yapılandırmış olan bir proje ayarlarını korur ve kendi raporları çalışmaya devam eder.

Eklenti yalnızca deponuzun kodunun kapsamını raporladığı için JaCoCo'yu bununla sınırlar: bir test görevi JaCoCo'nun `includes` değerini kendisi ayarlamadığı sürece, ajan yalnızca deponuzun derlediği sınıfların paketlerini instrument eder. Bir bağımlılığın da sınıflara sahip olduğu bir pakette, örneğin `android.util.Log` için bir test yedek sınıfı, ajan o paketin yalnızca deponuzun sınıflarını instrument eder. Bağımlılıklar, Android çerçevesi ve test çerçeveleriniz instrument edilmeden çalışır; bu da JaCoCo'nun verilerini ve test görevlerinin derleme önbelleği girdilerini küçük tutar.

Bir çalıştırmanın kapsamı kısmi olduğunda, eklenti bunun nedenini, örneğin derlemenin testlerini çalıştırmadığı projeleri belirten bir uyarı günlüğe kaydeder. Birim testleri olmayan projeler, örneğin `test` görevinde test kaynağı bulunmayan bir JVM kütüphanesi veya yalnızca instrument edilmiş testlere sahip bir Android kütüphanesi, hiçbir zaman dışarıda bırakılmış olarak sayılmaz.

### Android projeleri {#android-projects}

Eklenti, `testDebugUnitTest` gibi Android projelerinin yerel birim testlerini ölçer. Bir cihazda veya emülatörde çalışan instrument edilmiş testler ölçülmez.

Birim testleriniz Robolectric kullanıyorsa, JaCoCo'ya Robolectric'in yüklediği sınıfları dahil etmesini söyleyin. Robolectric, uygulamanızın sınıflarını kendi sınıf yükleyicisinde tanımlar ve JaCoCo varsayılan olarak bu tür sınıfları atlar, bu nedenle bu testlerin çalıştırdığı kod kapsanmamış olarak görünür. Android projesinin `build.gradle.kts` dosyasında:

```kotlin
pluginManager.withPlugin("jacoco") {
    tasks.withType<Test>().configureEach {
        extensions.configure<JacocoTaskExtension> {
            isIncludeNoLocationClasses = true
            excludes = listOf("jdk.internal.*")
        }
    }
}
```

Bu blok yalnızca kapsam açıkken geçerlidir, çünkü eklenti `jacoco`yu ancak o zaman uygular.

Android birim testleri varsayılan olarak kapsamı kaydeden ancak [her testin hangi kodu çalıştırdığını kaydetmeyen](#per-test-evidence)JUnit Platform üzerinde JUnit Vintage aracılığıyla çalıştırın.

### Kapsam yolları {#coverage-paths}

Varsayılan olarak Tuist, testlerinizin çalıştırdığı deponuzdaki her dosyayı ölçer. Depo, bir monorepo'da olduğu gibi başka projeler de içeriyorsa, kapsamı ve <.localized_link href="/guides/features/selective-testing/gradle#monorepos">kapsam tabanlı test seçimini</.localized_link> `paths` ile derlemenize ait dosyalarla sınırlayın:

```kotlin
tuist {
    coverage {
        enabled = true
        paths.addAll(listOf("**", "../shared/**", "!app/src/main/java/com/example/generated/**"))
    }
}
```

- **Kalıplar.** `settings.gradle.kts` dosyanızın, yani kök projenin dizinine göre göreli globlar; bu nedenle `**` tüm derlemeyi kapsar ve `../shared/**` bir kardeş dizine ulaşır. `*` ve `?` bir dizin içinde kalır ve `**` herhangi bir sayıda dizinle eşleşir. Bunlar, aynı dizine göre, seçici testin `trackedFiles` özelliğiyle aynı kurallardır.
- **Dışlamalar.** `!` ile başlayan bir kalıp, eşleştiği dosyaları dışarıda bırakır ve diğer kalıplara göre öncelik kazanır. Yalnızca dışlamalardan oluşan bir liste, geri kalan her şeyi dahil eder.
- **Dahil edilen derlemeler ve dış projeler.** `paths` en az bir dışlama olmayan kalıp içerdiğinde, dahil edilen derlemelerinizin (`includeBuild`) ve dizini kök projenin dizini dışında olan projelerin (`project(":shared").projectDir = file("../shared")`) dizinleri, depo içinde olduklarında sizin için eklenir. Testleriniz bunların kodunu çalıştırır ve `**` bunlara ulaşamaz.

`paths` dışındaki dosyalar asla saklanmaz, bu nedenle hiçbir şekilde, dosya listesinde veya seçimin okuduğu test başına kayıtlarda görünmezler. Seçim, izlenen dosyaları kontrol etmeden önce `paths` dışındaki değiştirilmiş bir dosyayı düşürür, bu nedenle Tuist'in varsayılan izlenen dosyaları yalnızca yollarınızın içinde eşleşir (bkz. <.localized_link href="/guides/features/selective-testing/gradle#monorepos">Monorepolar</.localized_link>). `paths` değerini boş bıraktığınızda hiçbir şey filtrelenmez.

`paths` değerini değiştirmek bir işlemeyi eksik yapmaz veya tam bir çalıştırma zorunlu kılmaz. Eklediğiniz dosyalar, bunları ölçen bir sonraki çalıştırmadan itibaren sayılmaya başlar.

### Parçalı çalıştırmalar {#sharded-runs}

Testlerinizi <.localized_link href="/guides/features/test-sharding/gradle">parçalara ayırdığınızda</.localized_link>, kapsamı açık çalıştırılan her parça, çalıştırdığı testlerin kapsamını raporlar ve Tuist bir çalıştırmanın parçalarını tek bir değerde birleştirir. Bir parça, test takımının bir kısmını bilerek çalıştırır, bu nedenle işlemenin kapsamını eksik bırakmaz.

### CI'da her işlemeyi tamamlama {#complete-each-commit}

Bir işlemenin kapsamı genellikle her parça için bir tane olmak üzere birkaç işten gelir. Tuist bunların sonuncusunun ne zaman rapor verdiğini bilemez, bu yüzden siz söyleyin. Bir işleme için tüm test işleri tamamlandığında, bunların hepsine bağımlı bir işte şunu çalıştırın:

```sh
./gradlew tuistCoverageComplete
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
    - run: ./gradlew tuistCoverageComplete
```

Varsayılan olarak, bağımlı olduğu işlerden biri başarısız olduğunda veya atlandığında bir iş atlanır. `!cancelled()` onu yine de çalıştırır: başarısız testler yine de kapsamını raporlar. İptal edilen bir iş akışının tüm testleri çalışmadan önce commit'ini de tamamlayan `always()` yerine bunu tercih edin. Diğer CI sağlayıcılarında, işi test işlerinin sonucuna bakılmaksızın çalışacak şekilde ayarlayın.

Tek bir iş bir commit'in tüm testlerini çalıştırdığında, testler başarısız olsa bile görevi testlerden sonra bir adım olarak çalıştırın: başarısız test içeren bir çalıştırma bile kapsamını raporlar.

Görev, checkout'un `HEAD`'inden, yani testlerinizin çalıştığı commit'ten commit bilgisini okur; farklı bir commit belirtmek için `-Ptuist.coverage.commit=<sha>` parametresini kullanın. Commit'in kapsamını panoda gösterildiği gibi yazdırır ve bu değerin kısmi olabileceğini belirterek gerçek kapsamın daha yüksek olabileceğini ifade eder. Bir commit tamamlanana kadar kapsamı **Devam ediyor** ve dalının trendine dahil edilmez.

Testlerinizin çalıştığı commit'i tamamlayın. GitHub'ın `pull_request` olayında bu, pull request'in head'i değil, `actions/checkout`'un checkout ettiği merge commit'idir; bu nedenle test işleriniz onu da checkout etmiyorsa `-Ptuist.coverage.commit` parametresine `github.event.pull_request.head.sha` değerini geçirmeyin.

Hiçbir şey bir commit'i tamamlamazsa, Tuist onu son yüklemesinden iki saat sonra tamamlar. Daha sonra ulaşan kapsam verileri yine de sayılır. O zamana kadar son commit'lerinizin hepsinde bulunan bir scheme eksikse, commit **Eksik**.

## Nasıl çalışır {#how-it-works}

### Tuist neyi ölçer {#what-tuist-measures}

- **Projeler.** Her Gradle projesi panoda kendi kapsamına sahip bir modüldür.
- **Yalnızca ürün kodu.** Test kaynak setlerinden derlenen sınıflar test kodudur. Tuist bunları saklar ancak hiçbir kapsam değerine dahil etmez.
- **Deponuzun dosyaları.** Bir sınıf, deponuzdaki yolu altında, derlendiği kaynak dosya olarak sayılır. Oluşturulan kaynaklar ve Git tarafından yok sayılan dosyalar raporlanmaz.
- **Her satırın çalışıp çalışmadığı.** JaCoCo kodun kaç kez çalıştığını değil, çalışıp çalışmadığını kaydeder, bu nedenle panodaki çalıştırma sayıları 0 veya 1'dir.

### Her testin hangi kodu çalıştırdığı {#per-test-evidence}

JUnit Platform'da (JUnit 5 veya JUnit Vintage üzerinden JUnit 4) çalışan testler için, kapsamı testlerle sınırlandırılmış bir derleme (`coverage { scope = "test" }` veya `TUIST_TEST_COVERAGE_SCOPE=test`), her testin hangi kodu çalıştırdığını ve her test sınıfının testleri dışında (örneğin `@BeforeAll` içinde) ne çalıştırdığını da kaydeder. Bu sayede Tuist, bir çalıştırmanın atladığı testlerin kapsam verilerini sonraki adıma taşıyabilir (bkz. [Atlanan testler](#skipped-tests)). Testlerinize hiçbir şey eklenmesine gerek yoktur.

Bu, her test JVM'si aynı anda yalnızca bir test çalıştırdığında işe yarar; JUnit'in paralel yürütmesini açmadığınız sürece Gradle testleri bu şekilde çalıştırır. `maxParallelForks` ile test sınıflarını birden fazla JVM'de çalıştırmak sorun değildir. Tek bir JVM'de aynı anda çalışan testler yine de kapsama dahil edilir, ancak tek tek sayılmazlar.

### Gradle derlemelerini çalıştıran testler {#testkit}

Gradle eklentileri kendilerini test ederken Gradle TestKit'in `GradleRunner`'ı ile derlemeleri çalıştıran testler, test altındaki kodu ayrı bir Gradle daemon'unda çalıştırır. Gradle 9.7 veya sonraki sürümlerde, eklenti bu daemon'lara da JaCoCo aracısını verir, böylece bir testin derlemelerinin çalıştırdığı kod, `withPluginClasspath()` aracılığıyla eklentinizin sınıfları da dahil olmak üzere, o testin kapsamı olarak sayılır. Testlerinize hiçbir şey eklenmesine gerek yoktur.

- **Gradle sürümü.** TestKit derlemeleri, bir test `withGradleVersion` ile başka bir sürüm seçmedikçe, testlerinizi çalıştıran Gradle'ı çalıştırır. 9.7'den önce, Gradle bir Java aracısı içeren ve yapılandırma önbelleğini kullanan bir TestKit derlemesini başarısız eder, bu nedenle testlerinizi çalıştıran derleme daha eski bir Gradle kullandığında eklenti TestKit derlemelerini hariç tutar. 9.7'den eski bir sürüm seçen ve `--configuration-cache` parametresini ileten bir test, aracı ile başarısız olur, bu nedenle onun test görevini hariç tutun (aşağıya bakın).
- **Daemon JVM argümanları.** Eklenti, aracıyı test JVM'sinin `org.gradle.jvmargs` parametresi üzerinden iletir; Gradle bunu bir TestKit derlemesinin kendi `gradle.properties` dosyasında ayarladığı yerine bunu okur. Bu nedenle, testleriniz kendi derlemeleri için `org.gradle.jvmargs` ayarladığında, eklenti bu derlemeleri aracı olmadan bırakır ve bulduğu argümanlarla bir uyarı günlüğe kaydeder. Bunları kaydetmek için, bu argümanları bunun yerine test görevinde ayarlayın; böylece aracı bunlara eklenir:

  ```kotlin
  tasks.withType<Test>().configureEach {
      systemProperty("org.gradle.jvmargs", "-Xmx1g")
  }
  ```

- **Bellek.** Gradle normalde TestKit daemon'larını test JVM'leri arasında yeniden kullanır. Aracı ile birlikte, her test JVM'si kendi daemon'larını başlatır, bu nedenle `maxParallelForks` testlerinizin çalışır durumda tuttuğu daemon sayısını katlar.
- **TestKit derlemelerini hariç tutma.** `settings.gradle.kts` içinde `coverage { testKit = false }` ile her test görevi için veya `systemProperty("tuist.coverage.testkit", "false")` ile tek bir test görevi için kapatın. Testlerin kendi kodu yine de sayılır, ancak derlemelerinin çalıştırdıkları sayılmaz. <.localized_link href="/guides/features/selective-testing/gradle">kapsam tabanlı test seçimi</.localized_link> ile, eklentinizin kaynaklarını `trackedFiles` içinde listeleyin, böylece bunlarda yapılan bir değişiklik her testi çalıştırır.

### Derleme önbelleği {#build-cache}

Gradle'ın derleme önbelleğinden geri yüklediği veya güncel olan bir test görevi hiçbir test çalıştırmaz, bu nedenle testleri, görevi `-x` ile hariç tutmuşsunuz gibi çalıştırmadan bırakılır ve çalıştırmanın kapsamı kısmi olur. Görevle birlikte geri yüklenen JaCoCo verileri ölçülmez. Bunun yerine, projenin kapsamı, testlerinin çalıştırdığı kod değişmediği sürece önceki çalıştırmalardan doldurulur (bkz. [Atlanan testler](#skipped-tests)). Test görevlerinin tamamı geri yüklenmiş bir derleme bile, hiçbir şey ölçmeyen kısmi bir çalıştırma olarak Tuist'e rapor verir.

### Atlanan testler {#skipped-tests}

Bir çalıştırma testleri atladığında, Tuist çalıştırdıkları kod değişmediği sürece kapsadıkları alanı önceki bir çalıştırmadan doldurur. Bunu yapamadığında, commit'in kapsamı **Eksik**. Bir çalıştırmanın hariç tuttukları:

- **Bir projenin test görevi hariç tutulduğunda** `-x :app:test` ile. Testleri, kodlarının değişmediği son çalıştırmadan ilerletilir.
- **Derleme önbelleğinden geri yüklenen veya güncel olan bir test görevi** (bkz [Derleme önbelleği](#build-cache)). Hariç tutulan bir test görevindekiler gibi testleri bir sonraki adıma taşınır.
- **<.localized_link href="/guides/features/selective-testing/gradle">Kapsam tabanlı test seçiminin</.localized_link> atladığı testler**, bir projenin tüm test görevi veya tekil testler olsun. Aynı şekilde bir sonraki adıma taşınırlar.
- **Bazı projelerin testleri** `./gradlew :core:test` ile veya **bazı testler** `--tests` ile. Çalıştırma yalnızca istediğinizi kapsar, bu nedenle commit'in başka bir çalıştırması her şeyi çalıştırmadığı sürece commit eksik sayılır.
- **İlk hatasında duran bir test görevi** (`failFast`).

Bazı testler kasıtlı olarak hariç tutulur ve bir commit'i eksik hale getirmez:

- **Derleme betiğinizdeki filtreler**, `filter { excludeTestsMatching(...) }` gibi, test paketinizin neleri çalıştıracağını tanımlayanlar.
- **Derleme betiğinizin kapattığı test görevleri**, `enabled = false` ile veya onları atlayan bir `onlyIf` ile.
- **<.localized_link href="/guides/features/test-insights/flaky-tests/gradle">Karantina</.localized_link> tarafından atlanan testler.** Sanki kaldırılmışlar gibi hariç tutulurlar, bu nedenle yalnızca onların kapsadığı satırlar kapsanmadı olarak sayılır.
- **Diğer shard'ların testleri**, ne zaman [testlerinizi shard'lara ayırırsınız](#sharded-runs).

### Tamamlanmış ve eksik commit'ler {#commit-status}

| Durum | Anlamı |
| --- | --- |
| Devam ediyor | Çalıştırmalar kapsamı raporladı, ancak `tuistCoverageComplete` henüz bu commit için çalışmadı ve son yükleme iki saatten az bir süre önce yapıldı. |
| Tamamlandı | Commit çalıştırmalarının her testi çalıştırıldı, bir sonraki adıma taşındı veya kasıtlı olarak hariç tutuldu. |
| Eksik | Bazı kapsam değerleri belirlenemedi, bu nedenle bu değer bir alt sınırdır. |
| Ölçülmedi | Commit için hiçbir çalıştırma kapsam bildirmedi. |

Bir dalın trendi yalnızca tamamlanmış commit'leri içerir.

## Performans etkisi {#performance-impact}

JaCoCo, test JVM'i sınıfları yüklerken onları enstrümanlandırır; bu nedenle derlenmiş sınıflarınız ve derleme görevlerinin derleme önbelleği girdileri, kapsam açık veya kapalıyken aynı kalır. SBOM oluşturucuları gibi her bağımlılık yapılandırmasını okuyan görevler de JaCoCo'nun ajanını görür, bu nedenle kapsamı açtığınızda çıktıları değişir. Testler biraz daha yavaş çalışır ve eklenti, test görevleri bittiğinde JaCoCo'nun verilerini okur. Kapsamı açık ve kapalı test görevlerinin ayrı derleme önbelleği girdileri vardır, bu nedenle kapsam açıkken yapılan ilk çalıştırma, kapsamsız sonuçları önbelleğe alınmış olsa bile testleri çalıştırır.

## Sınırlamalar {#limitations}

- **Yalıtılmış Projeler ve istek üzerine yapılandırma.** Bu derlemeler her projeyi yapılandırmaz, bu nedenle eklenti bir çalıştırmanın hangi projelerin testlerini hariç tuttuğunu söyleyemez ve bazı projelerin testlerinin bir çalıştırması tamamlanmış olarak sayılır.
- **Çatallardan gelen pull request'lerden kapsam verisi alınamaz.** Kapsam yalnızca Tuist ile kimlik doğrulaması yapan çalıştırmalar tarafından yüklenir ve CI genellikle çatallardan açılan pull request'lerden gizli anahtarları ve kimlik belirteçlerini gizler.

## Kapsamı sorgulama {#querying}

Panonun **Kod Kapsamı** sayfası her commit'in oranını, modüllerini ve dosyalarını, her çalıştırmanın kapsadığı satırlarla birlikte gösterir. Aynı verilere <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol sunucusu</.localized_link> aracılığıyla ajanlar da erişebilir..
