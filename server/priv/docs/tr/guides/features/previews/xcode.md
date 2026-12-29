---
{
  "title": "Xcode önizlemeleri",
  "titleTemplate": ":title · Önizlemeler · Tuist",
  "description": "Mevcut Xcode projelerinden ve Tuist tarafından oluşturulan projelerden uygulama önizlemelerini paylaşın."
}
---
# Xcode önizlemeleri

Uygulamanızı derleyin, ardından `tuist share` komutunu kullanarak Tuist projenize yayınlayın. Öncelikle projenizi <.localized_link href="/guides/get-started/existing-xcode-project">mevcut Xcode projesi</.localized_link> veya <.localized_link href="/guides/get-started/generated-xcode-project">oluşturulan proje</.localized_link> kılavuzunu kullanarak bağlayın.

## Derle ve paylaş

Tuist tarafından oluşturulan bir proje için:

```bash
tuist generate App
tuist xcodebuild build -scheme App -workspace App.xcworkspace \
  -configuration Debug -sdk iphonesimulator
tuist share App
```

Mevcut bir Xcode projesi için:

```bash
tuist xcodebuild build -scheme App -project App.xcodeproj \
  -configuration Debug -sdk iphonesimulator
tuist share App --configuration Debug --platforms iOS
```

Şema, proje ve çalışma alanı adlarını kendinizinkilerle değiştirin. Bir Release derlemesini paylaşmak için, derlerken `-configuration Release` ve paylaşırken `--configuration Release` kullanın.

## Fiziksel cihazlar

Cihaz derlemelerini, alıcının cihazına yüklemeye olanak tanıyan bir sağlama profiliyle imzalamaktan siz sorumlusunuz. Simülatör SDK'sı yerine bir cihaz hedefiyle derleyin:

```bash
tuist xcodebuild build -scheme App -project App.xcodeproj \
  -configuration Debug -destination 'generic/platform=iOS'
tuist share App --configuration Debug --platforms iOS
```

Önceden dışa aktarılmış bir IPA'yı da paylaşabilirsiniz:

```bash
tuist share App.ipa
```

Alıcılar, uygulamayı yüklemek için mobil cihazlarında bir IPA önizleme bağlantısını açabilir. Kimlik doğrulama ve projenin önizleme görünürlüğü kuralları geçerliliğini korur.

## CI ve derleme numaraları

Mevcut <.localized_link href="/guides/integrations/continuous-integration">CI kimlik doğrulamasını</.localized_link> kullanın ve her yeni derleme için `CFBundleVersion` değerini benzersiz yapın. Örneğin, GitHub Actions'ın <code v-pre>${{ github.run_number }}</code> değişkenini kullanın. Aynı ikili dosyayı ve derleme numarasını `tuist share` aracılığıyla tekrar yüklemek, yinelenen bir kayıt oluşturmak yerine hata verir.

```bash
tuist share App --track beta --release-notes "Fix sign-in"
```

Bakınız:  <.localized_link href="/guides/features/previews#run-a-preview">Önizleme çalıştırma</.localized_link> yayınlanan derlemeleri çalıştırmak, erişim, izler ve README rozetleri için

<!-- @snippet: ./_tuist-share -->

Alıcılar <.localized_link href="/guides/features/previews/run/macos">Tuist macOS uygulamasını</.localized_link> veya <.localized_link href="/guides/features/previews/run/ios">iPhone uygulamasını</.localized_link> derleme sistemi bütünleştirmesinden bağımsız olarak kullanabilir. iPhone kılavuzu ayrıca <.localized_link href="/guides/features/previews/run/ios#in-app-update-notifications">uygulama içi güncelleme bildirimlerini</.localized_link> Tuist SDK ile kullanmayı da kapsar.
