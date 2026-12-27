---
{"title": "Orca", "titleTemplate": ":title · Sandbox'lar · Özellikler · Kılavuzlar · Tuist", "description": "Orca çalışma alanlarını Tuist macOS sandbox'larında çalıştırın; Xcode ve iOS simülatörü Orca'ya yayınlanır."}
---
# Orca {#orca}

Bir [Orca](https://orca.dev) çalışma alanını bir Tuist macOS <.localized_link href="/guides/features/sandboxes">sandbox'ında</.localized_link> çalıştırın. Orca, sandbox'a SSH üzerinden bağlanır ve terminallerini, dosya ağacını ve aracılarını orada çalıştırır; böylece aracılar herhangi bir bilgisayardan Xcode ile derleme yapabilir ve iOS simülatörünü kullanabilir. Orca'nın simülatör bölmesi, sandbox'ın simülatörünü masaüstünüzde gösterir ve siz ile aracılarınız bunu kontrol edebilir.

Her çalışma alanı kendi sandbox'ına sahip olur. Çalışma alanını askıya aldığınızda, Orca sandbox'ı duraklatır ve dosyalarını saklar. Çalışma alanını devam ettirdiğinizde sandbox yeniden başlar ve çalışma alanını sildiğinizde sandbox silinir.

## Gereksinimler {#requirements}

- Orca 1.4.305 veya üzeri, **Cloud VM** Ayarlar → Deneysel bölümünde açık olmalıdır.
- Orca'yı çalıştıran bilgisayarda Node.js 22.19 veya üzeri.
- Depo, HTTPS veya GitHub remote'u olan bir Git sunucusuna push'lanmış olmalıdır. Sandbox onu klonlar ve çalışma alanının başlangıç commit'ini checkout eder; yerel checkout'unuz ve commit edilmemiş değişiklikleriniz kopyalanmaz.
- Sandbox'ları olan bir Tuist hesabı. `tuist auth login` ile giriş yapın veya `TUIST_TOKEN`'ı `account:sandboxes:write` kapsamına sahip bir <.localized_link href="/guides/server/authentication#account-tokens">hesap token'ına</.localized_link> ayarlayın.

## Tarifi ekleyin {#setup}

Bunu deponun kök dizinindeki `orca.yaml` dosyasına ekleyin ve commit edin, böylece depo üzerinde çalışan herkes bu seçeneğe sahip olur:

```yaml
environmentRecipes:
  - id: tuist-macos
    name: Tuist macOS sandbox
    create: npx --yes @tuist/orca-sandbox create
    suspend: npx --yes @tuist/orca-sandbox suspend
    resume: npx --yes @tuist/orca-sandbox resume
    destroy: npx --yes @tuist/orca-sandbox destroy
```

Birden fazla Tuist hesabına bağlıysanız, `create` komutuna `--account <handle>` ekleyin veya `TUIST_ACCOUNT_HANDLE` değişkenini ayarlayın. Bir Xcode sürümü veya macOS dağıtımı seçmek için `create` komutuna `--xcode <version>` veya `--os <macos-NN>` ekleyin. Orca'nın `orca vm recipe doctor` komutu, bu komutların depo betikleri olmadığını konusunda uyarır. Bu uyarıyı görmezden gelebilirsiniz.

## Çalışma alanı oluşturun {#workspace}

Bir çalışma alanı oluşturun ve **Tuist macOS sandbox'ını** altından **Şurada çalıştır**. İlk seferinde, Orca deponun tarifiye güvenilip güvenilmeyeceğini sorar. Sandbox'ın oluşturulması, deponun klonlanması ve bağlanması yaklaşık bir dakika sürer.

Tarif şunları yapar:

- Bir macOS sandbox'ı oluşturur ve depoyu içindeki `~/work/<name>` konumuna klonlar.
- Bilgisayarınızda `~/.local/state/tuist-orca-sandbox` altında sakladığı bir SSH anahtarını yetkilendirir. Orca, Tuist API'si üzerinden Tuist kimlik bilgilerinizle bağlanır, bu nedenle sandbox'ın genel bir adrese ihtiyacı yoktur.
- Bir GitHub deposu için, klonlama işlemleri yalnızca o klonlamaya iletilen bir GitHub belirteci kullanılarak yapılır. `GH_TOKEN` kullanır., `GITHUB_TOKEN` veya GitHub CLI belirtecini bu sırayla kullanır ve asla başka bir ana bilgisayara göndermez. Yalnızca hesap  **yalnızca oluşturucu erişimini** (organizasyon Ayarları → Sandbox'lar) açtığında, aracıların push yapabilmesi için belirteci github.com adına sandbox'ın Git kimlik bilgileri deposunda da saklar: aksi takdirde, sandbox'a önbellek erişimi olan herhangi bir üye içinde komut çalıştırabilir, anlık görüntüsünü alabilir ve belirteci okuyabilir. Bu olmadan, aracılar push yapmadan önce sandbox içinde GitHub oturumunu kendiniz açın; ideal olarak yalnızca depoyla sınırlı bir belirteç kullanın.
- Kurulumunu yapar: [serve-sim](https://www.npmjs.com/package/serve-sim) Orca'nın simülatör bölmesi için.

## Aracıları sandbox'ta çalıştırın {#agents}

Aracılar bilgisayarınızda değil, sandbox'ta çalışır; bu nedenle her birinin orada kurulması ve giriş yapılması gerekir. Çalışma alanında yeni bir sekme açın ve **Kur** Claude veya Codex'in yanına, ardından aracı terminalinden oturum açın. Sandbox, çalışma alanını silene kadar aracı kimlik bilgilerini ve eğer sakladıysa GitHub belirtecini muhafaza eder.

## iOS simülatörünü kullanın {#simulator}

Yeni bir sekme açın ve Orca'nın simülatör bölmesini açmak için telefon simgesini seçin. Bir cihaz seçin; Orca onu sandbox'ta başlatır ve masaüstünüze yayınlar. Aracılar, `orca emulator tap` ve `orca emulator ax` gibi `orca emulator` komutlarıyla aynı simülatörü kontrol eder, böylece ne yaptıklarını izleyebilirsiniz.

## Sınırlamalar {#limits}

- Yalnızca macOS sandbox'ları desteklenir. Linux sandbox'ları, Orca'nın ihtiyaç duyduğu SSH bağlantısını kabul etmez.
- Tuist, her SSH bağlantısını bir saat sonra sonlandırır ve Orca'nın ardından çalışma alanına yeniden bağlanması gerekir.
- Bir sandbox'ın ömrü 24 saattir ve çalışma alanı bağlıyken yenilenir. Süre dolduğunda, Tuist sandbox'ı duraklatır ve arşivler, dosyalarını saklar.
