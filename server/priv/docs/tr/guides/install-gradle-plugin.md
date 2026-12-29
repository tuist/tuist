---
{
  "title": "Gradle eklentisini yükle",
  "titleTemplate": ":title · Kılavuzlar · Tuist",
  "description": "Tuist'in Gradle eklentisini projenize nasıl yükleyeceğinizi ve yapılandıracağınızı öğrenin."
}
---
# Gradle eklentisini yükle {#install-the-gradle-plugin}

Tuist, Gradle projenize entegre olarak <.localized_link href="/guides/features/cache/gradle-cache">uzak derleme önbelleğe alma</.localized_link> ve <.localized_link href="/guides/features/build-insights/gradle">derleme içgörüleri</.localized_link> gibi özellikleri etkinleştiren bir Gradle eklentisi sunar. Bu kılavuz, eklentiyi yüklemenize ve yapılandırmanıza adım adım rehberlik eder.

Eklenti, Gradle 8.12.1 veya sonraki bir sürümünü gerektirir.

## 1. Tuist'i başlat {#initialize-tuist}

Gradle projenizin kök dizininde aşağıdaki komutu çalıştırın:

::: code-group

```bash [Mise]
mise x tuist@latest -- tuist init
```

```bash [Global Tuist (Homebrew)]
tuist init
```
<!-- -->
:::

Komut, kimlik doğrulama, Tuist projesi oluşturma veya seçme ve Gradle projeniz için yapılandırmayı oluşturma adımlarında size rehberlik edecektir.

## 2. Eklentiyi uygula {#apply-the-plugin}

`tuist init` komutunu çalıştırdıktan sonra, komut çıktısının talimatlarına göre Tuist eklentisini `settings.gradle.kts` dosyanıza eklemeniz gerekecektir:

<!-- @snippet: ./_gradle-plugin-block -->

## 3. Ekibinizi ve sürekli entegrasyonu doğrulayın {#authenticate}

`tuist init` sizi yerel olarak doğrulasa da, ekip arkadaşlarınızın ve <.localized_link href="/guides/integrations/continuous-integration">sürekli entegrasyon</.localized_link> ortamlarının ayrı ayrı kimlik doğrulaması yapması gerekecektir.

Her ekip arkadaşı, makinelerinde Tuist özelliklerine erişim sağlamak için aşağıdakileri çalıştırmalıdır:

```bash
tuist auth login
```

Kendiniz barındırdığınız veya yerel bir Tuist sunucusu kullanıyorsanız, `tuist.toml` dosyasında yapılandırılan aynı temel URL'yi iletin:

```bash
tuist auth login --url http://localhost:8080
tuist auth whoami --url http://localhost:8080
```

Ana bilgisayar adının yazımını tutarlı tutun. Örneğin, `localhost` için saklanan bir oturum açma bilgisi, `127.0.0.1` için saklanandan ayrıdır.

Otomatik çalıştırıcılar için, ortamınızın kimlik doğrulamasını yapılandırmak üzere <.localized_link href="/guides/server/authentication#continuous-integration">sürekli entegrasyon kimlik doğrulama kılavuzunu</.localized_link> izleyin.

GitHub Actions ve CircleCI'da ve Bitrise'ta bir <.localized_link href="/guides/server/authentication#bitrise">güven politikası</.localized_link> ve `TUIST_OIDC_ACCOUNT` ile eklenti, CI sağlayıcısının <.localized_link href="/guides/server/authentication#oidc-tokens">OpenID Connect belirteci</.localized_link> ile kendi kendine kimlik doğrulaması yapar; bu nedenle CI için bir `TUIST_TOKEN` gizli anahtarına veya Tuist CLI'ına ihtiyaç duyulmaz. GitHub Actions ve CircleCI'da depoyu Tuist projenize bağlayın ve işe bir kimlik belirteci atayın. GitHub Actions'ta bu, `permissions: id-token: write` şeklindedir.:

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v5
        with:
          distribution: temurin
          java-version: "21"
      - run: ./gradlew build
