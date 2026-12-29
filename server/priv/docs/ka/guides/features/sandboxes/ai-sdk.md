---
{
  "title": "Vercel AI SDK",
  "titleTemplate": ":title · სენდბოქსები · ფუნქციები · გზამკვლევი · Tuist",
  "description": "გაუშვით Vercel AI SDK-ის აგენტები და ხელსაწყოები Tuist-ის სენდბოქსებში, Linux-ზე ან macOS-ზე Xcode-ით, @tuist/ai-sdk-sandbox პაკეტის გამოყენებით."
}
---
# Vercel AI SDK {#ai-sdk}

AI SDK-ი [AI SDK](https://ai-sdk.dev) აძლევს ხელსაწყოებსა და აგენტებს საშუალებას, შეასრულონ ბრძანებები და ჩაასწორონ ფაილები [სენდბოქსში](https://ai-sdk.dev/docs/reference/ai-sdk-core/sandbox) თქვენი არჩევანის. `@tuist/ai-sdk-sandbox` პაკეტი ამ სენდბოქსს გარდაქმნის Tuist-ის <.localized_link href="/guides/features/sandboxes">სენდბოქსად</.localized_link>, Linux-ზე ან Mac-ზე Xcode-ით, რათა AI SDK-ით შექმნილმა აგენტმა შეძლოს Apple-ის პლატფორმის კოდის აგება და ტესტირება.

## ინსტალაცია {#install}

```bash
npm install @tuist/ai-sdk-sandbox ai
```

პაკეტს სჭირდება Node.js 22.15 ან უფრო ახალი ვერსია.

## ავთენტიფიკაცია {#authenticate}

შექმენით <.localized_link href="/guides/server/authentication#account-tokens">ანგარიშის ტოკენი</.localized_link> `account:sandboxes:write` წვდომით და დააყენეთ ის თქვენი ანგარიშის ჰენდლთან ერთად:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name ai-sdk
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

ასევე შეგიძლიათ გადასცეთ ისინი კოდში როგორც `token` და `accountHandle` პარამეტრები. დაამატეთ ქეშის წვდომები, როგორიცაა `ci`, ტოკენს, როცა სენდბოქსში ბრძანებებმა უნდა გამოიყენონ თქვენი ანგარიშის <.localized_link href="/guides/features/cache">ქეში</.localized_link>.

## ხელსაწყოსთვის სენდბოქსის მინიჭება {#tools}

შექმენით სესია, გადაეცით ის `generateText`-ს ან `streamText`-ს როგორც `experimental_sandbox` და გაანადგურეთ ის, როცა დაასრულებთ. ეს მაგალითი მოდელს საშუალებას აძლევს გამოიყენოს AI SDK-ის bash ხელსაწყო Mac-ზე:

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

`session.restricted()` ხელსაწყოებს წვდომას აძლევს მხოლოდ სენდბოქსის ბრძანებებსა და ფაილებზე. შეინახეთ თავად სესია თქვენს კოდში, რათა შეაჩეროთ, განაახლოთ ან წაშალოთ სენდბოქსი.

## აგენტის ჰარნესის გაშვება {#harness}

`HarnessAgent` აშვებს დამკვიდრებულ კოდირების აგენტებს AI SDK-ის მეშვეობით. გადაეცით მას Tuist-ის სესია როგორც მისი სენდბოქსი:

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

## აირჩიეთ Linux ან macOS {#platforms}

სესიები ეშვება Linux-ზე, თუ არ დააყენებთ `platform: "darwin"`. Xcode-ის ან macOS-ის ვერსიის მითითება ასევე ირჩევს macOS-ს:

```ts
const session = await createTuistNetworkSandboxSession({
  xcodeVersion: "26.1.1",
  osVersion: "macos-27",
})
```

იხილეთ <.localized_link href="/guides/features/sandboxes#xcode">აირჩიეთ Xcode</.localized_link> და <.localized_link href="/guides/features/sandboxes#macos-version">აირჩიეთ macOS-ის ვერსია</.localized_link> ხელმისაწვდომი ვერსიებისთვის. `vcpus`, `memoryMb` და `workspaceGb` ირჩევენ სენდბოქსის ზომას, როგორც <.localized_link href="/guides/features/sandboxes#platforms">Linux-სა და macOS-ში</.localized_link>.

## შეინახეთ სენდბოქსი გაშვებებს შორის {#resume}

სენდბოქსი ნაგულისხმევად ცოცხლობს ორი საათის განმავლობაში; დააყენეთ `lifetimeSeconds` ერთ დღემდე. `session.stop()` აჩერებს მას და ინახავს მის ფაილებს. მოგვიანებით, მაგალითად სხვა მოთხოვნაში, ხელახლა ასამოქმედებლად, შეინახეთ `session.id` და განაახლეთ ის:

```ts
import { resumeTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"

const session = await resumeTuistNetworkSandboxSession({ sandboxId })
```

`session.destroy()` შლის სენდბოქსს და მის ფაილებს.
