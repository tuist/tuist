---
{
  "title": "Gradle",
  "titleTemplate": ":title · Snapshots · Features · Guides · Tuist",
  "description": "Tuist Gradle eklentisiyle her Compose önizlemesinin anlık görüntüsünü alın veya Paparazzi ve Roborazzi'nin kaydettiklerini yükleyin."
}
---
# Gradle anlık görüntüleri {#gradle-snapshots}

> [!IMPORTANT]
> **Gereksinimler**
>
> - Hesabınız için anlık görüntüler etkinleştirildi. Şu anda yalnızca davetiyeyle kullanılabiliyor: [bize ulaşın](mailto:contact@tuist.dev) veya [topluluk Discord](https://discord.gg/VDX5Tq8x99) kanalında erişim talep edin.
> - <.localized_link href="/guides/install-gradle-plugin">Tuist Gradle eklentisini</.localized_link>.
> - [Paparazzi](https://github.com/cashapp/paparazzi) veya [Roborazzi](https://github.com/takahirom/roborazzi) ile anlık görüntü aldığınız modüllerde kurun.

Tuist Gradle eklentisi, Paparazzi ve Roborazzi'nin kaydettiği görselleri yükler ve Tuist bunları <.localized_link href="/guides/features/snapshots#how-it-works">temel sürüm</.localized_link> ile karşılaştırır. Paparazzi'nin uygulandığı modüllerde eklenti, her Compose `@Preview`'sunu işleyen bir test de oluşturur, böylece anlık görüntü testlerini elle yazmanıza gerek kalmaz.

## Kurulum {#set-up}

`settings.gradle.kts` dosyanızda anlık görüntüleri etkinleştirin:

```kotlin
tuist {
    snapshots {
        enabled = true
        set = "android-phone" // Defaults to the Gradle project's path.
    }
}
```

## Çalıştırma {#run}

CI ortamında `./gradlew test` önizlemeleri işler ve yükler; değişiklik yapıldıysa ve kimse bu değişiklikleri onaylamadıysa derleme başarısız olur. Yerel çalıştırmalar hiçbir şey yüklemez çünkü işlenmemiş değişiklikleri yüklerler. CI ortamında yüklemeleri kapatmak için `-Ptuist.snapshots=false` parametresini kullanın.

`recordPaparazziDebug` gibi Paparazzi ve Roborazzi kayıt görevleri, anlık görüntüler etkinleştirildiğinde her zaman yükleme yapar.

## Seçenekler {#options}

`snapshots` bloğu şu seçenekleri alır:

- `enabled`: Anlık görüntülerin yüklenip yüklenmeyeceği. Varsayılan değeri `false`..
- `set`: Derlemelerin karşılaştırıldığı küme. Varsayılan değeri Gradle projesinin yoludur.
- `directory`: Gradle projesine göre yüklenecek görsellerin bulunduğu dizin. Varsayılan değeri, oluşturulan önizleme testinin veya anlık görüntü kütüphanesinin yazdığı konumdur.
- `failOnChanges`: Kimse tarafından onaylanmayan değişikliklerde derlemenin başarısız olup olmayacağı. Varsayılan değeri `true`..
- `diffThreshold`: Bir görselin değişmiş sayılması için farklılık gösterebilecek piksel oranı (0 ile 1 arasında). Varsayılan değeri `0`..
- `previews { generateTests }`: Compose önizleme testinin oluşturulup oluşturulmayacağı. Varsayılan değeri `true`..
- `previews { packageTrees }`: Önizlemeler için taranan paketler. Varsayılan değeri Android namespace'idir.
- `previews { includePrivatePreviews }`: Özel `@Preview` fonksiyonlarının da işlenip işlenmeyeceği. Varsayılan değeri `false`..
- `previews { theme }`: Android önizlemelerinin işlendiği tema. Varsayılan değeri Paparazzi'nin temasıdır.
