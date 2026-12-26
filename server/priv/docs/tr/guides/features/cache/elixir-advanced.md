---
title: Gelişmiş Elixir önbellek yapılandırması
titleTemplate: ":title · Önbellek · Kılavuzlar · Tuist"
description: Ek derleme girdilerini, bağımlılık seçimini ve taşınabilir yeniden kullanımı yapılandırın.
---

# Gelişmiş Elixir önbellek yapılandırması

Şununla başlayın: <.localized_link href="/guides/features/cache/elixir">Elixir önbellek kurulum kılavuzu</.localized_link>.
Aşağıdaki seçenekler yalnızca projenizde ek derleme
girdileri, bağımlılık istisnaları veya farklı checkout yolları olduğunda gereklidir.

## Bağımlılıkları seçin

`cache: true` desteklenen bağımlılıkları otomatik olarak önbelleğe alır. Bir anahtar kelime listesi de
aynı otomatik seçime sahiptir, isteğe bağlı geçersiz kılmalarla:

```elixir
cache: [exclude: [:a_dependency_with_compile_time_side_effects]]
```

Önbelleğe almayı bunun yerine belirli bağımlılıklarla sınırlamak için:

```elixir
cache: [dependencies: [:nimble_options, :nimble_parsec]]
```

`dependencies: :all` desteklenen tüm bağımlılıkları açıkça seçer;
`dependencies: []` hiçbirini seçmez. `exclude:` her iki seçimin de önüne geçer.
Atlanması `cache`, veya şuna ayarlanması: `false` veya `nil`, önbelleğe almayı devre dışı bırakır.

Desteklenen bağımlılıklar Hex veya Git üzerinden çekilir ve standart Mix
derleyici hattını Elixir/Erlang kaynaklarıyla veya rebar3'ün sıradan saf-BEAM
derlemesiyle kullanır. Mix bağımlılıkları, yukarı akış
bağımlılıkları rebar3 kullandığında da yapıları yeniden kullanabilir. Rebar yapılandırması, kaynak/üstbilgi dosyaları ve rebar3
yürütülebilir dosyasının parmak izi anahtarlara katılır. Paketlenmiş `ebin/*.app` üstveri ve
pasif Makefile'lar da desteklenir. Rebar yapılandırma betikleri zaten
aramadan önce Mix tarafından değerlendirilmiştir; kaynakları ve etkili yapılandırmaları
anahtarlara girer. Uygulama kaynak betikleri (`*.app.src.script`) daha sonra
rebar3 tarafından değerlendirilir ve derleme eklentileri ile
derleme kancaları gibi denetlenmiş bir derleyici sözleşmesi gerektirir. Eksik bir rebar3 başlatıcısı, parmak izi alınmadan önce
Mix'in normal yükleyicisi kullanılarak kurulur; soğuk çalışanların hala bu yükleyiciye erişimi olması gerekir.

Özel izleyiciler, kaynak sembolik bağlantıları, umbrella kökleri ve yerel
bağımlılıklar içeren zincirler normal şekilde derlenir. Tuist'in kendi önyükleme bağımlılıkları da
soğuk çalışanlarda normal şekilde derlenir. Yapısal uygunluk, keyfi
derleme kodunun yalıtılmış olduğunu kanıtlamaz.

## Ek girdileri bildir

Kaynak ağaçları, kilitli bağımlılık kimlikleri, yukarı akış kaynakları, BEAM'ler ve kaynaklar,
bağımlılık çalışma zamanı/isteğe bağlı/uygulama bayrakları, çözümlenmiş uygulama üstverisi,
açık etkili uygulama yapılandırması, derleyici seçenekleri (lexer
ve parser seçenekleri dahil), Mix ortamı
ve hedefi ile araç zinciri kimliği otomatik olarak dahil edilir. Bağımlılığa özgü
`env:` ve `system_env:` anahtarı girin ve yapılandırma bu anahtar altında değerlendirilir
ortamında. Uygulama varsayılanları VM yükleme durumu aracılığıyla değil, kaynak girdileri aracılığıyla sağlanır.

Kaynak dizininin dışındaki dosyaları veya ek
derleme zamanında ortam değişkenlerini okuyan bağımlılıklar için bu girdileri tanımlayın:

