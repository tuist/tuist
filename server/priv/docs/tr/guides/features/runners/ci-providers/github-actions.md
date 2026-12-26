---
{
  "title": "GitHub Actions",
  "titleTemplate": ":title · CI sağlayıcıları · Runners · Özellikler · Kılavuzlar · Tuist",
  "description": "İlk GitHub Actions işinizi Tuist Runners üzerinde çalıştırın: GitHub'ı bağlayın, runs-on parametresini bir Tuist profiline yönlendirin ve panodan izleyin."
}
---
# GitHub Actions {#github-actions}

> [!IMPORTANT]
> **Yalnızca GitHub organizasyonları**
>
> Tuist Runners yalnızca kişisel hesaplar tarafından değil, bir GitHub organizasyonuna ait depolardan gelen işleri çalıştırır.

Filo üzerinde bir işi çalıştırmak üç değişiklik gerektirir: GitHub'ı bağlayın, `runs-on` parametresini bir Tuist <.localized_link href="/guides/features/runners/profiles">profiline</.localized_link> yönlendirin ve push edin.

1. **GitHub'ı bağlayın.** Projenizin GitHub organizasyonunuza <.localized_link href="/guides/integrations/gitforge/github">bağlı olduğundan</.localized_link> emin olun. Tuist, bu organizasyon için `workflow_job` olaylarını alır ve eşleşen işleri filoya dağıtır. Bu bağlantı olmadan, hiçbir iş çalıştırıcılarınıza ulaşmaz.
2. **`runs-on` parametresini bir Tuist profiline yönlendirin.** Etkinleştirilen her hesap, kullanıma hazır iki <.localized_link href="/guides/features/runners/profiles">profille</.localized_link> başlar: `linux` ve `macos`. Bunlara `tuist-` önekiyle atıfta bulunun:

   ```yaml
   jobs:
     build:
       runs-on: tuist-macos # or tuist-linux
       steps:
         - uses: actions/checkout@v4
         - run: tuist test
   ```

   > [!IMPORTANT]
   > **Çalıştırıcı profiliyle Xcode'u seçin**
   >
   > Bir macOS çalıştırıcı görüntüsü tek bir Xcode sürümü içerir ve Tuist, iş başlamadan önce profile göre bu sürümü seçer. GitHub tarafından barındırılan çalıştırıcılardan geçiş yapıyorsanız, `xcode-select --switch` (veya `xcode-select -s`) kullanan adımları ya da Xcode sürümlerini değiştirmek için kullanılan diğer araçları ve eylemleri kaldırın. Bu adımlar genellikle GitHub tarafından barındırılan görüntülere özgü Xcode kurulumlarına atıfta bulunur ve Tuist Runners üzerinde başarısız olabilir.
   >
   > Başka bir Xcode sürümü kullanmak için, o sürüme sahip bir <.localized_link href="/guides/features/runners/profiles#creating-a-profile">profil oluşturun veya seçin</.localized_link> ve `runs-on` parametresini güncelleyin, örneğin `runs-on: tuist-xcode-26-4`. `xcodebuild`, `xcrun` ve `swift` daha sonra iş akışında herhangi bir ek kurulum yapmadan profilin seçtiği Xcode'u kullanacaktır.

3. **Push edin ve izleyin.** İş sıraya alınır, bir çalıştırıcı tarafından alınır ve **Runners** bölümüne aktarılır; burada günlüklerini, adımlarını ve makine metriklerini takip edebilirsiniz.

## Önbellek birimleri {#cache-volumes}

Xcode, modül ve Gradle önbelleklerini ve diğer dizinleri işler arasında <.localized_link href="/guides/features/runners/cache-volumes">önbellek birimleriyle</.localized_link> koruyun. Bunları checkout işleminden sonra ve onları kullanan komutlardan önce ekleyin.

İşin önbellek birimlerinin ve önbelleğe alınmış checkout'unun başlar başlamaz bağlanması için işe `id-token: write` izni verin. Bu izin olmadan, çalıştırıcı GitHub'ın hangi işi çalıştırdığını bildirmesini bekler ve GitHub'ın geç bildirdiği bir iş boş önbelleklerle başlar. OpenID Connect ile Tuist'e giriş yapan bir iş akışı bu izni zaten verir.

```yaml
permissions:
  contents: read
  id-token: write
```
