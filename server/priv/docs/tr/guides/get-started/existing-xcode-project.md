---
{
  "title": "Xcode projesi",
  "titleTemplate": ":title · Başlarken · Kılavuzlar · Tuist",
  "description": "Proje oluşturmayı benimsemeden, Xcode derleme önbelleği, derleme ve test içgörüleri, paket boyutu takibi ve önizleme bağlantıları için mevcut bir Xcode projesini Tuist'e bağlayın."
}
---
# Xcode projesi {#existing-xcode-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/existing-xcode-project
```

:::

`.xcodeproj` veya `.xcworkspace` dosyanızı olduğu gibi tutmak ve proje oluşturmayı benimsemeden Tuist'in yeteneklerinden yararlanmak istiyorsanız bu yolu izleyin. Aşağıdaki her bölüm, günümüzde eksik olan şeyle başlar ve ardından bu boşluğu dolduran özelliği adım adım açıklar.

## Ön koşullar

- macOS ile **Xcode 26 veya üzeri** (derleme önbelleği ve modern içgörüler buna bağlıdır).
- <.localized_link href="/guides/install-tuist">Tuist komut satırı arayüzü</.localized_link>.

## Projeyi bağlama

Ajan odaklı bir kurulum için `build_system: "xcode"` ile <.localized_link href="/guides/get-started#account-and-project">MCP hesap ve proje oluşturma</.localized_link> adımlarını izleyin. Döndürülen `account/project` değerini, mevcut seçeneklerini koruyarak ve mevcut bir Xcode projesi için `project: .xcode()` kullanarak depodaki `Tuist.swift` dosyasında `fullHandle` olarak ayarlayın. Farklı bir Tuist sunucusu kullanıyorsanız orada `url` değerini ayarlayın. Yerel derleme kimlik doğrulaması için yetkili bir `TUIST_TOKEN` veya desteklenen iş yükü kimliği sağlayın; MCP kimlik doğrulaması CLI'da oturum açmaz. Bu yol için macOS ve Tuist CLI gereklidir, ancak derleme kimlik bilgileri mevcut olduğunda tarayıcıda oturum açmaya gerek yoktur.

Bunun yerine etkileşimli kurulum için:

Depo kök dizininde `tuist init` komutunu çalıştırın. Şunu seçin: **`<YourApp>` entegre et** Tuist çalışma alanınızı algıladığında, ardından tarayıcıda kimlik doğrulaması yapın ve projeyi sahiplenecek hesabı seçin. Tuist, kök dizine proje tutamacını sabitleyen bir `Tuist.swift` dosyası yazar; böylece ekip arkadaşlarınız ve CI aynı bağlantıyı paylaşır. Bu dosyayı commit edin.

MCP yerine CLI sağlamayı seçtiğinizde, önce CLI'da kimlik doğrulaması yapın, ardından etkileşimsiz formu kullanın:

```bash
tuist init --build-system xcode --name <project-handle> --account <account>
```

Aşağıdaki her şey isteğe bağlı ve bağımsızdır.

## Xcode derleme önbelleği

Xcode 26, dosya bazlı bir derleme önbelleği ile gelir, ancak deposu makinenin `DerivedData` dizininde bulunur. Temiz bir derleme onu yerel olarak doldurur; ekip arkadaşları ve CI çalıştırıcıları bu depoyu göremedikleri için sıfırdan yeniden derleme yapar.

`tuist setup cache`, Xcode'un derleme önbelleğini paylaşımlı Tuist önbellek ağına yönlendirir. Herhangi bir geliştirici makinesinde veya CI çalıştırmasında bir önbellek isabeti, aynı revizyonu derleyen diğer tüm makinelerin bundan faydalanmasını sağlar.

```bash
tuist setup cache
```

Komut, Xcode'un paylaşımlı önbelleği kullanması için gereken derleme ayarlarını yazdırır. Projenizi düzenlemez, bu nedenle <.localized_link href="/guides/features/cache/xcode-cache#configure-xcode-build-settings">Xcode derleme ayarlarını yapılandırma</.localized_link> kılavuzunda açıklandığı gibi bunları projenizin derleme ayarlarına veya bir `.xcconfig` dosyasına ekleyin..

Xcode'da derleyin, ardından aynı revizyonu ikinci bir makinede veya bir CI çalıştırıcısında derleyin. İkinci derleme sürenin çok küçük bir kısmında biter ve Xcode'un derleme raporu derleme önbelleği isabetlerini gösterir.

## Derleme içgörüleri

Xcode, hedef bazlı derleme sürelerini günlükte ve derleme raporunda kaydeder. Bunların hiçbiri çalıştırmalar veya makineler arasında toplu olarak izlenmez. Tek bir PR'a giren bir derleme süresi gerilemesi genellikle yalnızca genel olarak daha yavaş bir CI olarak ortaya çıkar ve hangi hedefin buna neden olduğu veya ne zaman olduğu hakkında belirgin bir sinyal vermez.

Derleme içgörüleri, her derlemenin süresini ve aşama zamanlamalarını kaydeder, böylece eğilim panoda görünür hale gelir. Şemanız için tek satırlık bir post-action'dır:

1. Xcode'da: **Product → Scheme → Edit Scheme…**
2. Genişlet **Build → Post-actions**, tıklayın **+**, seçin **New Run Script Action**.
3. Şunun altında: **Şuradan derleme ayarları sağlayın:**, uygulama hedefinizi seçin.
4. Tuist'i kurma şeklinize uyan satırı yapıştırın:
   ::: code-group
   ```bash [Mise]
   $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
   ```
   ```bash [Homebrew]
   tuist inspect build
   ```
   <!-- -->
   :::

   Xcode'un şema betikleri shell'inizin `PATH` değişkenini devralmaz, bu nedenle mise'ın shim'i tek başına bulunamaz. Yukarıdaki Mise satırı, mise'ı mutlak yoluyla çağırır ve projenizde sabitlenmiş sürümü seçmesi için `$SRCROOT`'tan yapılandırma yüklemesini ister.
5. Bir kez derleyin. Derleme, panodaki **Derlemeler** saniyeler içinde sekmesine geçin.

## Test içgörüleri

Xcode test günlüğü, test başına sonuçları her çalıştırmada tek tek listeler. Gerçekten ihtiyaç duyduğunuz çapraz çalışma verilerini birleştirmez: bir testin ne sıklıkla başarısız olduğu, geçen hafta ne kadar yavaşladığı veya yalnızca belirli simülatörlerde hata verip vermediği. On CI çalıştırması boyunca güvenilir durumdan kararsız duruma kayan bir test, tek bir şanssız çalıştırma ile aynı görünür.

Test içgörüleri her testin sonucunu ve süresini kaydeder ve sonuçları çalıştırmalar arasında ilişkilendirir. Yavaş testler, başarısızlıklar ve kararsız testler panonun **Testler** sekmesinde görünür.

1. **Product → Scheme → Edit Scheme…**
2. **Test → Post-actions → +** → **New Run Script Action**.
3. **Şuradan derleme ayarları sağlayın:** uygulama hedefi.
4. Yapıştırın:
   ::: code-group
   ```bash [Mise]
   $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
   ```
   ```bash [Homebrew]
   tuist inspect test
   ```
   <!-- -->
   :::
5. Test eylemini bir kez çalıştırın. Sonuçlar panonun **Testler** sekmesinde görünür.

## Paket içgörüleri

Bir IPA'nın kurulum ve indirme boyutu, eklenen her varlık ve bağlanan her sembolle değişir. Xcode boyutları isteğe bağlı olarak **Product → Show Archive**, menüsünde bildirir, bir seri halinde değil. Birleştirme kuyruğunda büyük bir varlık ekleyen bir PR, diğer herhangi bir PR'dan ayırt edilemez.

Paket içgörüleri, analiz edilen her derleme için kurulum ve indirme boyutlarını kaydeder ve dal başına bir eşik aşıldığında PR kontrolünü başarısız olarak işaretleyebilir. Bunu CI sürecinize derleme adımınızdan hemen sonra ekleyin:

```bash
tuist inspect bundle App.ipa
```

Açın **Paket içgörüleri** bölümünü panoda görüntüleyerek trendi görün ve eşikleri yapılandırın.

## Previews

TestFlight, her paylaşımda bir derleme ve inceleme gidiş-dönüşü gerektirir. İmzalı bir `.ipa` dosyasını doğrudan göndermek, alıcının UDID'sinin provisioning profilinde kayıtlı olmasını gerektirir. Her iki yöntem de yalnızca mevcut dalı denemek isteyen bir tasarımcı veya QA için pratik değildir.

Previews, bir derlemeyi tek bir komutla simülatörde veya cihazda çalışan paylaşılabilir bir bağlantıya dönüştürür:

```bash
tuist xcodebuild build -scheme App -workspace App.xcworkspace -configuration Debug -sdk iphonesimulator
tuist share App
```

Bağlantıyı gönderin. Alıcılar onu `tuist run <url>` veya Tuist macOS uygulaması ile çalıştırır.

## Ekibi dahil edin

Önbellek ve içgörülerin etkisi, projeye bağlı kişi sayısı arttıkça katlanarak büyür. Ekip arkadaşlarınızı panodaki hesap ayarlarından organizasyona davet edin ve <.localized_link href="/guides/integrations/authentication/sso">Tek Oturum Açma</.localized_link> (Google, Okta, Microsoft) ayarlarını yaparak işe alımların kişi başına `tuist auth login` yerine tek bir tıklama olmasını sağlayın..

## Sırada ne var

Eğer bu yol size yetmemeye başlarsa, atılacak en büyük adım Tuist tarafından oluşturulan projelerdir. Bu gerçek bir değişikliktir (hedefler bir `.xcodeproj` yerine Swift manifest'lerinde tanımlanır), ancak modül önbelleğinin ve seçici testin kilidini açan şey budur. <.localized_link href="/guides/get-started/generated-xcode-project">Oluşturulan Xcode projesi</.localized_link> kılavuzunda uçtan uca ele alınmıştır.
