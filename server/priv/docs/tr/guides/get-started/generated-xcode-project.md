---
{
  "title": "Oluşturulan Xcode projesi",
  "titleTemplate": ":title · Başlangıç · Kılavuzlar · Tuist",
  "description": "Modüler bir Xcode projesini bildirimsel Swift'e sıkıştırın ve grafik üzerine modül önbelleğe alma, seçici test, bir paket kayıt defteri ile derleme ve test içgörülerinin kilidini açın."
}
---
# Oluşturulan Xcode projesi {#generated-xcode-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/generated-xcode-project
```

:::

Tuist'in Xcode projenizi Swift manifestlerinden tanımlamasını ve oluşturmasını istediğinizde bu yolu izleyin. Oluşturulan bir proje, modüler bir Xcode projesinin karmaşıklığını, grafiğin kısa ve bildirimsel bir açıklamasına sıkıştırır. Aynı zamanda modül önbelleği ve seçici test için kesin bir gerekliliktir.

Aşağıdaki her bölüm, bugün neyin eksik olduğunu açıklayarak başlar ve ardından bu açığı kapatan özelliği adım adım anlatır.

## Ön koşullar

- Xcode kurulu macOS.
- <.localized_link href="/guides/install-tuist">Tuist komut satırı arayüzü</.localized_link>.

## Projeyi oluşturma

Ajanda destekli bir kurulum için `build_system: "xcode"` ile <.localized_link href="/guides/get-started#account-and-project">MCP hesap ve proje oluşturma</.localized_link> adımlarını izleyin; `generated-xcode` bir CLI iskele seçimidir, bir MCP derleme sistemi değeri değildir. Mac üzerinde, yerel projeyi boş bir dizinde ayrı olarak iskeleleyin:

```bash
tuist init --build-system generated-xcode --name MyApp --platform ios --no-server
```

Döndürülen `account/project` değerini, `project: .tuist()` ve diğer seçenekleri koruyarak oluşturulan `Tuist.swift` dosyasında `fullHandle` olarak ayarlayın. Farklı bir Tuist sunucusu için oraya `url` ayarlayın. Yerel derleme kimlik doğrulaması için yetkilendirilmiş bir `TUIST_TOKEN` veya desteklenen iş yükü kimliği sağlayın; MCP kimlik doğrulaması CLI'da oturum açmaz. `tuist generate --no-open` ve deposunun derleme/test komutlarıyla devam edin. macOS ve Tuist CLI hala gereklidir, ancak derleme kimlik bilgileri mevcut olduğunda tarayıcıda oturum açmak gerekmez.

Bunun yerine etkileşimli kurulum için:

Çalıştığını görmenin en hızlı yolu yeni bir projedir. Boş bir dizinde `tuist init` çalıştırın ve seçin **Oluşturulan bir proje**, platformu seçin, adı onaylayın, ardından kimlik doğrulaması yapın ve projeye sahip olması gereken hesabı seçin.

```bash
mkdir MyApp && cd MyApp
tuist init
```

MCP yerine CLI sağlamayı seçtiğinizde, önce CLI'da kimlik doğrulaması yapın, ardından etkileşimsiz formu kullanın:

```bash
tuist init --build-system generated-xcode --name MyApp --platform ios --account <account>
```

init tamamlandığında `tuist generate` çalıştırın. Tuist, manifestlerinizin yanına bir `.xcworkspace` yazar ve onu Xcode'da açar. Hedefi derleyin ve çalıştırın. Örnek uygulamanın simülatörde başlatıldığını görmelisiniz.

Bu "bağlı + oluşturan" durumudur. Aşağıdaki her şey isteğe bağlı ve bağımsızdır.

Mevcut bir uygulamayı taşıyorsanız, önce onu [Xcode projesi geçiş kılavuzu](https://tuist.dev/en/docs/guides/features/projects/adoption/migrate/xcode-project) ile bağlayın, ardından buraya dönün ve sorununuza uyan bölümlere devam edin.

## Proje oluşturma

Bir `.xcodeproj`, uygulamanızın şeklini XML'e paketler: dosya referansları, derleme aşamaları, hedef bağımlılıkları, şemalar ve derleme ayarlarının tamamı aynı ağaçta yaşar ve grafiği grafik olarak akıl yürütmek için hiçbir ilkel öğe yoktur. Proje büyüdükçe, bu şekli akılda tutmak zorlaşır ve Xcode'nin, hiçbir şey değişmediğinde işi atlamak için araçların onu hashlemesi adına kararlı bir tutamacı yoktur.

Oluşturulan projeler grafiği bildirimsel Swift'e sıkıştırır. `Project.swift` hedefleri, bağımlılıkları ve kaynakları doğrudan tanımlar ve Tuist bunun arkasında grafiğin kararlı bir modelini tutar. Aşağıdaki bölümlerin kilidini açan şey bu modeldir: modül önbelleğe alma ikili dosyaları yeniden kullanmak için onu hash'ler ve seçici test, girdileri değişmeyen testleri atlamak için onu hash'ler.

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "MyApp",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.MyApp",
            sources: ["MyApp/Sources/**"],
            dependencies: []
        )
    ]
)
```

