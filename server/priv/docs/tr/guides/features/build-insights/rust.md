---
{
  "title": "Rust Derleme İçgörüleri",
  "titleTemplate": ":title · Derleme İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist'te yavaş crate'leri bulun, derleme performansını karşılaştırın ve Rust derleyici uyarılarını ve hatalarını inceleyin."
}
---
# Rust derleme içgörüleri {#rust-build-insights}

Derleme İçgörüleri, Cargo derlemelerinizi yavaşlatan unsurları bulmanıza ve gerilemeleri tüm ekibeyi etkilemeden önce yakalamanıza yardımcı olur. Yerel derlemeleri CI ile karşılaştırabilir, derleme sürelerinin nasıl değiştiğini görebilir ve her derlemede derlenen crate'leri inceleyebilirsiniz.

> [!IMPORTANT]
> **Gereksinimler**
>
> - Şu kılavuzu izleyin: <.localized_link href="/guides/get-started/rust-project">Rust proje kurulumu</.localized_link> projenizi bağlamak ve kimlik doğrulaması yapmak için.

## Derlemelerinizi raporlayın {#report-your-builds}

Alışıldık Cargo komutlarınızı Tuist üzerinden çalıştırın:

```sh
tuist cargo build --workspace
tuist cargo check --all-targets
tuist cargo +nightly build --features tracing
```

Eğer mise kullanıyorsanız, <.localized_link href="/guides/get-started/rust-project#keep-typing-cargo">bir Cargo sarmalayıcısı yapılandırın</.localized_link> sıradan `cargo` komutları kullanmaya devam edin. Argümanlarınız, araç zinciri seçiminiz, çıktınız ve çıkış kodunuz aynı kalır.

## Derlemeyi yavaşlatan unsurları bulun {#explore-your-builds}

Şuradan bir derleme açın: **Derlemeler → Derleme Çalıştırmaları** panosunda. Benzer derlemeleri karşılaştırmak için tarih, ortam ve Rust sürümü filtrelerini kullanın. Derlemeler ve önbellek sayaçlarına şunun üzerinden de ulaşılabilir: `tuist build cargo list` ve `tuist build cargo show`, `GET /api/projects/{account_handle}/{project_handle}/cargo/builds`, `list_cargo_builds` ve `get_cargo_build` <.localized_link href="/guides/features/agentic-coding/mcp">MCP araçları</.localized_link>.

Şurada: **Genel Bakış**, kullanın **Derleyici işleri** yavaş crate'leri bulmak için. Şuna göre sıralayın: **Süre** veya **Şundan sonra başlama** (Cargo komutunun başlamasından bu yana geçen süre) veya crate adına ya da kök kaynak dosyasına göre arama yapın.

Her satır, bir `rustc` crate çağrısıdır ve birden fazla kaynak dosya içerebilir. **Crate kökü** kök kaynak dosyasını tanımlar; süre tüm derleyici işi içindir, sadece o dosya için değil. Bir crate, farklı hedefler veya yapılandırmalar için birden fazla görünebilir. Derleyici mesajları şurada gruplandırılır: **Uyarılar** ve **Hatalar**.

### Crate'leri derlemeler arasında takip edin {#crate-history}

Projeniz için kullanılabilir olduğunda, **Derlemeler → Kasalar** gözlemlenen kasaları ve derleme geçmişlerini gösterir. Bir kasayı açarak derlemeler arası kayıtlı sürelerini ve sonuçlarını karşılaştırabilir, ardından bir derlemeyi Cargo derlemesine kadar takip edebilirsiniz. Aynı envanter şu yollarla da kullanılabilir `/cargo/crates` proje API'sinde ve paylaşımlı MCP derleme-varlık araçlarında `kind: cargo_crates`.

Kasalar, tam kayıtlı kök yollarına, adına ve türüne göre gruplandırılır. Checkout yollarını değiştirmek geçmişleri bölebilir; profiller, özellikler ve hedef üçlüleri ayırt edilmez. Bu, çalışma alanınızdaki her kasanın değil, gözlemlenen derleyici işlerinin bir envanteridir. Önbelleğe alınmış veya güncel kasalar derleme örnekleri oluşturmaz.

### Derleme raporlarını nitelendirme {#report-attribution}

Kimliği doğrulanmış raporlar, kişisel kimlik bilgilerinin arkasındaki kişiyi tanımlar. Paylaşılan kimlik bilgilerinin bir kişiyi tanımlaması gerekmez. İsteğe bağlı olarak `TUIST_ACTOR_ID` kararlı, opak bir tanımlayıcıya ayarlayabilirsiniz; varsayılan olarak kapalıdır ve doğrulanmamış bir iddia olarak görüntülenir, asla yetkilendirme için kullanılmaz. Eski sunucular bu iddiayı göz ardı edebilir. İçine sır koymayın.

## Zamanlamaları okuma {#timing-boundaries}

Derleme süresi, tüm Cargo komutunun ne kadar sürdüğüdür. Derleyici işleri paralel olarak çalışabilir, bu nedenle süreleri derleme süresine eşit olmaz.