```

Ne `TUIST_TOKEN` ne de `tuist auth login` ile yapılmış bir oturum açma mevcutsa, eklenti Tuist'e yaptığı ilk istekte kimlik belirtecini değiştirir ve oluşan oturumu derleme için bellekte tutar. Bu oturumu asla diske yazmaz. Başka bir sağlayıcıdan gelen bir iş yükü kimliği, <.localized_link href="/guides/server/authentication#workload-identity-trust-policies">iş yükü kimliği güven politikalarında</.localized_link> açıklandığı üzere `TUIST_OIDC_TOKEN` ile birlikte `TUIST_OIDC_ACCOUNT` aracılığıyla iletilebilir.

## Yapılandırma önbelleği ve Yalıtılmış Projeler {#configuration-cache-and-isolated-projects}

Eklenti, Gradle'ın yapılandırma önbelleğini ve [Yalıtılmış Projeler](https://docs.gradle.org/current/userguide/isolated_projects.html). Eklentiyi `settings.gradle.kts` içinde tutun; her alt projeye ayrı ayrı uygulamanıza gerek yoktur.

Tuist bu özelliklerin hiçbirini otomatik olarak etkinleştirmez. Etkinleştirmek için aşağıdakileri `gradle.properties` dosyasına ekleyin:

```properties
org.gradle.configuration-cache=true
org.gradle.unsafe.isolated-projects=true
```

Derleme betiklerinizin ve diğer eklentilerinizin de bu özellikleri desteklemesi gerekir. Gradle, yapılandırma önbelleğini depolarken uyumluluk sorunlarını raporlar.

## Önizlemeleri yayımla {#publish-previews}

Android uygulama modülleri için eklenti, `tuistShare<Variant>` görevlerini kaydeder:

```bash
./gradlew :app:tuistShareDebug --track nightly
```

Görev, tek bir imzalı APK oluşturur ve doğrular, ardından mevcut Tuist kimlik doğrulamanızla yayımlar. Görevi çağırmak etkinleştirme anlamına gelir: sıradan `assemble`, `build` ve test görevleri önizlemeleri yayımlamaz. CLI yükleme adımı gerekmez. Uygunluk, önbellek yeniden oynatma ve hata davranışı için bkz. <.localized_link href="/guides/features/previews/gradle">Gradle önizlemeleri</.localized_link>.

## Yapılandırma referansı {#configuration-reference}

Aşağıdaki seçenekler `settings.gradle.kts` içindeki `tuist` uzantı bloğunda mevcuttur:

| Seçenek | Tür | Varsayılan | Açıklama |
| --- | --- | --- | --- |
| `project` | `String?` | `null` (isteğe bağlı) | `account/project` biçiminde proje tanımlayıcısı. Ayarlanmazsa, eklenti bunu `tuist.toml` dosyasından okur. |
| `url` | `String?` | `null` | Tuist sunucusunun temel URL'si. Ayarlanmazsa, varsayılan olarak `"https://tuist.dev"` veya `tuist.toml` içinde tanımlanan değeri kullanır. |
| `uploadInBackground` | `Boolean?` | `null` | Derleme ve test içgörülerinin arka planda yüklenip yüklenmeyeceği. `null` (varsayılan) olduğunda, yüklemeler yerel derlemeler için arka planda, sürekli entegrasyon çalıştırıcılarında ise ön planda çalışır. |
| `stressNewTests.mode` | `String?` | `null` | `"report"` veya `"enforce"`. Bir derlemenin eklediği test senaryolarını yeniden çalıştırır ve kararsız olduğu kanıtlananları işaretler; bkz. <.localized_link href="/guides/features/test-insights/flaky-tests/gradle#stress-testing-new-tests">yeni testleri stres testine tabi tutma</.localized_link>. Ayarlanmadığında kapalıdır. |
| `coverage.enabled` | `Boolean?` | `null` | JaCoCo ile test kapsamını ölçer ve her test çalıştırmasıyla birlikte yükler. Ayarlanmadığında kapalıdır. `TUIST_TEST_COVERAGE` ortam değişkeni bunu geçersiz kılar; bkz. <.localized_link href="/guides/features/test-code-coverage/gradle">Gradle kod kapsamı</.localized_link>. |

`http://` URL'si kullanan yerel bir sunucu için, güvensiz protokole yalnızca o yerel yapılandırmada izin verin:

```kotlin
tuist {
    buildCache {
        allowInsecureProtocol = true
    }
}
```

Barındırılan veya diğer `https://` sunucuları için `allowInsecureProtocol` seçeneğini etkinleştirmeyin.

> [!NOTE]
> **Tuist.toml**
>
> `project` (ve isteğe bağlı olarak `url`) yapılandırmasını önerilen şekilde, proje kök dizinindeki bir `tuist.toml` dosyası üzerinden yapın. Bu sayede yapılandırma, Tuist komut satırı arabirimi ile Gradle eklentisi arasında paylaşılır. Gerekirse bu değerleri `settings.gradle.kts` dosyasında geçersiz kılabilirsiniz.

```toml
project = "account/project"
url = "https://tuist.dev"
```

## HTTP proxy {#http-proxy}

Ağınız giden trafiği bir HTTP proxy üzerinden yönlendiriyorsa, <.localized_link href="/guides/integrations/http-proxy">HTTP proxy kılavuzuna</.localized_link> bakın.

## Sonraki adımlar {#next-steps}

Eklenti kurulduktan ve yapılandırıldıktan sonra şunları etkinleştirebilirsiniz:

- Ekibiniz ve sürekli tümleştirme çalıştırıcıları arasında derleme artefaktlarını paylaşmak için <.localized_link href="/guides/features/cache/gradle-cache">Uzak derleme önbelleği</.localized_link>
- Tuist panosunda görev sürelerini ve önbellek davranışını izlemek için <.localized_link href="/guides/features/build-insights/gradle">Derleme içgörüleri</.localized_link>
- Test performansını izlemek ve kararsız testleri tespit etmek için <.localized_link href="/guides/features/test-insights/gradle">Test içgörüleri</.localized_link>
- Kararsız testleri otomatik olarak tespit etmek, izlemek ve karantinaya almak için <.localized_link href="/guides/features/test-insights/flaky-tests">Kararsız testler</.localized_link>
- Commit, proje ve dosya bazında testlerinizin kapsamını takip etmek için <.localized_link href="/guides/features/test-code-coverage/gradle">Kod kapsamı</.localized_link>
