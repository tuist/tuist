---
{
  "title": "OpenAI Agents SDK",
  "titleTemplate": ":title · Sandboxes · Özellikler · Kılavuzlar · Tuist",
  "description": "@tuist/openai-agents-sandbox paketiyle OpenAI Agents SDK sandbox ajanlarını Tuist sandbox ortamlarında, Linux'ta veya Xcode ile macOS'te çalıştırın."
}
---
# OpenAI Agents SDK {#openai-agents}

OpenAI Agents SDK'dan bir `SandboxAgent` [OpenAI Agents SDK](https://developers.openai.com/api/docs/guides/agents/sandboxes) shell komutlarını çalıştırır ve dosyalarını bir sandbox istemcisinin oluşturduğu sandbox ortamında düzenler. `@tuist/openai-agents-sandbox` paketi, sandbox ortamları Tuist <.localized_link href="/guides/features/sandboxes">sandbox ortamları</.localized_link> olan bir istemci sağlar; Linux'ta veya Xcode'lu bir Mac'te çalışarak sandbox ajanının Apple platformu kodunu derlemesine ve test etmesine olanak tanır.

## Kurulum {#install}

```bash
npm install @tuist/openai-agents-sandbox @openai/agents
```

Paket, Node.js 22.13 veya sonraki bir sürümü ve `@openai/agents` 0.23 veya sonraki bir sürümü gerektirir.

## Kimlik Doğrulama {#authenticate}

`account:sandboxes:write` kapsamına sahip bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> oluşturun ve bunu hesabınızın tanıtıcısıyla ayarlayın:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name openai-agents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

Bunları kodda `token` ve `accountHandle` seçenekleri olarak da iletebilirsiniz. Sandbox'taki komutların hesabınızın <.localized_link href="/guides/features/cache">önbelleğini</.localized_link> kullanması gerektiğinde, belirtece `ci` gibi önbellek kapsamları ekleyin..

## Bir ajana sandbox ortamı atayın {#agent}

Çalıştırmanın sandbox istemcisi olarak bir `TuistSandboxClient` geçirin. Çalıştırıcı, ajanın manifestinden bir sandbox oluşturur ve çalıştırma bittiğinde onu siler:

```ts
import { run } from "@openai/agents"
import { Manifest, SandboxAgent } from "@openai/agents/sandbox"
import { TuistSandboxClient } from "@tuist/openai-agents-sandbox"

const agent = new SandboxAgent({
  name: "iOS engineer",
  model: "gpt-5.5",
  instructions: "Work in the sandbox workspace with your tools.",
  defaultManifest: new Manifest({
    entries: {
      "TASK.md": {
        type: "file",
        content: "Write hello.swift, which prints a greeting, and run it with `swift hello.swift`.\n",
      },
    },
  }),
})

const result = await run(agent, "Do the task in TASK.md and reply with what the program printed.", {
  sandbox: { client: new TuistSandboxClient({ platform: "darwin" }) },
})
console.log(result.finalOutput)
```

Ajan, SDK'nın sandbox araçlarının tamamına sahip olur ve bunların tümü sandbox içinde çalışır: yazabileceği uzun süreli ve etkileşimli olanlar da dahil olmak üzere shell komutları, dosya düzenlemeleri ve görüntü görüntüleme. `local_file` ve `local_dir` ile makinenizden kopyalananlar da dahil olmak üzere manifest dosyaları ve dizinleri, çalıştırma başlamadan önce sandbox'a yazılır.

## Linux veya macOS seçin {#platforms}

`platform: "darwin"` ayarlamadığınız sürece sandbox'lar Linux üzerinde çalışır. Bir Xcode veya macOS sürümü belirtmek de macOS seçimini sağlar:

```ts
const client = new TuistSandboxClient({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

Kullanılabilir sürümler için <.localized_link href="/guides/features/sandboxes#xcode">Xcode seçimi</.localized_link> ve <.localized_link href="/guides/features/sandboxes#macos-version">macOS sürümü seçimi</.localized_link> kılavuzlarına bakın. Mac üzerinde `repository`, o deposunun <.localized_link href="/guides/features/sandboxes#ready-macs">ön derlemesinden</.localized_link> başlar; ön derlemenin önbelleğinizi kullanabilmesi için belirtece `ci` kapsamını da verin. Mac üzerindeki ajanın çalışma alanı `/Users/runner/work` dizinidir..

## Sandbox içindeki bir sunucuya erişin {#ports}

macOS'te, kodunuzun ihtiyaç duyduğu bağlantı noktalarını `exposedPorts` içinde listeleyin. `session.resolveExposedPort(port)` ardından, ajanın o bağlantı noktasında başlattığı bir sunucuya erişen yerel bir adres döndürür:

```ts
const client = new TuistSandboxClient({ platform: "darwin", exposedPorts: [8080] })
const session = await client.create({ manifest: new Manifest() })

// After the agent starts a server on port 8080:
const { host, port } = await session.resolveExposedPort(8080)
const response = await fetch(`http://${host}:${port}/`)
```

## Çalıştırmalar arasında sandbox ortamını koruyun {#resume}

Bir sandbox ortamı varsayılan olarak iki saat yaşar; bir güne kadar süre ayarlamak için `lifetimeSeconds` parametresini kullanın. `pauseOnExit: true` ile, bir oturumu kapatmak sandbox ortamını duraklatır ve dosyalarını korur. Daha sonra aynı süreçte veya başka bir süreçte kaldığı yerden devam etmek için oturumun durumunu kaydedin:

```ts
const client = new TuistSandboxClient({ platform: "darwin", pauseOnExit: true })
const session = await client.create({ manifest: new Manifest() })
await run(agent, "Write your notes to notes.md.", { sandbox: { session } })

const saved = await client.serializeSessionState(session.state)
await session.close()

// Later:
const resumed = await client.resume(await client.deserializeSessionState(saved))
await run(agent, "Continue from notes.md.", { sandbox: { session: resumed } })
```

Kaydedilen durum herhangi bir kimlik bilgisi içermez; onu sürdüren istemci kendi belirtecini kullanır. Sandbox ortamı artık mevcut değilse, `resume` kaydedilen manifestten yeni bir tane oluşturur. `commandTimeoutMs`, ajanın çalıştırdığı bir komutun durdurulmadan önce ne kadar sürebileceğini ayarlar.
