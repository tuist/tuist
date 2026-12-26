---
{
  "title": "iPhone uygulamasıyla önizlemeleri çalıştır",
  "titleTemplate": ":title · Önizlemeler · Tuist",
  "description": "Tuist iOS uygulamasıyla Apple önizlemelerini bulun, filtreleyin ve erişin."
}
---
# iPhone uygulamasıyla önizlemeleri çalıştır

Yükleyin [Tuist iOS uygulamasını App Store'dan](https://apps.apple.com/us/app/tuist/id6748460335) Apple önizlemelerinizi bulmak ve görüntülemek için. Yayınlama iş akışının imzalama ve cihaz uygunluğu gereksinimleri hâlâ geçerlidir.

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/images/guides/features/ios-icon.png" style="height: 100px;" />
    <img src="/images/guides/features/tuist-app.png" style="width: 220px; padding-top: 8px;" />
    <a href="https://apps.apple.com/us/app/tuist/id6748460335" target="_blank" style="padding-top: 10px;">
        <img src="https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg" alt="Download on the App Store" style="height: 40px;">
    </a>
</div>

Uygulama adına veya sürüm notlarına göre arama yapın, ardından önizlemeleri filtrelemek için bir kanal seçin. Seçin **Tümü** seçeneğiyle kanalsız önizlemeler dahil tüm kanallara göz atın. Tam sürüm notlarını okumak için bir önizlemeyi açın.

## İstemci ve sunucu uyumluluğu {#client-and-server-compatibility}

Tuist uygulamasını güncel tutun. Tuist'i kendiniz barındırıyorsanız, kanal filtrelemeyi ve sürüm notlarını kullanmak için sunucunuzu güncelleyin. Eski sunucularda filtreleme yapmadan önizlemelere göz atmaya devam edebilirsiniz.

## Uygulama içi güncelleme bildirimleri {#in-app-update-notifications}

The [Tuist SDK](https://github.com/tuist/sdk) Apple uygulamanızın daha yeni bir önizlemeyi algılayıp test kullanıcılarını bilgilendirmesini sağlar. Güncellemeleri aynı **önizleme kanalı**. `tuist share --track` ile yayınlanan önizlemeler için, bu açık kanalı kullanır. Açık bir kanal yoksa git dalı kullanılır, bu nedenle `main` dalından oluşturulan bir önizleme yalnızca `main` dalındaki daha yeni önizlemeler hakkında bildirim gönderir.

### Kurulum {#sdk-installation}

Tuist SDK'yı Swift Package bağımlılığı olarak ekleyin:

```swift
.package(url: "https://github.com/tuist/sdk", .upToNextMajor(from: "0.1.0"))
```

### Güncellemeleri izleme {#sdk-monitor-updates}

Yeni önizleme sürümlerini periyodik olarak kontrol etmek için `monitorPreviewUpdates` kullanın:

```swift
import TuistSDK

struct MyApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .task {
                    TuistSDK(
                        fullHandle: "myorg/myapp",
                        apiKey: "your-api-key"
                    )
                    .monitorPreviewUpdates()
                }
        }
    }
}
```

### Tek seferlik güncelleme kontrolü {#sdk-single-check}

Manuel güncelleme kontrolü için:

```swift
let sdk = TuistSDK(
    fullHandle: "myorg/myapp",
    apiKey: "your-api-key"
)

if let preview = try await sdk.checkForUpdate() {
    print("New version available: \(preview.version ?? "unknown")")
}
```

### Güncelleme izlemeyi durdurma {#sdk-stop-monitoring}

`monitorPreviewUpdates` iptal edilebilen bir `Task` döndürür:

```swift
let task = sdk.monitorPreviewUpdates { preview in
    // Handle update
}

// Later, to stop monitoring:
task.cancel()
```

> [!NOTE]
> Güncelleme kontrolü, simülatörlerde ve App Store derlemelerinde otomatik olarak devre dışı bırakılır.
