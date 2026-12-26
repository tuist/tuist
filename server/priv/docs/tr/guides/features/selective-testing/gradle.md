---
{
  "title": "Gradle",
  "titleTemplate": ":title · Seçici test · Özellikler · Kılavuzlar · Tuist",
  "description": "Önceki çalıştırmaların test başına kod kapsamını kullanarak, Gradle projesinde değişikliğinizin etkileyemeyeceği testleri atlayın."
}
---
# Gradle için seçici test {#selective-testing-for-gradle}

Tuist Gradle eklentisi, değişikliğinizin etkileyemeyeceği testleri atlayabilir. Tuist'e, yakın zamanda yapılan tam bir çalıştırmadan bu yana değişikliğin, her testin önceki çalıştırmalarda kaydettiği kod kapsamından yola çıkarak hangi testlere ulaşabileceğini sorar ve yalnızca bunları çalıştırır.

## Gereksinimler {#requirements}

- `dev.tuist` Gradle eklentisinin <.localized_link href="/guides/get-started/gradle-project">Gradle projesiyle başlayın</.localized_link> kılavuzunda açıklandığı şekilde uygulanmış olması
- <.localized_link href="/guides/features/test-code-coverage/gradle">Kod kapsamı</.localized_link> CI derlemeleriniz için açık: her testi çalıştıran derlemeler aynı zamanda her testin kapsamını da kaydeder ve her derleme seçimini buna göre yapar
- Her testin hangi dosyaları yürüttüğünü kaydeden JUnit Platform'undaki testler (JUnit 5 veya Vintage aracılığıyla JUnit 4)
- Projenizin bir Git deposunda olması
- **Yeterince sıklıkta tam test çalıştırmaları.** Her testin derlemesi bir temel oluşturur ve seçici bir derleme, commit geçmişindeki yakın bir temel ile karşılaştırma yapar. Gradle eklentisi 0.33.0 veya daha yeni bir sürümle, projenizin <.localized_link href="/guides/features/selective-testing#branch-rules">dal kuralları</.localized_link> bu CI derlemelerinin hangileri olduğuna karar verir: varsayılan olarak, varsayılan dalınızdaki her derleme. Daha eski bir sürümle, bunları kendiniz şu şekilde ayarlayın: [Her testi kendiniz çalıştırmak](#running-every-test-yourself) anlatır.

## Kurulum {#setup}

Kapsam stratejisini `settings.gradle.kts` dosyanızdaki `tuist` bloğunda, kapsamın yanında ayarlayın:

```kotlin
tuist {
    coverage {
        enabled = true
    }
    selectiveTesting {
        strategy = "coverage"
    }
}
```

Komut satırından veya IDE'nizden yapılan yerel bir derleme, Tuist olmadan olduğu gibi her testi çalıştırır. Yerel olarak da seçim yapmak için `local = true` ayarını yapın:

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        local = true
    }
}
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL=1`, tek bir derleme için yerel seçimi açar; `TUIST_TEST_SELECTIVE_TESTING_LOCAL=0` ise yapılandırmada ne yazarsa yazsın bu seçimi kapatır. Testleri atlayan bir derleme, çıktısında kaç testin atlandığını belirtir.

### CI'da dal kuralları {#branch-rules-on-ci}

CI'da, projenizin <.localized_link href="/guides/features/selective-testing#branch-rules">dal kuralları</.localized_link> her derlemenin seçim mi yapacağını yoksa her testi mi çalıştıracağını ve her testin ne yürüttüğünü kaydedip kaydetmeyeceğini belirler, böylece aynı `./gradlew test` komutu her dalda çalışır. Varsayılan olarak, varsayılan dalınızdaki derlemeler her testi çalıştırır ve bu kanıtın yenilenmesi gerektiğinde her testin ne yürüttüğünü kaydeder, diğer tüm dallar ise seçim yapar. Kuralları şu adresten değiştirin: **Proje ayarları → Test seçimi** panosunda. <.localized_link href="/guides/features/selective-testing#branch-rules">Dal kuralları</.localized_link>, doğrudan varsayılan dala push yapan, sürüm dalları ve birleştirme kuyrukları kullanan bir ekip için örnekler içerir.

Kurallar Gradle eklentisi 0.33.0 veya daha yeni bir sürüm gerektirir. Daha eski bir sürümde, CI'daki her derleme seçim yapar, bu nedenle her testi kendiniz şu şekilde çalıştırın: [Her testi kendiniz çalıştırmak](#running-every-test-yourself) anlatır.

### İzlenen dosyalar {#tracked-files}

Bazı dosyalar, kapsamda görünmeden testleri etkiler; örneğin bir testin okuduğu fixture'lar ve kaynaklar. Bunları kök projenize göre glob olarak `trackedFiles` içinde listeleyin: bunlardan birindeki bir değişiklik her testi çalıştırır. `!` ile başlayan bir desen, Tuist'in varsayılan olarak izledikleri de dahil olmak üzere dosyaları hariç tutar.

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        trackedFiles.addAll(listOf("app/src/test/resources/**", "!**/*.md"))
    }
}
```

