---
{
  "title": "Xcode önbelleği",
  "titleTemplate": ":title · Önbellek · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist'in Xcode önbellek entegrasyonu ile yerel olarak ve CI'da Xcode derlemelerini hızlandırın."
}
---
# Xcode önbelleği {#xcode-cache}

Tuist, derleme sisteminin önbellek yeteneklerinden yararlanarak ekiplerin derleme artefaktlarını paylaşmasına olanak tanıyan Xcode derleme önbelleğini destekler.

Xcode önbelleği Xcode 26 ile tanıtıldı. Bazen Xcode derleme önbelleği olarak da adlandırılır; girdilerine göre anahtarlanan derleme artefaktlarını yeniden kullanır ve Tuist'in uzak önbelleği bu artefaktların makineler arasında paylaşılabilir olmasını sağlar. DerivedData ve Clang modül önbelleği ile ilişkisi için bkz. <.localized_link href="/references/concepts/build-cache#xcode">Xcode önbellekleri nelerdir?</.localized_link>. Önbelleğin yavaş bir derlemenin hangi kısmını ortadan kaldırdığını ve projede öncelikle neyin düzeltilmesi gerektiğini öğrenmek için bkz. [Yavaş derlemeler](https://tuist.dev/solutions/slow-builds).

> [!TIP]
> **Modül önbelleği ile birleştirin**
>
> Xcode önbelleği ve <.localized_link href="/guides/features/cache/module-cache">modül önbelleği</.localized_link> farklı ayrıntı düzeylerinde çalışır ve birbirini tamamlar. Modül önbelleği, derleme çalışmadan önce tüm modülleri önceden derlenmiş `.xcframework` dosyalarıyla değiştirirken, Xcode önbelleği derleme sırasında derleme çıktılarını yeniden kullanır.

> [!TIP]
> **Geliştirici makinelerinde, saklayın `CompilationCache.noindex` temizlediğinizde**
>
> Varsayılan olarak, derleme önbellek deposu şunun içinde yer alır `DerivedData`, bu nedenle silmek `DerivedData` onu derleme ürünleriyle birlikte atar. Bir geliştirici makinesinde, yalnızca derleme ürünlerini silmeyi tercih edin: yeniden derleme ardından diskteki depodan yeniden oynatılır ve hiçbir şey getirilmez.

## Kurulum {#setup}

Zaten bir Tuist hesabınız ve projeniz yoksa, aşağıdakini çalıştırarak bir tane oluşturabilirsiniz:

```bash
tuist init
```

Bir `Tuist.swift` dosyanız şunları referans aldığında `fullHandle`, aşağıdakini çalıştırarak projeniz için önbelleği ayarlayabilirsiniz:

```bash
tuist setup cache
```

