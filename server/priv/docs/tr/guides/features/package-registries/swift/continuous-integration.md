---
{
  "title": "Sürekli entegrasyon",
  "titleTemplate": ":title · Swift · Package Registries · Özellikler · Kılavuzlar · Tuist",
  "description": "Sürekli entegrasyonda Tuist Registry'nin nasıl kullanılacağını öğrenin."
}
---
# Sürekli entegrasyon (CI) {#continuous-integration-ci}

Registry, CI ortamında herhangi bir ek kimlik doğrulama kurulumu gerektirmeden doğrudan çalışır. Varsayılan olarak, kimliği doğrulanmamış isteklerin hız sınırı şu kadardır: **dakikada 1.000 istek** IP adresi başınadır.

Daha yüksek bir hız sınırına, yani **dakikada 20.000 istek**, `tuist registry login` komutunu çalıştırarak kimlik doğrulaması yapabilirsiniz. Bu işlem için `TUIST_TOKEN` ortam değişkeninin ayarlanmış olması gerekir. <.localized_link href="/guides/server/authentication#account-tokens">Kimlik doğrulama kılavuzunu</.localized_link> izleyerek bir hesap belirteci oluşturabilirsiniz..

> [!NOTE]
> Aşağıdaki anahtarlık kurulumu yalnızca daha yüksek hız sınırları almak için `tuist registry login` kullanıyorsanız gereklidir. Çoğu durumda, varsayılan kimliği doğrulanmamış hız sınırı yeterlidir ve bunu tamamen atlayabilirsiniz.
>
> Ayrıca, yeni bir önceden kilidi açılmış anahtarlık oluşturmak yalnızca paketlerin Xcode entegrasyonu kullanılırken gereklidir.


`tuist registry login` kimlik bilgilerini bir anahtarlıkta depoladığından, anahtarlığa CI ortamında erişilebildiğinden emin olmanız gerekir. Bazı CI sağlayıcılarının veya şu gibi otomasyon araçlarının: [Fastlane](https://fastlane.tools/) zaten geçici bir anahtarlık oluşturduğunu veya bir tane oluşturmak için yerleşik bir yol sağladığını unutmayın. Ancak, aşağıdaki kodla özel bir adım oluşturarak da bir tane oluşturabilirsiniz:
```bash
TMP_DIRECTORY=$(mktemp -d)
KEYCHAIN_PATH=$TMP_DIRECTORY/keychain.keychain
KEYCHAIN_PASSWORD=$(uuidgen)
security create-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
security set-keychain-settings -lut 21600 $KEYCHAIN_PATH
security default-keychain -s $KEYCHAIN_PATH
security unlock-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
```

Varsayılan anahtarlığınızın oluşturulduğundan ve kilidinin açıldığından emin olun _önce_ `tuist registry login` çalıştırmadan.

## Ortamlar arası artımlı çözümleme {#incremental-resolution-across-environments}

Temiz/soğuk çözümlemeler registry'mizle biraz daha hızlıdır ve çözümlenmiş bağımlılıkları CI derlemeleri arasında kalıcı hale getirirseniz çok daha büyük iyileştirmeler yaşayabilirsiniz. Registry sayesinde, depolamanız ve geri yüklemeniz gereken dizinin boyutu registry olmadığında duruma göre çok daha küçüktür ve bu da önemli ölçüde daha az zaman alır.
Varsayılan Xcode paket entegrasyonunu kullanırken bağımlılıkları önbelleğe almak için en iyi yol, `xcodebuild` aracılığıyla bağımlılıkları çözerken özel bir `clonedSourcePackagesDirPath` belirtmektir. Bu, `Tuist.swift` dosyanıza aşağıdakileri ekleyerek yapılabilir:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            additionalPackageResolutionArguments: ["-clonedSourcePackagesDirPath", ".build"]
        )
    )
)
```

Ayrıca, `Package.resolved` dosyasının yolunu bulmanız gerekir. `ls **/Package.resolved` komutunu çalıştırarak yolu alabilirsiniz. Yol şuna benzer görünmelidir: `App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.

Swift paketleri ve XcodeProj tabanlı entegrasyon için, projenin kök dizininde veya `Tuist` dizininde bulunan varsayılan `.build` dizinini kullanabiliriz. İş hattınızı kurarken yolun doğru olduğundan emin olun.

Varsayılan Xcode paket entegrasyonunu kullanırken bağımlılıkları çözmek ve önbelleğe almak için GitHub Actions iş akışı örneği:
```yaml
- name: Restore cache
  id: cache-restore
  uses: actions/cache/restore@v4
  with:
    path: .build
    key: ${{ runner.os }}-${{ hashFiles('App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved') }}
- name: Resolve dependencies
  if: steps.cache-restore.outputs.cache-hit != 'true'
  run: xcodebuild -resolvePackageDependencies -clonedSourcePackagesDirPath .build
- name: Save cache
  id: cache-save
  uses: actions/cache/save@v4
  with:
    path: .build
    key: ${{ steps.cache-restore.outputs.cache-primary-key }}
```