> [!NOTE]
> **Varsayılanlar her yerde eşleşir, desenleriniz derlemenizde eşleşir**
>
> - **Tuist'in varsayılanları** deponun herhangi bir derinliğinde eşleşir: derleme betikleri (`*.gradle`, `*.gradle.kts`), `gradle.properties`, sürüm katalogları, `gradle.lockfile`, Gradle wrapper'ın özellikleri, `buildSrc/**`, `build-logic/**` ve araç zinciri sabitlemeleri (`.java-version`, `.sdkmanrc`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/gradle.properties`, derlemenizdeki dosyayı, onun üzerindeki herhangi bir dizini ve depodaki diğer tüm projeleri eşleştirir.
> - **Desenleriniz**, hariç tutmalar dahil, kök projenizin dizinine göredir. Kök proje `android/` dizinindeyken, `app/src/test/resources/**`, `android/app/src/test/resources/**` dosyalarını izler ve `!**/*.md` yalnızca `android/` altındaki Markdown dosyalarının izlenmesini durdurur.
>
> Bu nedenle bir hariç tutma, başka bir projenin dosyalarının bir varsayılanla eşleşmesini engelleyemez. Bunun için [kapsam yollarını](#monorepos) kullanın.

### Monodepolar {#monorepos}

Varsayılan izlenen dosyalar herhangi bir derinlikte eşleşir, bu nedenle diğer projeleri barındıran bir depoda, başka bir projenin `gradle.properties` veya `mise.toml` dosyasındaki bir değişiklik tüm testlerinizi çalıştırır. Derlemenize ait dosyaları <.localized_link href="/guides/features/test-code-coverage/gradle#coverage-paths">kapsam yollarıyla</.localized_link> adlandırın:

```kotlin
tuist {
    coverage {
        enabled = true
        paths.addAll(listOf("**", "../shared/**"))
    }
    selectiveTesting {
        strategy = "coverage"
    }
}
```

Tuist bunları iki adımda uygular:

1. **Önce yollar.** Yollarınızın dışındaki değiştirilen dosyalar atılır: hiçbir test seçmezler ve asla her testi çalıştırmazlar.
2. **Geriye kalanlar üzerinde izlenen dosyalar.** Tuist'in varsayılanları da dahil olmak üzere izlenen dosya desenleri, kalan değiştirilen dosyalarla eşleştirilir.

`paths` hiçbir varsayılanı kapatmaz; varsayılanların hangi dosyaları göreceğine karar verir. `android/` içindeki bir kök proje için `paths` `**` olarak ayarlandığında, `server/mise.toml` dosyasındaki bir değişiklik ilk adımda atılırken, `android/gradle.properties` dosyasındaki bir değişiklik yine de varsayılan `**/gradle.properties` ile eşleşir ve her testi çalıştırır. Kendi dosyalarınızdan birinin izlenmesini durdurmak için bir `!` deseni ekleyin [`trackedFiles`](#tracked-files).

Dahil edilen derlemelerinizin ve kök projenizin dizini dışındaki projelerin dizinleri, depo içinde olduklarında yollarınıza otomatik olarak eklenir. Yollarınızın dışındaki kodu çalıştıran bir test, o kod değiştiğinde seçilmez, bu nedenle testlerinizin çalıştırdığı paylaşılan kodu listeleyin. `paths` olmadan, deponun tamamı sayılır.

### Her testi kendiniz çalıştırmak {#running-every-test-yourself}

> [!WARNING]
> **Bu ayarlar dal kurallarını geçersiz kılar**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` ve `coverage` içindeki bir `scope`, projenizin dal kurallarının belirlediğini geçersiz kılar. Bunları, kuralları yok sayan 0.33.0'dan daha eski bir Gradle eklentisiyle veya bir işin amaçlı olarak farklı davranmasını sağlamak için kullanın.

Varsayılan dalınızın CI görevi gibi her testi çalıştırması gereken derlemeler için seçimi devre dışı bırakmak için `TUIST_TEST_SELECTIVE_TESTING=0` kullanın..

#### Her testin neyi çalıştırdığının kaydedilmesi {#recording-what-each-test-executed}

Tuist, her testin hangi kodu yürüttüğüne göre seçim yapar ve bunu yalnızca kapsamı testlere göre belirlenmiş derlemeler kaydeder. Kendi kapsamınız yoksa, dal kuralları bunu seçer. Daha eski bir eklentide, seçim kapalı olan derlemelerde bile, kapsam stratejisi ayarlandığında kapsam varsayılan olarak testlere göre belirlenir. Yalnızca derlemenin kapsamını raporlamak için kapsamı derlemeye göre belirleyin:

```kotlin
tuist {
    coverage {
        enabled = true
        scope = "run"
    }
}
```

Her iki kapsam da aynı kapsam rakamlarını raporlar. `TUIST_TEST_COVERAGE` (`1`/`0`) kapsamı açar veya kapatır ve `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) yapılandırma ne derse desin kapsamı tek bir derleme için belirler, böylece CI'ınız yalnızca varsayılan dalda kayıt yapabilir:

| Derlemenin yaptıkları | Komut |
| --- | --- |
| Her test çalıştırır ve her birinin neyi çalıştırdığını kaydeder (varsayılan dal) | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| Her test çalıştırır ve kapsamı raporlar | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| Seçim yapar, kapsamı raporlar ve her testin neyi çalıştırdığını kaydeder | `TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| Seçim yapar ve kapsamı raporlar | `TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| Seçim yapar, kapsam olmadan | `TUIST_TEST_COVERAGE=0 ./gradlew test` |

Komutlar, yapılandırmanızda kapsamın açık olduğunu varsayar (`coverage { enabled = true }`); `TUIST_TEST_COVERAGE=1` açık olmadığında bir derleme için bunu açar.

Kayıt yapmadan seçim yapan bir derleme, çıktısında bunu belirtir. Tuist'in seçim yapmak için kullandığı kayıtları yenilemez: geçtiği bir test, bir sonraki sefer aynı kayıtlardan yeniden değerlendirilir ve son kayıt yapan derlemeden bu yana eklenen bir test her zaman çalışır. Kapsam olmadan yapılan bir derleme de bir test başarısız olduğunda sonraki seçimler için hiçbir iz bırakmaz. Varsayılan dalınızda kayıt yapan derlemeleri sürdürün: kayıtları yenilerler ve bir seçimin kaçırdıklarını yakalarlar.

## Nasıl çalışır {#how-it-works}

Test görevlerini çalıştıran her derleme, örneğin `./gradlew test`, `check` veya `build`, testleri çalıştırmadan önce Tuist'e değişikliğinizin hangi testleri etkileyebileceğini sorar ve neye karar verdiğini yazdırır:

```text
Tuist: Coverage-based test selection: 12 of 340 tests selected, 328 skipped.
Tuist: No test selected in :feature:settings, so their test tasks are skipped.
```

- Seçili test bulunmayan bir projede test görevleri atlanır. Diğer projelerde, Tuist'in seçmediği testler test filtreleriyle hariç tutulur.
- Yeni testler, son çalıştırmada başarısız olan testler, değişen bir test dosyasındaki testler ve kaydedilmiş kapsama alanı olmayan testler her zaman çalışır. Parametreli bir test, metodu çalıştığında her zaman bir bütün olarak çalışır.
- Filtreler, her test görevinin derleme önbellek anahtarının bir parçasıdır, bu nedenle seçici bir çalıştırma aslında başka testlerin seçildiği bir çalıştırmanın sonuçlarını yeniden kullanmaz. Değişmeyen bir seçim, yapılandırma önbelleğini korur.
- <.localized_link href="/guides/features/test-sharding/gradle">Test parçalama</.localized_link> ile, `tuistPrepareTestShards` bir kez seçim yapar ve yalnızca seçilen testleri planlar, her parça geri kalanı atlar.
- Karantinaya alınan testler eskisi gibi atlanmaya devam eder.

Bazen kapsam uygulanmaz ve çıktı nedenini söyler: her test çalışır. Bu, yakın bir baz olmadığında veya bir derleme betiği, bir sürüm kataloğu, `gradle.properties`, Gradle wrapper veya [takip edilen dosyalar](#tracked-files), veya Tuist checkout edilen commit'in dosyalarına veya bunları karşılaştırmak için baza sahip olmadığında (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: Coverage-based test selection not applied: tracked_file_changed (gradle/libs.versions.toml); every test runs.
```

Git'in takip ettiği dosyalardaki commit edilmemiş değişiklikler de değişiklik olarak sayılır ve her testin çalışmasına neden olduklarında, uyarı bunlardan en fazla beşini listeler. Bir CI işinin yazdığı gibi takip edilmeyen dosyalar sayılmaz. Hiçbir testin kapsamına dahil olmayan ve hiçbir desenin takip etmediği değiştirilmiş bir dosya hiçbir test seçmez. Seçim asla derlemenizi başarısız yapmaz: Tuist'e ulaşılamazsa, her test çalışır.

> [!NOTE]
> **Sınırlamalar**
>
> Seçim, her projenin yapılandırmasını okur, bu nedenle Yalıtılmış Projeler veya istek üzerine yapılandırma içeren derlemelerde kapalıdır. Gradle eklentilerinin testleri gibi TestKit ile Gradle derlemelerini çalıştıran testler, yalnızca Gradle 9.7 veya sonraki sürümlerde derlemelerinin çalıştırdığı koda göre seçilir (bkz. <.localized_link href="/guides/features/test-code-coverage/gradle#testkit">Gradle derlemelerini çalıştıran testler</.localized_link>); daha eski bir Gradle sürümüyle, eklentinin kaynaklarını `trackedFiles` içinde listeleyin. Kapsama alanı yalnızca bir testin yürüttüğü kodu görür: gerçek girdileri fixture'lar, kaynaklar, ağ veya ortam olan bir test, kapsanan koddan herhangi biri değişmeden başarısız olabilir, bu nedenle varsayılan dalınızda tam çalıştırmalar yapmak önemlidir.

> [!TIP]
> **Test kapsama alanı**
>
> Seçici bir çalıştırmanın kapsama raporu, atladığı testleri hariç tutar. Tuist'in <.localized_link href="/guides/features/test-code-coverage/gradle">kod kapsama alanı</.localized_link> bunun yerine onların kapsama alanını önceki bir çalıştırmadan ileri taşır, böylece commit'in kapsama oranı eksiksiz kalır.
