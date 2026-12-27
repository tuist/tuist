---
{
  "title": "Sentezlenen dosyalar",
  "titleTemplate": ":title · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist projelerindeki sentezlenen dosyalar hakkında bilgi edinin."
}
---
# Sentezlenen dosyalar {#synthesized-files}

Tuist, Xcode projelerini yönetmeyi ve onlarla çalışmayı kolaylaştırmak için oluşturma sırasında dosyalar ve kod üretebilir. Bu sayfada bu işlevsellik hakkında bilgi edinecek ve projelerinizde nasıl kullanabileceğinizi öğreneceksiniz.

## Hedef kaynakları {#target-resources}

Xcode projeleri, hedeflere kaynak eklenmesini destekler. Ancak, özellikle kaynakların ve kodların sıklıkla yer değiştirdiği modüler projelerle çalışırken ekiplere bazı zorluklar çıkarırlar:

- **Tutarsız çalışma zamanı erişimi**: Kaynakların nihai üründe nerede bulunacağı ve bunlara nasıl erişeceğiniz hedef ürüne bağlıdır. Örneğin, hedefiniz bir uygulamayı temsil ediyorsa, kaynaklar uygulama paketine kopyalanır. Bu durum, paket yapısı hakkında varsayımlarda bulunan ve kaynaklara erişen kodlara yol açar; bu da kodun anlaşılmasını zorlaştırdığı ve kaynakların yer değiştirmesini güçleştirdiği için ideal değildir.
- **Kaynakları desteklemeyen ürünler**: Statik kütüphaneler gibi paket olmayan ve bu nedenle kaynakları desteklemeyen bazı ürünler vardır. Bu nedenle, projenize veya uygulamanıza biraz ek yük getirebilecek çerçeveler gibi farklı bir ürün türüne başvurmanız gerekir. Örneğin, statik çerçeveler nihai ürüne statik olarak bağlanır ve yalnızca kaynakları nihai ürüne kopyalamak için bir oluşturma aşaması gerekir. Veya dinamik çerçeveler; burada Xcode hem ikili dosyayı hem de kaynakları nihai ürüne kopyalar, ancak çerçevenin dinamik olarak yüklenmesi gerektiğinden uygulamanızın başlangıç süresini artırır.
- **Çalışma zamanı hatalarına yatkın**: Kaynaklar adlarına ve uzantılarına (dizelere) göre tanımlanır. Bu nedenle, bunlardan herhangi birinde yapılacak bir yazım hatası, kaynağa erişilmeye çalışıldığında bir çalışma zamanı hatasına yol açacaktır. Bu, derleme zamanında yakalanmadığı ve sürümde çökmelere neden olabileceği için ideal değildir.

Tuist, yukarıdaki sorunları **paketlere ve kaynaklara erişmek için birleşik bir arayüz sentezleyerek** uygulama ayrıntılarını soyutlayarak çözer.

> [!WARNING]
> **Önerilir**
>
> Tuist tarafından sentezlenen arayüz üzerinden kaynaklara erişmek zorunlu olmasa da, kodun anlaşılmasını ve kaynakların yer değiştirmesini kolaylaştırdığı için bunu öneririz.


## Kaynaklar {#resources}

Tuist, `Info.plist` veya yetkiler gibi dosyaların içeriğini Swift'te bildirmek için arayüzler sağlar.
Bu, hedefler ve projeler arasında tutarlılığı sağlamak
ve derleme zamanında sorunları yakalamak için derleyiciden yararlanmak açısından kullanışlıdır.
İçeriği modellemek ve hedefler ile projeler arasında paylaşmak için kendi soyutlamalarınızı da geliştirebilirsiniz.

Projeniz oluşturulduğunda,
Tuist bu dosyaların içeriğini sentezler ve bunları, onları tanımlayan projeyi içeren dizine göreli olarak `Derived` dizinine yazar.

> [!TIP]
> **Derived dizinini gitignore'a ekleyin**
>
> `Derived` dizinini projenizin `.gitignore` dosyasına eklemenizi öneririz.


## Paket erişimcileri {#bundle-accessors}

Tuist, hedef kaynaklarını içeren pakete erişmek için bir arayüz sentezler.

### Swift {#swift}

Hedef, paketi açığa çıkaran `Bundle` türünün bir genişletmesini içerecektir:

```swift
let bundle = Bundle.module
```

