---
{
  "title": "Rust için Cargo derleme önbelleği",
  "titleTemplate": ":title · Önbellek · Özellikler · Kılavuzlar · Tuist",
  "description": "Aynı makinede yeniden kullanıma sahip deneysel Cargo derleme önbelleği, Apple silicon Mac'lerde onaylanmıştır. Makineler arası yeniden kullanım desteklenmez."
}
---
# Rust için Cargo derleme önbelleği {#rust-cache}

Tuist'in deneysel Cargo derleme önbelleği, aynı makinede desteklenen çıktıları `cargo clean`, bir dal değişikliği veya başka bir yoldan checkout işleminden sonra yeniden kullanır. Apple silicon Mac'lerde onaylanmıştır; makineler arası yeniden kullanım desteklenmez. Önbellek, Tuist CLI'ye yerleşiktir ve kurulması gereken ayrı bir önbellek yürütülebilir dosyası veya Cargo eklentisi yoktur. Yeniden kullanım derlemeyi önleyebilir, ancak girdi kontrolleri ve önbellek işlemleri ek yük getirir, bu nedenle iş yükünüz için toplam derleme süresini ölçün.

<!-- @snippet: ./_rust-experimental -->

## Önbelleğe almayı etkinleştir {#enable-caching}

Şunu izleyin: <.localized_link href="/guides/get-started/rust-project">Rust projesi kurulumu</.localized_link> projenizi bağlamak ve kimlik doğrulaması yapmak için. Ardından derlemenizi Tuist üzerinden çalıştırın:

```sh
tuist cargo build --release
```

Önbelleğe alma, uygun derlemeler için otomatiktir. Ek bir önbellek yapılandırması veya etkinleştirme bayrağı yoktur. Tuist, hesabınızın önbellek uç noktasını keşfeder ve mevcut proje ve sunucu yapılandırmanızı kullanarak önbellek kimlik bilgilerini alır.

mise kullanıyorsanız, <.localized_link href="/guides/get-started/rust-project#keep-typing-cargo">bir Cargo sarmalayıcısı yapılandırın</.localized_link> sıradan `cargo` komutları yazmaya devam etmek için.

## Nasıl çalışır {#how-it-works}

Cargo başlamadan önce, Tuist, önceki bir derlemenin aynı araç zinciri, profil ve yapılandırmayla ürettiği kayıt defteri ve git bağımlılıklarınızın çıktılarını geri yükler, böylece Cargo bunları güncel bulur. Cargo, neyi yeniden derleyeceğine karar vermekten sorumlu olmaya devam eder. Ardından, Cargo'nun hala çalıştırdığı her uygun derleme için Tuist:

1. Eşleşen çıktılar için yerel önbelleğini kontrol eder.
2. Yerel bir ıskalamada, Remote Execution API (REAPI) üzerinden Kura'yı sorgular, eksik içeriği indirir ve çıktıları geri yüklemeden önce doğrular.
3. Bir önbellek ıskalamasında, derleyiciyi çalıştırır. Başarılı bir derlemeden sonra, çıktıları yerel olarak depolar ve yetkilendirildiğinde bunları REAPI üzerinden Kura'ya yükler. Uzak önbellek girdisi, yalnızca başvurduğu tüm içerik kullanılabilir hale geldikten sonra yayımlanır.

CI'da, bir crate'in hedef dizindeki ilk derlemesi, Cargo 1.99 ve sonraki sürümlerin zaten varsayılan olarak yaptığı gibi, artımlı derleme olmadan çalışır: yeniden kullanılacak önceki bir oturum yoktur, CI derlediklerini düzenlemez ve bir oturum derlemek bu derlemeyi yavaşlatır ve önbellek girdisini büyütür. Tuist, crate'i hedef dizinde hatırlar, böylece hedef dizinini koruyan bir iş onu bir sonraki sefere artımlı olarak derler. Yerel derlemeler, Cargo'nun istediği gibi artımlı olarak derlenir, böylece yeni bir derlemeden sonraki ilk düzenleme hızlı kalır. Önbellek girdileri her iki durumda da paylaşılır.

Aynı makinedeki derlemeler, diğer çalışma ağaçları veya hedef dizinlerdeki derlemeler dahil olmak üzere yerel önbelleği paylaşır. Başka bir derleme zaten aynı crate'i derliyor veya aynı derleme betiğini çalıştırıyorsa, Tuist onu bekler ve aynı işi iki kez yapmak yerine onun çıktılarını geri yükler. Eğer bu derleme 10 dakikadan uzun sürerse, Tuist beklemeyi bırakır ve crate'i kendisi derler.

