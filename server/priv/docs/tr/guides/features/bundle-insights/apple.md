---
{
  "title": "Apple",
  "titleTemplate": ":title · Paket içgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Paket İçgörüleri ile iOS, iPadOS, macOS, watchOS ve tvOS paketlerini (.ipa, .xcarchive, .app) analiz edin."
}
---
# Apple {#bundle-insights-apple}

Bir Apple paketini şuraya işaretleyerek analiz edin `tuist inspect bundle` bir arşive, yüklenebilir bir dosyaya veya derlenmiş bir uygulamaya:

::: code-group
```bash [Analyze an .ipa]
tuist inspect bundle App.ipa
```
```bash [Analyze an .xcarchive]
tuist inspect bundle App.xcarchive
```
```bash [Analyze an app bundle]
tuist inspect bundle App.app
```
```bash [Analyze by app name]
tuist inspect bundle App --platforms ios --configuration Debug
```
<!-- -->
:::

macOS'te bir yol yerine bir uygulama adı belirttiğinizde, Tuist derlenmiş `.app` ürünleri Xcode'ın derleme ürünlerinden çözümler (ayarlanmışsa `--derived-data-path` dikkate alarak), aynı `tuist share` şekilde.

<!-- @snippet: ./_upload-result -->

## App Store Connect ile Karşılaştırma {#app-store-connect}

Tuist paketi tam olarak sağladığınız şekilde ölçer ve [app thinning](https://developer.apple.com/documentation/xcode/reducing-your-app-s-size)uygulamaz. Bildirilen boyutlar **evrensel** (inceltilmemiş) varyanta karşılık gelir - App Store Connect'in uygulama dosya boyutları raporunda "Universal" olarak etiketlenen satır - cihaza özel varyantlara değil.

Rakamların Universal satırıyla aynı aralıkta olmasını bekleyin, ancak tamamen aynı olmayabilirler:

- **Kurulum boyutu** Universal kurulum boyutuna yakındır. App Store Connect, ham dosya boyutu ölçümünün yakalayamadığı dosya sistemi blok tahsisi ve Apple'ın kendi tahmini gibi cihaz üzerindeki ek yükleri dahil ettiği için biraz daha yüksek bir değer bildirir.
- **İndirme boyutu** Universal indirme boyutundan düşüktür. Apple, yüklemeden sonra uygulama ikili dosyasını şifreler ve şifrelenmiş veriler daha az verimli sıkıştırılır, bu nedenle App Store'un sıkıştırılmış indirmesi `.ipa` Tuist'in ölçtüğü arşivden daha büyük olur. Bu durum, yüklemeden sonra Apple tarafında gerçekleşir, bu nedenle Tuist'in sayısına yansımaz.

App Store Connect'teki cihaza özel satırlar daha da küçüktür, çünkü app thinning belirli bir cihazın ihtiyaç duymadığı CPU mimarilerini ve varlık varyantlarını kaldırır. Tuist şu anda cihaza özel (inceltilmiş) boyutları bildirmemektedir.

<!-- @snippet: ./_shared -->