```elixir
cache: [
  inputs: ["schemas", "config/compiler-input.json"],
  env: ["YOUR_COMPILER_OPTION"]
]
```

Elixir makroları ve modül gövdeleri keyfi dosyaları, ortamı, ortam
kod yollarını, ağ yanıtlarını ve zamanı okuyabilir. Tuist bu okumaları otomatik olarak algılamaz.
Bu okumaları. Tanımlanmamış girdileri değiştirmek güncel olmayan çıktılar üretebilir. Hariç tutun
zamana/ağa bağımlı derlemeye sahip olan veya her derlemede çalışması gereken yan etkileri bulunan bağımlılıkları
her derlemede yürütün; kullanın `dependencies:` denetlenmiş bir bağımlılık izin listesi olarak
daha sıkı kontrole ihtiyacınız olduğunda.

Standart derleyici/çalışma zamanı değişkenleri (`ERL_COMPILER_OPTIONS`, `ELIXIR_ERL_OPTIONS`,
`ERL_AFLAGS`, `ERL_FLAGS`, `ERL_ZFLAGS`, `SOURCE_DATE_EPOCH`, `ERL_LIBS`, `MIX_PATH`
ve `MIX_ARCHIVES`) otomatik olarak yakalanır. Araç zinciri kimliği şunları içerir
Elixir derlemesi, mevcut olduğunda tam OTP sürümü, ERTS, derleyici bayt kodu, işletim sistemi/sürüm, 
mimari, sözcük boyutu ve bayt sırası. Etkin bağlam her aramadan önce yakalanır.
her arama. Bağımlılık başına girdi modelleri, tek bir hazırlık aşamasında arama planlaması için paylaşılabilir;
derleme planı temizler ve geri yükleme
yüklü uygulamanın kayıtlarını geçersiz kılar. Aşamalı kurulum ve yayınlama her zaman
arama planını yeniden kullanmadan yeni girdileri kontrol eder. Bir arama ıskalaması da yeni bir
anahtarı derlemeden önce yakalar. Değişen girdiler, kurmak yerine aşamalı bir isabeti reddeder
daha önceki girdiler için derlenmiş kod.

Anahtarlar deterministik terim kodlaması ve sıralı dosya sistemi geçişi kullanır. Sırasız
oluşturucu tanımlamaları ve tanımlanan girdi kümeleri sıralanır ve yinelenenler temizlenir; sıralı
derleyici seçenekleri sırasını korur. Dosya içerikleri, adları, çalıştırılabilir bitleri ve
eksik yollar önemlidir, dosya sistemi zaman damgaları değil. Dosya tanımlamaları
sahiplik, zaman damgaları veya diğer dosya sistemi meta verilerini modellemez; şunlardan türeten oluşturucuları
bu değerlerden çıktı türetenleri hariç tutun. Yukarı akış derleyici manifestleri
artımlı defter tutumu olarak hariç tutulur; içeriklerini kasıtlı olarak okuyan kod
onları ek girdiler olarak tanımlamalıdır. Regex yapılandırması kaynağını ve
seçeneklerini kullanır; VM yerelinde derlenmiş referansları asla kullanmaz. Diğer saydam olmayan çalışma zamanı değerleri
önbelleklemeyi atlar. Güncellenmiş anahtar modelleri, bir geçiş işlemi olmadan eski girdileri geçersiz kılar.

