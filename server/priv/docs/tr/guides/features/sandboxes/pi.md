---
{
  "title": "Pi",
  "titleTemplate": ":title · Sandbox Ortamları · Özellikler · Kılavuzlar · Tuist",
  "description": "Pi ve Pi Durable kodlama araçlarını Linux'ta veya Xcode ile macOS'te Tuist Sandbox Ortamlarında çalıştırın."
}
---
# Pi {#pi}

Bir Tuist <.localized_link href="/guides/features/sandboxes">sandbox ortamını</.localized_link> şunun için çalışma alanı olarak kullanın [Pi](https://github.com/earendil-works/pi) veya [Pi Durable](https://github.com/earendil-works/pi/tree/main/packages/durable). Pi, konuşma ve model kimlik bilgilerini makinenizde veya worker'ınızda saklar. Kodlama araçları sandbox içinde dosyaları okur, düzenler ve komutları çalıştırır. Bir macOS sandbox'ı Xcode içerir, böylece Pi bir Linux ana makinesinden Apple platformu kodunu derleyip test edebilir.

## Adaptörü ayarlama {#setup}

Adaptör Node.js 22.19 veya sonraki bir sürümü gerektirir. Tuist CLI ile aynı şekilde kimlik doğrulaması yapar:

- **Pi üzerinden oturum açın.** Bir oturumda `/tuist-login` komutunu çalıştırın veya Pi'yi `--tuist-login` parametresiyle başlatın. Pi, tarayıcıda onaylamanız için kısa bir kod gösterir. Oturum, Tuist CLI'nınkiyle birlikte saklanır; bu nedenle Pi, `tuist auth login` veya `mix tuist.login` ile oturum açtığınızda hepsinde oturum açmış olursunuz ve çakışmadan yenilenir. Bir sandbox'u ilk kez kullandığınızda, Pi hangi hesabınızı kullanacağınızı sorar ve bu seçimi konuşma boyunca hatırlar.
- **Bir hesap belirteci kullanın.** CI veya bir Pi Durable worker için, `account:sandboxes:write` kapsamına sahip bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> oluşturun ve `TUIST_TOKEN` değerini buna, `TUIST_ACCOUNT_HANDLE` değerini ise hesabına ayarlayın. `TUIST_TOKEN`, saklanan bir oturumdan önceliklidir.

Adaptör, ana makinenin ortam değişkenlerini veya kimlik bilgilerini Pi'nin uzak kabuğuna iletmez.

## Pi'yi Mac sandbox'ında çalıştırma {#cli}

Pi 1.9 kurulu ve `@tuist/pi-sandbox` 0.1.0 veya daha yeni bir sürümü npm'de mevcut olduğunda, Pi paketini bir kez kurun ve ardından bir sandbox oturumu başlatın:

```bash
pi install npm:@tuist/pi-sandbox
pi --tuist-login --tuist-sandbox macos
```

Oturum açtıktan sonra `--tuist-login` parametresini atlayın. Pi'den `xcodebuild -version` komutunu çalıştırmasını isteyin. `bash`, `read`, `write` ve `edit` araçlarının yanı sıra `!` ve `!!` kabuk komutları sandbox'u kullanır. Linux için `--tuist-sandbox linux` kullanın veya düz `pi` başlatın ve çalışma zamanında bir sandbox seçmek için `/tuist-sandbox` kullanın. Model, sandbox'tan bir PNG, JPEG, GIF veya WebP dosyasını, örneğin bir simülatör ekran görüntüsünü okuduğunda, Pi bunu modele bir görüntü olarak iletir ve görüntüleri destekleyen terminallerde satır içinde gösterir.

Diğer eklentiler ve MCP araçları hâlâ ana makinede çalışabilir. Yalnızca bu eklentiyi yüklemek ve MCP'yi devre dışı bırakmak için şu komutu çalıştırın:

```bash
pi --no-extensions --no-mcp -e npm:@tuist/pi-sandbox \
  --tuist-sandbox macos
```

## Sandbox değiştir veya sürdür {#switch}

Yeni bir Mac veya Linux sandbox'u oluşturmak, kaydedilmiş sandbox'a yeniden bağlanmak ya da hesabınızdaki veya ID'si bilinen bir sandbox'a bağlanmak için `/tuist-sandbox` komutunu çalıştırın. Pi, sandbox ID'sini ve çalışma dizinini konuşmayla birlikte kaydeder. Konuşmayı yeniden açtığınızda Pi, ilk araç çağrısında yeniden bağlanır. Sandbox artık kullanılamıyorsa başka bir tane seçmek için `/tuist-sandbox` kullanın.

Eklenti, geçiş yaptığınızda veya çıktığınızda oluşturduğu sandbox'ları duraklatarak dosyalarını korur. Yalnızca bağlandığınız sandbox'larla bağlantısını keser. Pi'ı başlatmadan önce `TUIST_SANDBOX_ID` ve `TUIST_SANDBOX_CWD` değerlerini de ayarlayabilirsiniz. Yerel checkout'unuz bağlanmaz; deposu önceden klonlanmış bir sandbox kullanın veya Pi'ın oraya klonlamasını sağlayın.

## Pi Durable araçlarını sandbox'ta çalıştır {#durable}

0.1.0 sürümü kullanıma sunulduğunda Pi Durable uygulamanızda `npm install @tuist/pi-sandbox` komutunu çalıştırın. Kaynak koddan denemek için adapter dizininde `npm pack` çalıştırıp tarball'ı yükleyin. Sandbox'un `env` değerini model kataloğunuz ve Durable depolama ile birlikte `Harness.open` parametresine iletin:

```ts
import { BACKGROUND_CONTEXT } from "@earendil-works/chord/context"
import { createRegistry, Harness } from "@earendil-works/pi-durable"
import { CodingTools } from "@earendil-works/pi-durable/tools"
import { createTuistPiSandbox } from "@tuist/pi-sandbox"

const sandbox = await createTuistPiSandbox({ platform: "darwin" })
const registry = createRegistry()
registry.install(CodingTools)

const harness = await Harness.open(storage, {
  models,
  registry,
  env: () => sandbox.env,
}, BACKGROUND_CONTEXT)
```

Bu örnek, sandbox'u harness içindeki tüm konuşmalar arasında paylaşır. Her konuşmaya kendi sandbox'unu atamak için sandbox ID'sini ve çalışma dizinini o konuşmayla birlikte kaydedin ve `env` ile bunları aratın. Worker yeniden başlatıldıktan sonra aynı dosyalara yeniden bağlanmak için `resumeTuistPiSandbox({ sandboxId, cwd })` kullanın. Eski bağlantıda çalışan komutlar devam etmez.

Worker kapandığında önce harness'ı kapatın. Bağlantıyı kesmek için `sandbox.close()`, VM'yi duraklatıp diskini korumak için `sandbox.stop()` veya konuşma artık ihtiyaç duymadığında onu silmek için `sandbox.destroy()` çağırın.
