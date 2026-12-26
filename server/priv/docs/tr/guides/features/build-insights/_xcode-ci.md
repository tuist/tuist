## CI'da derleme içgörüleri {#continuous-integration}

CI'da derleme içgörülerini izlemek için, CI'ın <.localized_link href="/guides/server/authentication#continuous-integration">kimlik doğrulamasının yapıldığından emin olun</.localized_link>.

Xcodebuild tabanlı CI için şunları yapmanız gerekir:
- Kullanın <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> çağırırken `xcodebuild` eylemleri.
- Ekleyin `-resultBundlePath` komutunuza `xcodebuild` ekleyin.

Olmadan `-resultBundlePath`, gerekli etkinlik günlükleri ve sonuç paketleri oluşturulmaz ve `tuist inspect build` derleme analiz edilemez.
