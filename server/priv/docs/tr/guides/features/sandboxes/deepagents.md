---
{
  "title": "LangChain Deep Agents",
  "titleTemplate": ":title · Sandbox'lar · Özellikler · Kılavuzlar · Tuist",
  "description": "langchain-tuist ve @tuist/deepagents-sandbox paketleriyle Tuist Sandbox'larında, Linux'ta veya Xcode ile macOS'ta LangChain Deep Agents ve LangGraph grafiklerini çalıştırın."
}
---
# LangChain Deep Agents {#deepagents}

[Deep Agents](https://docs.langchain.com/oss/python/deepagents/overview) , LangChain'in ajan altyapısıdır. Bir ajanın komutlarını ve dosya araçlarını seçtiğiniz bir [sandbox arka ucu](https://docs.langchain.com/oss/python/deepagents/sandboxes) olarak kullanmanızı sağlar. Python için `langchain-tuist` ve JavaScript için `@tuist/deepagents-sandbox` paketleri, bu arka ucu Linux'ta veya Xcode ve iOS Simulator'lı bir Mac'te bir Tuist <.localized_link href="/guides/features/sandboxes">sandbox'ına</.localized_link> dönüştürür; böylece bir Deep Agent, Apple platformu kodunu derleyip test edebilir.

## Kurulum {#install}

::: code-group

```bash [Python]
pip install langchain-tuist
```

```bash [JavaScript]
npm install @tuist/deepagents-sandbox deepagents
```

:::

Python paketi Python 3.11 veya sonraki bir sürümü ve `deepagents` 0.7.25 veya sonraki bir sürümü gerektirir.

## Kimlik Doğrulama {#authenticate}

`account:sandboxes:write` kapsamına sahip bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> oluşturun ve hesabınızın tanıtıcısı ile birlikte ayarlayın:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name deepagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

Bunları kod içinde de iletebilirsiniz: Python'da `token` ve `account_handle`, JavaScript'te `token` ve `accountHandle`.

## Bir sandbox'ta Deep Agent çalıştırma {#agent}

Bir sandbox oluşturun, onu ajanın `backend`'i olarak ona iletin ve işiniz bittiğinde silin. Bu ajan, bir Mac üzerinde bir Swift paketini derler ve çalıştırır:

::: code-group

```python [Python]
from deepagents import create_deep_agent
from langchain_tuist import TuistSandbox

sandbox = TuistSandbox.create(platform="darwin")
try:
    agent = create_deep_agent(model="openai:gpt-5.4-mini", backend=sandbox)
    task = "Create a Swift package that prints a greeting, then build and run it."
    result = agent.invoke({"messages": [{"role": "user", "content": task}]})
    print(result["messages"][-1].text)
finally:
    sandbox.kill()
```

```ts [JavaScript]
import { createDeepAgent } from "deepagents"
import { TuistSandbox } from "@tuist/deepagents-sandbox"

const sandbox = await TuistSandbox.create({ platform: "darwin" })
try {
  const agent = createDeepAgent({ model: "openai:gpt-5.4-mini", backend: sandbox })
  const task = "Create a Swift package that prints a greeting, then build and run it."
  const result = await agent.invoke({ messages: [{ role: "user", content: task }] })
  console.log(result.messages.at(-1)?.content)
} finally {
  await sandbox.kill()
}
```

:::

Ajanın `execute`, `read_file`, `write_file`, `edit_file`, `ls`, , `grep` ve `glob` araçlarının tümü sandbox içinde çalışır. Komutlar altı saate kadar çalışabilir ve tam çıktılarını döndürür; `kill()` sandbox'ı ve dosyalarını siler.

Bir sandbox'a dosyalarla başlangıç verisi yüklemek veya ajanın ürettiklerini toplamak için `upload_files()` ve `download_files()` ((JavaScript'te `uploadFiles()` ve `downloadFiles()`) kullanın. Herhangi bir boyuttaki ham baytları taşırlar.

## Linux veya macOS Seçimi {#platforms}

