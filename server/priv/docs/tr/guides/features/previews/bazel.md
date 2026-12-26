---
{
  "title": "Bazel önizlemeleri",
  "titleTemplate": ":title · Önizlemeler · Tuist",
  "description": "Bazel'den Android uygulamalarını, Apple uygulamalarını ve komut satırı araçlarını önizleme olarak yayınlayın."
}
---
# Bazel önizlemeleri

Mevcut Bazel hedeflerinizden Android APK'larını, Apple simülatör ve macOS uygulamalarını ve komut satırı araçlarını yayınlayın. Paylaşmak istediğiniz her çıktı için bir önizleme hedefi ekleyin; standart derlemeleriniz değişmeden kalır.

## Kurulum

Ekle [Tuist deposundan `rules_tuist` dosyasını](https://github.com/tuist/tuist/tree/main/bazel) kullanmak istediğiniz commit'i sabitleyerek `MODULE.bazel` dosyasına ekleyin:

```starlark
bazel_dep(name = "rules_tuist")

git_override(
    module_name = "rules_tuist",
    remote = "https://github.com/tuist/tuist.git",
    commit = "FULL_COMMIT_SHA",
    strip_prefix = "bazel",
)
```

Mevcut uygulama hedeflerinizi, yerel SDK'larınızı ve imzalama kurulumunuzu koruyun. Yayınlama araçlarını Bazel sağlar.

Doğrudan Bazel'den oturum açın:

```bash
bazel run @rules_tuist//:login
```

Bu, kimlik bilgilerini Tuist CLI ve Gradle eklentisiyle paylaşır; mevcut bir oturum açma da geçerlidir. CI ortamında `TUIST_TOKEN` kullanın veya Tuist'in <.localized_link href="/guides/integrations/continuous-integration">OIDC kimlik doğrulaması</.localized_link> ile oturum açma hedefini çalıştırın. Kimlik bilgilerini asla BUILD dosyalarına veya kural niteliklerine eklemeyin. Kendi barındırdığınız bir örneğe oturum açmak için `-- --url https://tuist.example.com` parametresini iletin.

`BUILD.bazel` dosyanızda yalnızca ihtiyacınız olan bağdaştırıcıyı yükleyin:

```starlark
load("@rules_tuist//:android.bzl", "android_preview")

android_preview(name = "preview_android", app = ":android_app")
```

Apple uygulamaları için:

```starlark
load("@rules_tuist//:apple.bzl", "apple_preview")

apple_preview(name = "preview_ios", app = ":ios_app")
apple_preview(name = "preview_macos", app = ":macos_app")
```

`cc_binary` gibi çalıştırılabilir hedefler için:

```starlark
load("@rules_tuist//:executable.bzl", "executable_preview")

executable_preview(name = "preview_cli", binary = ":my_tool")
```

Çalıştırılabilir önizleme, hedefin bildirilen çalışma zamanı dosyalarını içerir. Aracınızın ihtiyaç duyduğu kütüphaneleri ve kaynakları Bazel hedefinde bildirin ve derleme dizininiz dışında da çalışacak yollar kullanın.

## Derle ve yayınla

```bash
bazel run //:preview_android -- \
  --publish --project acme/app --track review
bazel run //:preview_ios --platforms=//platforms:ios_simulator -- \
  --publish --project acme/app --track review
bazel run //:preview_macos -- --publish --project acme/app --track review
bazel run //:preview_cli -- --publish --project acme/app --track review
```

Uygulama ve simülatör platform etiketlerini kendinizinkilerle değiştirin. Kendi barındırdığınız bir Tuist kaynağı için `--url` ve bir Git commit'i ilişkilendirmek için `--revision` parametresini iletin.

Başarılı bir derlemeyi paylaşmak için `--publish --project account/project` parametresini iletin. `--publish` olmadan veya `--no-publish` ile hiçbir şey yüklenmez ve oturum açma gerekmez. Standart `bazel build` komutu, önbellek isabetlerinde de dahil olmak üzere asla yayınlama yapmaz. `tuist bazel setup` yayınlamayı değil, önbelleğe almayı ve içgörüleri etkinleştirir.

## Desteklenen çıktılar

- **Android:** hata ayıklama derlemeleri dahil olmak üzere imzalı uygulama APK'ları. Android SDK derleme araçlarını ve komut satırı araçlarını kurun ve `ANDROID_HOME` veya `ANDROID_SDK_ROOT` değişkenlerini ayarlayın. Test APK'ları ve Android Uygulama Paketleri desteklenmez.
- **Apple:** macOS üzerinde derlenen ve doğrulanan, geçici olarak imzalanmış simülatör ve macOS uygulamaları. Fiziksel cihaz derlemeleri, framework'ler, uzantılar ve testler desteklenmez. Deneysel ağaç arşivleri yerine arşiv çıktısı kullanın.
- **Komut satırı araçları:** evrensel macOS ikili dosyaları da dahil olmak üzere arm64 veya x86_64 için macOS veya Linux çalıştırılabilir dosyaları. Betikler, alıcı sisteminde bir shebang ve bir yorumlayıcı gerektirir. Çalışma zamanı bağımlılıklarını hedefinizde bildirin; Tuist eksik kütüphaneleri veya dil çalışma zamanlarını yüklemez.

## Önbellek yeniden oynatma, hatalar ve saklama

Aynı yayınlamayı tekrarlamak, Bazel derlemeyi önbellekten geri yüklese bile, mevcut önizlemeyi tekrar yüklemeden yeniden kullanır. Çıktıyı, kanalı veya revizyonu değiştirmek yeni bir yayınlama oluşturur. Yükleme hatası komutu başarısız kılar; tekrar denemeden önce yayınlamanın tamamlanıp tamamlanmadığını kontrol etmek için komutu yeniden çalıştırabilirsiniz.

Komut, projenizin önizlemelerine bağlanır ve burada işlem biraz zaman alabilir. Önizlemeler, projenin varsayılan görünürlüğünü kullanır.

Barındırılan Tuist'te yapıt yayınlamaları 30 gün sonra sona erer. Kendi barındırdığınız örnekler `TUIST_APP_PREVIEW_RETENTION_DAYS` değişkenini kullanır; bu değişkeni ayarlamamak bu aile için sona ermeyi devre dışı bırakır. Süresi dolmuş yayınlama kayıtları, aynı niyet yeniden oynatılarak canlandırılamaz.

Bakınız <.localized_link href="/guides/features/previews#run-a-preview">Önizleme çalıştırma</.localized_link> yayınlanan derlemeleri çalıştırmak, erişim, kanallar ve README rozetleri için.

## Apple önizlemeleri

Apple simülatör ve macOS önizlemeleri için, bkz. <.localized_link href="/guides/features/previews/run/macos">Tuist macOS yardımcı uygulama talimatları</.localized_link>. Bunlar Bazel'in uygulama uygunluğunu veya imzalama gereksinimlerini değiştirmez.

## İlgili iş akışları {#publish-from-once}

Mevcut Struo entegrasyonları ayrı bir <.localized_link href="/guides/features/previews/struo">yapıt yayınlama kılavuzuna sahiptir</.localized_link>. Her iki iş akışı da yayınlamayı önbelleğe alınmış çizelge yürütmesinden ayrı tutar.
