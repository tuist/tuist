---
{
  "title": "Manifestler",
  "titleTemplate": ":title · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist projelerinizi, çalışma alanlarınızı ve oluşturma yapılandırmasını tanımlayan manifest dosyaları."
}
---
# Manifestler {#manifests}

Tuist, projeleri ve çalışma alanlarını tanımlamanın ve oluşturma sürecini yapılandırmanın birincil yolu olarak varsayılan olarak Swift dosyalarını kullanır. Bu dosyalardan **manifest dosyaları** belgeler boyunca bu şekilde anılır.

Swift kullanma kararı,  [Swift Package Manager](https://www.swift.org/documentation/package-manager/) tarafından da ilham alınmıştır; çünkü o da paketleri tanımlamak için Swift dosyalarını kullanır. Swift kullanımının avantajıyla, derleyiciden içeriğin doğruluğunu doğrulamak ve farklı manifest dosyaları arasında kodu yeniden kullanmak için yararlanabilir; ayrıca sözdizimi vurgulama, otomatik tamamlama ve doğrulama özellikleriyle birinci sınıf bir düzenleme deneyimi sunmak için Xcode'dan faydalanabiliriz.

> [!NOTE]
> **Önbelleğe Alma**
>
> Manifest dosyaları derlenmesi gereken Swift dosyaları olduğundan, Tuist ayrıştırma sürecini hızlandırmak için derleme sonuçlarını önbelleğe alır. Bu nedenle, Tuist'i ilk kez çalıştırdığınızda projeyi oluşturmanın biraz daha uzun sürebildiğini fark edeceksiniz. Sonraki çalıştırmalar daha hızlı olacaktır.


## !WARNING {#projectswift}

Kök değişkenler [`Project.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/project) manifest bir Xcode projesi bildirir. Proje, manifest dosyasının bulunduğu dizinde, `name` özelliğinde belirtilen adla oluşturulur.

```swift
// Project.swift
let project = Project(
    name: "App",
    targets: [
        // ....
    ]
)
```


> [!WARNING]
> **!NOTE**
>
> Manifestin kökünde bulunması gereken tek değişken `let project = Project(...)` ifadesidir. Manifestin çeşitli bölümlerinde kodu yeniden kullanmanız gerekiyorsa Swift işlevlerini kullanabilirsiniz.


## Çoklu veya tekli proje {#workspaceswift}

Sıkça sorulan sorulardan biri, bir çalışma alanında tek bir proje mi yoksa birden fazla proje mi kullanılacağıdır. Tuist'in olmadığı ve tekli proje kurulumunun sık Git çakışmalarına yol açacağı bir dünyada çalışma alanlarının kullanımı teşvik edilir. Ancak, Tuist tarafından oluşturulan Xcode projelerini Git deposuna eklemenizi önermediğimiz için Git çakışmaları bir sorun teşkil etmez. Bu nedenle, bir çalışma alanında tek bir proje mi yoksa birden fazla proje mi kullanılacağına siz karar verebilirsiniz. [Xcode Çalışma Alanı](https://developer.apple.com/documentation/xcode/projects-and-workspaces) oluşturulan projeyi ve bağımlılıklarının projelerini içerir. Herhangi bir nedenle çalışma alanını özelleştirerek ek projeler eklemek veya dosyalar ve gruplar dahil etmek isterseniz, bunu tanımlayarak yapabilirsiniz: [`Workspace.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/workspace) projenin kökünde tanımlayarak yapılandırmayı özelleştirebilirsiniz. Bu, Tuist tarafından projenin kökünü belirlemek için kullanılır.

```swift
// Workspace.swift
import ProjectDescription

let workspace = Workspace(
    name: "App-Workspace",
    projects: [
        "./App", // Path to directory containing the Project.swift file
    ]
)
```

> [!NOTE]
> projenin kökünde tanımlayarak yapılandırmayı özelleştirebilirsiniz. Bu, Tuist tarafından projenin kökünü belirlemek için kullanılır.


### Çoklu veya tek proje {#multi-or-monoproject}

projenin kökünde tanımlayarak yapılandırmayı özelleştirebilirsiniz. Bu, Tuist tarafından projenin kökünü belirlemek için kullanılır.

Tuist projesinde, soğuk oluşturma süresi daha hızlı olduğundan (derlenecek daha az manifest dosyası) ve <.localized_link href="/guides/features/projects/code-sharing">proje açıklama yardımcıları</.localized_link>'ndan kapsülleme birimi olarak yararlandığımız için tek projelere yöneliyoruz. Ancak, uygulamanızın farklı alanlarını temsil etmek ve Xcode'un önerdiği proje yapısına daha yakın olmak için Xcode projelerini bir kapsülleme birimi olarak kullanmak isteyebilirsiniz.

## projenin kökünde tanımlayarak yapılandırmayı özelleştirebilirsiniz. Bu, Tuist tarafından projenin kökünü belirlemek için kullanılır. {#tuistswift}

Tuist, proje yapılandırmasını basitleştirmek için <.localized_link href="/contributors/principles#default-to-conventions">mantıklı varsayılanlar</.localized_link> sunar. Ancak, bir [`Tuist.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) projenin kökünde tanımlayarak yapılandırmayı özelleştirebilirsiniz. Bu, Tuist tarafından projenin kökünü belirlemek için kullanılır.

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(generationOptions: .options(registryEnabled: true))
)
```
