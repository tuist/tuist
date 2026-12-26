---
{
  "title": "En iyi uygulamalar",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "Tuist ile oluşturulan projelerle çalışırken en iyi uygulamaları öğrenin."
}
---
# En iyi uygulamalar {#best-practices}

Farklı ekiplerle ve projelerle yıllar içinde çalışarak, Tuist ve Xcode projeleriyle çalışırken takip etmenizi önerdiğimiz bir dizi en iyi uygulama belirledik. Bu uygulamalar zorunlu değildir, ancak projelerinizi daha kolay bakım yapılabilir ve ölçeklenebilir bir şekilde yapılandırmanıza yardımcı olabilir.

## Xcode {#xcode}

### Önerilmeyen kalıplar {#discouraged-patterns}

#### Uzak ortamları modellemek için yapılandırmalar {#configurations-to-model-remote-environments}

Birçok kuruluş, farklı uzak ortamları modellemek için derleme yapılandırmalarını kullanır (ör. `Debug-Production` veya `Release-Canary`), ancak bu yaklaşımın bazı dezavantajları vardır:

- **Tutarsızlıklar:** Grafik boyunca yapılandırma tutarsızlıkları varsa, derleme sistemi bazı hedefler için yanlış yapılandırmayı kullanabilir.
- **Karmaşıklık:** Projeler, üzerinde düşünmesi ve sürdürmesi zor olan uzun bir yerel yapılandırma ve uzak ortam listesine sahip olabilir.

Derleme yapılandırmaları farklı derleme ayarlarını somutlaştırmak için tasarlanmıştır ve projelerin nadiren `Debug` ve `Release` yapılandırmalarından fazlasına ihtiyacı olur. Farklı ortamları modelleme ihtiyacı farklı şekillerde karşılanabilir:

- **Debug derlemelerinde:** Geliştirme sırasında erişilebilir olması gereken tüm yapılandırmaları uygulamaya dahil edebilir (ör. uç noktalar) ve bunları çalışma zamanında değiştirebilirsiniz. Değiştirme işlemi, şema başlatma ortam değişkenleri kullanılarak veya uygulama içindeki bir kullanıcı arayüzü ile gerçekleştirilebilir.
- **Release derlemelerinde:** Release durumunda, yalnızca release derlemesinin bağlı olduğu yapılandırmayı dahil edebilir ve derleyici yönergelerini kullanarak yapılandırmaları değiştirmeye yönelik çalışma zamanı mantığını dahil etmeyebilirsiniz.

> [!NOTE]
> **Standart dışı yapılandırmalar**
>
> Tuist standart dışı yapılandırmaları desteklese ve bunları standart Xcode projelerine kıyasla daha kolay yönetilebilir hale getirse de, yapılandırmalar bağımlılık grafiği boyunca tutarlı değilse uyarılar alırsınız. Bu, derleme güvenilirliğini sağlamaya yardımcı olur ve yapılandırmayla ilgili sorunları önler.


## Oluşturulan projeler

### Derlenebilir klasörler

