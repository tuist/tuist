---
{
  "title": "Bazel önbelleği",
  "titleTemplate": ":title · Önbellek · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist ile Bazel uzak önbellek girdilerini ekibiniz ve CI arasında paylaşın."
}
---
# Bazel önbelleği {#bazel-cache}

Tuist,  [Remote Execution API](https://github.com/bazelbuild/remote-apis) önbelleği sunar ve Bazel buna uzak önbellek olarak bağlanır. Bir eylemin çıktıları zaten önbellekteyse, Bazel eylemi atlar ve sonucu Tuist'in önbelleğinden çeker; bu da ekibiniz ve CI ortamları arasında derleme süresinden tasarruf sağlar. GitHub Actions kurulumu için bkz. [GitHub Actions'da Bazel](https://tuist.dev/solutions/bazel-github-actions). Uzak önbelleğe almanın nasıl çalıştığı ve kendi barındırdığınız ile yönetilen önbelleklerin nasıl karşılaştırıldığı hakkında bilgi için bkz. [Bazel uzak önbelleği](https://tuist.dev/solutions/bazel-remote-cache).

## Kurulum {#setup}

Bazel çalışma alanının kök dizininden şunu çalıştırın:

```bash
tuist bazel setup
```

Bu,  `.bazelrc.tuist`  dosyasını  `.bazelrc`, en yakın Tuist önbellek bölgesine bağlanır ve çalışma alanı başına bir kimlik bilgisi yardımcısı üzerinden doğrulanır. Ayrıca  `try-import` satırını depunuzun  `.bazelrc`:

```text
try-import %workspace%/.bazelrc.tuist
```

İlet `--no-add-bazelrc-import` eğer içe aktarmayı kendiniz yönetmek istiyorsanız.

Ekleyin `.bazelrc.tuist` dosyanıza `.gitignore` ve onu commit'lemek yerine her makinede kurulumu çalıştırın. Oluşturulan dosya, geçerli kullanıcının Tuist yapılandırma dizini altındaki mutlak bir kimlik yardımcısı yoluna ve onu oluşturan makineye en yakın önbellek bölgesine işaret eder, bu nedenle bu değerlerin hiçbiri bir ekip arkadaşına veya sürekli entegrasyon çalıştırıcısına aktarılmaz. Şunun içindeki  `try-import` satırında `.bazelrc`, her makinede aynıdır.

Kurulum, mevcut bir  `.bazelrc` dosyasına, bir Bazel çalışma alanı işaretçisi bulamadığında, dosya sembolik bir bağlantı olduğunda veya zaten bir uzak önbellek ya da Build Event Service yapılandırdığında dokunmaz. Bu sayede, tekrar çalıştırmak idempotent olur.

Entegrasyonu doğrulamak için normal bir Bazel komutu çalıştırın:

```bash
bazel build //...
```

Önbellek etkinliği daha sonra projenin  **Bazel Önbelleği** sayfasında görünür; bu sayfa önbellek aktarımını, indirmeleri ve yüklemeleri, okuma ve yazma gecikmesini, verimi ve eylem önbelleği isabet oranını gösterir. Proje  **Genel Bakış** aynı eylem önbelleği isabet oranının bir özetini derleme süresinin yanında içerir.

Bir komutun önbelleği nasıl kullandığını görmek için  **Çağrılar**. Çağrı sayfası, eylem önbelleği aramalarını içerik nesnesi isteklerinden ayırır, böylece soğuk bir eylem önbelleğini yavaş bir yapıt indirmesinden ayırt edebilirsiniz.

## Uzak yürütme {#remote-execution}

Tuist, Bazel eylemlerinizi Linux yürütücülerinde de çalıştırabilir; böylece önbellek ıskalamaları yerel makinede veya CI yürütücüsünde çalışmak yerine uzaktan çalışır. Her hesap bunu kullanabilir; kurulum için `--remote-execution` parametresini iletin:

```bash
tuist bazel setup --remote-execution
```

Kurulum ardından Bazel'i  `.bazelrc.tuist`, uzak önbelleğin yanında. Her çalıştığında geçerli yürütücüyü ve imajı arar, bu nedenle oluşturulan değerleri kopyalamak yerine kurulumu yeniden çalıştırın. Eylemler, makinenizde kurulu araçlar yerine yürütücünün Linux araç zinciriyle çalışır, bu nedenle eylemlerinizin ihtiyaç duyduğu araç zincirlerini çalışma alanında bildirin.

Kurulum ayrıca `--jobs` değerini, hesabınızın aynı anda çalıştırabileceği uzak eylem sayısının iki katına ayarlar, böylece her biri için bir sonraki eylem bekler. Bu olmadan, Bazel makinedeki çekirdek sayısı kadar eylemi paralel çalıştırır ve 2 çekirdekli bir CI çalıştırıcısı yalnızca iki uzak eylemi eşzamanlı yürütür.

Farklı bir değer kullanmak için `--jobs` komut satırında iletin veya `.bazelrc` sonra `try-import` satırından sonra. Bazel okuduğu son değeri kullanır, bu nedenle o satırdan önceki bir `--jobs` değeri, oluşturulan değerle değiştirilir.

### Araç zincirleri {#remote-execution-toolchains}

Uzak eylemler, Ubuntu 24.04, `/usr/bin` içinde GCC ve Clang, CMake ve Python 3'ün bulunduğu Linux x86_64 yürütücülerinde çalışır. JDK ve Rust araç zinciri içermezler. Eylemler herkese açık HTTPS'ye erişebilir. Bir derleme, bir eylemin çalıştırdığı her aracın yürütücüde aynı yolda bulunması veya doğrudan Bazel'den gelmesi durumunda uzaktan düzgün çalışır. Bazel'in indirdiği araç zincirleri (hermetik araç zincirleri) güvenilir bir seçimdir: yürütücüde veya makinenizde kurulu olanlara bağlı değildirler, bu nedenle bir derleme laptop'ta, CI'da ve Tuist'in yürütücülerinde aynı çıktıları verir ve önbellek girdileri bu üçü arasında paylaşılır.

En yaygın hata, Bazel'i çalıştıran makinede algılanan bir araç zinciridir. Bazel daha sonra `/Library/Java/...` gibi yolları işaret eden komutlar gönderir, `/opt/homebrew/...` veya `~/.cargo/bin/rustc` ve eylem uzaktan "No such file or directory" hatasıyla başarısız olur. Başarısız **Günlükler** ve **Komut** eylemin kartları ilgili yolu gösterir.

#### Bazel'i Linux'tan çalıştırın veya yürütme platformunu bildirin {#remote-execution-platform}

Bazel, varsayılan olarak Bazel'i çalıştıran makine olan yürütme platformu için araç zincirlerini seçer. Tuist Linux çalıştırıcısı gibi bir Linux x86_64 makinesinden bu zaten yürütücülerle eşleşir. macOS veya arm64 bir makineden bir Linux x86_64 platformu bildirin ve kaydedin:

```starlark
# BUILD.bazel at the workspace root
platform(
    name = "tuist_linux_x86_64",
    constraint_values = [
        "@platforms//os:linux",
        "@platforms//cpu:x86_64",
    ],
)
```

```bash
# .bazelrc
build --extra_execution_platforms=//:tuist_linux_x86_64
```

Bu platformda `exec_properties` ayarlamayın. Kurulum, yürütücünün özelliklerini, imajı da dahil olmak üzere `--remote_default_exec_properties` ile iletir ve Bazel bunları yalnızca hiçbir özellik ayarlamamış platformlar için kullanır.

#### C ve C++ {#remote-execution-cc}

Bazel'in otomatik yapılandırılmış C++ araç zinciri, Bazel'i çalıştıran makinede bulduğu derleyiciyi kullanır. `/usr/bin` içinde GCC bulunan bir Linux x86_64 makinesinde bu uzaktan da çalışır, ancak yerel ve uzak ortamlarda farklı derleyici sürümleri farklı çıktılar verir, bu nedenle önbellek isabetleri düşer. Hermetik bir LLVM araç zinciri her iki sorunu da çözer:

```starlark
# MODULE.bazel
bazel_dep(name = "toolchains_llvm", version = "1.14.0")

llvm = use_extension("@toolchains_llvm//toolchain/extensions:llvm.bzl", "llvm")
llvm.toolchain(llvm_version = "19.1.7")
use_repo(llvm, "llvm_toolchain")

register_toolchains("@llvm_toolchain//:all")
```

#### Rust {#remote-execution-rust}

Yürütücülerde `rustc` bulunmaz. `rules_rust`, kaydettiği her yürütme platformu için Rust araç zincirini indirir; bu nedenle bir sürümü sabitleyin ve araç zincirlerini kaydedin:

```starlark
# MODULE.bazel
bazel_dep(name = "rules_rust", version = "0.76.1")

rust = use_extension("@rules_rust//rust:extensions.bzl", "rust")
rust.toolchain(
    edition = "2021",
    versions = ["1.90.0"],
)
use_repo(rust, "rust_toolchains")

register_toolchains("@rust_toolchains//:all")
```

Büyük crate'lerin Rust derlemeleri varsayılan yürütücünün belleğinden daha fazlasına ihtiyaç duyabilir. Bir eylem yetersiz bellek hatasıyla başarısız olursa, o hedef için daha büyük bir yürütücü kullanın; bkz. [Yürütücü boyutları](#executor-sizes).

#### Java ve Kotlin {#remote-execution-java}

Yürütücülerde JDK bulunmaz. Varsayılan olarak Bazel, Java'yı Bazel'i çalıştıran makinede kurulu olan JDK (`local_jdk`) ile derler ve çalıştırır; bu uzaktan mevcut değildir. Bunun yerine Bazel'in indirdiği JDK'lardan birini kullanın:

```bash
# .bazelrc
build --java_language_version=21
build --java_runtime_version=remotejdk_21
build --tool_java_language_version=21
build --tool_java_runtime_version=remotejdk_21
```

#### Herkes için etkinleştirmeden önce bir derlemeyi kontrol edin {#remote-execution-check}

Uzak yürütme ile bir tam derleme çalıştırın, ardından aynı derlemeyi tekrar çalıştırın. İlk derleme, her eylemin uzaktan çalışıp çalışamayacağını gösterir; başarısız bir eylemin sayfası komutu ve eksik yolu gösterir. İkinci derleme neredeyse tamamen önbellek isabetlerinden oluşmalıdır. İkinci derlemede çok fazla ıskalama olması, eylemlerin girdilerinde veya ortamında derlemeler arasında bir şeylerin değiştiği anlamına gelir; örneğin Bazel'i çalıştıran makinede bulunan bir araç veya `--action_env` aracılığıyla iletilen bir ortam değişkeni..

### Limitler ve faturalandırma {#limits-and-billing}

Bir hesabın limitleri, uzak eylemlerinin aynı anda tutabileceği vCPU ve bellek miktarını sınırlar:

| Plan | vCPU | Bellek |
| --- | --- | --- |
| Air | 8 | 16 GB |
| Pro ve Enterprise | Başlangıçta 16, 64'e kadar büyür | Başlangıçta 32 GB, 128 GB'a kadar büyür |

Pro ve Enterprise planlarında, eylemler birkaç saniyeden fazla beklediğinde limitler kendi kendine büyür ve bu işlem saatte en fazla bir kez gerçekleşir, böylece büyüyen ekibin istekte bulunmasına gerek kalmaz. Derlemeleriniz 64 vCPU'da kuyrukta beklemeye devam ediyorsa, [bizimle iletişime geçin](mailto:contact@tuist.dev) hesap tanıtıcınızla ve derlemelerinizin aynı anda kaç eylem çalıştırdığıyla birlikte.

Uzak yürütme süresi, Linux yürütücü süresi gibi yürütücünün boyutuna göre faturalandırılır ve aynı ücretsiz aylık dakikaları paylaşır. Bir Air hesabı bunları kullandıktan sonra, uzak eylemleri bir sonraki aya veya bir yükseltmeye kadar başarısız olur; bu arada yerel olarak derlemek için kurulumu `--remote-execution` olmadan çalıştırın.

### Yürütücü boyutları {#executor-sizes}

Eylemler varsayılan olarak 4 GB bellek ve 2 vCPU kullanır. Daha küçük veya daha büyük bir VM istemek için `tuist-memory-gb` yürütme özelliğini ayarlayın:

| `tuist-memory-gb` | Bellek | vCPU | Çalışma alanı diski |
| --- | --- | --- | --- |
| `2` | 2 GB | 1 | 30 GB |
| `4` (varsayılan) | 4 GB | 2 | 30 GB |
| `8` | 8 GB | 4 | 30 GB |
| `16` | 16 GB | 8 | 30 GB |

Örneğin, bu **sonra** şu `try-import` satırında `.bazelrc` varsayılan olarak 8 GB istemek için:

```text
build --remote_default_exec_properties=tuist-memory-gb=8
```

Tek bir hedef için, bunun yerine Bazel kuralında `exec_properties = {"tuist-memory-gb": "8"}` kullanın. Yalnızca `2`, `4`, `8` ve `16` desteklenir. `2` aynı sınırlar içinde aynı anda iki kat daha fazla eylem çalıştırır, ancak büyük derleyici ve bağlayıcı adımlar bu durumda bellek yetersizliği yaşayabilir; bu hedefleri `4` veya daha yüksek bir değere geri ayarlayın. Daha büyük eylemler, hesabın ayrılmış vCPU ve bellek sınırlarından orantılı olarak daha fazla tüketir ve aynı anda çalışabilecek sayıyı azaltır. Bir şekil her iki sınıra da uymalıdır. Oluşturulan `--jobs` varsayılan şekli kullanır; daha büyük şekiller istediğinizde gerekirse bunu geçersiz kılın.

Yürütücüler şu anda Tuist'in Linux amd64 imajını kullanıyor. Özel konteyner imajları, farklı yürütme işletim sistemleri ve mimarileri, kalıcı eylem çalışanları ve kendi yürütücülerinizi kullanma seçenekleri kurulum aracılığıyla yapılandırılamaz. Geçerli imajı ve uç noktayı edinmek için kurulumu yeniden çalıştırın. Yürütücünün derleme ortamı değiştiğinde, uzaktan eylemler `tuist bazel setup --remote-execution` komutunu yeniden çalıştırmanızı isteyen bir mesajla başarısız olur; her işte kurulumu çalıştıran CI yeni imajı otomatik olarak kullanır.

### Çalışan eylemler ve kullanım {#running-actions-and-usage}

Projenin **Uzak yürütme** sayfası şu anda neyin çalıştığını ve daha önce neyin çalıştığını gösterir:

- **Çağrılar** kısmı öncelikle çalışan Bazel çağrılarını listeler, her beş saniyede bir yenilenir ve her birinin ne kadar süredir çalıştığını, kaç uzak eyleminin çalışıp kuyruğa alındığını gösterir. Bir çağrı, Kura hedef kalıplarını aldığında görünür ve tamamlanma raporu gelene kadar kalır. Birini açtığınızda **Çalıştırmalar**: kısmında önce bir VM'de çalışan veya VM bekleyen uzak eylemleri, ardından en son tamamlanan 50 eylemi sonuçlarıyla (Başarılı, Önbellekte, Başarısız veya Hata) birlikte gösterir; her birinin mnemonic değeri, hedefi, makine boyutu ve o ana kadarki süresi yer alır. Yeni bitmiş bir eylem, kaydı gelene kadar bir dakikaya kadar **Tamamlanıyor** olarak görünür. Her satır eylemin sayfasını açar; eylem hala çalışıyorken sayfa durumunu, makinesini ve digest değerini gösterir ve bittiğinde tam kaydı yükler. Yürütme ağ geçidinin önceden hazırladığı bir VM'de çalıştırdığı eylemler, çalıştıkları sürece listelenmez; bitenler arasında görünürler. Listeyi ararken veya filtrelerken çalışan çağrılar gösterilmez.
- **Analitik** seçili dönem için **Çalıştırmalar** ve **Toplam yürütme süresi** ile başlar; önceki döneme göre değişiklikleri ve zaman içindeki bir grafiği içerir. Toplam yürütme süresi, her eylemin yürütücüsünün VM'sinde ne kadar çalıştığıdır; buna girdileri getirme ve çıktıları yükleme dahildir ancak kuyruğa alma veya VM hazırlama dahil değildir. Bu, **Kullanım** sayfasının faturalandırdığı süredir. Önbellekten sunulan sonuçlar yürütme sayılmaz.

Aynı verilere `GET /api/projects/{account_handle}/{project_handle}/remote-execution/activity` ve `GET /api/projects/{account_handle}/{project_handle}/remote-execution/usage` (isteğe bağlı `from` ve `to`, varsayılan olarak son 30 gün ve en fazla 366 günü kapsar) ve `get_remote_execution_activity` ve `get_remote_execution_usage` MCP araçlarından ulaşılabilir.

### Uzak eylem zamanlamaları {#remote-action-timings}

sayfasının geri kalanı ve **Analitik** ve **Çağrılar** tablosu, kaydedilmiş uzak aşamaları olan eylemleri kapsar: önceki döneme göre değişikliklerle birlikte ortalama ve p50/p90/p99 kuyruk ve yürütme süreleri, trend grafikleri ve her çağrının aşama zamanlamalarına bağlantılar. Tarihe göre filtreleyin (en fazla 90 gün). Çağrılar tablosu her çağrının ortalama, p50 ve p90 yürütme süresini gösterir. Komut, hedef veya çağrı kimliğine göre arayın; duruma, komuta, hedeflere veya uzak eylem sayısına göre filtreleyin ve Çağrı hariç herhangi bir sütuna göre sıralayın. Arama ve tablo filtreleri yalnızca çağrılar tablosuna uygulanır, analitiğe değil.

Bir çağrının **Uzak yürütme** sekmesini açarak **Çalıştırmalar**, kısmında, uzak eylemlerini süreye (en uzun önce) veya başlangıç zamanına göre sıralanmış halde görebilirsiniz: her uzak eylem için bir satır, profile göre başlangıç zamanı, süresi ve kuyruk, girdi-getirme, yürütme ve çıktı-yükleme sürelerine bölünmüş, sayfadaki en uzun eyleme göre ölçeklendirilmiş bir çubuk. Her aşamanın süresi için bir çubuğun üzerine gelin. Tablo, yüklenen Bazel profillerini kullanır ve sunucu aşamalarını yalnızca aynı profil iş parçacığındaki belirgin bir eylemle ilişkilendirir.

Eksik zamanlamalar **Kaydedilmedi**, anlamına gelir, sıfır değil. Eski profiller, eksik eylem aralıkları ve Bazel tarafından atlanan kısa aşamalar, uzak çalışma gerçekleşmiş olsa bile tabloyu boş bırakabilir. Kaydedilen yeniden denemeler her eylem içinde toplanır. Sunucu meta verileri önbelleğe alınmış bir sonucu tanımlayabilir, bu nedenle bu zamanlamalar ne yeni bir yürütmenin kanıtıdır ne de faturalandırılabilir kullanım. İstemci girdi yüklemeleri ve yerel olarak yürütülen çıktıların yüklemeleri çıktı yükleme süresinden hariç tutulur.

Aynı verilere build-step REST uç noktasından `remote_execution=true` ve `list_bazel_build_steps` / `get_bazel_build_step` MCP araçları. Zamanlamalar, profil adımlarıyla birlikte 90 gün boyunca saklanır.

### Uzak bir eylemi incele {#inspect-a-remote-action}

Tuist yürütücüsü bir eylemi kaydettiğinde, çağrının **Uzak yürütme** sekmesi eylemin sayfasına bağlanır. **Genel Bakış** durumu ve çıkış kodunu, kuyruk, girdi çekme, yürütme ve çıktı yükleme sürelerini, eylemin zamanlanıp zamanlanmadığını veya çağrı için kiralanan bir çalışanda mı çalıştığını, çalışanı, belleği, zaman aşımını ve eylem özetini gösterir. Başarısız bir eylem ayrıca bir **Hatalar** kartı alır: dosyaya göre gruplandırılmış standart hatasında tanınan derleyici hataları (Clang, GCC, Swift, javac, Go ve rustc biçimleri) veya hiçbiri tanınmadığında çıkış kodu ve standart hatasının sonu. **Günlükler** satır numaralı tek bir günlükte, hata satırlarını vurgulayarak standart çıktıyı ve ardından standart hatayı gösterir. Bir CI iş günlüğü gibi sonunda açılır ve **Önceki satırları yükle** geriye doğru sayfa atar. Bir kayıt her akışın ilk 16 KiB'lik kısmını saklar; yürütücü ayrıca daha uzun bir akışı bütün halinde bir çalıştırma artefaktı olarak depolar, bu nedenle günlük ve **Hatalar** kartı çıktının tamamını kapsar. 16 MiB'yi aşan bir akış yalnızca ilk 16 KiB'lik ve son 16 MiB'lik kısmını saklar. Günlükteki bir işaret, baytların nerede ve neden eksik olduğunu gösterir: çok uzun bir akıştan atlanmış veya depolanmamış, örneğin kopyanın süresi dolmuş olabilir. **Komut** kartı **Genel Bakış** komut satırını gösterir;  **Kopyala** kopyalar; çalışma dizinini ve çıktı yollarını ve daraltılmış bölümlerdeki ortam ve platform özelliklerini gösterir.

Adlarında `TOKEN`, `SECRET`, `PASSWORD` veya `KEY`, ve bu şekilde adlandırılmış bayrakların değerleri şu şekilde gösterilir `****`. Kayıtlar en iyi çabadır: bağlantısı olmayan bir satır, eylemin yerel olarak çalıştığı anlamına gelmez, çıktısıyla hiçbir kaydın net olarak eşleşmediği anlamına gelir. Kayıtlar 90 gün boyunca saklanır. REST uç noktaları `GET /api/projects/{account_handle}/{project_handle}/bazel/invocations/{invocation_id}/remote-actions` ve `.../remote-actions/{operation_id}` ve `list_bazel_remote_actions` / `get_bazel_remote_action` MCP araçları aynı kayıtları döndürür; `.../remote-actions/{operation_id}/logs/{stdout|stderr}` ve `get_bazel_remote_action_log` günlükleri bayt aralığına göre okur. Depolanan günlük kopyaları çalıştırma artefaktlarıdır ve planın çalıştırma artefaktı penceresiyle birlikte sona erer.

## Derleme içgörüleri {#build-insights}

Varsayılan olarak, `tuist bazel setup` ayrıca tamamlanan komutların **Çağrılar** panosunda görünmesini sağlar. Bkz. <.localized_link href="/guides/features/build-insights/bazel">Bazel derleme içgörüleri</.localized_link> panonun neleri gösterdiğini ve özel meta verilerin nasıl ekleneceğini açıklar.

Yalnızca uzak önbelleği istiyor ve derleme olayı akışını göndermemeyi tercih ediyorsanız, şu şekilde devre dışı bırakın:

```bash
tuist bazel setup --no-build-insights
```

## Sürekli tümleştirme {#continuous-integration}

CI'yı aşağıdaki  <.localized_link href="/guides/server/authentication#continuous-integration">Kimlik Doğrulama kılavuzundaki </.localized_link>, ardından  `tuist bazel setup` checkout adımı sırasında bir kez çalıştırın, böylece  `.bazelrc.tuist` runner için doğru bölgeyi yansıtır.  <.localized_link href="/guides/integrations/continuous-integration">Sürekli Entegrasyon kılavuzuna </.localized_link> sağlayıcıya özgü örnekler için bakın.

## Veri saklama {#data-retention}

Tuist, uzak önbellek gözlemlerini 90 gün boyunca saklar.  <.localized_link href="/guides/server/data-retention">veri saklama</.localized_link> ilkesinin tamamı için bakın.
