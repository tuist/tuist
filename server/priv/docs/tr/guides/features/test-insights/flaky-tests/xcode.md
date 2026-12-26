---
{
  "title": "Xcode Kararsız Testleri",
  "titleTemplate": ":title · Kararsız Testler · Test İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist ile Xcode projelerindeki kararsız testleri tespit edin, yönetin ve karantinaya alın."
}
---
# Xcode kararsız testleri {#xcode-flaky-tests}

> [!ÖNEMLİ]
> **Gereksinimler**
>
> - <.localized_link href="/guides/features/test-insights/xcode">Xcode test içgörüleri</.localized_link> yapılandırılmış olmalı. Tuist, her test çalıştırmasında yüklenen test içgörüsü olaylarından kararsız testleri tespit eder.

<!-- @snippet: ./_intro -->

![Kararsız Testler sayfası](/images/guides/features/test-insights/flaky-tests-page.png)

## Kararsız test tespiti nasıl çalışır {#how-it-works}

Tuist kararsız testleri iki şekilde tespit eder:

### Test tekrarları {#test-retries}

Tekrarlama özelliğiyle testleri çalıştırdığınızda, Tuist her denemenin sonuçlarını analiz eder. Bir test bazı denemelerde başarısız olup diğerlerinde geçerse, kararsız olarak işaretlenir.

`tuist xcodebuild test` komutuna `-retry-tests-on-failure` veya `-test-iterations` parametrelerini iletin:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -retry-tests-on-failure \
  -test-iterations 3
```

![Kararsız test senaryosu detayı](/images/guides/features/test-insights/flaky-test-case-detail.png)

<!-- @snippet: ./_xcode-cross-run -->

<!-- @snippet: ./_managing -->

## Kararsız testleri karantinaya alma {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

Karantinaya alınmış bir test iki moddan birindedir:

- **Sessize alınmış**: test çalışmaya devam eder, ancak `tuist xcodebuild test` hatayı maskeler. Hatalar yine de kararsız test dedektörüne iletilir, böylece derlemeyi bozmadan testi izlemeye devam edebilirsiniz. Aktif olarak incelediğiniz bir test için bunu seçin.
- **Atlanmış**: xcodebuild `-skip-testing <identifier>` alır, bu nedenle test hiçbir zaman başlamaz. Yeni bir sonuç üretmez ve siz yeniden etkinleştirene kadar kararsız testler panosundan düşer. Test bozuksa, yavaşsa veya çalıştırılması yalnızca boşa harcanan CI dakikaları anlamına gelecek kadar sürekli kararsızsa bunu seçin.

<!-- @snippet: ./_quarantined-passing -->

### Testleri çalıştırma {#running-tests}

`tuist xcodebuild test`, her iki moda da otomatik olarak uyan bir geçiş sarmalayıcısıdır. Bunu xcodebuild'i çağırdığınız gibi kullanın:

```sh
tuist xcodebuild test -scheme MyScheme
```

Atlanan testler, xcodebuild çağrınıza `-skip-testing <identifier>` olarak eklenir ve hiçbir zaman başlamaz. Sessize alınmış testler normal şekilde çalışır; başarısız olurlarsa, hata oluşan derleme durumunda maskelenir.

#### Karantinayı atlama {#bypassing-quarantine}

`tuist xcodebuild test`, sessize alınmış ve atlanmış testler dahil her şeyi çalıştırmak için `--skip-quarantine` parametresini kabul eder:

```sh
tuist xcodebuild test --skip-quarantine -scheme MyScheme
```

#### xcodebuild'i doğrudan çağırma {#calling-xcodebuild-directly}

`tuist xcodebuild test` üzerinden geçemiyorsanız, `tuist test case list` komutuyla karantinaya alınmış testleri kendiniz `-skip-testing` argümanlarına dönüştürün:

```sh
xcodebuild test \
  -scheme MyScheme \
  $(tuist test case list --quarantined --skip-testing)
```

Bu, `tuist xcodebuild test` dışındaki güvenli varsayılandır: sessize alınmış testler için hata maskesi yalnızca bu komutu kullandığınızda gerçekleşir, bu nedenle her iki modu da atlamak geçersiz CI hatalarını önler. Daha hassas kontrole ihtiyacınız varsa, bunun yerine `tuist xcodebuild test` komutunu kullanın.

## Yeni testleri stres testine tabi tutma {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

Bir test senaryosu, projenin varsayılan dalında veya o zamandan beri üzerine gelmiş bir commit'te son 90 gündür CI'da çalıştırılmadıysa yeni olarak sayılır. Birleştirme kuyruğu ile, kuyruğun çalıştırdığı bir test senaryosu, kuyruğun commit'i geldiğinde bilinir ve kuyruk onu düşürürse yeni olarak kalır. Commit'ler, Tuist'in CI'da topladığı <.localized_link href="/guides/features/test-insights/xcode#git-history">Git geçmişi</.localized_link> üzerinden eşleştirilir.

<!-- @snippet: ./_stress-modes -->

Bunu geçiş argümanlarından önce iletin veya CI şeridi başına modu değiştirmek için `TUIST_TEST_STRESS_NEW_TESTS` değişkenini ayarlayın:

```sh
tuist xcodebuild test --stress-new-tests report -scheme MyScheme
```

<!-- @snippet: ./_stress-reruns -->

Yeniden çalıştırmalar, ilk geçişte derlenenleri yeniden kullanır.

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