Yerel ve CI derlemeleri aynı uzak önbellek protokolünü kullanır. Okuma ve yazma erişimi, Tuist'in sunucu tarafından verilen önbellek kimlik bilgilerinden ve hesabınızın <.localized_link href="/guides/features/cache#restrict-uploads-to-ci">önbellek yükleme politikasından</.localized_link> gelir. Bir hesap, geliştiricilerin indirmesine izin verebilirken yüklemeleri CI ve hesap belirteçleriyle kısıtlayabilir. Önbellek yazıcıları güvenilir kod üreticileridir: önbelleğe alınan derleyici çıktıları yürütülebilir koddur, bu nedenle yalnızca güvendiğiniz makinelere ve belirteçlere yazma erişimi verin.

Uzak kurulum başarısız olursa, yerel önbelleğe alma kullanılabilir olmaya devam eder. Kullanılamayan, eksik veya bozuk önbellek girdileri derlemeye geri döner. Bir yükleme hatası, derlemeyi başarısız yapmaz veya yerel önbellek girdisini atmaz.

## Neler önbelleğe alınabilir {#what-can-be-cached}

Önbellek şunları destekler:

- Çalışma alanı ve yol crate'leri, bağımlılıkları olan crate'ler ve oluşturulan kaynaklara sahip crate'ler dahil olmak üzere kütüphane crate'leri. Tuist, bunları derleyicinin okuduğu kaynaklara göre anahtarlar.
- `cargo check` ve `cargo clippy`, kütüphaneleri yalnızca meta verilere derler. Girdileri derlemelerinkinden ayrıdır, bu nedenle bir kontrol hiçbir zaman şuna bir kütüphane sağlamaz: `cargo build`. Düz derleyiciyle `cargo clippy` derlenen, çalışma alanı dışındaki yol crate'leri gibi, şunun girdilerini yeniden kullanır: `cargo check`.
- Apple silicon Mac'lerde ve glibc'li x86_64 ve arm64 Linux'ta, kaynak incelemesinin önceden anahtarlayamadığı derlemeler; prosedürel makrolar, satır içi derleme veya yerel kütüphaneler kullanan crate'ler, prosedürel makroların kendileri ve bağlanmış yürütülebilir dosyalar. Tuist, her birinin okuduğu dosyaları, ortam değişkenlerini ve salt okunur komutları, örneğin `git describe` kaydeder ve bunlara göre anahtarlar. Linux'ta, bir bağlamanın okuduğu sistem bağlayıcısı, C kütüphanesi ve başlangıç dosyaları anahtarının bir parçasıdır.
- Aynı platformlarda, gerçekleştirdikleri C derlemeleri dahil olmak üzere derleme betiği çalıştırmaları (macOS'te varsayılan Apple derleyicisi ile, Linux'ta dinamik olarak bağlanmış herhangi bir derleyici ile). Bir çalıştırma, yalnızca okuduğu dosyalar, ortam ve komutlar değişmediğinde geri yüklenir.
- Önbelleğe alınan bir crate'in tekrar gösterdiği uyarılar ve diğer tanılar, Clippy'nin lint'leri dahil.

Aşağıdakiler hala normal olarak derlenir:

- glibc olmayan Linux dağıtımlarında, örneğin Alpine'de, derleme betikleri ve kaydedilmiş derlemeler.
- Ağa bağlanan, Tuist'in gözlemleyemediği programları başlatan (Linux'ta, statik olarak bağlanmış programlar) veya çıktı dizinlerinin dışına yazan derleme betikleri.
- Özel hedefler ve desteklenmeyen derleyici argümanları veya kaynak girdileri.
- Prosedürel makroların ve derleme betiklerinin Clippy derlemeleri ve şunu etkinleştiren Clippy çalıştırmaları: `cargo` lint grubu, çalışma alanının her manifestosunu ve kilit dosyasını şu yolla okur `cargo metadata`.
- Beklenmeyen derleyici çıktısı üreten derlemeler.
- Dinamik yükleyici ayarlarıyla çalışan derlemeler, örneğin `LD_PRELOAD`, ya da `LD_LIBRARY_PATH` Rust araç zinciri ve hedef dizini dışındaki dizinler, örneğin kabuğunuzdan veya bir `build.build-dir` hedef dizini dışında.

Önceden var olan global bir derleyici sarmalayıcısı, Tuist'in derleme önbelleğini ve derleyici gözlemcisini devre dışı bırakır. Clippy'ninki dışındaki özel çalışma alanı sarmalayıcıları da önbelleğe almayı atlar. Bkz. <.localized_link href="/guides/features/build-insights/rust#other-compiler-tools">derleyici araç uyumluluğu</.localized_link>.

