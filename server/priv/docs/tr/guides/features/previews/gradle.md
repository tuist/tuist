---
{
  "title": "Gradle önizlemeleri",
  "titleTemplate": ":title · Önizlemeler · Tuist",
  "description": "Tuist Önizlemeleri ile Gradle projelerinden Android uygulamaları ve yerel komut satırı araçları oluşturun ve paylaşın."
}
---
# Gradle önizlemeleri

Gradle üzerinden doğrudan Android uygulamaları ve yerel komut satırı araçları oluşturun ve paylaşın. Şununla başlayın: <.localized_link href="/guides/get-started/gradle-project">Gradle proje kılavuzu</.localized_link> projeyi bağlamak ve kimlik doğrulamak için.

## Android uygulamaları

```bash
./gradlew :app:tuistShareDebug
```

`dev.tuist` ayar eklentisi, Android Gradle Eklentisinden (8.8.2 veya üzeri) gelen her uygulama varyantı için bir `tuistShare<Variant>` görevi kaydeder. Uygulama modülünüz ve varyantınızla `app` ve `Debug` kısımlarını değiştirin; örneğin bir ürün çeşidi için `:app:tuistShareDemoDebug`. Görev, APK'yı yayınlamadan önce Gradle'ın bildirilen yapı bağımlılıkları üzerinden derler. Derleme çıktıları güncelse veya derleme önbelleğinden geri yüklendiyse de çalışır.

Yalnızca tek, imzalı, evrensel bir uygulama APK'sı desteklenir. Android'in hata ayıklama varyantı normalde bir hata ayıklama imzalama anahtarı kullanır; yayın varyantları kendi imzalama yapılandırmanıza ihtiyaç duyar. Görev, kimlik doğrulama veya yükleme öncesinde APK imzasını doğrular. İmzasız, geçersiz, enstrümantasyon ve bölünmüş APK'lar reddedilir. Kütüphane modülleri, test APK'ları ve Android Uygulama Paketleri (`.aab`) yayınlama hedefleri değildir.

## Yerel komut satırı araçları

Gradle'ın `cpp-application` veya `swift-application` eklentisini kullanan projeler, her yerel ikili dosya için bir paylaşma görevi alır:

```bash
./gradlew :app:tuistShareMainDebug
```

Görev, başlatıcısı ve çalışma zamanı kütüphaneleri dahil olmak üzere kurulu dağıtımı derler ve paketler. Yayın ikili dosyası için `tuistShareMainRelease` kullanın. Birden fazla makineyi hedefleyen projelerin her ikili dosya için bir görevi vardır; adlarını bulmak için `./gradlew :app:tasks --all` komutunu çalıştırın.

arm64 veya x86_64 için yerel macOS ve Linux yürütülebilir dosyaları desteklenir. Gradle eklentinizin gerektirdiği araç zinciri ile hedef platformda derleme yapın. JVM uygulamaları ve bunların oluşturduğu başlatıcı betikleri bu entegrasyon tarafından desteklenmez.

## Yayınlama davranışı

Paylaşma görevleri, Tuist CLI'yi çağırmadan eklentinin mevcut Tuist kimlik bilgilerini kullanarak yayın yapar. Normal `assemble`, `build` ve test görevleri hiçbir zaman önizleme yayınlamaz.

Paylaştıktan sonra, bağlantıyı kopyalamak için **Önizlemeler** projenizde açın. Aynı derleme ve kanalın paylaşımını tekrarlamak, bir derleme önbelleği isabetinden sonra bile yayını yeniden kullanır. Başarısız veya onaylanmamış yüklemeler paylaşma görevini başarısız kılar; başarılı önizlemeler olarak raporlanmazlar.

## CI ve kanallar

Yapılandırın <.localized_link href="/guides/integrations/continuous-integration">CI kimlik doğrulamasını</.localized_link> eklentinin diğer kimlik doğrulamalı özellikleri için kullandığınız aynı kimlik bilgileriyle yapın, ardından yayınlamayı açıkça talep edin:

```bash
./gradlew :app:tuistShareDebug --track nightly
```

Aynı şekilde yerel bir paylaşma görevine `--track nightly` ekleyin. Görevler yapılandırılmış Tuist projesini, sunucu URL'sini ve proxy ayarlarını kullanır. Önizleme yayınlaması her zaman kimlik doğrulama gerektirir. Git revizyon meta verileri, sürüm notları ve otomatik çekme isteği yorumları bu görevler tarafından eklenmez.

Barındırılan Tuist'te yapı yayınları 30 gün sonra sona erer. Kendi kendine barındırılan örnekler `TUIST_APP_PREVIEW_RETENTION_DAYS` kullanır; bu değeri ayarlamamak bu aile için sona ermeyi devre dışı bırakır. Süresi dolmuş yayınlar aynı niyet tekrarlanarak canlandırılamaz.

## Mevcut bir APK'yı paylaşma

Bu iş akışının dışında derlenen bir APK için veya eski yükleme akışıyla sürüm notlarını dahil etmek için CLI kullanılabilir olmaya devam eder:

```bash
tuist share app/build/outputs/apk/debug/app-debug.apk \
  --track nightly --release-notes "Improve checkout"
```

Bakınız <.localized_link href="/guides/features/previews#run-a-preview">Önizleme çalıştırma</.localized_link> yayınlanan derlemeleri çalıştırma, erişim, kanallar ve README rozetleri için.

<!-- @snippet: ./_tuist-share -->
