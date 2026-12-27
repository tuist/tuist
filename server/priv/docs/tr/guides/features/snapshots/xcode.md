---
{
  "title": "Xcode",
  "titleTemplate": ":title · Snapshots · Özellikler · Kılavuzlar · Tuist",
  "description": "Bir Xcode projesindeki her SwiftUI önizlemesinin anlık görüntüsünü alın ve değişiklikleri Tuist'te inceleyin."
}
---
# Xcode Snapshots {#xcode-snapshots}

> [!IMPORTANT]
> **Gereksinimler**
>
> - Hesabınızda Snapshots özelliğinin etkin olması gerekir. Şu anda yalnızca davetlilere açıktır: [bize ulaşın](mailto:contact@tuist.dev) veya [topluluk Discord](https://discord.gg/VDX5Tq8x99) erişim talep etmek için
> - Tuist'e <.localized_link href="/guides/get-started/existing-xcode-project">bağlı bir proje</.localized_link>.
> - Önizlemeleri oluşturmak için iOS 17 veya macOS 14.

The [tuist/snapshots](https://github.com/tuist/snapshots) kütüphanesi, uygulamanızdaki her SwiftUI önizlemesini bir görüntüye dönüştürür, böylece anlık görüntü testlerini elle yazmanıza gerek kalmaz. `tuist xcodebuild test` çalıştırma sonrasında görüntüleri yükler ve Tuist bunları <.localized_link href="/guides/features/snapshots#how-it-works">temel sürüm</.localized_link> ile karşılaştırır..

## Kurulum {#set-up}

1. Xcode'da, `0.1.0` sürümünden itibaren `https://github.com/tuist/snapshots` paketini ekleyin.
2. Uygulamanızın barındırdığı bir birim testi hedefi, örneğin `AppSnapshotTests` oluşturun ve paketin `TuistSnapshotsTesting` ürününü buna bağlayın.
3. Bu hedefe bir test sınıfı ekleyin. Her önizleme kendi testine dönüşür:

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

4. Hedefi çalıştıran bir şema ekleyin, örneğin `AppSnapshots`. Şema, anlık görüntü kümesine ad verir.

## Çalıştırma {#run}

Testleri `tuist xcodebuild test` üzerinden, her zaman aynı simülatörde çalıştırın, çünkü farklı bir cihaz farklı boyutta görüntüler oluşturur:

```bash
tuist xcodebuild test -scheme AppSnapshots -destination 'platform=iOS Simulator,name=iPhone 17'
```

CI ortamında, testlerin oluşturduğu görüntüler çalıştırma sonrasında yüklenir ve görüntülerde bir değişiklik olduğu halde kimse bu değişiklikleri onaylamazsa komut başarısız olur. Yerel çalıştırmalar hiçbir şey yüklemez, çünkü commit edilmemiş değişiklikleri yüklemiş olurlar.

<!-- @snippet: ./_previews-library -->