Her `tuist generate`, manifestlerden deterministik bir çalışma alanı üretir. `.xcodeproj` ve `.xcworkspace` dosyalarını `.gitignore` dosyasına ekleyin.

## Modül önbelleği

Sıfırdan modüler bir Xcode projesini derlemek makine başına bir maliyettir. Her ekip arkadaşı ve her CI çalıştırıcısı, aynı nesne dosyalarının kendi kopyasını üretir. Xcode derleme önbelleği iç döngüyü kısaltır ancak her hedefin makine başına derlemesini ortadan kaldırmaz ve tüm bir çerçeveyi önceden derlenmiş bir ikili dosya ile değiştiremez.

Modül önbelleği bunu yapar. Grafiğinizdeki önbelleğe alınabilir her bağımlılığı (çerçeveler, kütüphaneler, paketler) bir kez derler, ortaya çıkan ikili dosyaları hedefin girdilerinin bir hash'ine karşı saklar ve sonraki oluşturmalarında hedefi kendi ikili dosyasıyla değiştirir. Değişmeyen modüller derlenmeyi bırakır:

```bash
tuist cache
```

İlk çalıştırma her şeyi derler ve ikili dosyaları hesabınıza yükler. Bir sonraki `tuist generate` işleminde, değişmeyen bağımlılıklar önbelleğe alınmış ikili dosyalarıyla değiştirilir ve Xcode, kaynaktan derlemek yerine `.xcframework` dosyalarına bağlanır.

## Seçici test

`xcodebuild test` bir değişikliğin hangi testleri etkilediğini bilmez, bu nedenle CI her push işleminde tüm paketi çalıştırır. Paket büyüdükçe, aslında çalışması gerekenler ile çalışanlar arasındaki fark dakikalardan onlarca dakikaya uzar.

Seçici test, proje grafiğini ve modül önbelleğinin güvendiği aynı hash algoritmasını kullanarak yalnızca son başarılı test çalıştırmasından bu yana değişenlerden etkilenen testleri çalıştırır:

```bash
tuist test
```

İlk `tuist test` her şeyi çalıştırır ve hedef başına hash'leri kalıcı hale getirir. Sonraki çalıştırmalar, girdileri değişmeyen hedefleri atlar. `tuist test` komutunu `xcodebuild test` yerine CI'a taşıyın ve geri bildirim dakikalar yerine saniyeler içinde gelsin.

## Paket kayıt defteri

Swift Package Manager, paketler bir kayıt defteri yerine URL ile adreslendiğinden, her paketin git geçmişini derinlemesine klonlayarak bağımlılıkları çözer. Düzinelerce geçişli paketi olan bir projede, çözümleme temiz bir çekimde dakikalar sürer ve her CI işinde tekrarlanır.

Tuist Paket Kayıt Defteri, Swift Package Index'in izlediği aynı paketleri sunar, ancak gerçek bir kayıt defteri olarak SwiftPM'nin yalnızca gerçekten ihtiyaç duyduğunuz commit'i getirmesini sağlar. `Tuist.swift` dosyanızda `registryEnabled: true` ayarını yaparak bunu bir kez etkinleştirin:

```swift
let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            registryEnabled: true
        )
    )
)
```

Yeniden oluşturun. Paket çözümlemesi dakikalardan saniyelere düşer.

## Derleme içgörüleri

Xcode, günlükte ve derleme raporunda hedef başına derleme sürelerini kaydeder. Bunların hiçbiri çalıştırmalar veya makineler arasında toplu olarak izlenmediğinden, derleme süresindeki bir gerileme genellikle yalnızca genel olarak daha yavaş CI olarak ortaya çıkar.

Derleme içgörüleri, oluşturulan şemalar için her derlemenin süresini ve aşama zamanlamalarını otomatik olarak kaydeder. Yapılandırmanız gereken ekstra bir şey yok. Panonun **Derlemeler** sekmesini bir sonraki `tuist generate` + derleme döngüsünden sonra açın.

## Test içgörüleri

Xcode, her çalıştırmada test bazlı sonuçları raporlar. Gerçekten ihtiyacınız olan çalıştırmalar arası sinyali toplamaz: kararsızlık oranı, haftadan haftaya süre değişimleri ve hangi simülatör varyantlarının başarısız olduğu.

Test içgörüleri, oluşturulan şemalar için her testin sonucunu ve süresini otomatik olarak kaydeder ve sonuçları çalıştırmalar arasında ilişkilendirir. Kararsız testler, yavaş testler ve başarısızlıklar panonun **Testler** sekmesinde görünür. Kararsız testler biriktiğinde, birleştirmeleri engellememeleri için onları panodan karantinaya alın.

## Ekibi dahil edin

Modül önbelleği ve seçici test, herkes aynı paylaşılan alanda çalıştığında en iyi sonuçları verir. Panodaki hesap ayarlarından ekip arkadaşlarınızı organizasyona davet edin ve yeni üyelerin ekibe katılması kişi başı `tuist auth login` yerine tek bir tıklama olması için <.localized_link href="/guides/integrations/authentication/sso">Tek Oturum Açma</.localized_link> (Google, Okta, Microsoft) kurulumunu yapın..
