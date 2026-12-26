---
{
  "title": "OpenCode",
  "titleTemplate": ":title · Sandboxes · Özellikler · Kılavuzlar · Tuist",
  "description": "OpenCode'un kodlama araçlarını Linux'ta veya Xcode ile macOS'te Tuist Sandbox'larında çalıştırın."
}
---
# OpenCode {#opencode}

Bir Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link>'ı çalışma alanı olarak kullanın [OpenCode](https://opencode.ai). OpenCode arayüzünü, konuşmalarını ve model kimlik bilgilerini makinenizde tutar. Kodlama araçları sandbox'ta, Linux'ta veya macOS'te dosyaları okur, düzenler, arar ve komutları çalıştırır. Çoğu proje için bir Linux sandbox'u ve Xcode ile simülatörleri içeren bir macOS sandbox'unu kullanarak herhangi bir makineden Apple platformu uygulamalarını derleyin, test edin ve çalıştırın.

## Eklentiyi yükleyin {#install}

Eklenti, OpenCode 1.18.29 veya sonraki sürümleri ve OpenCode 2 ile çalışır. Sandbox'ları yalnızca o projede kullanmak için global `~/.config/opencode/opencode.json` dosyasındaki veya projenin `opencode.json` dosyasındaki eklentilere `@tuist/opencode-sandbox` ekleyin.

OpenCode 2'de:

```json
{
  "plugins": [{ "package": "@tuist/opencode-sandbox" }]
}
```

OpenCode 1'de:

```json
{
  "plugin": ["@tuist/opencode-sandbox"]
}
```

OpenCode'u başlatın ve `uname -a` komutunu çalıştırmasını isteyin. İlk araç çağrısı birkaç saniye süren bir Linux sandbox'u oluşturur.

Varsayılan olarak macOS sandbox'larını kullanmak için `platform` seçeneğini ayarlayın. Başlamaları bir dakikaya kadar sürebilir.

```json
{
  "plugins": [
    { "package": "@tuist/opencode-sandbox", "options": { "platform": "macos" } }
  ]
}
```

OpenCode 1'de girdi `["@tuist/opencode-sandbox", { "platform": "macos" }]` şeklindedir. Her iki durumda da `/tuist-sandbox macos` veya `/tuist-sandbox linux` tek bir oturumu değiştirir.

## Oturum açın {#sign-in}

Eklenti, Tuist CLI ile aynı şekilde kimlik doğrulaması yapar:

- **OpenCode'dan oturum açın.** Eğer `tuist auth login` komutunu çalıştırdıysanız, OpenCode bu oturumu kullanır ve CLI ile çakışmadan yeniler. Aksi takdirde, ilk araç çağrısı oturum açmak için tarayıcınızı açar. OpenCode 2, oturumda bağlantıyı ve kontrol edilecek kodu içeren bir oturum açma istemi gösterir ve bunu kapatmak oturum açmayı iptal eder. OpenCode 1 kodu bir bildirimde ve aracın başlığında gösterir. OpenCode 2'de `/tuist-login` önceden oturum açar. Oturum Tuist CLI ile paylaşıldığından her ikisi için de tek seferde oturum açarsınız.
- **Bir hesap belirteci kullanın.** CI için `account:sandboxes:write` kapsamına sahip bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> oluşturun ve `TUIST_TOKEN` değerini buna, `TUIST_ACCOUNT_HANDLE` değerini ise hesabına ayarlayın. `TUIST_TOKEN`, kayıtlı bir oturuma göre önceliklidir.

Birden fazla kuruluşa üyeyseniz, OpenCode 2 oturumun sandbox'larının hangi hesaba ait olduğunu sorar. OpenCode 1'de veya soruyu atlamak için `account` seçeneğini veya `TUIST_ACCOUNT_HANDLE` değerini ayarlayın.

## Sandbox'ta neler çalışır {#tools}

Eklenti, OpenCode'un yerleşik araçlarını sandbox kullanan sürümlerle değiştirir: `read`, `write`, `edit`, `glob`, `grep` ve her yerde kabuk, ayrıca OpenCode 2'de `patch` ve `apply_patch`, `multiedit` ve OpenCode 1'de `list`. Alt ajanlar üst oturumlarının sandbox'unu kullanır. OpenCode'un kendisi, web getirme işlemleri, beceriler ve MCP sunucuları hala makinenizde çalışır.