Deterministik anahtar kodlaması, deterministik derleyici çıktısından ayrıdır. Eğer
yakın Elixir sürümlerinde aksi takdirde özdeş olan derlemeler arasında yukarı akış BEAM meta verileri değişirse,
şunu ayarlamayı düşünün `ERL_COMPILER_OPTIONS='[deterministic]'` şundan önce
SDK önyüklemesi, tohumlama ve önbellek tüketiminden önce. Bunu mevcut tüm derleyici
seçenekleriyle birleştirin ve ayarı değiştirirken bağımlılık çıktılarını bir kez yeniden derleyin. SDK
onu otomatik olarak ayarlamaz; tam değeri anahtarın bir parçası olarak kalır. Tamamla
yukarı akış baytları hala hashlenir, normalleştirilmez veya sıyrılmaz. Bu bir
çapraz çekme veya keyfi derleyici yeniden üretilebilirlik garantisi değildir. Derleyici seçeneği
kaynak/seçenekleri şuradan da atlar: `module_info(:compile)`, bu nedenle kapsamı,
hata ayıklama ve kaynak keşif araçlarını benimsemeden önce doğrulayın. Derleyici bayrakları
Sırasız derleme zamanı üreteçleri düzeltildi. SDK, Mint 1.12.0 veya daha yeni sürümleri gerektirir,
güvenlik düzeltmeleri için. Mint 1.10 ve sonraki sürümler, HTTP/2 çerçeve işlevlerini oluşturmak için kullanılan haritaları sıralar; daha eski
Mint kilit girdilerini SDK'yı yükseltirken güncelleyin. Diğer bağımlılıklar ve derleyici geçişleri
şu etkin olsa bile hâlâ değişken bootstrap BEAM'leri üretebilir: `deterministic` etkin.

Lexer ve ayrıştırıcı çıktıları, ancak olmadıklarında türetilmiş dosyalar olarak değerlendirilir
kilitli Git ağacında veya Hex paket dosya manifestinde. Gönderilen `.erl` dosyaları ve
şeffaf olmayan dizin/alt modül içerikleri sıradan girdiler olarak kalır; yeniden oluşturulan gönderilen
dosyalar aynı sahneleme sonrası girdi uzlaştırmasından geçmelidir. Oluşturucu şablonları
OTP'nin `parsetools` araç zinciri kimliğine de girer. Bağımlılık kaynak
çekimlerini eşzamanlı derlemeler arasında yalıtılmış tutun: oluşturucular ve yerel derleyiciler
şuraya yazabilir `deps/`. İç içe geçmiş/özel rebar oluşturucu düzenleri hâlâ bir
denetlenmiş `generated` bildirimine ihtiyaç duyabilir.

## Yerel ve özel derleyiciler

Denetlenmiş bir Mix, rebar3 veya Make derleyicisi için, bağımlılık başına bir sözleşme bildirin:

```elixir
cache: [
  builders: [
    bcrypt_elixir: [
      platform: "build-image@sha256:YOUR_IMMUTABLE_IMAGE_DIGEST",
      outputs: ["priv/bcrypt_nif.so"],
      tools: ["cc", "make"],
      env: ["YOUR_BUILDER_OPTION"]
    ]
  ]
]
```

`platform` uyumlu yerel derleme ortamını tanımlar. Değiştirilemez bir
görüntü/araç zinciri kimliği kullanın; derleyicileri, SDK'ları, sistem başlıklarını ve paylaşılan
kütüphaneleri kapsayan, şu gibi yeniden kullanılabilir bir etiket değil `linux`. Elixir/OTP ve olağan
platform kontrolleri hâlâ geçerlidir. Bu, derleyicinin açık bir denetimidir, yerel girdilerin veya gerekli yan etkilerin
otomatik keşfi değildir. Geçersiz açık
derleyici sözleşmeleri, sessizce önbelleğe almayı devre dışı bırakmak yerine harekete geçirilebilir bir yapılandırma hatası
oluşturur.

`outputs` bağımlılığın uygulama derleme
dizinine göreli olarak gerekli yolları listeler. Çalışma zamanında gereken gerçek kütüphaneleri/yürütülebilir dosyaları listele. Eksik
çıktılar, Mix BEAM'leri
güncel olarak değerlendirirse bile geri yüklemeyi veya derlemeyi tetikler; eksik anlık görüntüler reddedilir. Ek ortam
değişkenlerini derleyicinin `env` ve harici dosyaları/dizinleri onun
`inputs`, tüketen projeye göreli olarak bildirin. Yerel anahtarlar otomatik olarak
şunlar gibi standart derleme ortamı değişkenlerini içerir: `PATH`, `CC`, `CXX`, `CFLAGS`,
`LDFLAGS`, `SDKROOT` ve `RUSTFLAGS`, bağımlılığın etkin `system_env`
geçersiz kılmalarını kullanır. Çözümlenmiş Mix proje yapılandırması da oluşturucu anahtarlarına dahil olur.
Bağımlılığın kendi `mix.exs`, yakalanmış bir derleme
takma adları, o dosyanın baytları zaten bir girdi olduğu için isimleriyle dahil olur; diğer
fonksiyon değerli yapılandırmalar önbelleğe alınamaz.

