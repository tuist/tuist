---
{
  "title": "Eklentiler",
  "titleTemplate": ":title · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist'in işlevselliğini genişletmek için eklentilerin nasıl oluşturulacağını ve kullanılacağını öğrenin."
}
---
# Eklentiler {#plugins}

Eklentiler, Tuist yapılarını birden fazla proje arasında paylaşmak ve yeniden kullanmak için bir araçtır. Aşağıdaki yapılar desteklenmektedir:

- Birden fazla projede <.localized_link href="/guides/features/projects/code-sharing">proje tanımı yardımcıları</.localized_link>.
- Birden fazla projede <.localized_link href="/guides/features/projects/templates">şablonlar</.localized_link>.
- Birden fazla projede görevler.
- Birden fazla projede <.localized_link href="/guides/features/projects/synthesized-files">kaynak erişimcisi</.localized_link> şablonu

Eklentilerin Tuist'in işlevselliğini genişletmenin basit bir yolu olarak tasarlandığını unutmayın. Bu nedenle, **dikkate alınması gereken bazı sınırlamalar vardır**:

- Bir eklenti başka bir eklentiye bağımlı olamaz.
- Bir eklenti üçüncü taraf Swift paketlerine bağımlı olamaz
- Bir eklenti, eklentiyi kullanan projeden proje tanımı yardımcıları kullanamaz.

Daha fazla esnekliğe ihtiyacınız varsa, araç için bir özellik önermeyi veya Tuist'in oluşturma çerçevesi üzerine kendi çözümünüzü oluşturmayı düşünün, [`TuistGenerator`](https://github.com/tuist/tuist/tree/main/cli/Sources/TuistGenerator).

## Eklenti türleri {#plugin-types}

### Proje tanımı yardımcı eklentisi {#project-description-helper-plugin}

Proje tanımı yardımcı eklentisi, eklentinin adını bildiren bir `Plugin.swift` manifest dosyası ve yardımcı Swift dosyalarını içeren bir `ProjectDescriptionHelpers` dizinini içeren bir dizin ile temsil edilir.

::: code-group
```bash [Plugin.swift]
import ProjectDescription

let plugin = Plugin(name: "MyPlugin")
```
```bash [Directory structure]
.
├── ...
├── Plugin.swift
├── ProjectDescriptionHelpers
└── ...
```
<!-- -->
:::

### Kaynak erişimcisi şablonları eklentisi {#resource-accessor-templates-plugin}

Sentezlenmiş <.localized_link href="/guides/features/projects/synthesized-files#resource-accessors">kaynak erişimcilerini</.localized_link> paylaşmanız gerekiyorsa
bu tür bir eklentiyi kullanabilirsiniz. Eklenti, eklentinin adını bildiren bir `Plugin.swift` manifest dosyası ve kaynak erişimci şablon dosyalarını içeren bir `ResourceSynthesizers` dizinini içeren bir dizin ile temsil edilir.


::: code-group
```bash [Plugin.swift]
import ProjectDescription

let plugin = Plugin(name: "MyPlugin")
```
```bash [Directory structure]
.
├── ...
├── Plugin.swift
├── ResourceSynthesizers
├───── Strings.stencil
├───── Plists.stencil
├───── CustomTemplate.stencil
└── ...
```
<!-- -->
:::

