---
{
  "title": "Bazel Test İçgörüleri",
  "titleTemplate": ":title · Test İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Test performansını ve güvenilirliğini izlemek için Tuist kontrol panelinde Bazel test analizlerini takip edin."
}
---
# Bazel test içgörüleri {#bazel-test-insights}

> [!IMPORTANT]
> **Gereksinimler**
>
> - <.localized_link href="/guides/get-started/bazel-project">Bazel projesiyle başlayın</.localized_link> kılavuzunda açıklandığı üzere `tuist bazel setup` ile bağlanmış bir Bazel çalışma alanı.

`tuist bazel setup`, `.bazelrc.tuist` içinde senaryo bazlı raporlamayı yapılandırır, böylece sıradan bir `bazel test` komutu, diğer tüm derleme sistemlerinin kullandığı kontrol panellerine tek tek test senaryolarını raporlar:

```bash
bazel test //app:tests
```

Ayrıca <.localized_link href="/guides/features/test-insights/flaky-tests/bazel">karantinayı</.localized_link> uygulamak için testleri bunun yerine Tuist sarmalayıcısı üzerinden çalıştırın. `--` sonrasındaki argümanlar `bazel test` komutuna iletilir:

```bash
tuist bazel test -- //app:tests
```

## Neler izlenir {#what-is-tracked}

Tuist, `test.xml` raporlarını ayrıştırır ve Bazel'in her test hedefi için ürettiği `test.log` çıktısını yakalar, ardından bunları paylaşımlı test çalıştırmaları modelinde birleştirir. Her çalıştırma şunları kaydeder:

- Süreyle birlikte tek tek test senaryolarının başarılı, başarısız ve atlanmış durumları.
- Test hedefi, sınıf ve suite yapısı.
- Bazel kararsız testleri yeniden denemeye yapılandırıldığında yeniden deneme girişimleri.
- Hedefin `test.log` dosyasından yakalanan hata çıktısı.

Bu **Test Çalıştırmaları**, **Test Senaryoları**, ve tek tek test sayfaları, Bazel için diğer derleme sistemlerinde olduğu gibi aynı şekilde çalışır.

## Senaryo bazlı JUnit raporları oluşturma {#per-case-junit-reports}

Senaryo bazlı satırlar, test hedefinin Bazel'in sağladığı `$XML_OUTPUT_FILE` yoluna bir JUnit `test.xml` yazmasına bağlıdır. Çalıştırıcı bir tane yazmadığında, Bazel hedefin adını taşıyan sentezlenmiş tek senaryolu bir rapora geri döner ve Tuist hedef başına tek bir satır gösterir (şu şekilde etiketlenmiş **Bazel hedefi** Test Senaryoları listesinde) ve ham `test.log` dosyası hâlâ çalıştırma sayfasında erişilebilir durumda.

Çoğu Bazel test kuralı zaten gerçek bir `test.xml` üretir:

- `java_test` ve `kt_jvm_test`: JUnit yerleşik olarak gelir.
- `cc_test` ile GoogleTest: çalıştırıcı, güncel bir gtest ile derlendiğinde JUnit yazar; eski kurulumların `--gtest_output=xml:$XML_OUTPUT_FILE` kullanması gerekir.
- `py_test`: `--junitxml=$XML_OUTPUT_FILE` ile pytest veya `rules_python` pytest çalıştırıcısını kullanın.
- `go_test`: `go test -json` komutunu `gotestsum --junitfile=$XML_OUTPUT_FILE` üzerinden geçirin veya JUnit çıktısı veren bir yardımcı ile sarmalayın.

`rules_rust` ve `rules_rs`'den `rust_test`, standart `libtest` donanımını çalıştırır ve bu, kararlı Rust'ta JUnit yazmaz. Test hedefini `libtest` çıktısını ayrıştıran ve JUnit'i `$XML_OUTPUT_FILE`'a yazan bir betikle sarmalayın; Tuist'te senaryo bazlı satırları korursunuz ve aynı çalıştırma tek bir Bazel test hedefi olarak kalır.

## Test kimliği {#test-identity}

Senaryolar hedef etiketi, sınıf adı (geri dönüş olarak suite adı) ve test adı ile tanımlanır. Bu, farklı sınıflarda aynı ada sahip yöntemleri ayrı tutar. Farklı bir kapsayıcı suite adı kullanan eski raporlar, geçmişlerini eski kimlik altında tutar; eski kimliğe uygulanan durum değişikliklerinin yeni kimliğe yeniden uygulanması gerekir ve komut, bir hata eski bir kimlikle eşleştiğinde sizi uyarır, böylece hangi kuralı taşımanız gerektiğini bilirsiniz.

## CI bağlamı sağlama {#providing-ci-context}

Tuist, aynı commit üzerindeki çalıştırmaların ortamlar arasında karşılaştırılabilmesi için Bazel'in derleme meta verilerinden git commit ve dal bilgilerini okur. Çoğu sürekli entegrasyon sistemi bunları zaten ayarlar; sizin sisteminiz ayarlamadığında, bunları açıkça iletin:

```bash
tuist bazel test -- \
  --build_metadata=CI=true \
  --build_metadata=GIT_COMMIT="$GIT_COMMIT" \
  --build_metadata=GIT_BRANCH="$GIT_BRANCH" //app:tests
```

Aynı `--build_metadata` bayrağı, <.localized_link href="/guides/features/build-insights/bazel#custom-metadata">Bazel derleme içgörüleri</.localized_link> sayfasında çalıştırmaları etiketlemek için açıklanan bayraktır, bu nedenle tek bir bayrak kümesi her iki arayüzü de kapsar.

## Kararsız testler ve karantina {#flaky-tests-and-quarantine}

Yeniden denemeler, çalıştırmalar arası kararsızlık algılama ve senaryo bazlı karantina (Sessize Al ve Atla) işlemlerinin tamamı `tuist bazel test` üzerinden çalışır. Tüm iş akışı için <.localized_link href="/guides/features/test-insights/flaky-tests/bazel">Bazel kararsız testleri</.localized_link> sayfasına bakın.

## Veri saklama {#data-retention}

Tuist, bir test çalıştırmasını üreten Bazel çağrısını, günlüklerini ve bekleyen test alım kayıtlarını 90 gün boyunca saklar. Test senaryoları ve çalıştırma geçmişleri, diğer tüm derleme sistemleriyle aynı modeli kullanır ve bu süre penceresine dahil değildir. Tam politika için <.localized_link href="/guides/server/data-retention">veri saklama</.localized_link> sayfasına bakın.