Tuist 4.62.0 sürümüyle  **derlenebilir klasörler**  (Xcode'ın senkronize grupları) özelliğine destek eklenmiştir. Bu özellik, Xcode 16'da birleştirme çakışmalarını azaltmak için tanıtılmıştır.

Tuist'in joker karakter kalıpları (ör. `Sources/**/*.swift`) oluşturulan projelerde birleştirme çakışmalarını ortadan kaldırsa da, derlenebilir klasörler ek avantajlar sunar:

- **Otomatik senkronizasyon**: Proje yapınız dosya sistemiyle senkronize kalır - dosya eklerken veya kaldırırken yeniden oluşturmaya gerek yoktur
- **Yapay zeka dostu iş akışları**: Kodlama asistanları ve ajanlar, proje yeniden oluşturulmasını tetiklemeden kod tabanınızı değiştirebilir
- **Daha basit yapılandırma**: Açık dosya listelerini yönetmek yerine klasör yollarını tanımlayın

Daha akıcı bir geliştirme deneyimi için geleneksel `Target.sources` ve `Target.resources` öznitelikleri yerine derlenebilir klasörleri benimsemenizi öneririz.

::: code-group

```swift [With buildable folders]
let target: Target = .target(
  name: "App",
  destinations: .iOS,
  product: .app,
  bundleId: "dev.tuist.App",
  buildableFolders: ["App/Sources", "App/Resources"]
)
```

```swift [Without buildable folders]
let target: Target = .target(
  name: "App",
  destinations: .iOS,
  product: .app,
  bundleId: "dev.tuist.App",
  sources: ["App/Sources/**"],
  resources: ["App/Resources/**"]
)
```
<!-- -->
:::

### Bağımlılıklar

#### CI ortamında çözümlenen sürümleri zorlama

CI ortamında Swift Package Manager bağımlılıklarını yüklerken, deterministik derlemeler sağlamak için `--force-resolved-versions` bayrağını kullanmanızı öneririz:

```bash
tuist install --force-resolved-versions
```

Bu bayrak, bağımlılıkların `Package.resolved` dosyasında sabitlenmiş tam sürümler kullanılarak çözümlenmesini sağlayarak, bağımlılık çözümlemesindeki determinizm eksikliğinden kaynaklanan sorunları ortadan kaldırır. Bu, yeniden üretilebilir derlemelerin kritik olduğu CI ortamlarında özellikle önemlidir.

#### GitHub Actions'da önbelleğe alınmış bağımlılık kurulumu {#dependency-cache-volumes}

Oluşturulan projeler için [tuist/install](https://github.com/tuist/install) `Package.resolved` dosyasında sabitlenmiş bağımlılıkları yüklemek ve bunları çalıştırmalar arasında önbelleğe almak. Tuist Runner'larında otomatik olarak <.localized_link href="/guides/features/runners/cache-volumes">önbellek birimleri</.localized_link>, diğer runner'larda ise GitHub önbelleğini kullanır.

```yaml
name: Generate project
on:
  push:
    branches: [main]
  pull_request:

permissions:
  contents: read

jobs:
  generate:
    runs-on: tuist-macos
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v4
      - uses: tuist/install@v1
      - run: tuist generate --no-open
```

Alt dizindeki bir proje için, checkout dizinine göreli yolunu belirtin:

```yaml
- uses: tuist/install@v1
  with:
    path: apps/ios
```

Bakınız [aksiyon referansına](https://github.com/tuist/install#usage) ek seçenekler için.

### Ajan destekli kodlama ve worktree'ler {#agentic-coding-and-worktrees}

Kodlama ajanları ve insan katılımcılar giderek daha fazla paralel çalışıyor: bir geliştirici, inceliyor olduğu özellik için bir worktree'yi açık tutarken, bir veya daha fazla ajan kardeş worktree'lerde kendi dalları üzerinde iterasyon yapıyor. Birkaç proje seçimi bu süreci çok daha sorunsuz hale getirir.

#### Ajan destekli düzenlemeler için derlenebilir klasörler kullanın {#worktrees-buildable-folders}

Bir ajan dosya eklediğinde veya sildiğinde, `Project.swift` içindeki dosya listesine bağlı olan her şey, proje tekrar derlenmeden önce `tuist generate` komutunun çalıştırılmasını gerektirir. [Derlenebilir klasörler](#buildable-folders) bu sorumluluğu Xcode'ın senkronize edilmiş gruplarına aktarır, böylece dosya ağacı düzenlemeleri artık yeniden oluşturma tetiklemez.

Bunu, ajanlara bir Tuist projesinin günlük iş akışını öğreten `generated-projects` <.localized_link href="/guides/features/agentic-coding/skills">yetenek</.localized_link> ile birleştirin.

#### Önbelleği worktree başına yalıtmayın {#worktrees-shared-cache}

Tuist, <.localized_link href="/cli/directories">XDG Temel Dizin Spesifikasyonu</.localized_link>'nu takip eder, bu nedenle varsayılan olarak aynı makinedeki her worktree `~/.cache/tuist` ve `~/.local/state/tuist` dizinlerini paylaşır. İstediğiniz de tam olarak budur: bir worktree'de derlenen yardımcı araçlar, başka bir worktree'de indirilen eklentiler ve üçüncü bir worktree tarafından çekilen modül önbelleği ikili dosyalarının tümü yeniden kullanılabilir.

Worktree'ler arasındaki eşzamanlı `tuist` çağrılarını paralel olarak çalıştırmak güvenlidir. Özellikle yalıtıma ihtiyacınız olmadıkça `TUIST_XDG_CACHE_HOME` değişkenini worktree'ye özel bir yola yönlendirmekten kaçının; bunu yapmak her worktree'yi yardımcılar, eklentiler ve ikili dosyalar için yeniden önbellek doldurmaya zorlar.

#### SwiftPM scratch dizinini worktree başına ayırın {#worktrees-swiftpm-scratch}

Swift Package Manager kendi yol kontrollerine sahiptir. `--scratch-path` değiştirilebilir çalışma durumudur ve varsayılan olarak `.build` iken, `--cache-path` paylaşılan önbellek dizinidir. Birden fazla worktree etkinken bu iki yol aynı şekilde değerlendirilmemelidir.

Tuist'in varsayılan `tuist install` davranışı zaten SwiftPM scratch dizinini paket dizini altında tutar, böylece her worktree kendi `.build` dizinine sahip olur. Bu yalıtımı koruyun. Tek bir paylaşılan SwiftPM scratch dizini, ilgisiz dallardan gelen checkouts, derleme ara dosyaları, eklentiler, makrolar ve kilit dosyalarını birbirine karıştırabilir.

SwiftPM argümanlarını `tuist install -- ...` veya `Tuist.swift` içindeki `installOptions` üzerinden geçiriyorsanız, daha hızlı bağımlılık çekme işlemleri için `--cache-path` parametresini paylaşın, ancak `--scratch-path` parametresini ayarlanmamış bırakın veya worktree'ye özel bir dizine yönlendirin:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        installOptions: .options(
            passthroughSwiftPackageManagerArguments: [
                "--cache-path",
                "/Users/Shared/swiftpm/cache/xcode-16-macos",
            ]
        )
    )
)
```

Önbellek yolunun Xcode, Swift araç zinciri veya platforma göre değişmesi gerekiyorsa bir sarmalayıcı veya CI ortam değişkeni kullanın. Paylaşılan bir `--scratch-path` değerini depoya commit etmekten kaçının.

Bağımlılık durumu yalnızca bir worktree'de bozuk görünüyorsa, o worktree'nin `.build` dizinini silin ve `tuist install` komutunu tekrar çalıştırın. Paylaşılan SwiftPM önbelleğinin kendisi worktree'ler arasında şüpheli görünüyorsa, bağımlılıkları yeniden yüklemeden önce `swift package purge-cache` komutunu kullanın.

#### Modül önbelleğine güvenin {#worktrees-module-cache}

<.localized_link href="/guides/features/cache/module-cache">Modül önbelleği</.localized_link>, paralel worktree'leri yönetilebilir kılan şeydir. Tuist her hedef için deterministik bir <.localized_link href="/guides/features/projects/hashing">hash</.localized_link> hesapladığından, geçmişlerinin çoğunu paylaşan dallara işaret eden iki worktree aynı ikili dosyaları yakalar. CI'dan `main` dalına yapılan her commit'te `tuist cache` komutunu çalıştırın; yerel olarak, her worktree'de `tuist generate` komutu önbellekten çekebileceği her şeyi çeker ve yalnızca dalınızın gerçekten değiştirdiği kısımları derler.

Bir worktree, önbellek isabeti beklediğinizde kaynak derlemelerine geri dönerse, <.localized_link href="/guides/features/projects/hashing#debugging">hash oluşturma hata ayıklama adımlarını</.localized_link>izleyin; belirleyici olmayan hash'ler (genellikle projedeki mutlak yollardan kaynaklanır) en yaygın nedendir ve iki worktree karşılaştırıldığında açıkça ortaya çıkar.

#### Registry ile Swift Package çözümlemesini hızlandırın {#worktrees-registry}

Her worktree Swift paketlerini bağımsız olarak çözümler. Büyük bir bağımlılık grafiğine sahip bir projede bu hızla toplanır.  <.localized_link href="/guides/features/package-registries/swift">Tuist Registry</.localized_link> geçişini yapmak git geçmişlerinin yeniden klonlanmasını önler ve çözümleme süresini dakikalardan saniyelere düşürür.

#### Ajanlara proje içgörülerine erişim sağlayın {#worktrees-mcp}

Derlemeler ve testler birçok çalışma ağacında çalışırken bir ajanın yapabileceği en faydalı şey, şunları değerlendirmektir *hangi* çalışmaların gerilediğini, hangi testlerin kararsız olduğunu veya paket boyutunun nasıl değiştiğini. Tuist bu verileri <.localized_link href="/guides/features/agentic-coding/mcp">MCP sunucusu</.localized_link> ve <.localized_link href="/guides/features/agentic-coding/skills">Skills</.localized_link> paketi. Her iş akışı için birini seçin ve ona sadık kalın; aynı görev için ikisini birden kullanmak genellikle tutarsız ajan davranışlarına yol açar.

## İlgili {#related}

Okuyun [Monzo'nun Tuist ile büyüyen modüler bir projeyi nasıl tutarlı tuttuğunu](https://tuist.dev/customers/monzo) bir ekibin oluşturulan projeleri büyük ölçekte uygulama deneyimi için.