Yerel checkout'unuz bağlanmaz. Bağlı bir GitHub deposu checkout edilmiş olarak bir macOS sandbox'u başlatmak için `repository` seçeneğini kullanın veya OpenCode'un onu sandbox'ta klonlamasını sağlayın.

## Bir sandbox'u değiştirin veya devam ettirin {#switch}

Her OpenCode oturumu kendi sandbox'unu saklar. Bir oturuma daha sonra devam ettiğinizde, eklenti aynı sandbox'a yeniden bağlanır ve duraklatılmışsa devam ettirir. Eklenti, oluşturduğu bir sandbox'u 15 dakika boyunca araç çağrısı yapılmadığında ve OpenCode'dan çıkıldığında duraklatır; bu, dosyalarını korur.

Oturumun sandbox'unu seçmek için `/tuist-sandbox` komutunu çalıştırın. OpenCode 2'de mevcut sandbox, yeni bir macOS veya Linux sandbox, hesabınızın son sandbox'ları ve herhangi bir sandbox kimliği için bir alan içeren bir seçici açar. OpenCode 1'de ajan aynı seçenekleri listeler ve hangisini kullanacağınızı sorar. Seçiciyi `/tuist-sandbox macos` ile de atlayabilirsiniz, `/tuist-sandbox linux` veya `/tuist-sandbox <id>`. Eklenti yalnızca bağlandığınız sandbox'ların bağlantısını keser ve bunları asla duraklatmaz.

## Simülatörler {#simulators}

Bir macOS sandbox'unda, ajan `sim_boot` ile iOS, iPadOS, tvOS, watchOS ve visionOS simülatörlerini sürer, `sim_screenshot`, `sim_describe` (erişilebilirlik ağacı), `sim_tap`, `sim_swipe`, `sim_type`, `sim_button` ve `sim_launch`. `sim_boot` bir cihaz adı alır, örneğin `Apple TV 4K (3rd generation)` veya `Apple Vision Pro`, ve onu platformunun en yeni çalışma zamanında başlatır. Bir isim verilmezse en yeni Pro iPhone'u başlatır. Ekran görüntükleri modele görüntü olarak ulaşır. Simülatör araçları bir macOS sandbox'u gerektirir; bir Linux sandbox'unda geçiş yapmanızı isterler.

OpenCode'un terminal arayüzü simülatörü çizemez, bu nedenle `sim_boot` tarayıcınızda canlı olarak gösteren ve ayrıca dokunup yazabileceğiniz bir bağlantı döndürür. Bağlantı, Tuist API'nin sandbox'a yönlendirdiği makinenizdeki bir bağlantı noktasını işaret eder ve OpenCode çalışırken geçerlidir. Bir simülatör başlatmak ve bağlantısını almak için `/tuist-sim` komutunu çalıştırın. Bağlantıyı kapatmak için `simulatorView` seçeneğini `false` olarak ayarlayın.

## Seçenekler {#options}

| Seçenek | Ortam değişkeni | Amaç |
| --- | --- | --- |
| `platform` | `TUIST_SANDBOX_PLATFORM` | Yeni sandbox'lar için `macos` veya `linux`. Varsayılan olarak Linux'tur. |
| `account` | `TUIST_ACCOUNT_HANDLE` | Sandbox'lara sahip olan Tuist hesabı. |
| `xcodeVersion` | `TUIST_SANDBOX_XCODE_VERSION` | Bir macOS sandbox'ının tam Xcode sürümü, örneğin `26.1.1`. |
| `repository` | | Bir macOS sandbox'ında `~/work/app` konumuna checkout edilen, `acme/app` gibi bağlı bir GitHub deposu. |
| `sandboxId` | `TUIST_SANDBOX_ID` | Yeni bir sandbox oluşturmak yerine yeni oturumları bu sandbox'a bağlayın. |
| `cwd` | `TUIST_SANDBOX_CWD` | Sandbox'taki çalışma dizini. |
| `idleMinutes` | | Oluşturulan bir sandbox'ın duraklatılmadan önce araç çağrısı yapılmadan geçecek dakika sayısı. Varsayılan değer 15'tir; `0` çalışmaya devam etmesini sağlar. |
| `simulatorView` | | `sim_boot`'un canlı bir görünüm bağlantısı döndürüp döndürmeyeceği. Varsayılan değer `true`'tur.. |

Ortam değişkenleri seçeneklere göre önceliklidir.
