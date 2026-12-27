---
{
  "title": "Swift",
  "titleTemplate": ":title · Paket Kayıt Defterleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist'in küresel önbellek ağı tarafından desteklenen Tuist Swift paket kayıt defteri ile Swift Package Manager çözümlemesini dakikalardan saniyelere hızlandırın."
}
---
# Swift Paket Kayıt Defteri {#swift-package-registry}

Bağımlılık sayısı arttıkça, bunları çözümleme süresi de uzar. Şunun gibi diğer paket yöneticileri: [CocoaPods](https://cocoapods.org/) veya [npm](https://www.npmjs.com/) merkeziyken, Swift Package Manager merkezi değildir. Bu nedenle SwiftPM, bağımlılıkları her depoyu derinlemesine klonlayarak çözümlemelidir; bu işlem zaman alıcı olabilir ve merkezi bir yaklaşıma kıyasla daha fazla bellek tüketir. Bu sorunu çözmek için Tuist, şunun bir uygulamasını sunar: [Package Registry](https://github.com/swiftlang/swift-package-manager/blob/main/Documentation/PackageRegistry/PackageRegistryUsage.md); böylece yalnızca gerçekten ihtiyaç duyduğunuz commit'leri _gerçekten ihtiyaç duyduğunuz_. Registry'deki paketler şuna dayanır: [Swift Package Index](https://swiftpackageindex.com/) -- orada bir paket bulabilirseniz, bu paket Tuist Registry'de de mevcuttur. Ayrıca paketler, çözümleme sırasında en düşük gecikmeyi sağlamak için edge depolama kullanılarak küresel çapta dağıtılır.

## Kullanım {#usage}

Registry'yi kurmanın iki yolu vardır:

### Seçenek 1: Oluşturma sırasında otomatik kurulum (önerilir) {#automatic-setup}

Projenizi oluşturmak için Tuist kullanıyorsanız, şunu ayarlayarak Registry'yi etkinleştirebilirsiniz: `registryEnabled` seçeneğini `Tuist.swift` yapılandırmanızda:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            registryEnabled: true
        )
    )
)
```

Bu seçenekle, `tuist generate` otomatik olarak çalışma alanınızda Registry yapılandırma dosyasını oluşturur. Bu da şunu çalıştırma ihtiyacını ortadan kaldırır: `tuist registry setup` ayrıca.

> [!TIP]
> `registryEnabled` ayrıca, Tuist'in XcodeProj tabanlı bütünleştirmesi yerine Xcode'un varsayılan Swift Package Manager bütünleştirmesi aracılığıyla bağımlılıkları bütünleştiren projeler için de Registry'yi yapılandırır. Xcode'u, Registry'den kaynak kontrol URL'si ile bildirilen paketleri çözümleyecek şekilde yapılandırmaz. Bunu yapmak için şunu çalıştırın: `tuist registry setup` her makinede bir kez çalıştırın, şu bölümde açıklandığı gibi: <.localized_link href="/guides/features/package-registries/swift/xcode-project#resolving-source-control-packages">Kaynak kontrol paketlerini çözümleme</.localized_link>.


### Seçenek 2: Manuel kurulum {#manual-setup}

Registry'yi manuel olarak kurmak için proje dizininizde aşağıdaki komutu çalıştırın:

```bash
tuist registry setup
```

Bu komut, projeniz için Registry'yi etkinleştiren bir Registry yapılandırma dosyası oluşturur. Ekibinizin de Registry'den yararlanabilmesi için bu dosyayı commit ettiğinizden emin olun.

### Kimlik doğrulama (isteğe bağlı) {#authentication}

Kimlik doğrulama **isteğe bağlıdır**. Kimlik doğrulama olmadan, Registry'yi şu hız sınırıyla kullanabilirsiniz: **dakikada 1.000 istek** IP adresi başına. Şu daha yüksek hız sınırına erişmek için: **dakikada 20.000 istek**, şunu çalıştırarak kimlik doğrulaması yapabilirsiniz:

```bash
tuist registry login
```

> [!NOTE]
> Kimlik doğrulama, bir <.localized_link href="/guides/server/accounts-and-projects">Tuist hesabı ve projesi gerektirir</.localized_link>.


### Bağımlılıkları çözme {#resolving-dependencies}

Bağımlılıkları kaynak kontrolü yerine Registry'den çözmek için proje kurulumunuza göre okumaya devam edin:
- <.localized_link href="/guides/features/package-registries/swift/xcode-project">Xcode projesi</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/generated-project">Xcode paket bütünleştirmesi ile oluşturulan proje</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/xcodeproj-integration">XcodeProj tabanlı paket bütünleştirmesi ile oluşturulan proje</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/swift-package">Swift paketi</.localized_link>

CI'da Registry'yi kurmak için şu kılavuzu izleyin: <.localized_link href="/guides/features/package-registries/swift/continuous-integration">Sürekli entegrasyon</.localized_link>.

### Paket Registry tanımlayıcıları {#package-registry-identifiers}

Paket Registry tanımlayıcılarını bir `Package.swift` veya `Project.swift` dosyasında kullandığınızda, paketin URL'sini Registry kuralına dönüştürmeniz gerekir. Registry tanımlayıcısı her zaman şu biçimdedir `{organization}.{repository}`. Örneğin, şu paket için Registry'yi kullanmak için `https://github.com/pointfreeco/swift-composable-architecture` paketinin paket Registry tanımlayıcısı şu olurdu `pointfreeco.swift-composable-architecture`.

> [!NOTE]
> Tanımlayıcı birden fazla nokta içeremez. Depo adı bir nokta içeriyorsa, alt çizgi ile değiştirilir.
> Örneğin, şu `https://github.com/groue/GRDB.swift` paketinin Registry tanımlayıcısı şu olurdu `groue.GRDB_swift`.