İsteğe bağlı `tools` adları, o etkin `PATH`; göreli araç yolları
bağımlılık kaynak dizinine göredir. Çalıştırılabilir dosya baytları ve çözümlenmiş
yolları anahtara dahil olur ve kullanılamayan bildirilmiş araçlar önbelleği atlar. Bir başlatıcı veya
derleyici sarmalayıcı parmak izi SDK'larını, alt süreçlerini veya sistem
kütüphanelerini kapsamaz: değişmez `platform` ve ek `inputs` bunları kapsamalıdır.
`MAKEFLAGS` birebir korunur çünkü özel oluşturucular onu okuyabilir. Devralınan
GNU make iş sunucusu tanımlayıcıları bu nedenle
çalıştırmalar arasında güvenli önbellek ıskalamalarına neden olabilir; bu değerlerin anahtardan kaldırıldığını varsaymak yerine yalıtılmış bir önbellek işinde kararlı derleme bayrakları kullanın.
değerler anahtardan kaldırılır.

Bazı oluşturucular `deps/` yerine yalnızca `_build/`altında dosyalar oluşturur. Bu
yollarını, o bağımlılığın kaynak dizinine göre `generated`içinde listeleyin, örneğin
`generated: ["priv/native"]`. Yalnızca bu oluşturulan yollar kaynak
girdilerinden hariç tutulur. Orijinal kaynakları veya kaynak dosyaları hariç tutmayın: bunlar
girdi olarak kalmalıdır. Yollar gerçek değerlerdir, glob veya dizin geçişi içermez. Sözleşme, platform,
ek girdiler, ortam değerleri ve herhangi bir özel bağımlılık derleme komutu
hepsi anahtarlara dahil olur. `compile: false` derlemeden muaf tutma seçeneği olarak kalır;
bu tür bağımlılıklar ne önbelleğe alınır ne de raporlanır.

Denetlenen anlık görüntüler, kaynak destekli `ebin`, `priv`, `include` ve `src`
kaynaklarını geri yüklenen uygulamaya dahil eder. Yerel kütüphaneler, port çalıştırılabilir dosyaları,
üst bilgiler ve oluşturulan kaynaklar bu nedenle bağımlılık kaynaklarını
değiştirmeden soğuk bir checkout'tan sağ çıkar. Çalıştırılabilir dosya modları ve içerilen göreli
kaynak sembolik bağlantıları korunur; kaçan, mutlak ve döngüsel bağlantılar reddedilir.
Tüm yukarı akış uygulama kaynakları, sıradan
`priv` kaynakları ve özel çıktı dizinleri dahil olmak üzere aşağı akış anahtarlarına dahil olur; bu yalnızca yerel kütüphaneler veya BEAM'ler için değil, tümünü kapsar.
Üretici kaynak yollarını doğrudan okuyan kodlar yeniden konumlandırılmaz; şunlara sahip yapı oluşturucular
uygulama artefaktı dışındaki zorunlu yan etkiler hâlâ bu adımlara ihtiyaç duyar.

### Yerel olmayan yapı oluşturucular

Bazı özel derleme adımları yerel bir araç zinciri çalıştırmaz: bir dosyayı kopyalayan bir takma ad
paketin zaten sunduğu, çalıştıran `mix format` biçimlendirilmiş kaynaklar üzerinde veya bir
boş dizin, bir uygulama kaynak betiği, yalnızca bir
belge sağlayıcı ekleyen veya bir
paket içindeki sağlama toplamı dosyasına göre doğrulanan önceden derlenmiş NIF indirmesi. Bunları `native: false` yerine
`platform`:

```elixir
cache: [
  builders: [
    phoenix: [native: false, outputs: []],
    lumis: [
      native: false,
      outputs: ["priv/native"],
      generated: ["priv/native"],
      env: ["LUMIS_BUILD", "LUMIS_USE_LEGACY_ARTIFACTS", "TARGET_ARCH", "TARGET_OS"]
    ]
  ]
]
```