Sandbox'lar, `platform` değerini `darwin` olarak ayarlamadığınız sürece Linux'ta çalışır. Bir Xcode veya macOS sürümü belirtmek de macOS'u seçer:

```python
sandbox = TuistSandbox.create(xcode_version="26.1.1", os_version="macos-27")
```

Kullanılabilir sürümler için <.localized_link href="/guides/features/sandboxes#xcode">Xcode Seçimi</.localized_link> ve <.localized_link href="/guides/features/sandboxes#macos-version">macOS Sürümü Seçimi</.localized_link> bölümlerine bakın. `vcpus`, , `memory_mb` ve `workspace_gb` ise <.localized_link href="/guides/features/sandboxes#platforms">Linux ve macOS</.localized_link>'ta olduğu gibi sandbox'ın boyutunu belirler..

macOS'te `/` salt okunur bir sistem birimidir. Deep Agents, büyük araç sonuçlarını ve konuşma geçmişini `/large_tool_results/` ve `/conversation_history/` altında tutar; bu nedenle arka uç bu yolları `/tmp/deepagents` altında saklar ve ajanın dosya araçları onları orada bulur.

## Her LangGraph iş parçacığı için bir sandbox tutma {#langgraph}

Bir sandbox varsayılan olarak iki saat yaşar; `lifetime_seconds` ((veya `lifetimeSeconds`) bir güne kadar ayarlayın ve `extend()` ile tekrar başlatın. Ömrü dolduğunda duraklatılır ve arşivlenir, dosyaları korunur. `TuistSandbox.connect(sandbox_id)` bir sandbox'a yeniden bağlanır; duraklatılmışsa devam ettirir, arşivlenmişse geri yükler.

Bu, bir LangGraph grafiğinin tur boyunca her iş parçacığı için bir sandbox tutmasını sağlar. İş parçacığının sandbox kimliğini iş parçacığıyla birlikte saklayın ve grafik fabrikasında ona bağlanın:

```python
import asyncio

from deepagents import create_deep_agent
from langchain_core.runnables import RunnableConfig
from langchain_tuist import TuistSandbox

sandbox_by_thread: dict[str, str] = {}  # your store or the thread's metadata


async def agent(config: RunnableConfig):
    thread_id = config["configurable"]["thread_id"]
    if sandbox_id := sandbox_by_thread.get(thread_id):
        backend = await asyncio.to_thread(TuistSandbox.connect, sandbox_id)
    else:
        backend = await asyncio.to_thread(TuistSandbox.create, lifetime_seconds=3600)
        sandbox_by_thread[thread_id] = backend.id
    return create_deep_agent(model="openai:gpt-5.4-mini", backend=backend)
```

`pause()` bir sandbox'ı anında duraklatır ve dosyalarını korur; bir sonraki komut onu devam ettirir.

## Deep Agents Code Kullanımı {#deep-agents-code}

Python paketi bir `tuist` sandbox sağlayıcısını kaydeder [Deep Agents Code](https://docs.langchain.com/oss/python/deepagents/cli), LangChain'in kodlama ajanı CLI'ı:

```bash
pip install 'langchain-tuist[code]'
dcode --sandbox tuist
```

Mac için, sağlayıcıyı `~/.deepagents/config.toml` dosyasında `class_path` ile tanımlayın, çünkü Deep Agents Code `params` değerini yalnızca orada tanımlanan sağlayıcılara iletir:

```toml
[sandboxes.providers.tuist]
class_path = "langchain_tuist.provider:TuistProvider"

[sandboxes.providers.tuist.params]
platform = "darwin"
```

`--sandbox-id`, halihazırda sahip olduğunuz bir sandbox'a bağlanır. Deep Agents Code 0.1.88, etkileşimsiz bir çalıştırma (`dcode -n`) sona erdiğinde oluşturduğu sandbox'ı silmez; boşta kaldığında duraklatılır ve ömrü dolduğunda arşivlenir, bu süreyi kısaltmak için `params` içindeki `lifetime_seconds` değerini ayarlayın.