### Objective-C {#objectivec}

Objective-C'de, pakete erişmek için bir `{Target}Resources` arayüzü alırsınız:

```objc
NSBundle *bundle = [MyFeatureResources bundle];
```

> [!WARNING]
> **Dahili hedeflerle ilgili sınırlama**
>
> Şu anda Tuist, yalnızca Objective-C kaynakları içeren dahili hedefler için kaynak paketi erişimcileri oluşturmamaktadır. Bu, bilinen bir sınırlamadır ve şu adreste takip edilmektedir: [#6456 numaralı sorun](https://github.com/tuist/tuist/issues/6456).


> [!TIP]
> **Paketler aracılığıyla kütüphanelerde kaynakları destekleme**
>
> Bir hedef ürünü, örneğin bir kütüphane, kaynakları desteklemiyorsa Tuist, kaynakların nihai üründe yer almasını ve arayüzün doğru pakete işaret etmesini sağlamak için kaynakları `bundle` ürün türündeki bir hedefe dahil eder. Bu sentezlenen paketler otomatik olarak `tuist:synthesized` ile etiketlenir ve üst hedeflerinden tüm etiketleri devralarak bunları <.localized_link href="/guides/features/projects/metadata-tags#system-tags">önbellek profillerinde</.localized_link> hedeflemenize olanak tanır..


## Kaynak erişimcileri {#resource-accessors}

Kaynaklar, dizeler kullanılarak adlarına ve uzantılarına göre tanımlanır. Bu, derleme zamanında yakalanmadığı ve sürümde çökmelere yol açabileceği için ideal değildir. Bunu önlemek için Tuist,  [SwiftGen](https://github.com/SwiftGen/SwiftGen) aracını proje oluşturma sürecine entegre ederek kaynaklara erişmek için bir arayüz sentezler. Bu sayede, derleyiciden yararlanarak sorunları yakalayabilir ve kaynaklara güvenle erişebilirsiniz.

Tuist,  [şablonları](https://github.com/tuist/tuist/tree/main/cli/Sources/TuistGenerator/Templates) varsayılan olarak aşağıdaki kaynak türleri için erişimcileri sentezlemek üzere kullanır:

| Kaynak türü | Sentezlenen dosya |
| --- | ---- |
| Görseller ve renkler | `Assets+{Target}.swift` |
| Dizeler | `Strings+{Target}.swift` |
| Plist'ler | `{NameOfPlist}.swift` |
| Yazı tipleri | `Fonts+{Target}.swift` |
| Dosyalar | `Files+{Target}.swift` |

> Not: Proje seçeneklerine `disableSynthesizedResourceAccessors` seçeneğini ileterek kaynak erişimcilerinin sentezlenmesini proje bazında devre dışı bırakabilirsiniz.

### Özel şablonlar {#custom-templates}

Diğer kaynak türleri için erişimcileri sentezlemek üzere kendi şablonlarınızı sağlamak istiyorsanız,
bunun  [SwiftGen](https://github.com/SwiftGen/SwiftGen),
tarafından desteklenmesi gerekir; şablonları `Tuist/ResourceSynthesizers/{name}.stencil` konumunda oluşturabilirsiniz,
burada name, kaynağın camel-case biçimidir.

| Kaynak | Şablon adı |
| --- | --- |
| strings | `Strings.stencil` |
| assets | `Assets.stencil` |
| plists | `Plists.stencil` |
| fonts | `Fonts.stencil` |
| coreData | `CoreData.stencil` |
| interfaceBuilder | `InterfaceBuilder.stencil` |
| json | `JSON.stencil` |
| yaml | `YAML.stencil` |
| files | `Files.stencil` |

Erişimcileri sentezlenecek kaynak türlerinin listesini yapılandırmak istiyorsanız,
kullanmak istediğiniz kaynak sentezleyicilerinin listesini ileterek `Project.resourceSynthesizers` özelliğini kullanabilirsiniz:

```swift
let project = Project(name: "App", resourceSynthesizers: [.strings(), .fonts()])
```

> [!NOTE]
> **Referans**
>
> Kaynaklara erişim sentezlemek için özel şablonların nasıl kullanılacağına dair bir örnek görmek için  [bu örneği](https://github.com/tuist/tuist/tree/main/examples/xcode/generated_ios_app_with_templates) inceleyebilirsiniz.

