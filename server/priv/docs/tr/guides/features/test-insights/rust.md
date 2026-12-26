---
{
  "title": "Rust Test İçgörüleri",
  "titleTemplate": ":title · Test İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Rust doctestleri dahil olmak üzere Cargo test sonuçlarını Tuist panosundan takip edin."
}
---
# Rust test içgörüleri {#rust-test-insights}

Tuist, birim testleri, entegrasyon testleri ve doctestler dahil olmak üzere `cargo test` komutundan gelen bireysel test sonuçlarını raporlar. Herhangi bir Rust bağımlılığı veya ek test çalıştırıcısı gerekmez.

> [!ÖNEMLİ]
> **Gereksinimler**
>
> - <.localized_link href="/guides/get-started/rust-project">Rust projesi kurulumu</.localized_link> kılavuzunu takip edin..

## Test çalışmalarınızı raporlayın {#report-your-test-runs}

```sh
tuist cargo test --workspace
```

mise Cargo sarmalayıcısı yapılandırıldığında, `cargo test` yazmaya devam edebilirsiniz. Cargo, testlerinizi her zamanki argümanları, çıktısı ve çıkış koduyla derlemeye ve çalıştırmaya devam eder. Raporlama hataları testlerinizin sonucunu değiştirmez.

Her zamanki gibi bir paket seçebilir veya testleri filtreleyebilirsiniz:

```sh
tuist cargo test -p store
tuist cargo test authentication
```

## Tuist'in takip ettikleri {#what-is-tracked}

- Tamamlanan test paketlerinden geçen, başarısız olan ve yok sayılan testler.
- Birim testleri, entegrasyon testleri ve doctestler.
- Tüm test paketi süreleri ve Tuist testi kendi sürecinde çalıştırdığında her bir testin süresi.
- Kullanılabilir dal, commit, CI ve çalıştırıcı üst verileri.

Filtrelenen testler ve bir hata sonrası çalıştırılmayan testler hiçbir zaman geçen olarak raporlanmaz. Sonuçlar, panodaki **Testler** bölümü altında görünür.

## Sürekli entegrasyon {#continuous-integration}

Tuist; GitHub Actions, GitLab CI, Bitrise, CircleCI, Buildkite ve Codemagic'i tanır ve her çalıştırmayı kendi CI işine bağlar. Diğer tüm CI sistemlerinde, `CI` ortam değişkeni ayarlandığında bir çalıştırma CI çalıştırması olarak sayılır. Çoğu CI sistemi bunu ayarlar; Fly.io Machines gibi ayarlamayan sistemlerde bunu kendiniz ayarlayın. Kararsız test algılama yalnızca CI çalıştırmalarını karşılaştırır.

Bir dal yerine bir commit'i çeken bir iş, Git'in adlandıracağı bir dalı olmadan kalmasına neden olur, bu nedenle çalıştırmalarının bir dalı yoktur. Tuist'in tanıdığı CI sistemlerinde dal, sağlayıcıdan gelir. Diğer durumlarda, onu `TUIST_GIT_BRANCH` ile adlandırın.:

```sh
CI=true TUIST_GIT_BRANCH=main tuist cargo test --workspace
```

## Paketler, modüller ve test senaryoları {#test-hierarchy}

Tuist, sonuçları Cargo paketi ve hedefine göre gruplandırır. Rust modül yolları, bir hedef içindeki bireysel testleri gruplandırır:

| Pano etiketi | Rust anlamı | Örnek |
| --- | --- | --- |
| Modüller | Cargo paketi ve hedefi | `store::api` |
| Test Paketleri | Rust modül yolları | `api::authentication` |
| Test Senaryoları | Bireysel testler | `rejects_invalid_token` |

Doctestler, `store::doctest/store` gibi ayrı bir modül kullanır. İsimleri kaynak konumunu içerir, bu nedenle bir örneğin yerini değiştirmek kimliğini değiştirebilir.

## Doctestler ve süreler {#cargo-test}

Doctestler, `compile_fail`, `should_panic` ve `no_run` örnekleriyle birlikte çalışır. Yalnızca doctestleri çalıştırmak için:

```sh
tuist cargo test --doc
```

Tuist, kendi sürecinde çalıştırdığı her bir testin süresini ölçer; bunu, kod kapsamı toplayan veya karantina ya da test seçimi nedeniyle testlerin atlandığı test hedeflerinde yapar. Diğer durumlarda, kararlı libtest bireysel test sürelerini değil, tüm paket süresini raporlar. Ölçülemeyen süreler, senaryo başına süre geçmişlerinden ve süre analizlerinden hariç tutulurken, test sonuçları güvenilirlik ve çalıştırma sayılarına katkıda bulunmaya devam eder.

## Raporlama sınırları {#reporting-limits}

Bireysel sonuçlar, Cargo/libtest'in varsayılan çıktısından toplanır. `--no-run` kullanan komutlar, `--list`, sessiz veya Cargo-verbose çıktısı, alternatif biçimler veya yakalanmamış test çıktısı, bireysel test raporlaması olmadan normal şekilde çalışır. Özel test çatıları, eksik özetler, belirsiz hedef atamaları ve aşırı büyük raporlar yüklenmez.

Çalışma alanı paketleri aynı adlı entegrasyon hedeflerine sahipse, `-p <package>` ile birini seçin. Raporlama, tam çalışma alanı paket adlarını destekler; bağımlılık paketleri, sürüm nitelikli seçiciler ve globlar normal şekilde çalışır ancak raporlanmaz. Mutlak doctest yolları, checkout yollarının test kimliklerine karışmasını önlemek için atlanır.

Tuist, sonuçları toplarken çıktıyı akış olarak alır. Bu durum otomatik renk algılamayı etkileyebilir. Cargo kapandıktan sonra çıktı borularını açık tutan arka plan süreçleri, raporun atlanmasına neden olabilir ancak Cargo'nun çıkış durumunu değiştirmez.

## Güvenilirlik ve seçim {#reliability-and-selection}

Kararsız testleri incelemek ve susturmak ya da atlamak için <.localized_link href="/guides/features/test-insights/flaky-tests/rust">kararsız test algılama ve karantina</.localized_link> özelliğini kullanın. <.localized_link href="/guides/features/test-sharding/rust">Test parçalama</.localized_link>, tüm Cargo hedeflerini CI çalışanları arasında dağıtır. Test çalıştırmalarınızın satır kapsamını takip etmek için <.localized_link href="/guides/features/test-code-coverage/rust">kod kapsamını</.localized_link> açın. Kapsam tabanlı test seçimi ve tek seferlik derleme dağıtımı, düz Cargo test çalıştırmalarında kullanılamaz.

## Sorun giderme {#troubleshooting}

Bir test çalıştırması panoda görünmüyorsa, raporunun neden gönderilmediğini görmek için hata ayıklama çıktısını etkinleştirin:

```sh
TUIST_DEBUG=1 tuist cargo test --workspace
```