Bu anahtarlar `PATH` ve diğer yerel derleme değişkenlerini hariç tutar, böylece
farklı imajlara ve araç zinciri konumlarına sahip makineler artefaktları paylaşır. `tools` ve
`platform` kabul edilmez. Geri kalan her şey hâlâ geçerlidir: kaynaklar,
bağımlılığın çözümlenmiş yapılandırması ve derleme takma adları, Elixir/OTP ve
işletim sistemi ailesi anahtarda kalır ve `outputs`, `generated`, `env` ve
`inputs` yukarıdakiyle aynı anlama gelir. Adımın okuduğu her değişkeni tanımlayın, örneğin
önceden derlenmiş bir NIF varyantını seçen veya kaynak derlemesini zorlayanlar.
Şuraya yazan bir adım `deps/` bu yolları `generated`içinde listelemelidir. Değişen
kaynaklar hâlâ derlemeden sonra yakalanır. Kullan `native: false` yalnızca
çıktısı yerel bir araç zincirine bağlı olmayan bir adım için; bir derleyici çalıştığında bir
`platform` sözleşmesi kullanın.

Girdileri ve çıktıları denetlenene kadar özel yapı oluşturucuları hariç tutun. Bir
sözleşmesi soğuk SDK önyükleme derlemesini, 64 MiB artefakt
sınırını veya uyumlu bir derleme ortamı ihtiyacını ortadan kaldırmaz.

## Checkout yolları arasında yeniden kullanım

Checkout yolları varsayılan olarak anahtarlara dahil edilir. Bağımlılıklarınız
üretici yollarına bağlı değilse, farklı checkout konumları arasında yeniden kullanımı etkinleştirin:

```elixir
cache: [portable: true]
```

Checkout yolunu içeren yapılandırılmış değerler, örneğin
`__DIR__` içinde `config/config.exs`, taşınabilir anahtarları değiştirmez. Şurası da
Elixir araç zincirinizin kurulu olduğu yer de değiştirmez: arşivler ve rebar3 içeriklerine göre sayılır.
Yapı oluşturucu anahtarları `PATH`, adı bildirilen `tools` adına ve baytına göre
bulundukları konumdan ziyade, ve diğerinin içindeki checkout yolunu değiştirir
yerel derleme değişkenleri. Aynı araçlarla derlenen yerel bir bağımlılık
aynı `platform` bu nedenle başka bir makinede anahtarını korur. Aşağı yöndeki
bağımlılıklar da yerel çıktılar bayt düzeyinde aynı olduğunda anahtarları paylaşır, bu da
mutlak yolları kaydeden derleyici hata ayıklama bilgileri tarafından engellenir.

Önbelleğe alınan BEAM'ler, üretici hata ayıklama/kaynak yollarını ve derleme zamanı `__DIR__`,
`__ENV__.file` ve `File.cwd!()` değerlerini korur. Taşınabilir yeniden kullanım bunları yeniden yazmaz.
Kaynak bağlantıları mevcut kaynak checkout'una işaret eder. Yukarı yöndeki BEAM baytları da
anahtarları etkiler ve yollar gömebilir, bu nedenle yeniden kullanım yukarı yöndeki
kapanışını bağımsız olarak yeniden derlemek yerine aynı önbellekten geri yüklemeyi gerektirebilir.

## Depolama ve erişim

| Seçenek | Varsayılan | Amaç |
| --- | --- | --- |
| `remote` | `true` | Yerel bir ıskalamadan sonra paylaşılan uzak önbelleği kullan. |
| `upload` | `true` | Yeni paketleri uzaktan yayımla. `false` hala okumalara ve yerel anlık görüntülere izin verir. |
| `path` | Tuist'nin önbellek dizini, şunun altında `mix/dependencies/v1` | Farklı bir yerel depo seç. |
| `endpoint` | Otomatik olarak keşfedilir | Hesabın HTTPS REAPI uç noktasını geçersiz kıl. |

