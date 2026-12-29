---
{
  "title": "Oluşturulan Xcode projesi",
  "titleTemplate": ":title · Kararsız Testler · Test İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist tarafından oluşturulan bir Xcode projesinde kararsız testleri algılayın, yönetin ve karantinaya alın."
}
---
# Oluşturulan Xcode projesi {#generated-xcode-project-flaky-tests}

> [!ÖNEMLİ]
> **Gereksinimler**
>
> - <.localized_link href="/guides/features/test-insights/xcode">Xcode test içgörüleri</.localized_link> yapılandırılmış olmalı (otomatik oluşturulan şemalar `tuist inspect test` son eylemini içerir; özel şemalara bunun eklenmesi gerekir).

<!-- @snippet: ./_intro -->

![Kararsız Testler sayfası](/images/guides/features/test-insights/flaky-tests-page.png)

## Kararsız test algılama nasıl çalışır {#how-it-works}

Tuist, kararsız testleri iki şekilde algılar:

### Test yeniden denemeleri {#test-retries}

Yeniden deneme özelliğiyle testleri çalıştırdığınızda, Tuist her denemenin sonuçlarını analiz eder. Bir test bazı denemelerde başarısız olur ancak diğerlerinde geçerse, kararsız olarak işaretlenir.

`tuist test` aracılığıyla `-retry-tests-on-failure` veya `-test-iterations` parametrelerini iletin:

```sh
tuist test MyScheme -- -retry-tests-on-failure -test-iterations 3
```

![Kararsız test senaryosu ayrıntısı](/images/guides/features/test-insights/flaky-test-case-detail.png)

<!-- @snippet: ./_xcode-cross-run -->

<!-- @snippet: ./_managing -->

## Kararsız testleri karantinaya alma {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

Karantinaya alınmış bir test iki moddan birindedir:

- **Sessize alınmış**: test çalışmaya devam eder, ancak `tuist test` hatayı maskeler. Hatalar yine de kararsız test algılayıcısını besler, böylece derlemeyi bozmadan testi izlemeye devam edebilirsiniz. Aktif olarak incelediğiniz bir test için bunu seçin.
- **Atlanmış**: xcodebuild `-skip-testing <identifier>` alır, bu nedenle test hiç başlamaz. Yeni bir sonuç üretmez ve siz yeniden etkinleştirene kadar kararsız testler panosundan düşer. Test bozuksa, yavaşsa veya çalıştırılması yalnızca boşa harcanan CI dakikaları olacak kadar kalıcı olarak kararsızsa bunu seçin.

<!-- @snippet: ./_quarantined-passing -->

### Testleri çalıştırma {#running-tests}

`tuist test` her iki moda da otomatik olarak uyar:

```sh
tuist test
```

Atlanan testler xcodebuild'e `-skip-testing` olarak iletilir ve hiç başlamaz. Sessize alınmış testler normal şekilde çalışır; başarısız olurlarsa, hata elde edilen derleme durumunda maskelenir.

Karantinayı tamamen atlamak ve sessize alınmış ve atlanmış testler dahil her şeyi çalıştırmak için:

```sh
tuist test --skip-quarantine
```

## Yeni testleri stres testine tabi tutma {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

Bir test senaryosu, projenin varsayılan dalında veya o zamandan beri üzerine gelmiş bir commit'te son 90 gündür CI'da çalıştırılmamışsa yeni sayılır. Birleştirme kuyruğu ile, kuyruğun çalıştırdığı bir test senaryosu, kuyruğun commit'i geldiğinde bilinir ve kuyruk onu bırakırsa yeni olarak kalır. Commit'ler, Tuist'in CI'da topladığı <.localized_link href="/guides/features/test-insights/xcode#git-history">Git geçmişi</.localized_link> üzerinden eşleştirilir.

<!-- @snippet: ./_stress-modes -->

Her iki modda da, <.localized_link href="/guides/features/selective-testing/generated-xcode-project">seçici test</.localized_link> bir sonraki çalıştırmada kararsız yeni bir test senaryosuna sahip bir test hedefini atlamaz. Hedef tekrar çalışır ve geçit, tüm yeniden çalıştırmalarını geçene kadar test senaryosunu tekrar stres testine tabi tutar.

Bunu iletilen argümanlardan önce iletin veya CI hattı başına modu değiştirmek için `TUIST_TEST_STRESS_NEW_TESTS` değişkenini ayarlayın:

```sh
tuist test --stress-new-tests report
```

<!-- @snippet: ./_stress-reruns -->

Yeniden çalıştırmalar, ilk geçişte derlenenleri yeniden kullanır.

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
