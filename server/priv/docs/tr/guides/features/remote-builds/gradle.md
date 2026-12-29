---
{
  "title": "Gradle",
  "titleTemplate": ":title · Uzak derlemeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist'in Linux runner'larında tuist gradle --remote ile bir Android projesinin Gradle görevlerini çalıştırın ve APK'yı Preview olarak geri alın."
}
---
# Gradle uzak derlemeleri {#gradle-remote-builds}

`tuist gradle <tasks> --remote` komutu, hesabınızdaki Tuist Linux runner'larından birinde (Android SDK ile birlikte gelir) ilettiğiniz görevlerle projenizin Gradle wrapper'ını çalıştırır. Checkout'unuzu olduğu gibi, işlenmemiş değişiklikler de dahil olmak üzere gönderir, bu nedenle önce hiçbir şeyin push edilmesi gerekmez. Komut, Gradle'ın çıktısını terminalinize akıtarak iletir. Derleme bir APK yazdığında, APK'yı bir Android telefona yükleyebileceğiniz özel bir Önizleme olarak paylaşır.

## Gereksinimler {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> ile hesapta en az bir Linux runner profili.
- GitHub deposuna bağlı bir Tuist projesi. Tam tanıtıcısı `tuist.toml` dosyasındaki `project` alanından okunur..
- Linux veya macOS üzerinde Gradle wrapper'ı (`gradlew`) içeren bir depo Git checkout'u.
- Projeye erişebilen bir hesap yöneticisi veya `account:remote_builds:write` ya da `account:runners:write` kapsamına sahip bir hesap belirteci. Bağlı Amp çalışma alanlarındaki ve Claude Code ortamlarındaki <.localized_link href="/guides/features/remote-builds#agents">Agents</.localized_link> bunlardan birine sahiptir.

## Hızlı başlangıç {#quick-start}

Gradle wrapper'ın bulunduğu dizinden veya onun altındaki herhangi bir dizinden, çalıştırılacak görevleri iletin:

```bash
tuist gradle :app:assembleDebug --remote
```

```text
✔ Sent 06daaaa0c5 (4.1 MB) and 2 changed files (612 bytes)
✔ Queued job 4000000000000091
Running gradle :app:assembleDebug on Tuist Runners
Applied the local changes (2 files)
Tuist cache volume attached (warm=true)
openjdk version "17.0.13" 2024-10-15
...
BUILD SUCCESSFUL in 41s
Sharing app-debug.apk as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000091/jobs/4000000000000091
```

Her bağımsız değişken wrapper'a tam olarak yazdığınız gibi gider, bu nedenle testler ve diğer görevler aynı şekilde çalışır:

```bash
tuist gradle :app:testDebugUnitTest --remote
tuist gradle :app:lintDebug -Pci=true --info --remote
```

`--remote` gereklidir: yerel olarak derlemek için `./gradlew` çalıştırın. Komut, iş başarısız olduğunda sıfır olmayan bir durumla çıkar ve Gradle'ın çıktısındaki yollar yerel checkout'unuzu işaret eder.

## Runner üzerinde ne çalışır {#what-runs}

1. **Checkout.** İş, checkout'unuzun bulunduğu commit'i checkout eder ve işlenmemiş değişikliklerinizi, izlenmeyen dosyalar da dahil olmak üzere uygular. Runner depoyu asla klonlamaz.
2. **Önbellekler.** İş, CI'ınızın `tuist-gradle` <.localized_link href="/guides/features/runners/cache-volumes">önbellek biriminde</.localized_link> tuttuğu Gradle önbelleklerini ve wrapper dağıtımlarını ve ayrıca [listelediğiniz önbellekleri bağlar.](#configuration). Bunları okur ve asla kaydetmez. Proje <.localized_link href="/guides/features/cache/gradle-cache">Tuist Gradle eklentisini</.localized_link> uyguladığında, Gradle uzak derleme önbelleğini de okur.
3. **JDK.** Temurin JDK 17'yi veya sabitlediğiniz sürümü kurar; ancak runner image'ında bir JDK bulunuyorsa ve siz bir sürüm sabitlemezseniz bu kural geçerli değildir. Tuist, her sürümün tam sürüm numarasını sabitler ve arşivi açmadan önce sağlama toplamını kontrol eder.
4. **Kurulum.** Varsa hazırlık betiğinizi çalıştırır.
5. **Derleme.** Komutu çalıştırdığınız yere en yakın wrapper dizininde `./gradlew` komutunu bağımsız değişkenlerinizle çalıştırır. Tuist Gradle eklentisi ile derleme ve testleri <.localized_link href="/guides/features/build-insights/gradle">Build Insights</.localized_link> ve <.localized_link href="/guides/features/test-insights">Test Insights</.localized_link> bölümlerinde görünür..
6. **Önizleme.** Derleme `app-debug.apk` gibi tam olarak bir imzalı APK yazdığında, APK'yı bildirim göndermeyen özel bir Önizleme olarak paylaşır. Test ve imzasız APK'lar sayılmaz. Birden fazla yazdığında, örneğin her flavor için bir tane, bir Önizleme almak için bir varyantı derleyin.

Bir iş 60 dakikaya kadar çalışabilir. Android App Bundle'lar (`.aab`) paylaşılmaz ve henüz Önizlemeyi çalıştıran bir bulut Android cihazı yoktur.

## Yapılandırma {#configuration}

Uzak Gradle derlemeleri yapılandırma olmadan çalışır. Deponun kök dizinindeki `tuist.toml` runner profilini ve JDK'yu seçebilir, runner'ı hazırlayabilir ve daha fazla CI önbelleği bağlayabilir:

```toml
project = "acme/app"

[remote.linux]
profile = "linux-large"
java = "21"
prepare = "scripts/prepare-remote-build"

[[remote.linux.caches]]
key = "npm"
paths = ["~/.npm"]
```

| Anahtar | Açıklama |
| --- | --- |
| `[remote.linux] profile` | Derleme yapılacak Linux runner profili |
| `[remote.linux] java` | Temurin JDK ana sürümü: `"8"`, `"11"` veya `"16"` ile `"27"` arası. Runner image'ında JDK yoksa varsayılan olarak `"17"` kullanılır. |
| `[remote.linux] prepare` | Gradle'dan önce çalışan, deponun kök dizinine göreli bir betik |
| `[[remote.linux.caches]]` | <.localized_link href="/guides/features/remote-builds/xcode#ci-caches">Xcode uzak derlemelerinde</.localized_link> olduğu gibi bağlanacak CI önbellekleri |

`profile` belirtilmediğinde, derleme, hesabın Android SDK içeren Tuist imajını kullanan ilk Linux profilinde (isme göre) çalışır. `prepare` varsayılan olarak `[sandbox.linux] boot` değerini alır. Projenin uzak derlemelerinin kullanabileceği <.localized_link href="/guides/features/remote-builds#secrets">hesap sırları</.localized_link> ortam değişkenleri olarak sağlanır; örneğin özel bir Maven deposunu okumak için kullanılabilir.

## Komut referansı {#reference}

```bash
tuist gradle <tasks and options> --remote [--detach] [--no-preview] [--path <directory>]
```

| Seçenek | Açıklama |
| --- | --- |
| `--remote` | Tuist runner'larında derleyin. Zorunludur. |
| `--detach` | İşi kuyruğa al ve takip etmeden geri dön. |
| `--no-preview` | APK'yı Önizleme olarak paylaşma. |
| `--path` | `tuist.toml` ve wrapper'ı içeren dizin. Varsayılan olarak geçerli dizindir. |
