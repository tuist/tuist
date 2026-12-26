---
{
  "title": "Gradle Kararsız Testleri",
  "titleTemplate": ":title · Kararsız Testler · Test İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist ile Gradle projelerindeki kararsız testleri algılayın, yönetin ve karantinaya alın."
}
---
# Gradle kararsız testleri {#gradle-flaky-tests}

> [!IMPORTANT]
> **Gereksinimler**
>
> - <.localized_link href="/guides/features/test-insights/gradle">Gradle test içgörüleri</.localized_link> yapılandırıldı.

<!-- @snippet: ./_intro -->

![Kararsız Testler sayfası](/images/guides/features/test-insights/flaky-tests-page.png)

## Kararsız test algılama nasıl çalışır {#how-it-works}

Tuist, kararsız testleri iki şekilde algılar:

### Test yeniden denemeleri {#test-retries}

Yeniden deneme özelliğiyle testleri çalıştırdığınızda, Tuist her denemenin sonuçlarını analiz eder. Bir test bazı denemelerde başarısız olup diğerlerinde geçerse, kararsız olarak işaretlenir.

Şunu kullanabilirsiniz: [Test Retry eklentisi](https://github.com/gradle/test-retry-gradle-plugin) veya başarısız testleri yeniden çalıştırmak için benzer bir mekanizma kullanabilirsiniz. Tuist, bazı denemelerde geçen ancak diğerlerinde başarısız olan testleri algılar.

Eklentiyi `build.gradle.kts` dosyanıza ekleyin:

```kotlin
plugins {
    id("org.gradle.test-retry") version "1.6.2"
}

tasks.test {
    retry {
        maxRetries = 3
        maxFailures = 5
        failOnPassedAfterRetry = false
    }
}
```

![Kararsız test senaryosu ayrıntısı](/images/guides/features/test-insights/flaky-test-case-detail.png)

### Çapraz çalıştırma algılama {#cross-run-detection}

Test yeniden denemeleri olmadan bile, Tuist aynı commit ve aynı Gradle projesi üzerindeki farklı CI çalıştırmaları arasındaki sonuçları karşılaştırarak kararsız testleri algılayabilir. Bir test aynı commit ve proje için bir CI çalıştırmasında geçip diğerinde başarısız olursa, başarısız olan yürütme kararsız olarak işaretlenir.

Gradle projesi karşılaştırma anahtarının bir parçasıdır çünkü aynı test projeler arasında deterministik olarak farklı davranabilir; örneğin, farklı bağımlılıklarla derlenmiş veya farklı bir modül fikstüründe çalıştırılmış paylaşımlı bir test sınıfı. Farklı Gradle projelerindeki aynı commit'in iki çalıştırması, ayrı yürütme varyantları olarak kabul edilir ve birbirini kararsız olarak işaretlemez.

Bu, özellikle yeniden denemelerle yakalanamayacak kadar tutarlı bir şekilde başarısız olmayan ancak yine de aralıklı CI hatalarına neden olan kararsız testleri yakalamak için kullanışlıdır.

<!-- @snippet: ./_managing -->

## Kararsız testleri karantinaya alma {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

Karantinaya alınmış bir test iki moddan birindedir:

- **Sessize alınmış**: test çalışmaya devam eder, ancak eklenti `ignoreFailures = true` ayarını yapar ve derlemeyi yalnızca karantinada olmayan hatalarda yeniden başarısız kılar. Hatalar yine de kararsız test algılayıcısını besler, böylece derlemeyi bozmadan testi izlemeye devam edebilirsiniz. Aktif olarak incelediğiniz bir test için bunu seçin.
- **Atlanmış**: eklenti, testi Gradle'ın `excludeTestsMatching` özelliğiyle filtreler, böylece hiçbir zaman başlamaz. Yeni bir sonuç üretmez ve siz yeniden etkinleştirene kadar kararsız testler panosundan düşer. Test bozuksa, yavaşsa veya çalıştırılması yalnızca boşa harcanan CI dakikaları olacak kadar kalıcı olarak kararsızsa bunu seçin.

<!-- @snippet: ./_quarantined-passing -->

### Karantinayı etkinleştirme {#enabling-quarantine}

Karantina,  **CI'da otomatik olarak etkinleştirilir** (`CI` ortam değişkeni ayarlandığında) ve yerel derlemeler için devre dışı bırakılır. Eklenti, her test görevinden önce Tuist sunucusundan karantinaya alınmış testlerin listesini getirir; sessize alınmış testler normal şekilde çalışır ve hataları maskelenir, atlanmış testler filtrelenir.

Bunu `settings.gradle.kts` dosyanızda açıkça kontrol edebilirsiniz:

```kotlin
tuist {
    testQuarantine {
        enabled = true  // or false to disable
    }
}
```

`enabled` ayarlanmadığında, otomatik algılamaya varsayar: CI'da etkin, yerel olarak devre dışı.

## Yeni testleri stres testine tabi tutma {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

Bir test senaryosu, projenin varsayılan dalında veya o zamandan beri üzerine gelmiş bir commit'te son 90 gündür CI'da çalıştırılmamışsa yeni olarak sayılır. Birleştirme kuyruğu ile, kuyruğun çalıştırdığı bir test senaryosu, kuyruğun commit'i geldiğinde bilinir ve kuyruk onu düşürürse yeni kalır. Commit'ler, Tuist'in CI'da topladığı <.localized_link href="/guides/features/test-insights/gradle#git-history">Git geçmişi</.localized_link> üzerinden eşleştirilir.

<!-- @snippet: ./_stress-modes -->

Bunu `settings.gradle.kts` içinde tanımlayın veya CI hattı başına modu değiştirmek için `TUIST_TEST_STRESS_NEW_TESTS` değişkenini ayarlayın:

```kotlin
tuist {
    stressNewTests {
        mode = "report" // or "enforce"
    }
}
```

Karantinadan farklı olarak, bu kontrol noktasının CI farkında bir varsayılanı yoktur. `mode` ayarlanmadığında hiçbir yerde çalışmaz.

<!-- @snippet: ./_stress-reruns -->

Her yeniden çalıştırma, yalnızca o test senaryosuna filtrelenmiş iç içe bir Gradle derlemesidir, bu nedenle her yeniden çalıştırma yeni bir test JVM'i alır.

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