Önbellek anahtarları paket içeriğini, derleyiciyi ve araç zincirini, argümanları ve derleme ortamını içerir. Clippy girdileri ayrıca Clippy sürümüne, şu lint argümanlarına `CLIPPY_ARGS`, `CLIPPY_CONF_DIR`, `CLIPPY_DISABLE_DOCS_LINKS`, paketin `Cargo.toml` ve `clippy.toml` veya `.clippy.toml` Clippy yükler. Checkout, hedef dizin, Cargo home ve araç zinciri konumları yer tutucularla değiştirilir, böylece başka bir yoldaki checkout aynı girdileri yeniden kullanır. Çıktısı kendi yolunu gömen bir crate, örneğin şu yolla `env!("CARGO_MANIFEST_DIR")`, yalnızca o yolda yeniden kullanılır. Kimlik bilgileri, Tuist raporlama ayarları ve tanınan CI çalıştırma meta verileri girdileri geçersiz kılmaz. Derleme sırasında bu hariç tutulan değişkenleri okuyan crate'ler önbelleğe alınmaz.

## Yeniden kullanımı doğrulama {#verify-reuse}

Cargo zaten güncel çıktıları yeniden derlemekten kaçınır. Cargo'nun mevcut çıktıları yerine Tuist'in önbelleğini test etmek için bir kez derleyin, Cargo'nun çıktılarını kaldırın ve ardından aynı derlemeyi tekrarlayın:

```sh
tuist cargo build --release
cargo clean
tuist cargo build --release
```

Uygun kütüphaneler ikinci derlemede geri yüklenebilir; desteklenmeyen crate'ler hala derlenir. Cargo'nun çıktılarını kaldırmak Tuist'in ayrı yerel önbelleğini kaldırmaz. Bu, yeniden kullanımı kontrol eder, mutlaka uzak indirmeleri değil: yerel bir isabet Kura'dan bir aktarım gerektirmez. Girdi doğrulama ve önbellek işlemleri ek yük getirir, bu nedenle derlemeyi atlamak küçük crate'ler için daha hızlı derlemeleri garanti etmez.

İsabetlerin doğru olduğunu kontrol etmek için, örneğin CI'da bir kanarya olarak, değişkenlerden birini şu değere ayarlayın `sampled` (64 crate'ten biri, her derlemede aynı crate'ler) veya `always`:

- `TUIST_CARGO_VERIFY` bir isabetin anahtarlandığı girdilerin hala derleyici veya derleme betiğinin okudukları olup olmadığını kontrol eder.
- `TUIST_CARGO_VERIFY_RECOMPILE` isabetleri tekrar derler ve çıktılarını önbellektekilerle karşılaştırır.

Kontrol edilen bir crate, önbelleğe alınmamış gibi geri yüklenmek yerine derlenir, böylece çıktıları her zaman yenidir ve doğrulama derleme sonuçlarını değiştirmez. Doğrulama, kontrol edilen crate'in önbellek girdisini asla saklamaz veya değiştirmez. Yeni çıktıları önbellektekilerden farklıysa, ona bağımlı olan crate'ler ıskalar ve önbelleğe alınmamış bir derlemede olduğu gibi önbelleğe alınır. Artımlı derlemeler tekrarlanabilir değildir, bu nedenle bunlar için `TUIST_CARGO_VERIFY_RECOMPILE` yalnızca meta verileri ve bağımlılık bilgilerini karşılaştırır. Şu ayarla `TUIST_DEBUG=1`, her kontrol bir `Tuist Cargo cache: verified` satırı yazdırır ve fark bulunan kontroller, derlemenin önbellek ölçümlerinde sapma olarak sayılır.

## Önbellek etkinliğini incele {#inspect-cache-activity}

Aç **Cargo Cache** projenizin kontrol panelinde isabet oranlarını, kayıtlı aktarımları, gecikmeyi, verimliliği ve son derlemeleri incelemek için. Bir derlemenin **Önbellek** sekmesinde bireysel görev kararlarını ve CAS çıktılarını görebilirsiniz.

Eksik ölçümler sıfır olarak sayılmaz ve bir önbellek isabeti mutlaka bir uzak indirme anlamına gelmez. Bkz. <.localized_link href="/guides/features/build-insights/rust#cache-measurements">Rust önbellek ölçümleri</.localized_link> ayrıntılar için.

## Sorun Giderme {#troubleshooting}

Önbellek aktarım ve raporlama hatalarını incelemek için hata ayıklama çıktısını etkinleştirin:

```sh
TUIST_DEBUG=1 tuist cargo build --release
```

Hata ayıklama çıktısı ayrıca bir derlemenin veya derleme betiği çalıştırmasının neden saklanmadığını da açıklar. Hiç isabet görmüyorsanız, başka bir derleyici sarmalayıcısının öncelikli olmadığını ve derleyicinin, bayrakların ve ortamın önbelleği dolduran derlemeyle eşleştiğini kontrol edin. Uzak yüklemeler için ayrıca kimlik doğrulamayı ve hesabın önbellek yükleme politikasını kontrol edin.
