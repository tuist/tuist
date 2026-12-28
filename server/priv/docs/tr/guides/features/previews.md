---
{
  "title": "Önizlemeler",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Önizlemeler ile mobil uygulamaları, masaüstü uygulamalarını ve komut satırı araçlarını paylaşın; böylece ekip arkadaşlarınız bir derlemeyi yerel olarak yeniden derlemeden deneyebilir."
}
---
# Önizlemeler {#previews}

Tuist Önizlemeler, ekip arkadaşlarınızın mobil uygulamaları, masaüstü uygulamalarını ve komut satırı araçlarını yerel olarak yeniden derlemeden denemesine olanak tanır. Derlemenizi Tuist projenize yayınlayın ve ardından önizleme bağlantısını paylaşın.

## Neleri önizleyebilirsiniz {#what-you-can-preview}

- **Mobil uygulamalar:** Android APK'ları ve Apple uygulama paketleri veya IPA'ları. Desteklenen cihazlar, simülatörler ve imzalama gereksinimleri yayınlama iş akışına bağlıdır.
- **Masaüstü uygulamalar:** macOS uygulama paketleri.
- **Komut satırı araçları:** macOS veya Linux çalıştırılabilir dosyaları, tek başlarına veya bağımlılıklarıyla birlikte paketlenmiş olarak.

Bakınız <.localized_link href="/guides/features/previews/types">Desteklenen türler</.localized_link> paketleme ve uyumluluk gereksinimleri için. Yapıt türü bir önizlemenin nerede çalışabileceğini belirler; hangi derleme sisteminin onu ürettiğini belirlemez.

## Önizleme yayınlama {#publish-a-preview}

Kurulum ve yayınlama komutları için derleme sisteminizi seçin:

<.home_cards>
  <.home_card
    title="Xcode"
    details="Share applications from existing Xcode projects or Tuist-generated projects."
    link="/guides/features/previews/xcode"
  />
  <.home_card
    title="Gradle"
    details="Share Android apps and native command-line tools from Gradle projects."
    link="/guides/features/previews/gradle"
  />
  <.home_card
    title="Bazel"
    details="Share Android apps, Apple apps, and command-line tools with companion Bazel rules."
    link="/guides/features/previews/bazel"
  />
  <.home_card
    title="Struo"
    details="Publish eligible Android, Apple simulator, and macOS applications with Struo's native artifact provider."
    link="/guides/features/previews/struo"
  />
</.home_cards>

Zaten desteklenen bir derlemeniz varsa, <.localized_link href="/cli/share">`tuist share`</.localized_link> kullanarak derleme sistemi entegrasyonu olmadan yayınlayın. Paketleme ve imzalama gereksinimleri geçerliliğini korur.

## Önizleme çalıştırma {#run-a-preview}

Alıcıların, önizlemeyi üreten derleme sistemine ihtiyacı yoktur. Uyumlu bir derlemeye nasıl erişileceğini seçin:

<.home_cards>
  <.home_card
    title="CLI"
    details="Run mobile apps, macOS apps, and command-line previews with tuist run."
    link="/guides/features/previews/run/cli"
  />
  <.home_card
    title="macOS app"
    details="Run compatible Apple previews through the Tuist menu bar app."
    link="/guides/features/previews/run/macos"
  />
  <.home_card
    title="iPhone app"
    details="Find and access your Apple previews on iPhone."
    link="/guides/features/previews/run/ios"
  />
</.home_cards>

## Görünürlük {#visibility}

Önizlemeler, projenin varsayılan görünürlüğünü kullanır. Özel önizlemeler kimlik doğrulama ve proje erişimi gerektirir. <.localized_link href="/guides/features/remote-builds">Uzaktan derlemeler</.localized_link> ile oluşturulan önizlemeler, herkese açık bir projede bile her zaman özeldir. Önizlemeleri yalnızca derleme herkesle paylaşılabildiğinde proje ayarlarından herkese açık yapın. Herkese açık görünürlük, platform imzalama veya cihaza yükleme gereksinimlerini atlamaz.

## Kanallar {#tracks}

Kanallar, önizlemeleri dahili test kullanıcıları için `beta` veya otomatik derlemeler için `nightly` gibi adlandırılmış gruplar halinde düzenler. İş akışınız için yayınlama komutuyla bir kanal belirtin; kanallar ilk kullanıldıklarında tembelce oluşturulur. Önizlemeleri amacına göre gruplandırmak ve Tuist kontrol panelinde önizlemeleri filtrelemek için bunları kullanın.

## README rozeti {#readme-badge}

En son önizlemeye yönlendiren bir rozeti deponuzun `README` dosyasına ekleyin:

[![Tuist Önizleme](https://tuist.dev/Dimillian/IcySky/previews/latest/badge.svg)](https://tuist.dev/Dimillian/IcySky/previews/latest)

Hesap ve proje tanıtıcılarını kendinizinkilerle değiştirin:

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest)
```

Proje farklı paket tanımlayıcılarına sahip birden fazla uygulama içeriyorsa, uygulamayı seçmek için bir `bundle-id` sorgu parametresi ekleyin:

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest?bundle-id=com.example.app)
```
