---
{
  "title": "Rust Kararsız Testleri",
  "titleTemplate": ":title · Kararsız Testler · Test İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "CI geçmişi kullanarak kararsız Cargo testlerini tespit edin ve inceleyin."
}
---
# Rust kararsız testleri {#rust-flaky-tests}

Tuist, tutarsız Cargo test sonuçlarını tespit edebilir ve bunları şu adreste incelemenize yardımcı olabilir: **Testler → Kararsız Testler**.

> [!IMPORTANT]
> **Gereksinimler**
>
> - <.localized_link href="/guides/features/test-insights/rust">Rust Test İçgörüleri</.localized_link> özelliğini yapılandırın.

## Kararsız test algılama nasıl çalışır {#how-it-works}

Tuist, aynı commit üzerindeki CI çalıştırmalarını karşılaştırır. Bir çalıştırmada geçip diğerinde başarısız olan bir test kararsız olarak işaretlenebilir. Tuist'in tanımadığı bir CI sisteminde, çalıştırmaların CI çalıştırması olarak sayılması için `CI=true` ayarlayın: <.localized_link href="/guides/features/test-insights/rust#continuous-integration">sürekli entegrasyon</.localized_link> bölümüne bakın.

Her çalıştırmayı her zamanki komutla raporlayın:

```sh
tuist cargo test --workspace
```

Cargo, başarısız olan testleri otomatik olarak yeniden denemez. Aynı commit üzerinde bir CI işini yeniden çalıştırmak, çalıştırmalar arası algılama için başka bir sonuç sağlar.

<!-- @snippet: ./_managing -->

## Kararsız testleri karantinaya alma {#quarantining}

Bir testi ayrıntı sayfasından susturun veya atlayın ya da karantinayı şu adreste yapılandırın: **Otomasyonlar**. Bir sonraki `tuist cargo test` komutu, projenin mevcut karantina durumunu getirir:

- **Susturulan** testler hala çalışır ve gerçek sonuçlarını raporlar, ancak başarısızlıkları komutun başarısız olmasına neden olmaz. Diğer test başarısızlıkları, derleme hataları, çökmeler ve eksik sonuçlar normal şekilde başarısız olmaya devam eder.
- **Atlanan** testler yürütmeden hariç tutulur ve karantinaya alınmış atlamalar olarak raporlanır. Eşleştirme paketi, hedefi, Rust modül yolunu ve test adını içerir, böylece benzer adlı testler bağımsız kalır.

Susturma, seçilen çalışma alanı paketlerini ve özelliklerini korur ve susturulan bir hedef başarısız olduktan sonra bile seçilen tüm hedefleri çalıştırır. Atlama karantinası tek bir seçilmiş paket gerektirir: çoklu paketli çalışma alanı komutu yerine `tuist cargo test -p store` kullanın. Tuist, komutu daraltmanın Cargo'nun birleştirilmiş bağımlılık özelliklerini değiştirebileceği için çoklu paket atlamayı reddeder.

Karantina ayrıca <.localized_link href="/guides/features/test-sharding/rust">parçalanmış Cargo çalıştırmaları</.localized_link> için de geçerlidir. Tuist durumu getiremezse uyarır ve karantina olmadan çalıştırır; başarısızlıklar bastırılmaz. Bilerek karantina olmadan çalıştırmak için:

```sh
TUIST_TEST_SKIP_QUARANTINE=1 tuist cargo test --workspace
```

### Sınırlamalar {#limitations}

- Uygulama, standart libtest harness'larını ve yakalanan varsayılan çıktıyı gerektirir. Sessiz, ayrıntılı, alternatif biçimli veya yakalanmamış çıktıya sahip komutlar, karantina uygulanması gerektiğinde başarısız olur.
- Hedef ataması belirsizse `-p <package>` ile tam bir çalışma alanı paketi seçin. Özel harness'lar, paket/hedef adı glob'ları ve çözümlenmemiş paket seçimleri desteklenmez.
- Doctest'ler de susturulabilir veya atlanabilir, ancak Rustdoc'un test filtrelemesi olası her örnek adı çiftini ayırt edemez. Bir örneği atlamanın etkin bir örneği de atlayacak olması veya kısmi bir doctest hariç tutmanın `--exact` kullanması durumunda Tuist, atlanan örneği yürütmek veya etkin testleri sessizce atlamak yerine bir tanılama ile başarısız olur. İnceleme sırasında yukarıdaki geçersiz kılma özelliğini kullanın.

## Yeni testleri stres testine tabi tutma {#stress-testing-new-tests}

Tuist, yeni Cargo testlerini stres testine tabi tutmaz. Başarısız olan bir testi incelerken tekrarlamak için bir Cargo test filtresi kullanın:

```sh
tuist cargo test -p store rejects_invalid_token
```

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
