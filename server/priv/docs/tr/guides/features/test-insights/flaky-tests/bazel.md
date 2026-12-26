---
{
  "title": "Bazel Kararsız Testleri",
  "titleTemplate": ":title · Kararsız Testler · Test İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Kararsız Bazel testlerini tespit edin, hatalarını sessize alın ve karantinaya alınan hedefleri atlayın."
}
---
# Bazel kararsız testleri {#bazel-flaky-tests}

> [!IMPORTANT]
> **Gereksinimler**
>
> - <.localized_link href="/guides/features/test-insights/bazel">Bazel test içgörüleri</.localized_link> `tuist bazel setup` ile yapılandırılmış.

<!-- @snippet: ./_intro -->

## Kararsızlık tespiti nasıl çalışır {#how-it-works}

Tuist, sürekli entegrasyonda aynı commit ve hedef seçiminin yeniden denemeleri ve çalıştırmaları arasındaki tutarsız sonuçları tespit etmek için Bazel'ın `test.xml` raporlarındaki tek tek senaryoları kullanır. Yerel çalıştırmalar görünür kalır ancak test senaryolarını otomatik olarak kararsız olarak işaretlemez.

### Test yeniden denemeleri {#test-retries}

Yeniden denemeler isteğe bağlıdır ve karantinadan bağımsızdır. `--flaky_test_attempts=3`, test başına **toplam üç Bazel denemesi** sağlar, ek üç yeniden deneme değil. Mevcut yeniden deneme yapılandırmanızı `.bazelrc` içinde tutun veya açıkça iletin:

```sh
tuist bazel test -- --flaky_test_attempts=3 //app:tests
```

Tuist'in sonuçlarını gözlemleyebilmesi için yeniden denemelerin gerçekten çalıştırılması gerekir. Bir Bazel hedefinin kararsız özeti tek başına hangi senaryonun kararsız olduğunu belirlemez.

### Çalıştırmalar arası tespit {#cross-run-detection}

Çalıştırmaları karşılaştırmak için commit ve dal meta verilerine ihtiyaç vardır. Derleme ortamınız bunları zaten yayınlamıyorsa sağlayın:

```sh
tuist bazel test -- \
  --build_metadata=CI=true \
  --build_metadata=GIT_COMMIT="$GIT_COMMIT" \
  --build_metadata=GIT_BRANCH="$GIT_BRANCH" //app:tests
```

Senaryolar, <.localized_link href="/guides/features/test-insights/bazel">Bazel test içgörüleri</.localized_link>nde açıklandığı üzere hedef etiketi, sınıf adı (yoksa suite adı) ve test adı ile tanımlanır..

<!-- @snippet: ./_managing -->

## Kararsız testleri karantinaya alma {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

`tuist bazel test`, her çağrıdan önce karantina politikasını getirir ve bunu temel `bazel test` çalıştırmasına uygular. Sıradan `bazel test` hala test sonuçlarını raporlar ancak karantina uygulamaz:

```sh
tuist bazel test -- //app:tests
```

`--` sonrasındaki argümanlar `bazel test`'e iletilir. Projeyi ve çalışma dizinini seçmek için `--path`, `bazelisk` gibi farklı bir yürütülebilir dosya seçmek için `--bazel` kullanın. `--config=ci` gibi adlandırılmış bir Bazel yapılandırması isteğe bağlıdır ve aynı şekilde çalışır.

### Sessize al {#mute}

Kullanın **Sessize al** olarak birincil karantina iş akışını kullanın. Sessize alınan senaryolar çalışmaya devam eder, hataları görünür kalır ve sağlıklı kardeş senaryolar hala sonucu etkiler. Tuist, Bazel'ın test hatası çıkışını yalnızca raporlar başarısız her hedefteki her hatayı sessize alınmış bir senaryoya atfettiğinde başarıya dönüştürür. Derleme hataları, zaman aşımları, kesintiye uğramış çalıştırmalar, eksik veya tamamlanmamış raporlar ve sessize alınan kümenin dışındaki hatalar Bazel'ın hata durumunu korur.

### Atla {#skip}

Atlama, Bazel hedefi başına çalışır: bir senaryoyu atlamak, Bazel her test çerçevesi için tek tek senaryoları filtreleyemediğinden sağlıklı senaryolar da dahil olmak üzere tüm hedefini hariç tutar. Tercih edin **Sessize al** tüm hedefi hariç tutmayı amaçlamıyorsanız. Komut, derleme günlüklerinin karantina politikasının neleri dışarıda bıraktığını göstermesi için hariç tutulan her hedef etiketini yazdırır.

Atlanan bir hedef artık mevcut değilse, Tuist bunu bir uyarıda belirtir ve bu hariç tutma olmadan çalışır. Eski senaryoları **Etkin** durumuna döndürerek politikalarını kalıcı olarak kaldırın. Hiç test hedefi kalmazsa, Bazel normal "test bulunamadı" çıkış durumunu korur.

<!-- @snippet: ./_quarantined-passing -->

### Karantinaya alınan testleri yeniden çalıştırma {#running-quarantined-tests-again}

Bir düzeltmeyi araştırmak veya doğrulamak için karantina politikasını atlayın:

```sh
tuist bazel test --no-quarantine -- --nocache_test_results //app:tests
```

Senaryoyu **Etkin** durumuna döndürerek hedefini sonraki normal çalıştırmalara dahil edin. Atlanan senaryolar, açıkça dahil edilene kadar yeni çalıştırma üretmez; bu nedenle başarılı yeni çalıştırmalara dayanan bir otomasyon, bunları kurtarabilmesi için önce bir doğrulama çalıştırmasına ihtiyaç duyar.

### Sınırlamalar {#limitations}

- Açık bir `--build_event_json_file` veya `--target_pattern_file`, aktif karantina ile birleştirilemez. Hedef kalıplarını doğrudan iletin.
- Tuist karantina politikasını getiremezse, komut testleri çalıştırmadan önce durur. Asla kısmi bir politika uygulamaz. Kasıtlı olarak politika olmadan çalıştırmak istiyorsanız `--no-quarantine` kullanın.
- Eski bir suite tabanlı kimlik altında kaydedilmiş bir sessize alma ile eşleşen bir hata engelleyici olmaya devam eder ve komut yeniden uygulanacak politikayı adlandırır.

Bazel'ın [test filtreleri](https://bazel.build/docs/user-manual#test-filter), [komut seçenekleri](https://bazel.build/reference/command-line-reference), ve [derleme olayı açıklamaları](https://bazel.build/remote/bep-glossary) altta yatan davranış için.

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