`upload: false` istemci davranışını kontrol eder, yetkilendirmeyi değil. Proje önbelleği
izinleri sunucu tarafından zorlanır. Yalnızca
proje önbelleğini okuyabilen kimlik bilgileri yüklemeleri otomatik olarak atlar. Proje `endpoint:` seçenekleri ve keşfedilen
uç noktalar HTTPS gerektirir, loopback hariç (`localhost`, `127.0.0.1`, `::1`)
geliştirme uç noktaları.

Boş olmayan bir `TUIST_CACHE_ENDPOINT` her ikisini de geçersiz kılar `endpoint:` ve keşif. Barındırılan
çalıştırıcılar bunu küme içi özel önbelleklerine erişmek için kullanır. Bu operatör kontrollü
ortam geçersiz kılma ayrıca loopback olmayan ana makinelerde HTTP'ye de izin verir. HTTP,
proje kapsamındaki önbellek belirtecini ve yapıları şifrelemeden gönderir, bu nedenle yalnızca güvenilir
ağda kullanın. Geçersiz bir geçersiz kılma, keşif denemeden yerel anlık görüntülere geri döner.

Yerel anlık görüntüler ve uzak paketler 64 MiB ile sınırlıdır; daha büyük
yapılar önbelleğe alınmadan derlenir. Yerel depoda otomatik bir tahliye yoktur;
gerektiğinde içeriğini kaldırın. Uzak yapılar Kura'nın mevcut saklama,
tahliye ve proje temizleme kurallarını kullanır.

> [!IMPORTANT]
> Derleyici bildirimleri ve BEAM'ler üretici yollarını ve derleme zamanı değerlerini gömebilir,
> gizli anahtarlar dahil. Proje önbelleği okuyucuları bu yapılara erişebilir. Önbellek
> yazarları güvenilir kod üreticileridir: sağlama kontrolleri bozulmayı algılar, kötü niyetli
> çalıştırılabilir BEAM'leri algılamaz. Önbellek yazma kimlik bilgilerini güvenilmeyen
> PR işlerine açmayın veya bu kimlik bilgileri erişilebilir durumdayken güvenilmeyen bağımlılıkları derlemeyin.

## Eksik isabetlerin sorununu giderme

- Çalıştır `mix tuist.setup` paketini kurduktan sonra ve oluşturulan
  Mix yapılandırmasını commit'leyin. Kurulum diğer takma adları ve Tuist seçeneklerini korur; özelleştirilmiş
  derleme eylemlerini sessizce kaldırmak yerine reddeder.
- Oluşturulan derleme takma adını koruyun. Doğrudan `mix tuist.compile` görev
  keşfi, önbellek onları inceleyemeden bağımlılıkları derleyebilir.
- Seçilen, desteklenen bağımlılıklar için zaten güncel ve geçerli çıktılar
  nedeniyle yerel isabet olarak sayılır `up_to_date`. Geriye dönük olarak yayınlanmazlar ve
  yapı anahtarı, aktarılan bayt, geri yükleme gecikmesi veya tahmini kaydedilen süre içermezler. Bir
  anlık görüntü geri yüklemesini test etmek için, önbelleği doldurduktan sonra yalnızca desteklenen bir bağımlılığın derlemesini
  `mix deps.clean NAME --build` ile temizleyin, ardından tekrar derleyin.
- Güncel çıktılar yayınlanmadığından, kendi `_build`
  değerlerini çalıştırmalar arasında saklayan bir CI işi, yalnızca yeniden derlediği bağımlılıkları yükler. Diğer
  makinelerin her şey için isabet almasını sağlamak için, boş bir `_build` içinden yazma
  erişimiyle her `MIX_ENV` kullandıkları ortamda derleyin.
- Ayarla `TUIST_DEBUG=1` her bağımlılığın sonucunu yazdırmak için (`local_hit`,
  `remote_hit`, `miss` veya `bypass` nedeniyle birlikte) ve yapı anahtarını. Bu
  derleme raporu gönderilemediğinde, örneğin salt okunur
  bir önbellek belirteciyle bile çalışır. Farklı bir girdiyi bulmak için makineler arasındaki anahtarları karşılaştırın.
- Eşleştir `MIX_ENV`, `MIX_TARGET`, derleyici ayarlarını ve bildirilen girdileri. Yol değişiklikleri
  taşınabilir yeniden kullanım etkinleştirilmediği sürece anahtarları da değiştirir.
