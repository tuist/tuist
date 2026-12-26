---
{
  "title": "Oluşturulan Xcode projesi",
  "titleTemplate": ":title · Snapshot'lar · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist tarafından oluşturulan bir projenin her SwiftUI önizlemesinin snapshot'ını alın ve değişiklikleri Tuist'te inceleyin."
}
---
# Oluşturulan Xcode projesi snapshot'ları {#generated-xcode-project-snapshots}

> [!IMPORTANT]
> **Gereksinimler**
>
> - Hesabınız için snapshot'lar etkinleştirildi. Şu anda yalnızca davetiye ile erişilebilir: [bize ulaşın](mailto:contact@tuist.dev) veya [Discord topluluğu](https://discord.gg/VDX5Tq8x99) erişim talep edin.
> - Tuist'e <.localized_link href="/guides/get-started/generated-xcode-project">bağlı bir proje</.localized_link>.
> - Önizlemeleri oluşturmak için iOS 17 veya macOS 14.

Bu  [tuist/snapshots](https://github.com/tuist/snapshots) kitaplığı, uygulamanızdaki her SwiftUI önizlemesini bir görüntüye dönüştürür, böylece snapshot testlerini elle yazmanıza gerek kalmaz. `tuist test` çalıştırma sonrasında görüntüleri yükler ve Tuist bunları <.localized_link href="/guides/features/snapshots#how-it-works">temel sürümle</.localized_link> karşılaştırır..

## Kurulum {#set-up}

Paketi `Tuist/Package.swift` dosyasına ekleyin:

```swift
let package = Package(
    name: "App",
    dependencies: [
        .package(url: "https://github.com/tuist/snapshots", .upToNextMinor(from: "0.1.0")),
    ]
)
```

Ardından, uygulamanıza ve `TuistSnapshotsTesting`'e bağımlı bir birim testi hedefi ve onu çalıştıran bir şema ekleyin. Şema, snapshot kümesini adlandırır:

```swift
import ProjectDescription

let project = Project(
    name: "App",
    targets: [
        // Your app target, named "App".
        .target(
            name: "AppSnapshotTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.app-snapshot-tests",
            deploymentTargets: .iOS("17.0"),
            sources: ["Tests/AppSnapshotTests/**"],
            dependencies: [
                .target(name: "App"),
                .external(name: "TuistSnapshotsTesting"),
            ]
        ),
    ],
    schemes: [
        .scheme(
            name: "AppSnapshots",
            buildAction: .buildAction(targets: [.target("App")]),
            testAction: .targets([.testableTarget(target: "AppSnapshotTests")])
        ),
    ]
)
```

Hedefe bir test sınıfı ekleyin. Her önizleme kendi testine dönüşür:

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

Paketi çekmek için `tuist install` komutunu çalıştırın.

## Çalıştırma {#run}

Şemayı `tuist test` ile çalıştırın, her zaman aynı simülatörde çalıştırın çünkü farklı bir cihaz farklı boyutlarda görüntüler oluşturur:

```bash
tuist test AppSnapshots --device "iPhone 17"
```

CI ortamında, testlerin oluşturduğu görüntüler çalıştırma sonrasında yüklenir ve görüntüler değiştiyse ve kimse değişiklikleri onaylamadıysa komut başarısız olur. Yerel çalıştırmalar hiçbir şey yüklemez, çünkü commit edilmemiş değişiklikleri yüklerlerdi.

> [!TIP]
> <.localized_link href="/guides/features/selective-testing">Seçici test</.localized_link> ile, bir snapshot test hedefi yalnızca görüntüleri başarılı olduğunda veya onaylandığında atlanır; bu nedenle, yeniden çalıştırma, değişikliklerini kimsenin incelemediği bir hedefi atlayamaz. Bir çalıştırma hedefleri atladığında, oluşturmadığı görüntüler kaldırılmış değil, atlanmış olarak sayılır.

<!-- @snippet: ./_previews-library -->
