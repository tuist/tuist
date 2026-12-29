---
{
  "title": "Dinamik yapılandırma",
  "titleTemplate": ":title · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Projenizi dinamik olarak yapılandırmak için ortam değişkenlerini nasıl kullanacağınızı öğrenin."
}
---
# Dinamik yapılandırma {#dynamic-configuration}

Oluşturma sırasında projenizi dinamik olarak yapılandırmanız gerekebilecek bazı senaryolar vardır. Örneğin, projenin oluşturulduğu ortama bağlı olarak uygulamanın adını, paket tanımlayıcısını veya dağıtım hedefini değiştirmek isteyebilirsiniz. Tuist bunu, manifest dosyalarından erişilebilen ortam değişkenleri aracılığıyla destekler.

## Ortam değişkenleri ile yapılandırma {#configuration-through-environment-variables}

Tuist, manifest dosyalarından erişilebilen ortam değişkenleri aracılığıyla yapılandırma aktarılmasına olanak tanır. Örneğin:

```bash
TUIST_APP_NAME=MyApp tuist generate
```

Birden fazla ortam değişkeni aktarmak istiyorsanız bunları sadece bir boşlukla ayırın. Örneğin:

```bash
TUIST_APP_NAME=MyApp TUIST_APP_LOCALE=pl tuist generate
```

## Ortam değişkenlerini manifestlerden okuma {#reading-the-environment-variables-from-manifests}

Değişkenlere [`Environment`](https://projectdescription.tuist.dev/documentation/projectdescription/environment) type. Ortamda tanımlanan veya komutlar çalıştırılırken Tuist'e aktarılan ve `TUIST_XXX` kuralına uyan tüm değişkenlere `Environment` tipi kullanılarak erişilebilir. Erişimciler, `TUIST_` öneki olmadan camel-case formatındaki değişken adını kullanır; bu nedenle `TUIST_APP_NAME`, `Environment.appName` olarak ve `TUIST_ENABLE_ANALYTICS`, `Environment.enableAnalytics` olarak okunur. Manifestin CI'da değerlendirilip değerlendirilmediğini kontrol etmek için `Environment.isCI` Boole değerini kullanın. Aşağıdaki örnek `TUIST_APP_NAME` değerini okur:

```swift
func appName() -> String {
    if case let .string(environmentAppName) = Environment.appName {
        return environmentAppName
    } else {
        return "MyApp"
    }
}
```

Değişkenlere erişim, aşağıdaki değerlerden herhangi birini alabilen `Environment.Value?` tipinde bir örnek döndürür:

| Durum | Açıklama |
| --- | --- |
| `.string(String)` | Değişken bir dizeyi temsil ettiğinde kullanılır. |

Ayrıca, aşağıda tanımlanan yardımcı yöntemlerden birini kullanarak dize veya Boole `Environment` değişkenini de alabilirsiniz; bu yöntemler, kullanıcının her seferinde tutarlı sonuçlar almasını sağlamak için bir varsayılan değerin aktarılmasını gerektirir. Bu, yukarıda tanımlanan appName() fonksiyonunu tanımlama ihtiyacını ortadan kaldırır.

::: code-group

```swift [String]
Environment.appName.getString(default: "MyApp")
```

```swift [Boolean]
Environment.enableAnalytics.getBoolean(default: false)
```
<!-- -->
:::

## Manifestlere ek ortam değişkenleri iletme {#forwarding-additional-environment-variables-to-manifests}

Varsayılan olarak, yalnızca `TUIST_` ile başlayan değişkenlerin yanı sıra `CI` ve `DEVELOPER_DIR`, `Project.swift` dosyasını değerlendiren alt sürece iletilir, `Workspace.swift`, `Package.swift` ve proje açıklaması yardımcıları. Bu, oluşturmayı deterministik tutar ve ilgisiz shell veya CI değişkenlerinin manifest önbelleğini geçersiz kılmasını engeller.

Bir manifest, kontrolünüz altında olmayan değişkenleri okuması gerektiğinde (örneğin, halihazırda `OPENSWIFTUI_LIBRARY_TYPE` değerini okuyan üçüncü taraf bir `Package.swift`), bunları oluşturma seçeneklerindeki `manifestEnvironment` aracılığıyla `Tuist.swift` içinde bildirin. Her giriş ya tam bir ad ya da önek eşleştirmesi için `*` ile biten bir addır:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            manifestEnvironment: [
                "OPENSWIFTUI_*",
                "MY_VAR",
            ]
        )
    )
)
```

Listelenen değişkenler manifest önbellek karmasına katılır, bu nedenle değerlerindeki değişiklikler beklendiği gibi önbelleği geçersiz kılar. Listelenmeyen değişkenler manifest değerlendirmesinden gizli kalır.