Cargo yalnızca yeniden derlenmesi gereken kasaları derler. Zaten güncel olan kasalar derleyici listesinde görünmez. Tuist'in derleme önbelleği ile geri yüklenen işler, derleyici yürütmeleri olarak değil, önbellek ölçümlerinde görünür.

Tuist derleme betiklerini ayrı olarak ölçmez veya bir Derleme Zaman Çizelgesi göstermez. Büyük bir derleme, eğer daha fazlası kaydedildiyse bir bildirimle birlikte ilk 500 derleyici işini gösterir.

## Önbellek ölçümlerini okuma {#cache-measurements}

`tuist cargo` Tuist CLI'de uygulanan deneysel bir derleme önbelleği içerir. Şu kılavuzu takip edin <.localized_link href="/guides/features/cache/rust">Rust önbellek kılavuzu</.localized_link> kurulum, Kura üzerinden uzak okuma ve yazma işlemleri, desteklenen derlemeler ve sorun giderme için.

Açın **Cargo Önbelleği** proje kenar çubuğunda, derlemeler arası önbellek isabet oranlarını ve kayıtlı aktarım, gecikme ve verim ölçümlerini takip edin. Tarih veya ortama göre filtreleyin, günlük eğilimler ile tekil derleme isabet oranları arasında geçiş yapın veya önbellek etkinliğini incelemek için yakın tarihli bir derlemeyi açın. Önbellek ölçümleri olmayan derlemeler, sıfır olarak sayılmak yerine kullanılamaz olarak kalır.

Bir derlemenin **Önbellek** sekmesinde görev isabetlerini, görev ıskalamalarını, isabet oranını ve indirilen ile yüklenen baytları görebilirsiniz. Bu sekme, derleme önbellek verisi raporladığında görünür.

- **Önbelleklenebilir Görevler** hangi derleyici ve derleme betiği görevlerinin önbelleğe alınmış çıktıları yeniden kullandığını gösterir. Görevlerde arama yapın veya filtreleyin, önbellek okuma/yazma gecikmesini inceleyin ve çıktılarını görmek için bir satırı genişletin.
- **CAS Çıktıları** boyutları, süreleri ve verimleriyle birlikte yapıt indirmelerini ve yüklemelerini gösterir. Grafik tamamlanan aktarımları sayar; halihazırda mevcut olan yapıtlar ve başarısız denemeler tabloda kalır.

**İsabet** önbelleğe alınmış çıktıların yeniden kullanıldığı anlamına gelir. **Iskalama** görevin bunun yerine derlendiği anlamına gelir. İsabetler yerel ve uzak olarak ayrılmaz; CAS Çıktıları kayıtlı yapıt işlemlerini gösterir.

Ayrıntılı kayıtlar eksik veya tamamlanmamışsa sayfa bir bildirim gösterir. Özet yine de tüm derlemeyi kapsar. Tahmini kaçınılan derleyici işi **geçen derleme süresi tasarrufu değil**.

<!-- @snippet: ../cache/_rust-experimental -->

Artımlı derlemeler normal şekilde derlenir.

### Test çalıştıran derlemeler {#builds-that-run-tests}

`tuist cargo test` testleri de dahil olmak üzere tüm komutun süresini raporlar. Ayrıca şu yol aracılığıyla doctest'ler dahil tekil test sonuçlarını raporlar <.localized_link href="/guides/features/test-insights/rust">Rust Test İçgörüleri</.localized_link>. Tekil test sonuçları şu bölümde görünür **Testler**; komut süresi derleme içgörülerinde görünür.

## Diğer derleyici araçları {#other-compiler-tools}

Tuist, şu yollarla yapılandırılmış mevcut derleyici sarmalayıcılarını korur `RUSTC_WRAPPER`, `CARGO_BUILD_RUSTC_WRAPPER`, veya Cargo yapılandırması ve `RUSTC_WORKSPACE_WRAPPER` değişmeden bırakır. Önceden var olan global bir sarmalayıcı, Tuist'in önbelleğini ve derleyici gözlemcisini devre dışı bırakır: Tuist, bu sarmalayıcının gerçekten rustc'yi çalıştırıp çalıştırmadığını belirleyemez. Özel çalışma alanı sarmalayıcıları da raporda daha az derleyici görevi bırakabilir.

Tuist, Cargo'yu rustup aracılığıyla bulur. Özel bir kurulum kullanıyorsanız, `TUIST_CARGO_EXECUTABLE` çalıştırılabilir dosya yoluna ayarlayın. Cargo'yu doğrudan bir araç zinciri yoluyla çağırmak, mise'nin sarmalayıcısını atlar. Bir Cargo takma adı, şunun gibi yerleşik bir komutun yerini alamaz: `build`.

Cargo'nun nightly `-C` seçeneğini kullanıyorsanız, bunun yerine önce çalışma alanına geçin: Tuist, `-C` komutlarını iletir ancak derleme zamanlamalarını toplamaz.

## Sorun Giderme {#troubleshooting}

Bir derleme panoda görünmüyorsa, raporunun neden gönderilmediğini görmek için hata ayıklama çıktısını etkinleştirin:

```sh
TUIST_DEBUG=1 tuist cargo build --workspace
```

Raporlama, derlemenizin sonucunu değiştirmez.
