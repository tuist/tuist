---
{
  "title": "Bazel Derleme İçgörüleri",
  "titleTemplate": ":title · Derleme İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist panosunda Bazel komut süresini, önbellek toplamlarını ve kritik yol tanılarını izleyin."
}
---
# Bazel derleme içgörüleri {#bazel-build-insights}

Tamamlanan her `build`, `test` ve diğer Bazel komutu projenin **Çağrılar** panosunda görünür: komut türü, çıkış durumu, başlangıç ve bitiş zamanı, süre ve Bazel'in aynı çağrıya atfettiği önbellek isabetleri, ıskalamaları, indirmeler ve yüklemeler.

Çağrı verileri Bazel'in [Build Event Protocol](https://bazel.build/remote/bep) aracılığıyla iletilir. Kurulum, `tuist bazel setup` çalıştırdığınızda bunu sizin için ayarlar; çağrıları görmeye başlamak için ek bayraklara gerek yoktur.

## Panonun gösterdikleri {#what-the-dashboard-shows}

Her çağrı şunları kaydeder:

- Bazel'in çalıştırdığı komut, çıkış kodu, başlangıç ve bitiş zamanı ve toplam süre.
- Eylem, hedef ve paket sayıları.
- Sınırlı bir derleme zaman çizelgesi ve kritik yol özeti.
- Çağrıya atfedilen önbellek isabetleri, ıskalamaları, indirmeler ve yüklemeler.
- Çalıştırma sırasında yakalanan ilerleme günlüğü satırları, yürütme sırasına göre.
- Bazel sürümü, Bazel bunları raporladığında git dalı ve commit'i ve çalıştırmanın CI'da gerçekleşip gerçekleşmediği.

Bazel'in tamamlanmış bir çağrıya atfedemediği önbellek etkinliği, örneğin bir komut çalıştırma sırasında yarıda kesildiğinde, yine de projenin **Genel Bakış** sayfasında ham bir uzak önbellek gözlemi olarak görünür. Komut başarısının, süresinin veya test sonuçlarının bir kanıtı olarak değerlendirilmez.

## Özel meta veriler {#custom-metadata}

Farklı ekiplerden, donanımlardan veya iş akışlarından gelen çalıştırmaları karşılaştırmak için çağrılara anahtar-değer verileri ekleyin. Değerler her çağrının ayrıntı sayfasında ve uygulama programlama arayüzü ile Model Context Protocol araçları aracılığıyla görünür.

Meta verileri Bazel'in yerleşik `--build_metadata` bayrağı ile ayarlayın:

```bash
bazel build --build_metadata=TICKET=TUIST-123 --build_metadata=RUNNER=macos-14 //...
```

Veya bunları `.bazelrc`:

```text
build:ci --build_metadata=RUNNER=macos-14
```

Her çağrı en fazla 20 özel giriş taşıyabilir. Anahtarlar en fazla 50, değerler ise en fazla 500 karakter içerebilir. Bu sınırları aşan girişler, çağrı depolanmadan önce düşürülür; bu nedenle geçersiz bir giriş, raporun geri kalanının kaydedilmesini engellemez.

Tuist'in derleme ortamından türettiği bağlam anahtarları, örneğin `CI`, `GIT_BRANCH` ve `GIT_COMMIT`, çağrıdaki birinci sınıf alanları zaten doldurdukları için özel değerler olarak saklanmaz.

Özel meta veriler, panoda ve uygulama programlama arayüzü ile Model Context Protocol araçları aracılığıyla proje üyeleri tarafından görülebilir. Bunları kimlik bilgileri, erişim belirteçleri veya diğer hassas veriler için kullanmayın.

## Devre dışı bırakma {#opting-out}

Build Event Protocol akışı komut satırı argümanlarını, ortam değerlerini ve komut çıktısını taşır. Tuist yalnızca yukarıda listelenen tamamlanmış komut alanlarını saklar ve geri kalanını atar, ancak olay akışını hiç göndermemeyi tercih ederseniz kurulumu şu komutla yeniden çalıştırın:

```bash
tuist bazel setup --no-build-insights
```

Oluşturulan `.bazelrc.tuist` yalnızca uzak önbelleği yapılandırır. Çağrılar panoda görünmeyi durdurur ve önbellek gözlemleri **Genel Bakış** sayfasında kalır.

## Veri saklama {#data-retention}

Tuist, Bazel çağrılarını ve günlüklerini 90 gün boyunca saklar. Bakınız: <.localized_link href="/guides/server/data-retention">veri saklama</.localized_link> tam politikası için.