Bu komut, bir [LaunchAgent](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html) başlangıçta yerel bir önbellek hizmeti çalıştırmak için [derleme sistemi](https://github.com/swiftlang/swift-build) tarafından derleme artefaktlarını paylaşmak üzere kullanılır. İlk olarak geliştirici makinenizde ve her CI işinin kurulumunun bir parçası olarak çalıştırın.

CI'da önbelleği kurmak için, <.localized_link href="/guides/server/authentication#continuous-integration">kimlik doğrulaması yaptığınızdan emin olun</.localized_link>.

### Önbellek bileşenlerini güncelleme {#updating-the-cache-components}

Önbellek proxy'si, kurulumu en son çalıştıran Tuist kurulumuna sabitlenmiş bir yol yerine kararlı bir başlatıcı kullanır. Yüklendikten sonra, `tuist setup cache` ve önbellek etkin `tuist generate` kullanılabilir bir hedefi daha yeni Tuist sürümlerine ilerletir. Daha eski bir Tuist'e sabitlenmiş projeler bu nedenle paylaşılan proxy'nin sürümünü düşürmez. Oluşturma yalnızca mevcut bir başlatıcı hedefini günceller: bir hizmet yüklemez, kimlik doğrulaması yapmaz, eklentiyi değiştirmez veya proxy'yi yeniden başlatmaz. Özel eklenti, proxy, soket veya kayıt defteri geçersiz kılmaları otomatik ilerlemeyi atlar.

Çalışan proxy, yeni hedefi ancak önbellek istekleri olmadan en az 30 saniye sonra, havada hiçbir istek veya arka plan çalışması olmadığında ve yayın kuyrukları boşaltıldığında benimser. Ardından çıkar ve launchd, hizmetin argümanlarını ve kimlik bilgisi ortamını koruyarak seçilen CLI'yi başlatır. Yalnızca hedefi gerçekten benimseyen proxy, disk üzerindeki eklentiyi paketinden atomik olarak yeniler; kurulum, eski proxy hala boşalırken daha yeni bir eklenti yüklemez. Yüklü eklenti eksikse, açıkça belirtilen boşta kurulum seçilen proxy'yi yenilemeyi yeniden denemek için yeniden başlatır. Yine de kayıt defterine ve kuyruklara sahip olan yalnızca bir proxy vardır. Kullanılamayan bir hedef veya boşaltılmamış yüklemeler, etkin istekleri kesintiye uğratmak yerine geçişi erteler. Kimlik bilgisi yenileme, geçişten önce bile seçilen CLI'yi takip eder, bu nedenle daha eski bir CLI kurulumunun kaldırılması, boşaltılmayı bekleyen yüklemeleri aksatmaz.

Kararlı başlatıcıdan önce oluşturulmuş mevcut bir kurulumun açık bir geçişe ihtiyacı vardır. Hiçbir derleme çalışmıyorken aşağıdakini çalıştırın:

```bash
tuist setup cache
```

Bu geçişten sonra, Tuist'i güncellemek ve her zamanki `tuist generate` çalıştırmak, proxy'yi ve yüklü eklentiyi ilerletmek için yeterlidir; her CLI sürümü için kurulumu yeniden çalıştırmanıza gerek yoktur. Farklı bir Xcode seçmek için açık kurulum hala gereklidir; bu, aynı yolda güncellenmiş bir Xcode'u da içerir. Kurulum, yapılandırması değiştiğinde paylaşılan hizmetin yerini alabilir, bu nedenle önce makinedeki tüm derlemelerin bitmesini bekleyin. Proxy, önceki eklenti protokolünü mevcut olanın yanı sıra destekler, bu nedenle Xcode'da zaten yüklü olan uyumlu bir eklenti proxy yükseltmesi sırasında çalışmaya devam eder. En yeni eklentiyi yüklemek için Xcode'dan tamamen çıkın ve yeniden açın, ancak uyumlu yüklü bir eklentinin acil bir yeniden başlatmaya ihtiyacı yoktur. Bir sürüm oluşturulan derleme ayarlarını değiştirdiğinde projeleri yeniden oluşturun.

Seçilen Tuist kurulumunu kullanılabilir durumda tutun: başlatıcı bunu başlangıç, yapılandırma ve kimlik bilgisi yenileme için kullanır. Başlatıcı ilerledikten sonra eski kurulumlar kaldırılabilir. Seçilen yürütülebilir dosya silinmişse veya artık yürütülebilir değilse, `tuist setup cache` kullanılabilir bir kurulum, hatta daha eski bir sürüm kullanarak, önbelleği önceden sökmeden hedefi onarabilir. Kararlı çalıştırılabilir takma adları paket yöneticisi yükseltmeleri boyunca korunur; sembolik bağlantılar yalnızca kurulum kimliği karşılaştırılırken çözülür. Başlangıçta proxy, yerinde güncellemeler veya kasıtlı geri almalar da dahil olmak üzere gerçekten başlatılan sürümü kaydeder ve kullanılabilir bir kurulumun ilgisiz eski checkout'lar tarafından değiştirilmesini önlemek için kullanılan en yüksek sürümü korur.

Yayın sürümü olmayan ve açıkça `TUIST_CAS_PLUGIN_PATH` veya `TUIST_CAS_PROXY_PATH` kurulumları, otomatik sürüm seçimi yerine açık bir başlatma yapılandırması kullanır. Bu bileşenleri yeniden derledikten sonra kurulumu yeniden çalıştırın. Kurulum, bunların güncelliğini denetler ve yalnızca yedeği hazır olduktan sonra yönetilen hedef ilerlemesini devre dışı bırakır.

`tuist teardown cache` başlatıcı hedefini kaldırmadan önce hizmeti durdurur ve mevcut projeler için kararlı eklentiyi korur. Hizmetin durdurulması başarısız olursa, başlatıcısı yeniden başlatma ve başka bir sökme denemesi için kullanılabilir olmaya devam eder. Oluşturma, başarılı bir sökme işleminden sonra hizmeti yeniden oluşturamaz.

### Xcode Derleme Ayarlarını Yapılandırma {#configure-xcode-build-settings}

Mevcut bir Xcode projesi için, tarafından yazdırılan derleme ayarlarını `tuist setup cache` projenizin Derleme Ayarlarına veya mevcut bir `.xcconfig` dosyasına kopyalayın. Komut, hesabınızın yapılandırmasını yazdırır; bir yapılandırma dosyası oluşturmaz veya Xcode projenizi düzenlemez. Genişletirken `$(inherited)` genişletirken `OTHER_SWIFT_FLAGS` böylece diğer derleyici seçenekleri korunur.

Ayarlar şunları içerir:

```
COMPILATION_CACHE_ENABLE_CACHING = YES
COMPILATION_CACHE_ENABLE_PLUGIN = YES
COMPILATION_CACHE_PLUGIN_PATH = $HOME/.local/state/tuist/libtuist_cas_plugin.dylib
COMPILATION_CACHE_REMOTE_SERVICE_PATH = $HOME/.local/state/tuist/cas-proxy.sock
COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES = YES
COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS = YES
OTHER_SWIFT_FLAGS = $(inherited) -cas-plugin-option tuist-instance=your-org/your-project
```

Şuna dikkat edin: `COMPILATION_CACHE_ENABLE_PLUGIN`, `COMPILATION_CACHE_PLUGIN_PATH`, `COMPILATION_CACHE_REMOTE_SERVICE_PATH`, ve `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` olarak eklenmelidir **kullanıcı tanımlı derleme ayarları** çünkü Xcode'un derleme ayarları kullanıcı arayüzünde doğrudan görünmezler.

> [!NOTE]
> **Eklenti yolu**
>
> `libtuist_cas_plugin.dylib` Tuist ile birlikte gelen derleme önbelleği eklentisidir ve `tuist` çalıştırılabilir dosyasının yanındadır. `tuist setup cache` onu şuraya kopyalar: `$HOME/.local/state/tuist/libtuist_cas_plugin.dylib`, ve `COMPILATION_CACHE_PLUGIN_PATH` bu kopyayı işaret eder. Yol her makinede aynıdır ve Tuist'i güncellediğinizde değişmez, bu nedenle ayarı projenizle birlikte commit edebilirsiniz. Kurulum ve yeni başlatılan proxy, kopyayı seçilen Tuist paketinden yeniler; daha eski bir checkout'tan kurulum çalıştırmak daha yeni bir eklentinin sürümünü düşürmez.

> [!NOTE]
> **Her proje için tek bir soket**
>
> `tuist setup cache` makine başına tek bir önbellek proxy'si kurar, bu nedenle her proje aynı `COMPILATION_CACHE_REMOTE_SERVICE_PATH`.  `tuist-instance` eklenti seçeneği projeyi tanımlayan şeydir.
>
> Xcode `OTHER_SWIFT_FLAGS` yalnızca Swift derleyicisine iletir, derleme sisteminin kendi yaptığı önbellek aramalarına değil. Bu aramalar, projeyi aynı derlemedeki Swift derleyicisinin seçeneklerinden öğrenir. `tuist build`, `tuist test` ve `tuist xcodebuild` de projeyi doğrudan onlara iletir. Swift kodu içermeyen ve başka bir şekilde derlenen bir proje, örneğin düz `xcodebuild` veya Xcode uygulaması, projeyi soket yolundan sonra ekleyebilir: `COMPILATION_CACHE_REMOTE_SERVICE_PATH = $HOME/.local/state/tuist/cas-proxy.sock?tuist-instance=your-org/your-project`. Aksi takdirde, önbellek proxy'si projeyi henüz görmemiş bir makinedeki ilk derleme, işler arasında sıfırlanan bir CI makinesi gibi, zaten önbelleğe alınmış bazı dosyaları yeniden derleyebilir.

> [!IMPORTANT]
> **`COMPILATION_CACHE_REMOTE_SERVICE_PATH` C ve Objective-C**
>
> Bu ayarı \"önbellek hizmetinin nerede yaşadığı\" olarak okumak ve onu isteğe bağlı olarak görmek kolaydır. Ayrıca C, Objective-C, önceden derlenmiş modüller ve önceden derlenmiş başlıkların tamamen paylaşılıp paylaşılmayacağına karar veren anahtardır: derleme sistemi, bunlar için yalnızca bir uzak önbellek hizmeti yapılandırıldığında önbelleğe almayı çalıştırır. Bunu atlarsanız yine de Swift derlemelerinin paylaşıldığını görürsünüz, ancak her C/Objective-C dosyası ve her modül, projeyi daha önce derlememiş herhangi bir makinede yeniden derlenir.

> [!NOTE]
> **Eşzamanlı önbellek aramaları**
>
> `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` derleme sistemi için her derleme sırasında yapılan uzak önbellek aramalarını, derlemenin yürütme hatlarında aynı anda birkaç tane yapmak yerine, derlemenin geri kalanıyla paralel olarak çalıştırır. Uzak bir önbellekten çok sayıda derlemeyi ıskalayan veya geri yükleyen derlemeler daha erken tamamlanır.

Bu ayarları çalıştırırken de belirtebilirsiniz `xcodebuild` aşağıdaki gibi bayraklar ekleyerek:

```
xcodebuild build -project YourProject.xcodeproj -scheme YourScheme \
    COMPILATION_CACHE_ENABLE_CACHING=YES \
    COMPILATION_CACHE_ENABLE_PLUGIN=YES \
    COMPILATION_CACHE_PLUGIN_PATH=$HOME/.local/state/tuist/libtuist_cas_plugin.dylib \
    COMPILATION_CACHE_REMOTE_SERVICE_PATH=$HOME/.local/state/tuist/cas-proxy.sock \
    COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES=YES \
    COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES \
    'OTHER_SWIFT_FLAGS=$(inherited) -cas-plugin-option tuist-instance=your-org/your-project'
```

> [!NOTE]
> **Xcode 27 ve sonrasında önek eşleme**
>
> Xcode 27 ve sonraki sürümlerde, `tuist setup cache` ayrıca şunları yazdırır: `SWIFT_ENABLE_PREFIX_MAPPING`, `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING`, `CLANG_ENABLE_PREFIX_MAPPING`, ve `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`. Bu ayarlar, derleme önbellek anahtarlarını projenin ve `DerivedData` bulunduğu konumdan bağımsız hale getirir. Bunları kullanıcı tanımlı derleme ayarları olarak ekleyin. Bunları etkinleştirmek her önbellek anahtarını değiştirir, bu nedenle bir sonraki derleme önbelleği yeniden doldurur. `tuist generate` bunları sizin için ayarlar `enableCaching` etkin olduğunda.
>
> Derleyici ayrıca eşlenen yolları kod kapsamı verilerine yazar ve Xcode bunları çözümleyemez, bu nedenle bir kapsam raporu önek eşleme ile derlenen her kaynağı atlar. Yazdırılan ayarlar, `TUIST_PREFIX_MAPPING_FOR_COVERAGE_*` ayarlarıyla birlikte, kod kapsamı toplayan derlemelerde önek eşlemeyi kapatır. `tuist generate` de aynı şeyi yapar. Bu derlemeler yine de derleme önbelleğini kullanır, ancak önbellek anahtarları proje ve `DerivedData` yollarına bağlıdır.
>
> Bu ayarları `xcodebuild` komut satırında aktardığınızda, `$(...)`içeren değerleri tek tırnak içine alın, tıpkı `OTHER_SWIFT_FLAGS` yukarıdaki gibi. Aksi takdirde shell bunları boş dizelere genişletir ve önek eşleme kapatılır:
>
> ```
> xcodebuild build -project YourProject.xcodeproj -scheme YourScheme \
>     'SWIFT_ENABLE_PREFIX_MAPPING=$(TUIST_PREFIX_MAPPING_FOR_COVERAGE_$(CLANG_COVERAGE_MAPPING))' \
>     SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES \
>     'CLANG_ENABLE_PREFIX_MAPPING=$(TUIST_PREFIX_MAPPING_FOR_COVERAGE_$(CLANG_COVERAGE_MAPPING))' \
>     CLANG_ENABLE_PROJECT_PREFIX_MAPPING=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_NO=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_YES=NO
> ```

> [!NOTE]
> **Oluşturulan projeler**
>
> Projeniz Tuist tarafından oluşturulduysa ayarları manuel olarak belirlemenize gerek yoktur.
>
> Bu durumda, tek yapmanız gereken `enableCaching: true` öğesini `Tuist.swift` dosyanızda:
> ```swift
> import ProjectDescription
>
> let tuist = Tuist(
>     fullHandle: "your-org/your-project",
>     project: .tuist(
>         generationOptions: .options(
>             enableCaching: true
>         )
>     )
> )
> ```

### Önek eşleme ile kapsam {#coverage-with-prefix-mapping}

Varsayılan olarak, oluşturulan projeler Xcode'ın kapsam raporlarını ve `xccov` çalışır durumda tutmak için kapsam derlemelerinde önek eşlemeyi devre dışı bırakır. Kapsam derlemelerini farklı checkout'lar arasında paylaşılabilir tutmak için bunu etkinleştirebilirsiniz:

```swift
let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            enableCaching: true,
            coverage: .coverage(prefixMapping: true)
        )
    )
)
```

Bu `TUIST_COVERAGE_PREFIX_MAPPING` ortam değişkeni (`1` veya `0`) üzerinde önceliğe sahiptir `prefixMapping`. Bu seçenek Xcode 27 ve sonrasında geçerlidir ve `enableCaching`gerektirir. Kapsam `tuist test` yüklemeleri bunu destekler: Tuist, çalıştırmayı `llvm-cov`ile ölçer; bu, kaynakları eşlenen yollarla okur ve bunları deponuzun dosyalarına geri bağlar. Xcode'ın kendi kapsam raporu ve `xccov` bu kaynakları yine de atlayabilir ve sonuç paketinin `xccov` raporuna geri dönen bir yükleme de atlayabilir, çünkü `llvm-cov` dışa aktarımı başarısız olmuştur. Eşlenen `#filePath` değerler, test sabitlerini kaynak dosyalara göre konumlandıran testleri de etkileyebilir; bunun yerine sabitleri açık çalışma zamanı checkout yolları üzerinden çözümleyin. Kapsam verisini kendiniz işliyorsanız, enstrümente edilmiş her ikili dosyayı hedefinin `$(TARGET_TEMP_DIR)/compilation-prefix-map.json`, sanal önekleri yerel dizinlere geri eşler. Proje başına eşleme etkinleştirildiğinde, bir hedefin eşlemesini her ikili dosya için yeniden kullanmayın.

coverage-prefix ayarları, kapsam yapıtlarına yazılan yolları kontrol ettikleri için ikili-önbellek ve seçici-test hash'lerine katılır. Bu seçeneği değiştirmek veya `TUIST_COVERAGE_PREFIX_MAPPING` farklı ayarlamak, bu hash'leri sıradan derlemeler için bile geçersiz kılar. Geliştiriciler ve CI işleri ikili önbellekleri ve seçici test sonuçlarını paylaşacaksa, değeri tutarlı tutun.

### Oluşturulan projelerde hata ayıklama {#debugging-generated-projects}

Geri yüklenen yerel modüllerin, derleme önbelleğine erişimin yanı sıra bağlantılı hata ayıklama bilgilerine de ihtiyacı vardır. Tuist, Debug ve Release modüllerini dSYM'ler ve dilim başına kaynak kimlik meta verileriyle ısıtır, onları kapatan yapılandırmalar için bile hata ayıklama sembolleri üreterek (`GCC_GENERATE_DEBUGGING_SYMBOLS`), ardından bir hedefi değiştirmeden önce meta verileri tüketici tarafından bildirilen kaynaklara karşı doğrular. Eksik veya uyumsuz meta veriler, o hedefin kaynaklarını korur. Betik tarafından oluşturulan `.generated(...)` kaynaklar, doğrulanabilir içerik sağlama toplamları yerine bildirim parmak izlerine sahiptir, bu nedenle bu hedefler kaynak tabanlı derlenmiş olarak kalır ve yerel modül önbelleğine yayınlanmaz. Gerçek içerik sağlama toplamlarına sahip oluşturulan kaynak erişimcileri uygun kalmaya devam eder. Desteklenmeyen hata ayıklama bilgileri, ilgisiz ürünleri engellemeden etkilenen hedefin yayınını atlar; kaynak değişikliği ve iptal yine de ısıtmayı başarısız kılar. Önbellek biçimi değiştiğinden, eski sürümler tarafından ısıtılan yapıtların yeniden ısıtılması gerekir.

Doğrulanmış değiştirmeler için Tuist, tüketiciye ait dSYM UUID plist'lerinde kaynak yeniden konumlandırmaları hazırlar ve statik önbelleğe alınmış kod için yalnızca hata ayıklama amaçlı eşlikçileri bağlar. Önbelleğe alınmış ikili dosyaları yeniden yazmaz veya LLDB'nin kalıcı genel kaynak haritasına üretici-kaynak yollarını yüklemez. Açık hata ayıklayıcı başlatıcıları ve modül yükleyici ayarları geçerliliğini korur. CI üzerinde ( `CI` veya `JENKINS_URL` ayarlandığında), bunu yapan şema ön eylemi hiçbir değişiklik yapmadan çıkar, çünkü orada testlere hiçbir hata ayıklayıcı eklenmez. Hata ayıklama sembolleri ve kaynak yeniden konumlandırma, kaynakla ilişkili çalışma zamanı dosya erişimini veya yerel Xcode kapsam raporlarını onarmaz; kapsam varyantı seçimi ve LLVM dışa aktarımı ayrı özellikler olarak kalır.

İle `enableCaching: true`, Tuist, Run ve Test eylemleri için LLDB kaynak haritalarını yapılandırır. Bir eylem özel bir LLDB başlatıcısına sahip olduğunda, Tuist önce çözümlenmiş kaynak haritasını yazar, ardından haritayı genişletebilmesi veya geçersiz kılabilmesi için özel başlatıcıyı kaynak olarak yükler. Aksi takdirde `~/.lldbinit-Xcode` dosya mevcutsa, geri dönüş olarak `~/.lldbinit`, kaynak haritasını değiştirmeden önce. Yalnızca bir home dosyası yükler, çift kaynak yükleme olmadan kullanıcı başına hata ayıklayıcı kurulumunu geri yükler. Değiştirme işlemi, önceki çalıştırmalardan kalan eşlemeleri kaldırır ve home dosyası kaynak haritalarına öncelik verir; korunması gereken kaynak haritası girişlerini eylemin özel başlatıcısına yerleştirin. Diğer home ayarları korunur. Tuist'in önbelleğe özgü modül arama yolları, yükleyici ayarları ve Clang bayrakları daha sonra uygulanır ve bu ayarlar için kullanıcı değerlerine öncelik verir. Home dosyası hataları, sonraki komutların yüklenmesini durdurmadan görünür kalır ve komutlar yankılanmaz. Bu başlatıcı koruma, Tuist modül önbelleğinden geri yüklenen ikili dosyalar için hata ayıklamayı yapılandırdığında, şunun olmadan da geçerlidir: `enableCaching` ve daha eski Xcode sürümlerinde.

Xcode 27 ve sonraki sürümlerde, oluşturulan projeler Xcode'un proje başına önek eşlemelerini (`SWIFT_ENABLE_PROJECT_PREFIX_MAPPING` ve `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`) bir proje bunları ayarlamadıkça kapalı bırakır. Bunun gibi önekleri, `/^src`, her projede farklı bir dizini adlandırır ve LLDB bunları yalnızca hata ayıklanan hedefin projesine göre çözümler. Kaynaklar bunun yerine çalışma alanı genelindeki önekler altında kaydedilir: `/^root` Tuist kök dizini için, `/^spm` Swift paketi scratch dizini için ve `/^intermediates` ve `/^products` derleme çıktıları için. Her biri her projede aynı dizini adlandırır, böylece kesme noktaları çalışma alanındaki herhangi bir projeden gelen kaynaklarda çözümlenir.

Tuist kökü dışındaki yollar eşlenmez. Kök dışındaki bir projenin önbellek anahtarları, nerede checkout edildiğine bağlıdır, bu nedenle diğer checkout'lar ve makineler bunun için önbelleği ıskalar. Anahtarlarını checkout konumundan bağımsız tutmak için, o projenin manifest'inde proje başına eşlemeleri açın:

```swift
let checkoutIndependentSettings = Settings.settings(base: [
    "SWIFT_ENABLE_PROJECT_PREFIX_MAPPING": "YES",
    "CLANG_ENABLE_PROJECT_PREFIX_MAPPING": "YES",
])
```

Bu ayarları şuna iletin: `Project`. Başka bir projeden bir hedefte hata ayıkladığınızda, LLDB o projenin kaynaklarını bulamaz. Manifest proje tabanı ayarları, proje düzeyindeki xcconfig değerlerine öncelik verir, bu nedenle bunları manifest'in kendisinde ayarlayın.

Bu ayarları değiştirmek derleme-önbelleği anahtarlarını, ikili-önbellek hash'lerini ve seçici-test hash'lerini değiştirir, bu nedenle bu önbelleklerin yeniden ısıtılması gerekir. Tercihi ekibiniz genelinde tutarlı tutun.

### Önbellek yükleme politikası {#cache-upload-policy}

Varsayılan olarak, önbellek hizmeti yapıtları hem uzak önbelleğe indirir hem de yükler. Bunu `xcodeCache` dosyanızdaki `Tuist.swift` dosyasında, yapıtların indirildiği ancak hiçbir zaman yüklenmediği salt okunur modu etkinleştirmek için:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        upload: false
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

Yaygın bir desen, yerel ortamları salt okunur tutarken, yapıtları yalnızca derlemelerin yeniden üretilebilir olduğu CI'dan itmektir. Bunu `Environment.isCI`kullanarak başarabilirsiniz; bu, çoğu CI sağlayıcısı tarafından ayarlanan `CI` ortam değişkenini kontrol eder:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        upload: Environment.isCI
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

Bu kurulumla, yerel derlemeler yükleme yapmadan önbelleğe alınmış yapıtlardan yararlanırken, CI derlemeleri ekibin geri kalanı için önbelleği doldurur.

Yükleme politikası, şunu çalıştıran makinede proje başına kaydedilir `tuist setup cache`. Değiştirmek için `upload` ve çalıştırın `tuist setup cache` tekrar, ve `tuist generate` Tuist projenizi oluşturuyorsa da aynı şekilde geçerlidir. Bundan sonraki yüklemeler, o makinede önbelleği yeniden başlatmadan yeni politikayı izler. Aynı proje için aynı anda tek bir makinede çalışan işler bu politikayı paylaşır, dolayısıyla en son `tuist setup cache` hepsi için geçerli olan politikayı belirler.

### Depo boyutu sınırı {#store-size-limit}

Bir derleme önbellek deposu her derlemede büyür. Projenin depolarını sınırlamak için `storeSizeLimit` değerini `Tuist.swift` dosyanızda:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        storeSizeLimit: .gigabytes(20)
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

Tuist, önbellek proxy'si başladığında herhangi bir derleme bunları kullanmadan önce ve hiçbir derleme çalışmıyorken her 10 dakikada bir projenin depolarının her birini kontrol eder. `tuist setup cache` proxy çalışmıyorken onu başlatır, bu nedenle `tuist setup cache` derlemelerinden önce ve `tuist teardown cache` sonrasında çalıştırması, her işin başında uzun ömürlü bir çalıştırıcının depolarını sınırlar. Daha yeni derlemeler sınırın yaklaşık yarısını yazdığında, deponun en eski önbelleğe alınmış çıktılarını siler, böylece depo yaklaşık sınıra yerleşir. Derlemeler çalışırken bir depo sınırdan daha büyük olabilir ve sınırı belirlediğinizde zaten sınırdan büyük olan bir depo, yeni derlemeler bu kadarını yazdığında küçülür. Birden fazla proje aynı depoyu kullandığında, varsayılan konumunda olduğu gibi, bunların en küçük sınırı geçerli olur. Sınır, şunu çalıştırdığınız her makinede uygulanır `tuist setup cache`, bu nedenle sınırı değiştirdikten sonra tekrar çalıştırın. Zaten çalışmakta olan bir önbellek proxy'si çalışmaya devam eder ve yeni sınırı bir sonraki kontrolünde uygular.

### Modül önbelleği karmaları {#module-cache-hashes}

Derleme önbelleği ayarları <.localized_link href="/guides/features/projects/hashing">modül önbelleği karmalarının parçası değildir</.localized_link>. Tuist her `COMPILATION_CACHE_*` derleme ayarını ve her `-cas-plugin-option` bayrağını değeriyle birlikte karmadan çıkarır. Açmak `enableCaching` veya kapatmak ya da yükleme politikasını değiştirmek hedeflerinizin karmalarını korur, böylece <.localized_link href="/guides/features/cache/module-cache">modül önbelleği</.localized_link> önceden hazırladığınız ikili dosyalar geçerliliğini korur. Xcode önbelleği ile ve olmadan yapılan derlemeleri aynı modül önbelleğine karşı karşılaştırabilirsiniz.

> [!NOTE]
> **Önek eşleme ayarları karmaya dahildir**
>
> Xcode 27 ve sonraki sürümlerde, `enableCaching: true` ayrıca `SWIFT_ENABLE_PREFIX_MAPPING`, `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING`, `CLANG_ENABLE_PREFIX_MAPPING`, `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`ve `TUIST_PREFIX_MAPPING_FOR_COVERAGE_*` ayarlarını ayarlar. Bu ayarlar modül önbelleği karmalarının parçasıdır, bu nedenle Xcode 27 ve sonraki sürümlerde açmak `enableCaching` veya kapatmak hedeflerinizin karmalarını değiştirir.

### Büyük çıktıların parçalarını yeniden kullanma {#reusing-parts-of-large-outputs}

Sunucu desteklediğinde, Xcode önbelleği büyük çıktıları parçalar halinde aktarır ve yalnızca önceki bir sürümden bu yana değişen parçaları gönderir veya alır. Parçalar, şundan ayrı küçük bir yerel önbellekte tutulur `DerivedData`, bu nedenle derleme önbelleğini temizleme işleminden sağ kurtarırlar. Küçük çıktılar, eski sunucular ve eski istemciler sıradan bütün çıktı aktarımlarını kullanır.

Bu, ne kadar indirilip yüklendiğini azaltır, ne kadar yeniden derlendiğini değil. Eşleşen parçası olmayan soğuk bir makine yine de tüm çıktıyı indirir.

### Sürekli tümleşim {#continuous-integration}

CI ortamınızda önbelleğe almayı etkinleştirmek için, yerel ortamlardakiyle aynı komutu çalıştırmanız gerekir: `tuist setup cache`.

İş, `xcode-select` veya `DEVELOPER_DIR` kullanarak bir Xcode sürümü seçiyorsa, bunu `tuist setup cache` komutundan önce çalıştırın. Xcode 26 ve Xcode 27 derleme çıktılarını farklı biçimlerde depolar ve bu sıra izlenmezse bazı Tuist sürümleri uzak önbellek isabeti alamaz veya yükleme yapamaz.

Kimlik doğrulama için <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC kimlik doğrulamasını</.localized_link> (desteklenen CI sağlayıcıları için önerilir) veya bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirtecini</.localized_link> şunun `TUIST_TOKEN` ortam değişkeni aracılığıyla kullanabilirsiniz.

OIDC kimlik doğrulaması kullanan GitHub Actions için örnek bir iş akışı:
```yaml
name: Build

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist auth login
      - run: tuist setup cache
      - # Your build steps
```

Bakınız <.localized_link href="/guides/integrations/continuous-integration">Sürekli Entegrasyon kılavuzuna</.localized_link> token tabanlı kimlik doğrulama ve Xcode Cloud, CircleCI, Bitrise ve Codemagic gibi diğer CI platformları dahil olmak üzere daha fazla örnek için.

#### İşler arasında durumunu koruyan runner'lar {#persistent-runners}

Bir iş `TUIST_TOKEN` (veya kullanımdan kaldırılmış `TUIST_CONFIG_TOKEN`) ile kimlik doğrulaması yaptığında, `tuist setup cache` komutunun başlattığı önbellek hizmeti bu belirteci LaunchAgent yapılandırmasında ve ortamında saklar. Hizmet çalışırken, aynı macOS kullanıcısı olarak çalışan herhangi bir iş bunu okuyabilir. Her işten sonra imha edilen Tuist ve GitHub tarafından barındırılan runner'lar gibi runner'lar bundan etkilenmez.

**Kendi barındırdığınız GitHub Actions runner'larında**, Tuist 4.222.0'dan itibaren, iş sona erdiğinde hizmet kendi kendine durur; iş başarısız olsa veya iptal edilse bile. Saniyeler içinde LaunchAgent'ını kaldırır, bekleyen yüklemeleri bitirmek için iki dakikaya kadar zaman harcar ve ardından sonlanır. Sonlanana kadar belirteç hala ortamında bulunur. Birden fazla iş hizmeti paylaştığında, `tuist setup cache` komutunu çalıştıran son işten sonra durur. Bir macOS kullanıcısının tek bir önbellek hizmeti vardır, bu nedenle önbelleği bir belirteçle kuran bir iş, sizin veya başka bir işin aynı kullanıcı için daha önce kurduğu hizmetin de yerini alır ve ardından onu durdurur.

> [!WARNING]
> **Her işte `tuist setup cache` çalıştırın**
>
> Bir işte bir belirteçle bir kez `tuist setup cache` çalıştırdıysanız ve sonraki işlerde hizmeti kullanmayı beklediyseniz, bu işler artık yalnızca yerel önbellekleri ile derlenir. Önbelleği kullanan her işe `tuist setup cache` ekleyin. Bunun yerine hizmetin işten sonra çalışmaya devam etmesini sağlamak için, bir belirteçle `tuist setup cache` çalıştıran her işte `--keep-running` bayrağını iletin veya `TUIST_SETUP_CACHE_KEEP_RUNNING=1` ayarlayın. Bu durumda belirteç, `tuist teardown cache` komutunu çalıştırana kadar sonraki işler tarafından okunabilir kalır..

**Diğer CI sağlayıcılarında ve Tuist'in daha eski sürümlerinde**, hizmet, işten sonra çalışmaya devam eder. Birden fazla iş çalıştıran kendi barındırdığınız Mac'lerde, belirteci ayarlayan her işin sonunda, bir başarısızlıktan sonra da çalışan bir adım ile hizmeti durdurun. Örneğin, GitHub Actions'ta:

```yaml
      - run: tuist setup cache
      - # Your build steps
      - if: always()
        run: tuist teardown cache
```

`tuist teardown cache` hizmeti durdurur ve LaunchAgent'ını kaldırır; belirtece ihtiyaç duymaz. Devam eden yüklemeleri beklemez ve aynı macOS kullanıcısının çalışan diğer derlemelerini yalnızca yerel önbellekleriyle sınırlı bırakır. Makine adım çalışmadan önce durursa, belirteç siz orada `tuist teardown cache` çalıştırana kadar makinede kalır. Aynı durum, bu adımı kullanmadan bu tür işleri zaten çalıştırmış olan makineler için de geçerlidir.

Her iki durumda da, tamamlanmayan yüklemeler diskte kalır ve derleme önbellek deposu silinmediği veya bir saatten fazla zaman geçmediği sürece, o makinede bir sonraki `tuist setup cache` komutundan sonra gönderilir.

Bir Mac aynı anda birkaç iş çalıştırıyorsa, her runner'a kendi macOS kullanıcısını verin. Fork'lardan gelen pull request'ler gibi güvenmediğiniz işleri, gizli bilgileri olan işlerle aynı macOS kullanıcısı olarak çalıştırmayın. Bunlar için her işten sonra imha edilen bir runner kullanın. Böyle bir makinede zaten güvenilmeyen işler çalıştıysa, belirteci iptal edin ve yenisini oluşturun.

CI sağlayıcınızın desteklediği durumlarda, <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC kimlik doğrulamasını</.localized_link> tercih edin. Oturumları da makinede saklanır ancak bir saat içinde sona erer. Hesap belirteçlerine yalnızca işin ihtiyaç duyduğu kapsamları ve projeleri verin ve bir son kullanma tarihi belirleyin.

### CI'da derleme önbellek deposu {#compilation-cache-store-on-ci}

Derleme önbellek deposu, Xcode'un derleme çıktılarını sakladığı yerel dizindir. `COMPILATION_CACHE_CAS_PATH` derleme ayarı konumunu belirler ve varsayılan olarak `CompilationCache.noindex` içindeki `DerivedData`.

#### Durum koruyan depo {#stateful-store}

Derlemeler arasında bir depoyu korumak için `COMPILATION_CACHE_CAS_PATH` (ve `TUIST_COMPILATION_CACHE_CAS_PATH` için `tuist cache`) kalıcı bir yola yönlendirin ve boyutunu bir [depo boyutu sınırı ile sınırlayın](#store-size-limit).

## Sorun Giderme {#troubleshooting}

### Derlemeler, Xcode önbellek proxy'sinin başarısız olduğu konusunda uyarır {#cas-proxy-failed}

Bir derleme, Xcode'un `CAS error:` veya `CAS operation failed:` ile öne eklediği, aşağıdakine benzer bir uyarı gösteriyorsa (hangi derlemenin hatayla ilk karşılaştığına bağlı olarak):

```
warning: CAS error: The Tuist Xcode cache proxy at /Users/you/.local/state/tuist/cas-proxy.sock failed (proxy connect: No such file or directory (os error 2)). Compilations that needed it used the local cache only, without remote cache hits. Their uploads are kept on disk and sent once the proxy is reachable again. Run `tuist setup cache` if the proxy is not running.
```

o zaman derleme önbelleği, yerel önbellek proxy'sine ulaşamamış demektir. `tuist setup cache` kurulu proxy. Derleme yine de başarılı olur, ancak etkilenen derlemeler uzak önbellek isabeti alamaz, bu nedenle boş bir önbellekle çalışır. Yüklemeleri diskte tutulur ve proxy istekleri tekrar işlemeye başladığında gönderilir: zamanında geri dönerse aynı derlemenin ilerleyen aşamalarında, aksi takdirde aynı makinedeki bir sonraki derlemede. İşlem sonrası atılan bir CI makinesi bunları kaybeder. Uyarı, her derlemede bir kez, Xcode'un Sorun gezgininde ve `xcodebuild` çıktısında görünür.

Proxy'nin çalışıp çalışmadığını kontrol etmek için, uyarıda adı geçen soketi dinleyen bir işlem arayın:

```bash
lsof ~/.local/state/tuist/cas-proxy.sock
```

Komut hiçbir şey yazdırmazsa, proxy'yi tekrar başlatmak için `tuist setup cache` çalıştırın. CI'da, her işte herhangi bir `tuist setup cache` çağrısından önce `xcodebuild` çalıştırın.

### Derlemeler son derece yavaştır ve `CAS error: deadlineExceeded` uyarıları veriyorsa {#cas-deadline-exceeded}

Derlemeleriniz beklenenden çok daha uzun sürüyorsa ve Xcode derleme günlüğü aşağıdakine benzer uyarılarla doluysa:

```
Warning: CAS error: deadlineExceeded(connectionError: Optional(connect(descriptor:addr:size:): No such file or directory (errno: 2)))
note: cache key query failed
```

veya:

```
Warning: CAS error: deadlineExceeded(connectionError: Optional(connect(descriptor:addr:size:): Connection refused (errno: 61)))
```

o zaman `COMPILATION_CACHE_REMOTE_SERVICE_PATH` hiçbir şeyin dinlemediği bir soketi işaret ediyor demektir, genellikle proje başına açılan soket (`~/.local/state/tuist/<org>_<project>.sock`) Tuist'in önceki sürümleri tarafından yapılandırılmıştı. Tuist artık bu sokete hizmet vermiyor. Xcode, hızlı bir şekilde başarısız olmak yerine her derleme önbelleği isteğinde bağlantıyı yeniden dener, bu da bir derlemenin bir saat veya daha uzun sürmesine neden olabilir ve Tuist bu davranışı değiştiremez.

Bunu düzeltmek için:

- **Oluşturulan projeler**: çalıştırın `tuist generate` tekrar.
- **Diğer projeler**: değiştirin `COMPILATION_CACHE_*` derleme ayarlarını şunlarla `tuist setup cache` yazdırır, ... içinde açıklandığı üzere [Xcode Derleme Ayarlarını Yapılandırma](#configure-xcode-build-settings).

Xcode önbelleğini kullanmıyorsanız, ... kaldırın `COMPILATION_CACHE_*` bunun yerine derleme ayarlarını kaldırın ve ... çalıştırın `tuist teardown cache`.

### `uploaded CAS output` yüklemeler devre dışı olsa bile yerel olarak görünür {#uploaded-cas-output-with-upload-disabled}

Ne zaman `xcodeCache: .xcodeCache(upload: false)` (veya `upload: Environment.isCI` CI olmayan bir makinede) ayarlandığında, yine de ... görebilirsiniz `note: uploaded CAS output ...` derleme günlüğünde. `xcodebuild` bu çağrıları atlamanın bir yolu yoktur, bu nedenle Tuist bunları yine de alır ancak Tuist sunucusuna hiçbir şey yayınlamaz. Kontrol paneli ölçümleri bunu dikkate alır, böylece sahte yükleme trafiği raporlanmaz.

## İlgili {#related}

Keşfedin [Tuist'in paylaşımlı önbelleği](https://tuist.dev/cache) mühendislik ekiplerinin ve kodlama ajanlarının derleme çıktılarını nasıl yeniden kullandığını görmek için.
