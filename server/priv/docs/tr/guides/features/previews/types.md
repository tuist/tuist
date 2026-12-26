---
{
  "title": "Desteklenen önizleme türleri",
  "titleTemplate": ":title · Önizlemeler · Tuist",
  "description": "Mobil uygulamalar, macOS uygulamaları ve komut satırı önizlemeleri için paketleme ve uyumluluk gereksinimleri."
}
---
# Desteklenen önizleme türleri

Önizleme türü, onu oluşturan derleme sisteminden bağımsız olarak, neyi paketlediğinizi ve nerede çalışabileceğini belirler. Her yayınlama iş akışının kendi imzalama ve uygunluk gereksinimleri vardır.

## Mobil uygulamalar {#mobile-apps}

- **Android:** imzalı bir uygulama APK'sı. Alıcıların uyumlu bir Android cihaza veya emülatöre ihtiyacı vardır. Android App Bundle'lar (`.aab`) önizleme kurulum paketleri değildir.
- **Apple:** simülatör için bir uygulama paketi veya fiziksel cihazlar için dışa aktarılmış bir IPA. Cihaz derlemeleri, alıcının cihazına kurulmasına izin veren bir sağlama profili gerektirir.

İlgili <.localized_link href="/guides/features/previews/xcode">Xcode</.localized_link>, <.localized_link href="/guides/features/previews/gradle">Gradle</.localized_link>, ve <.localized_link href="/guides/features/previews/bazel">Bazel</.localized_link> kılavuzları, her iş akışının hangi çıktıları yayınlayabileceğini açıklar. Örneğin, Bazel ve Struo yayınlaması uygun Apple simülatörü ve macOS uygulamalarını destekler, fiziksel cihaz derlemelerini desteklemez.

## Masaüstü uygulamaları {#desktop-apps}

Derlenmiş bir macOS uygulama paketini paylaşın:

```bash
tuist share path/to/MyApp.app
```

İmzalama ve notere sunma gereksinimleri geçerliliğini korur. Bir masaüstü uygulama paketi, alıcıların önizlemeleri çalıştırmak için kullanabileceği Tuist macOS uygulamasından farklıdır.

## Komut satırı araçları {#command-line-tools}

macOS veya Linux üzerinde bağımsız bir yürütülebilir dosya paylaşın:

```bash
tuist share path/to/my-tool
```

CLI'ın kaynak paketlerine, dinamik kütüphanelere veya yardımcı yürütülebilir dosyalara ihtiyacı varsa, bir dağıtım dizini oluşturun ve giriş noktasını bu dizine göreli olarak belirtin:

```bash
tuist share path/to/distribution --executable bin/my-tool
```

Dağıtım dizininin tamamı yüklenir. Aracınızın ihtiyaç duyduğu kütüphaneleri, kaynakları ve yardımcıları ekleyin ve derleme dizininiz dışında çalışabileceğinden emin olun. Betiklerin, alıcının sisteminde kurulu bir shebang ve yorumlayıcıya ihtiyacı vardır.

Yürütülebilir dosyaların kendi simgesi yoktur. Önizlemede bir simge göstermek için `--icon` ile bir PNG iletin, örneğin bir Linux masaüstü uygulaması için:

```bash
tuist share path/to/distribution --executable bin/my-app --icon path/to/icon.png
```

## Birden fazla CLI hedefi {#multiple-cli-targets}

Bir önizleme, tek bir commit için aynı CLI'ın derlemelerini gruplandırır; her derleme bir işletim sistemi ve bir veya daha fazla CPU mimarisi için bir dağıtım içerir. Örneğin, bir önizleme macOS arm64, macOS x86_64 ve Linux x86_64 dağıtımlarını içerebilir. Evrensel bir macOS yürütülebilir dosyası, tek bir derlemede her iki Mac mimarisini de kapsar.

Her hedefi ayrı ayrı derleyin, ardından dağıtımları aynı Git checkout'undan, aynı giriş noktası temel adı ve track kullanarak sırayla yayınlayın:

```bash
tuist share dist/macos-arm64 --executable bin/tuist --track pr
tuist share dist/macos-x86_64 --executable bin/tuist --track pr
tuist share dist/linux-x86_64 --executable bin/tuist --track pr
```

Bu yüklemeler, aynı önizleme bağlantısına derlemeler ekler. Yüklemeler arasında proje, commit, yayınlama hesabı, CLI adı ve track aynı kalmalıdır. Tuist, alıcının işletim sistemi ve CPU mimarisiyle eşleşen derlemeyi seçer.

## İstemci ve sunucu uyumluluğu {#client-and-server-compatibility}

Masaüstü ve komut satırı önizlemelerini çalıştırmak için güncel bir Tuist CLI kullanın. Tuist'i kendiniz barındırıyorsanız, bu türleri yayınlamadan önce sunucunuzu güncelleyin. Mobil önizlemeler eski istemcilerle çalışmaya devam eder.

Alıcılarınızın işletim sistemleri ve CPU mimarileri için derleyin. Tuist, uygulamanızı çapraz derlemez veya bağımlılıklarını yüklemez; Linux araçlarının da uyumlu sistem kütüphanelerine ihtiyacı vardır.

Önizlemeler bir korumalı alanda değil, kullanıcı hesabınızın izinleriyle çalışır. Yalnızca güvendiğiniz yazarlardan ve çekme isteklerinden gelen derlemeleri çalıştırın.

Bakınız <.localized_link href="/guides/features/previews/run/cli">Önizlemeleri CLI ile çalıştırma</.localized_link> yürütme davranışı ve bağımsız değişken yönlendirme için, ayrıca <.localized_link href="/guides/features/previews#visibility">önizleme genel bakış</.localized_link> erişim, track'ler ve README rozetleri için.
