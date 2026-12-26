---
{
  "title": "LangChain Deep Agents",
  "titleTemplate": ":title · სენდბოქსები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "გაუშვით LangChain Deep Agents და LangGraph გრაფები Tuist Sandboxes-ში, Linux-ზე ან macOS-ზე Xcode-ით, langchain-tuist და @tuist/deepagents-sandbox პაკეტების გამოყენებით."
}
---
# LangChain Deep Agents {#deepagents}

[Deep Agents](https://docs.langchain.com/oss/python/deepagents/overview) არის LangChain-ის აგენტის ჰარნესი. ის აგენტის ბრძანებებს და ფაილების ინსტრუმენტებს აშვებს [სენდბოქს ბექენდში](https://docs.langchain.com/oss/python/deepagents/sandboxes) თქვენი არჩევანის. Python-ისთვის განკუთვნილი `langchain-tuist` პაკეტი და JavaScript-ისთვის `@tuist/deepagents-sandbox` პაკეტი ამ ბექენდს Tuist <.localized_link href="/guides/features/sandboxes">სენდბოქსად</.localized_link> აქცევს, Linux-ზე ან Mac-ზე Xcode-ითა და iOS Simulator-ით, რათა Deep Agent-მა შეძლოს Apple-ის პლატფორმის კოდის აგება და ტესტირება.

## ინსტალაცია {#install}

::: code-group

```bash [Python]
pip install langchain-tuist
```

```bash [JavaScript]
npm install @tuist/deepagents-sandbox deepagents
```

:::

Python-ის პაკეტს სჭირდება Python 3.11 ან უფრო ახალი ვერსია და `deepagents` 0.7.25 ან უფრო ახალი ვერსია.

## ავთენტიფიკაცია {#authenticate}

შექმენით <.localized_link href="/guides/server/authentication#account-tokens">ანგარიშის ტოკენი</.localized_link> `account:sandboxes:write` სკოუპით და დააყენეთ ის თქვენი ანგარიშის ჰენდლთან ერთად:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name deepagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

ასევე შეგიძლიათ გადასცეთ ისინი კოდში: `token` და `account_handle` Python-ში, `token` და `accountHandle` JavaScript-ში.

## Deep Agent-ის გაშვება სენდბოქსში {#agent}

შექმენით სენდბოქსი, გადაეცით ის აგენტს როგორც მისი `backend` და წაშალეთ ის, როცა დაასრულებთ. ეს აგენტი აგებს და უშვებს Swift პაკეტს Mac-ზე:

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

აგენტის `execute`, `read_file`, `write_file`, `edit_file`, `ls`, `grep` და `glob` ინსტრუმენტები ყველა სენდბოქსში ეშვება. ბრძანებებს შეუძლიათ იმუშაონ ექვს საათამდე და დააბრუნონ სრული გამოტანა; `kill()` შლის სენდბოქსს და მის ფაილებს.

სენდბოქსის ფაილებით შესავსებად ან აგენტის მიერ შექმნილის შესაგროვებლად, გამოიყენეთ `upload_files()` და `download_files()` (`uploadFiles()` და `downloadFiles()` JavaScript-ში). ისინი გადააქვთ ნედლი ბაიტები ნებისმიერი ზომის.

## აირჩიეთ Linux ან macOS {#platforms}

სენდბოქსები ეშვება Linux-ზე, თუ არ დააყენებთ `platform`-ს `darwin`-ზე. Xcode-ის ან macOS-ის ვერსიის მითითება ასევე ირჩევს macOS-ს:

```python
sandbox = TuistSandbox.create(xcode_version="26.1.1", os_version="macos-27")
```

იხილეთ <.localized_link href="/guides/features/sandboxes#xcode">აირჩიეთ Xcode</.localized_link> და <.localized_link href="/guides/features/sandboxes#macos-version">აირჩიეთ macOS-ის ვერსია</.localized_link> ხელმისაწვდომი ვერსიებისთვის. `vcpus`, `memory_mb` და `workspace_gb` ირჩევენ სენდბოქსის ზომას, როგორც <.localized_link href="/guides/features/sandboxes#platforms">Linux და macOS</.localized_link>-ში.

macOS-ზე, `/` არის მხოლოდ წაკითხვისთვის განკუთვნილი სისტემური ტომი. Deep Agents ინახავს დიდ ინსტრუმენტების შედეგებს და საუბრის ისტორიას `/large_tool_results/` და `/conversation_history/` ქვეშ, ასე რომ ბექენდი ინახავს ამ გზებს `/tmp/deepagents` ქვეშ და აგენტის ფაილების ინსტრუმენტები პოულობს მათ იქ.

## შეინახეთ ერთი სენდბოქსი თითო LangGraph ძაფისთვის {#langgraph}

სენდბოქსი ნაგულისხმევად ცოცხლობს ორი საათის განმავლობაში; დააყენეთ `lifetime_seconds` (`lifetimeSeconds`) ერთ დღემდე, და `extend()` თავიდან უშვებს მას. როცა მისი სიცოცხლის ხანგრძლივობა მთავრდება, ის პაუზირდება და არქივდება, და მისი ფაილები ინახება. `TuistSandbox.connect(sandbox_id)` თავიდან უკავშირდება სენდბოქსს, აგრძელებს მას პაუზისას ან აღადგენს არქივაციისას.

ეს საშუალებას აძლევს LangGraph გრაფს შეინახოს ერთი სენდბოქსი თითო ძაფზე სხვადასხვა რაუნდში. შეინახეთ ძაფის სენდბოქსის ID ძაფთან ერთად და დაუკავშირდით მას გრაფის ფაქტორიში:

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

`pause()` მაშინვე აპაუზებს სენდბოქსს და ინახავს მის ფაილებს; შემდეგი ბრძანება აგრძელებს მას.

## გამოიყენეთ Deep Agents Code {#deep-agents-code}

Python-ის პაკეტი არეგისტრირებს `tuist` სენდბოქსის პროვაიდერს [Deep Agents Code](https://docs.langchain.com/oss/python/deepagents/cli)-ისთვის, LangChain-ის კოდინგის აგენტის CLI:

```bash
pip install 'langchain-tuist[code]'
dcode --sandbox tuist
```

Mac-ისთვის, გამოაცხადეთ პროვაიდერი `~/.deepagents/config.toml`-ში მისი `class_path`-ით, რადგან Deep Agents Code `params`-ს მხოლოდ იქ გამოცხადებულ პროვაიდერებს გადასცემს:

```toml
[sandboxes.providers.tuist]
class_path = "langchain_tuist.provider:TuistProvider"

[sandboxes.providers.tuist.params]
platform = "darwin"
```

`--sandbox-id` უკვე არსებულ სენდბოქსს უკავშირდება. Deep Agents Code 0.1.88 არ შლის მის მიერ შექმნილ სენდბოქსს არაინტერაქტიული გაშვების (`dcode -n`) დასრულებისას; ის ჩერდება უქმობისას და არქივდება მისი სიცოცხლის ციკლის დასრულებისას, ამიტომ ამ პერიოდის შესამცირებლად მიუთითეთ `lifetime_seconds` მნიშვნელობა `params`-ში.
