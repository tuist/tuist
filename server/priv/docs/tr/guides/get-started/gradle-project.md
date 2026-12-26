---
{
  "title": "Gradle projesi",
  "titleTemplate": ":title · Başlangıç · Kılavuzlar · Tuist",
  "description": "Paylaşılan bir uzak derleme önbelleği, CI genelinde derleme ve test içgörüleri, paket boyutu takibi ve önizleme bağlantıları için bir Gradle projesini Tuist'e bağlayın."
}
---
# Gradle projesi {#gradle-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/gradle-project
```

:::

Mevcut bir Gradle projesini Tuist'e yönlendirmek için bu yolu izleyin. `dev.tuist` Gradle eklentisi, Gradle'ın yerel derleme önbelleğini Tuist'in uzak önbelleğine bağlar ve tek bir `./gradlew` komutunu değiştirmeden derleme ve test verilerini kontrol paneline yükler.

Aşağıdaki her bölüm, günümüzde eksik olan şeylerle başlar ve ardından bu açığı kapatan özelliği adım adım anlatır.

## Ön koşullar

- `settings.gradle.kts` (veya `settings.gradle`) içeren bir Gradle projesi).
- Gradle 8.12.1 veya üzeri. Eklentiye yetkili bir `TUIST_TOKEN` sağlandığında Tuist CLI isteğe bağlıdır.

## Projeyi bağlama

Agent odaklı bir kurulum için <.localized_link href="/guides/get-started#account-and-project">MCP hesap ve proje oluşturma</.localized_link> adımlarını `build_system: "gradle"` ile takip edin, ardından `get_gradle_integration_guide` komutunu çağırın. Bu kılavuz depo yapılandırmasını, ayrı derleme kimlik bilgilerini ve MCP rapor doğrulamasını kapsar. Kapsamlı bir `TUIST_TOKEN` ile bu yolun ne tarayıcı oturum açmasına ne de Tuist CLI'a ihtiyacı vardır.

Eşdeğer manuel kurulum, döndürülen tanıtıcıyı kullanarak kök dizindeki bir `tuist.toml` dosyasına `project = "account/project"` yazmak ve ardından aşağıdaki ayarlar eklentisini uygulamaktır. Farklı bir Tuist sunucusu kullanırken bu dosyada `url` değerini ayarlayın. Kimlik bilgilerini dosyanın dışında tutun.

Bunun yerine <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link> ile etkileşimli kurulum için:

Gradle projesinin kök dizininden `tuist init` komutunu çalıştırın. Seçin **Gradle projesini entegre et**, ardından tarayıcıda kimlik doğrulaması yapın ve projeye sahip olması gereken hesabı seçin.

```bash
tuist init
```

MCP yerine CLI kurulumunu seçtiğinizde, önce CLI'da kimlik doğrulaması yapın, ardından etkileşimsiz formu kullanın:

```bash
tuist init --build-system gradle --name <project-handle> --account <account>
```

Tuist, depo kök dizinine proje tanıtıcısını içeren bir `tuist.toml` dosyası yazar ve bir `plugins { ... }` bloğu çıktısı verir. Bunu `settings.gradle.kts` dosyasının en üstüne yapıştırın:

<!-- @snippet: ../_gradle-plugin-block -->

`./gradlew help` ile sağlama yapın. Gradle hatasız yüklenmelidir. Eklentiyi bulamazsa, bloğun `build.gradle.kts` içinde değil, `settings.gradle.kts` içinde olduğundan emin olun.

Aşağıdaki her şey isteğe bağlıdır ve bağımsızdır.

## Uzak derleme önbelleği

Gradle'ın yerel derleme önbelleği, görev çıktılarını onları üreten makinede saklar. Aynı dal üzerindeki iki geliştirici önbellek isabetini kendi `~/.gradle` dizinlerinde alır, birbirlerinin dizinlerinde değil; CI ise her işte yepyeni ve boş bir önbellek isabeti alır.

Tuist uzak önbelleği, Gradle'ın makineler arasında zaten kullandığı aynı anahtar/değer protokolünü genişletir. Bir görevin çıktıları, onu ilk çalıştıran makinede yüklenir ve aynı girdilerle karşılaşan diğer herkes tarafından indirilir. `gradle.properties` dosyasında etkinleştirin:

```properties
org.gradle.caching=true
```

Ardından iki ortamda derleme yapın:

```bash
./gradlew clean build --build-cache --info
```

Önbelleğe alınabilir görevler ikinci çalıştırmada `FROM-CACHE` raporlar. Açın **Önbellek** kontrol panelinde zaman içindeki isabet oranlarını görmek için.

## Derleme içgörüleri

Gradle, bir derlemenin sonunda görev zamanlamalarını yayımlar ve `--profile` ile derleme bazlı bir HTML raporu yazar. Bunların hiçbiri çalıştırmalar arasında toplama yapmaz. Bir dizi commit boyunca yavaşlayan bir görev, tek bir derlemenin raporunda her zamanki gibi görünür.

`dev.tuist` eklentisi, eklenti uygulandıktan sonra her derleme için görev zamanlamalarını otomatik olarak kontrol paneline yükler. Yapılandırılması gereken ekstra bir şey yoktur. Açın **Derlemeler** kontrol panelinde bir sonraki `./gradlew build` işleminden sonra trendi görmek için.

## Test içgörüleri

Gradle'ın test raporları derleme bazlı olarak `build/reports/tests/` altında bulunur. On farklı CI çalıştırması boyunca aralıklı olarak başarısız olan bir test, belirli bir raporda, yalnızca bir kez başarısız olmuş kararlı bir test gibi görünür.

Test içgörüleri, her `./gradlew test` çalıştırması için her görevin sonucunu ve süresini kaydeder ve sonuçları çalıştırmalar arasında ilişkilendirir. Kararsız testler, yavaş testler ve başarısızlıklar kontrol panelinin **Testler** sekmesinde görünür. Kararsız testler biriktiğinde, birleştirmeleri engellemeyi durdurmaları için onları kontrol panelinden karantinaya alın.

Eklenti ayrıca bir **yük testi modunu** destekler; bu mod, bir derlemenin tanıttığı test senaryolarını yeniden çalıştırır ve yerleşmeden önce kararsız olduğu kanıtlananları işaretler. `settings.gradle.kts` içindeki `tuist` uzantısına ekleyin:

```kotlin
tuist {
    stressNewTests {
        mode = "report" // or "enforce"
    }
}
```

## Kod kapsama oranı

JaCoCo, her test görevi ve makine için ayrı bir kapsama raporu oluşturur. Bir commit'in CI işlerinin raporlarını birleştiren veya bir dalın kapsamasının artıp azaldığını gösteren bir araç yoktur.

Eklenti, JVM ve Android birim testlerinizi JaCoCo ile ölçebilir ve her test çalıştırmasında kapsama verilerini yükleyebilir. Tuist, bir commit'in tüm çalıştırmalarını, shard'lar dahil olmak üzere tek bir değerde birleştirir. `settings.gradle.kts` dosyasındaki `tuist` uzantısında etkinleştirin.:

```kotlin
tuist {
    coverage {
        enabled = true
    }
}
```

Aç **Kod Kapsaması** panosunda her commit ve dosya bazında görmek için. CI'da bir commit'i tamamlama ve Robolectric kurulumu için <.localized_link href="/guides/features/test-code-coverage/gradle">Gradle kod kapsaması</.localized_link> kılavuzuna bakın.

## Bundle insights

Android Gradle Plugin, oluşturulan `.aab` dosyasının boyutunu derleme çıktısında raporlar. Bu rakam dal silindiğinde kaybolur ve sürümler arası boyutları karşılaştırmak manuel bir hesaplama işidir. Play Console da aynı boyutları raporlar, ancak yalnızca artifact yüklendikten sonra.

Bundle insights, her `.aab` (önerilen) veya `.apk` için kurulum ve indirme boyutlarını kaydeder ve dal bazlı bir eşik aşıldığında PR kontrolünü başarısız olarak işaretleyebilir. Bunu CI'ınıza derleme adımınızdan hemen sonra ekleyin:

```bash
tuist inspect bundle App.aab
```

Aç **Bundle insights → Android** panosunda trendi görmek ve eşikleri yapılandırmak için.

## Previews

Play Console'un dahili test kanalı, her paylaşımda inceleme ve yayılma gecikmesi ekler. Ham bir `.apk` dosyasını Slack veya e-posta ile göndermek daha hızlıdır, ancak belirli bir mesajın hangi derlemeye atıfta bulunduğunu takip edemezsiniz.

Eklenti, ayrı bir CLI yüklemesi olmadan doğrudan bir uygulama varyantını derleyip yayınlayabilir:

```bash
./gradlew :app:tuistShareDebug --track nightly
```

Bir `tuistShare<Variant>` görevi çağırmak, o çalıştırmayı yayınlamaya dahil eder; sıradan derlemeler asla preview yüklemez. Desteklenen APK'lar, imzalama ve kurulum için <.localized_link href="/guides/features/previews/gradle">Gradle previews</.localized_link> kılavuzuna bakın.

## Ekibi dahil edin

Önbellek isabetleri, içgörüler ve stres testleri, projeye bağlı kişi sayısıyla birlikte katlanarak değer kazanır. Ekip arkadaşlarınızı panodaki hesap ayarlarından kuruluşa davet edin ve <.localized_link href="/guides/integrations/authentication/sso">Tekil Oturum Açma</.localized_link> (Google, Okta, Microsoft) özelliğini ayarlayın; böylece yeni üye eklemek kişi başına `tuist auth login` yerine tek bir tıklamaya dönüşür..

CI için kişisel bir giriş kullanmayın. CI sağlayıcınızın OIDC kimliği ile kimlik doğrulaması yapın veya **CI** ön ayarıyla panoda bir hesap belirteci oluşturun ve bunu `TUIST_TOKEN` olarak ayarlayın. <.localized_link href="/guides/server/authentication#gradle-plugin-authentication">Gradle eklenti kimlik doğrulaması</.localized_link> kılavuzuna bakın..

## Tam eklenti referansı

Burada ele alınan her şey, bir Gradle projesinde Tuist'ten değer almanın temel gereksinimleridir. `tuist` uzantı bloğu, `stressNewTests` modu ve CI kimlik doğrulaması için yapılandırma seçenekleri [Gradle eklentisini yükle](https://tuist.dev/en/docs/guides/install-gradle-plugin) referansında yer alır.