- Desteklenmeyen bağımlılıklar **Önbelleğe alınmadı**, olarak görünür, ıskalama olarak değil. İsabet oranından
  hariç tutulurlar. Ne arama ne de güncel yerel isabet içeren bir derlemenin
  kullanılamayan bir oranı vardır, 0% değil.
- Eksik kimlik bilgileri, kullanılamayan uç noktalar ve bozuk anlık görüntüler derlemeye
  geri döner. Derleyici hataları yine de derlemeyi başarısız kılar.
- CAS kayıtları derleme raporundan sonra gelebilir. Yeni içe aktarılan
  aktarımları görmek için yenileyin. Yerel isabetler ve eski derlemelerin uzak CAS çıktıları yoktur.

Sunucuların derleme raporu sözleşmesi için destek sağlaması gerekir `0.2` kaydetmek `up_to_date`
için yerel isabetler. Daha eski bir sunucu önbellek verilerini veya bir şemayı
numaralandırma değerini açıkça reddederse paket, bu yeni yeniden kullanım
gözlemleri olmadan raporu bir kez yeniden dener. Derleme ayrıntıları ve diğer önbellek sonuçları korunur;
yeni yerel yeniden kullanım sunucu yükseltilene kadar kullanılamaz. Sunucuyu
önce dağıtmak bu ek isteği önler. Sözleşme sürümü
desteğini müzakere etmez ve kimlik doğrulama hataları, taşıma hataları ile diğer doğrulama
iletileri yeniden denenmez. Numaralandırma hataları eski
sunucularda alanlarını tanımlamaz; tutulan geçersiz bir alan tek yeniden denemede yine de başarısız olur.

## Manuel derleme entegrasyonu

Kurulum projenizin yapılandırmasını güvenle düzenleyemiyorsa bu takma adı ve
bu işlevleri Mix proje modülünüze özel
derleme eylemlerini koruyarak manuel olarak ekleyin:

```elixir
# In aliases/0:
compile: &compile/1

# In the same Mix project module:
defp compile(args) do
  if "--no-compile" not in args do
    compile_tuist_ex()
  end

  Mix.Task.run("deps.loadpaths", ["--no-compile", "--no-deps-check"])
  Mix.Task.run("tuist.compile", args)
end

defp compile_tuist_ex do
  deps =
    ["tuist_ex"]
    |> Mix.Dep.filter_by_name(Mix.Dep.load_and_cache(), include_children: true)
    |> Enum.reject(&(Mix.Dep.ok?(&1) and &1.scm.fetchable?()))
    |> Enum.map(&Atom.to_string(&1.app))

  if deps != [], do: Mix.Task.run("deps.compile", deps)
end
```

Bu işlevler diğer bağımlılıklardan önce, ayrıca
soğuk paralel derlemelerde Tuist'i derler ve yükler; Tuist ve bağımlılıkları
zaten derlenmişse veya komut `--no-compile`ile çalışıyorsa bu işi atlar. Aynı işlevler
Hex, Git ve yol kurulumlarıyla çalışır; betik yoluna gerek yoktur.

Takma adınız `deps.compile tuist_ex --include-children`ile başlıyorsa her
`mix compile` işlemde Tuist'in bağımlılıklarını yeniden derler ve tüm
projenizi yeniden derleyebilir. Değiştirmek için `mix tuist.setup` tekrar çalıştırın.

## Nasıl çalışır

Elixir önbelleğe alma, ayrı bir Mix depolama hizmeti yerine Bazel tarafından kullanılan paylaşımlı REAPI ActionCache/CAS hattını, kimlik doğrulamayı ve
Kura ile imzalanmış analitikleri kullanır. Modellenmiş
bir girdi anahtarı, eksiksiz bir derleme paketinin ham bayt SHA-256 özetini içeren bir ActionResult'a
başvurur. Tuist; dosyalarını, uygulama meta verilerini,
bildirilen BEAM'leri ve SCM manifestosunu aşamalı kurulumdan önce doğrular. Bozuk girdiler
başarılı bir derlemeden sonra onarılır.