Şablonun adı, kaynak türünün [camel case](https://en.wikipedia.org/wiki/Camel_case) sürümüdür:

| Kaynak türü | Şablon dosya adı |
| ------------- | ------------------ |
| Strings | Strings.stencil |
| Assets | Assets.stencil |
| Property Lists | Plists.stencil |
| Fonts | Fonts.stencil |
| Core Data | CoreData.stencil |
| Interface Builder | InterfaceBuilder.stencil |
| JSON | JSON.stencil |
| YAML | YAML.stencil |

Projedeki kaynak sentezleyicileri tanımlarken, şablonları eklentiden kullanmak için eklenti adını belirtebilirsiniz:

```swift
let project = Project(resourceSynthesizers: [.strings(plugin: "MyPlugin")])
```

### Görev eklentisi <Badge type="warning" text="deprecated" /> {#task-plugin-badge-typewarning-textdeprecated-}

> [!WARNING]
> **Kullanımdan kaldırıldı**
>
> Görev eklentileri kullanımdan kaldırıldı. Projeniz için bir otomasyon çözümü arıyorsanız [bu blog yazısına](https://tuist.dev/blog/2025/04/15/automation-in-swift-projects) göz atabilirsiniz.


Görevler, `tuist-<task-name>` adlandırma kuralına uydukları takdirde `tuist` komutu aracılığıyla çağrılabilen ve `$PATH` içinde tanımlı yürütülebilir dosyalardır. Önceki sürümlerde Tuist, `tuist plugin` altında `build`, `run`, Swift Packages'ta `test` ve `archive` görevleri yürütülebilir dosyalar tarafından temsil ediliyordu, ancak bu özelliği kullanımdan kaldırdık çünkü aracın bakım yükünü ve karmaşıklığını artırıyor.

Görevleri eklenti olarak dağıtıyorsanız, bunun yerine bunları bağımsız yürütülebilir dosyalar olarak derleyin:

- Her Tuist sürümüyle dağıtılan `ProjectAutomation.xcframework`'ı kullanarak, mantığınızdan proje grafiğine `let graph = try Tuist.graph()` ile erişmeye devam edebilirsiniz. Bu, `tuist`'i bir alt süreç olarak çalıştırır ve proje grafiğinin bellek içi temsilini döndürür.
- Görevleri dağıtmak için GitHub sürümlerinde `arm64` ve `x86_64`'i destekleyen evrensel bir ikili dosya yayınlamanızı ve [Mise'i](https://mise.jdx.dev) kurulum aracı olarak kullanmanızı öneririz. Mise'e aracınızı nasıl kuracağını belirtmek için bir eklenti deposuna ihtiyacınız olacak. Referans olarak [Tuist'nin](https://github.com/asdf-community/asdf-tuist) deposunu kullanabilirsiniz.
- Aracınızı `tuist-{xxx}` olarak adlandırırsanız ve kullanıcılar `mise install` komutunu çalıştırarak kurabilirse, aracı doğrudan çağırarak veya `tuist xxx` üzerinden çalıştırabilirler..

> [!NOTE]
> **ProjectAutomation'ın geleceği**
>
> `ProjectAutomation` ve `XcodeGraph` modellerini, proje grafiğinin tamamını kullanıcıya sunan tek bir geriye dönük uyumlu çerçevede birleştirmeyi planlıyoruz. Ayrıca, oluşturma mantığını kendi CLI'ınızdan da kullanabileceğiniz yeni bir katman olan `XcodeGraph`'a çıkaracağız. Bunu kendi Tuist'inizi oluşturmak gibi düşünün.


## Eklentileri kullanma {#using-plugins}

Bir eklentiyi kullanmak için, projenizin [`Tuist.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) bildirim dosyasına eklemeniz gerekir:

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .local(path: "/Plugins/MyPlugin")
    ])
)
```

Bir eklentiyi farklı depolarda bulunan projeler arasında yeniden kullanmak istiyorsanız, eklentinizi bir Git deposuna gönderebilir ve `Tuist.swift` dosyasında referans verebilirsiniz:

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .git(url: "https://url/to/plugin.git", tag: "1.0.0"),
        .git(url: "https://url/to/plugin.git", sha: "e34c5ba")
    ])
)
```

Eklentileri ekledikten sonra, `tuist install` eklentileri genel bir önbellek dizinine getirecektir.

> [!NOTE]
> **Sürüm çözümlemesi yok**
>
> Fark etmiş olabileceğiniz gibi, eklentiler için sürüm çözümlemesi sağlamıyoruz. Tekrarlanabilirliği sağlamak için Git etiketleri veya SHA'lar kullanmanızı öneririz.


> [!TIP]
> **Proje tanımı yardımcıları eklentileri**
>
> Bir proje tanımı yardımcıları eklentisi kullanırken, yardımcıları içeren modülün adı eklentinin adıdır
> ```swift
> import ProjectDescription
> import MyTuistPlugin
> let project = Project.app(name: "MyCoolApp", platform: .iOS)
> ```

