---
{
  "title": "e2e",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Tuist Mac sandbox'larındaki uzak iOS simülatörlerinde Linux veya macOS üzerinden e2e testleri ve ajan odaklı iOS kontrolleri çalıştırın."
}
---
# e2e {#e2e}

Çalıştırma [e2e](https://e2e.com/docs) Linux veya macOS iş istasyonundan ya da CI çalıştırıcısından, iOS uygulamanız bir Tuist <.localized_link href="/guides/features/sandboxes">Mac sandbox</.localized_link>'ındaki simülatörde çalışırken e2e çalıştırın. Aynı hedefi otomatik testler için ve e2e'nin MCP sunucusu aracılığıyla uygulamayı incelemesi, dokunması veya görüntü yakalaması gereken bir ajan için kullanın.

## Kurulum ve kimlik doğrulama {#install}

22.x serisinde Node.js 22.22.3 veya üzeri ya da Node.js 24.8 veya üzeri ve `PATH`'inizde `tuist sandbox port-forward` kullanılabilir durumda olan bir Tuist CLI'ye ihtiyacınız var..

```bash
npm install -D @tuist/e2e@^0.1.0 @e2e-dev/mobile@^0.13.1 e2e@^0.26.1

tuist auth login
export TUIST_ACCOUNT_HANDLE=my-account
```

CI ortamında, etkileşimli olarak oturum açmak yerine `account:sandboxes:write` kapsamına sahip kayıtlı bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> kullanarak `TUIST_TOKEN` değişkenini ayarlayın.

## iOS'ta bir test çalıştırma {#test}

Simülatörün Ayarlar uygulamasını açan bir iOS hedefiyle `e2e.config.ts` dosyasını oluşturun:

```ts
import { mobile } from "@e2e-dev/mobile"
import { tuistSimulators } from "@tuist/e2e"

export default {
  workers: 1,
  cleanupTimeout: 60_000,
  targets: [{
    name: "ios",
    engine: mobile({ platform: "ios", device: tuistSimulators() }),
    app: { bundleId: "com.apple.Preferences" },
  }],
}
```

Bu smoke testini `tests/settings.e2e.ts` olarak kaydedin:

```ts
import { test } from "@e2e-dev/mobile"
import { expect } from "e2e"

test("opens iOS Settings", async ({ app, device }) => {
  await app.open()
  expect((await device.foregroundApp()).bundleId).toBe("com.apple.Preferences")
  await app.screenshot()
})
```

```bash
npx e2e run --target ios
```

Kendi uygulamanızı test etmek için `app` yerine `{ appPath: "./artifacts/MyApp.app" }` kullanın. Önce uygulamayı Apple silicon iOS simülatörü için derleyin. Adaptör `.app` paketini kurar; uygulamayı derlemez veya fiziksel bir cihaz için derlenmiş bir `.ipa` dosyasını yüklemez.

## Bir ajana simülatör erişimi sağlama {#mcp}

Çalışma dizini `e2e.config.ts` dosyasını içeren klasör olacak şekilde, ajanınıza `npx e2e mcp --target ios` komutunu bir stdio MCP sunucusu olarak kaydedin. Ajandan bir `ios` oturumu açmasını, uygulamayı gözlemlemesini, görünür bir kontrole dokunmasını ve ekran görüntüsü almasını isteyin. İşlem bittiğinde oturumu kapatın.

## Simülatör ve sandbox yaşam döngüsü {#lifecycle}

Adaptör varsayılan olarak Xcode 26.6, iOS 26.5 ve iPhone 17 Pro kullanır. Bunları değiştirmek için `xcode`, `runtime` ve `device` parametrelerini uyumlu bir Xcode sürümü ile CoreSimulator çalışma zamanı ve cihaz türü tanımlayıcılarıyla birlikte `tuistSimulators()` fonksiyonuna iletin.

Her çalışan veya MCP oturumu ücretlendirilebilir bir Mac sandbox'ı ayırır ve kimliği doğrulanmış bir tünel üzerinden bağlanır. Adaptör, sonlandırma sırasında sandbox'ı siler. İstemci temizlikten önce çıkarsa, sandbox'ın 30 dakikalık bir çalışma zamanı sınırı vardır. Adaptör yalnızca iOS simülatörlerini destekler.