OTP 28 ve sonraki sürümlerde uzak oturumlar, en az 1 KiB'lık ByteStream
aktarımları için zstd sıkıştırmasını müzakere eder. Sıkıştırılamayan yüklemeler, eski OTP çalışma zamanları ve
sıkıştırma desteği olmayan sunucular kimlik taşıması kullanır. Özetler, yapıt sınırları ve bildirilen
baytlar sıkıştırılmamış içeriği ifade eder. Kodu çözülmüş baytlar sınırlanır ve kurulumdan önce
doğrulanır. Her bağımlılık tek bir CAS paketi olarak kalır ve dosya başına veya
Küçük yapı çıktıları için istekleri parçalara ayırın.

Uzak kimlik bilgileri/bağlantılar tembel olarak çözümlenir; boşta bekleyen derlemeler ve yerel isabetler
(halihazırda güncel olan çıktılar dahil) uzak uç noktalarla iletişime geçmez. Her çıkışta, şunlar da dahil olmak üzere bir oturum kapatılır:
derleyici hatası. İstemci RPC'lerinin 30 saniyelik bir zaman aşımı vardır. Mix sorumluluğu üstlenmeye devam eder
kilit kontrolleri, yerel bağımlılık derlemesi ve desteklenmeyen işlemler için.

Pano gecikme süresi/baytları yerel ve uzak kökeni korur ve
ölçülen sıfır ile kullanılamayan değerleri ayırt eder. Uzak zamanlama, istemci CAS aktarımlarını ölçer,
yerel zamanlama ise doğrulama ve kurulumu içerir; hiçbirinde
derleme bulunmaz. CAS Çıktıları, yerel kopyaları veya
eylem girdisi anahtarlarını değil, başarılı Kura imzalı aktarımları kullanır. Verim, ölçülen zamana bölünen bayt miktarıdır; sıkıştırılmış
boyutlar kullanılamaz. Tahmini kaçınılan derleme süresi, üreticinin
orijinal derleme süresidir, ölçülen uçtan uca derleme tasarrufu değil.

Bağımsız, hazır bağımlılıklar, aynı HTTP/2 bağlantısı üzerinden dört eşzamanlı
istek kadar olan pencerelerde getirilir. Bu, kodu çözülmüş paket arabelleğe almayı
her biri 64 MiB sınırına tabi olan dört yapı çıktısıyla sınırlar. Anahtar planlama, Mix durumu ve
kurulum serileştirilmiş kalır. Aşağı akış anahtarları yukarı akış yapı çıktılarını bekler;
önceden getirilen baytlar yalnızca tam girdi anahtarları altında tüketilir ve girdiler
uzak kurulumdan önce yeniden kontrol edilir. Halihazırda güncel olan çıktılar ve yerel anlık görüntüler
spekülatif uzak isteklere neden olmaz. Derleme ve yüklemeler, seçilen önbellek
ıskalamaları için serileştirilmiş kalır; eşzamanlılılık, her derlemenin daha hızlı olacağının bir garantisi değildir.

## Her bağımlılık derlemeyi atlayabilir mi?

Uyumlu bir isabet, desteklenen bir bağımlılığın derlemesini atlayabilir, ancak `cache: true`
hataya açık bir yaklaşımdır, sıfır derleme garantisi değildir. Eksik/çıkarılan girdiler,
desteklenmeyen oluşturucular ve soğuk SDK önyüklemesi yine de derlenebilir. Yüksek bir isabet
oranı tek başına duvar saati hızlanmasını garanti etmez.

Bir kez derle/çok kez test et CI için
<.localized_link href="/guides/features/test-sharding/elixir">Elixir test parçalama</.localized_link>
tam hazırlanmış derlemeyi dağıtmak için kullanın, her çalışanın
onu bağımlılık başına önbellek isabetlerinden yeniden oluşturmasını beklemek yerine. Tam bir derlemeyi, özellikle de
yerel kitaplıklar içeren birini yeniden kullanmak, yine de uyumlu bir platform, araç zinciri
ve yapılandırma gerektirir. Rastgele özel derlemeler, derleme adımlarını güvenli bir şekilde atlayamaz
dış girdilerini, çıktılarını ve gerekli yan etkilerini modellemeden.
