---
{
  "title": "Vercel AI SDK",
  "titleTemplate": ":title · Sandboxes · Özellikler · Kılavuzlar · Tuist",
  "description": "@tuist/ai-sdk-sandbox paketiyle Vercel AI SDK ajanlarını ve araçlarını Tuist Sandboxes ortamlarında, Linux'ta veya Xcode ile macOS'ta çalıştırın."
}
---
# Vercel AI SDK {#ai-sdk}

Bu [AI SDK](https://ai-sdk.dev) araçların ve ajanların komutlarını çalıştırmasına ve dosyalarını [sandbox](https://ai-sdk.dev/docs/reference/ai-sdk-core/sandbox) ortamında çalışmasına olanak tanır. `@tuist/ai-sdk-sandbox` paketi, bu sandbox ortamını Linux'ta veya Xcode yüklü bir Mac'te bir Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> ortamına dönüştürür; böylece AI SDK ile geliştirdiğiniz bir ajan, Apple platformu kodlarını derleyip test edebilir.

## Kurulum {#install}

```bash
npm install @tuist/ai-sdk-sandbox ai
```

Paket, Node.js 22.15 veya sonraki bir sürümünü gerektirir.

## Kimlik Doğrulama {#authenticate}

`account:sandboxes:write` kapsamına sahip bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> oluşturun ve bunu hesabınızın tanıtıcısıyla ayarlayın:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name ai-sdk
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

Bunları kod içinde `token` ve `accountHandle` seçenekleri olarak da iletebilirsiniz. Sandbox içindeki komutların hesabınızın <.localized_link href="/guides/features/cache">önbelleğini</.localized_link> kullanması gerektiğinde, belirtece `ci` gibi önbellek kapsamları ekleyin..

## Bir araca sandbox ortamı atayın {#tools}

Bir oturum oluşturun, bunu `experimental_sandbox` olarak `generateText` veya `streamText` işlevlerine iletin ve işiniz bittiğinde oturumu sonlandırın. Bu örnek, bir modelin Mac üzerinde AI SDK'nın bash aracını kullanmasına olanak tanır:

```bash
npm install @ai-sdk/tool-bash
```

```ts
import { createBashTool } from "@ai-sdk/tool-bash"
import { createTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"
import { generateText, isStepCount } from "ai"

const session = await createTuistNetworkSandboxSession({ platform: "darwin" })

try {
  const result = await generateText({
    model: "anthropic/claude-sonnet-5.5",
    tools: { bash: createBashTool() },
    experimental_sandbox: session.restricted(),
    stopWhen: isStepCount(8),
    prompt: "Write a Swift program that prints a greeting, then compile and run it.",
  })
  console.log(result.text)
} finally {
  await session.destroy()
}
```

`session.restricted()`, araçlara yalnızca sandbox ortamının komutlarına ve dosyalarına erişim sağlar. Sandbox ortamını duraklatmak, devam ettirmek veya silmek için oturumu kendi kodunuzda tutun.

## Bir ajan altyapısı çalıştırın {#harness}

`HarnessAgent`, yerleşik kodlama ajanlarını AI SDK aracılığıyla çalıştırır. Ona bir Tuist oturumunu sandbox ortamı olarak iletin:

```ts
import { HarnessAgent } from "@ai-sdk/harness/agent"
import { createPi } from "@ai-sdk/harness-pi"
import { createTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"

const agent = new HarnessAgent({ harness: createPi({ auth: "openai" }) })
const sandboxSession = await createTuistNetworkSandboxSession({ platform: "linux" })
const session = await agent.createSession({ sandboxSession })

try {
  const result = await agent.generate({
    session,
    prompt: "Create fizzbuzz.py, run it, and reply with its output.",
  })
  console.log(result.text)
} finally {
  await session.destroy()
  await sandboxSession.destroy()
}
```

## Linux veya macOS Seçin {#platforms}

`platform: "darwin"` ayarlamadığınız sürece oturumlar Linux üzerinde çalışır. Bir Xcode veya macOS sürümü belirtmek de macOS seçer:

```ts
const session = await createTuistNetworkSandboxSession({
  xcodeVersion: "26.1.1",
  osVersion: "macos-27",
})
```

Kullanılabilir sürümler için <.localized_link href="/guides/features/sandboxes#xcode">Xcode Seçin</.localized_link> ve <.localized_link href="/guides/features/sandboxes#macos-version">macOS sürümü seçin</.localized_link> bölümlerine bakın. `vcpus`, `memoryMb` ve `workspaceGb`, <.localized_link href="/guides/features/sandboxes#platforms">Linux ve macOS</.localized_link> seçeneklerinde olduğu gibi sandbox ortamının boyutunu belirler..

## Çalıştırmalar arasında sandbox ortamını koruyun {#resume}

Bir sandbox ortamı varsayılan olarak iki saat yaşar; bir güne kadar süre için `lifetimeSeconds` ayarlayın. `session.stop()` onu duraklatır ve dosyalarını saklar. Daha sonra, örneğin başka bir istekte devam etmek için `session.id` değerini kaydedin ve oturumu devam ettirin:

```ts
import { resumeTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"

const session = await resumeTuistNetworkSandboxSession({ sandboxId })
```

`session.destroy()`, sandbox ortamını ve dosyalarını siler.
