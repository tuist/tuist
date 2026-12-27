---
{
  "title": "Mastra",
  "titleTemplate": ":title · Korumalı Alanlar · Özellikler · Kılavuzlar · Tuist",
  "description": "Mastra ajanlarının komutlarını ve dosyalarını @tuist/mastra-sandbox paketiyle Tuist Korumalı Alanlarında, Linux'ta veya Xcode ile macOS'ta çalıştırın."
}
---
# Mastra {#mastra}

Bir [Mastra](https://mastra.ai) ajanı, komutlarını çalıştırır ve dosyalarını çalışma alanının [korumalı alanında](https://mastra.ai/docs/workspace/sandbox). `@tuist/mastra-sandbox` paketi bu korumalı alanı, bir Mastra ajanının Apple platformu kodunu derleyip test edebilmesi için Linux'ta veya Xcode'lu bir Mac'te çalışan bir Tuist <.localized_link href="/guides/features/sandboxes">korumalı alanına</.localized_link> dönüştürür.

## Kurulum {#install}

```bash
npm install @tuist/mastra-sandbox @mastra/core
```

Paket, Node.js 22.13 veya sonraki bir sürümü ve `@mastra/core` 1.80 veya sonraki bir sürümü gerektirir.

## Kimlik Doğrulama {#authenticate}

`account:sandboxes:write` kapsamına sahip bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> oluşturun ve bunu hesabınızın tanıtıcısı ile ayarlayın:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name mastra
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

Korumalı alandaki komutların hesabınızın <.localized_link href="/guides/features/cache">önbelleğini</.localized_link> kullanması gerektiğinde, belirtece `ci` gibi önbellek kapsamları ekleyin.

## Bir ajana korumalı alan verin {#agent}

Bir `TuistSandbox` oluşturun, bunu çalışma alanının korumalı alanı ve dosya sistemi olarak kullanın ve çalışma alanını ajanınıza verin:

```ts
import { Agent } from "@mastra/core/agent"
import { Workspace } from "@mastra/core/workspace"
import { TuistSandbox } from "@tuist/mastra-sandbox"

const sandbox = new TuistSandbox({ platform: "darwin" })
const workspace = new Workspace({ sandbox, filesystem: sandbox.filesystem })

const agent = new Agent({
  id: "ios-agent",
  name: "iOS agent",
  instructions: "Build and test the app in the workspace.",
  model: "openai/gpt-5.1",
  workspace,
})

try {
  const result = await agent.generate("Write a Swift program that prints a greeting, then compile and run it.")
  console.log(result.text)
} finally {
  await workspace.destroy()
}
```

Ajan, korumalı alanda çalışan tüm Mastra çalışma alanı araçlarına sahip olur: komutlar, yazıp durdurabileceği arka plan işlemleri ve dosya işlemleri.

## Linux veya macOS seçin {#platforms}

Korumalı alanlar, `platform: "darwin"` ayarlamadığınız sürece Linux'ta çalışır. Bir Xcode veya macOS sürümü belirtmek de macOS'u seçer:

```ts
const sandbox = new TuistSandbox({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

Mevcut sürümler için <.localized_link href="/guides/features/sandboxes#xcode">Bir Xcode seçin</.localized_link> ve <.localized_link href="/guides/features/sandboxes#macos-version">Bir macOS sürümü seçin</.localized_link> bölümlerine bakın. Bir Mac'te `repository`, o depoyu <.localized_link href="/guides/features/sandboxes#ready-macs">ön derlemesinden</.localized_link> başlatır; ön derlemenin önbelleğinizi kullanabilmesi için belirtece `ci` kapsamını da verin.

## Korumalı alandaki bir sunucuya erişin {#ports}

macOS'ta `sandbox.forwardPort(port)`, kodunuzun ajanın başlattığı bir sunucuya erişmek için çağırabileceği yerel bir URL döndürür ve `sandbox.networking.getPortUrl(port)`, hesabınızın üyelerinin tarayıcılarında açabileceği bir URL döndürür.

## Çalıştırmalar arasında korumalı alanı saklayın {#resume}

Bir korumalı alan varsayılan olarak iki saat boyunca etkin kalır; bir güne kadar süre için `lifetimeSeconds` ayarlayın. `stop()` onu duraklatır ve dosyalarını saklar. Daha sonra kaldığınız yerden devam etmek için `sandbox.sandboxId` değerini kaydedin ve geri iletin:

```ts
const sandbox = new TuistSandbox({ sandboxId })
```

`destroy()` korumalı alanı ve dosyalarını siler. Tüm ana makineler meşgulken, `capacityWaitMs` vazgeçmeden önce ne kadar süre boyunca istek gönderileceğini ayarlar.
