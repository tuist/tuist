---
{
  "title": "Mastra",
  "titleTemplate": ":title · სენდბოქსები · ფუნქციები · გზამკვლევები · Tuist",
  "description": "გაუშვით Mastra აგენტების ბრძანებები და ფაილები Tuist სენდბოქსებში, Linux-ზე ან macOS-ზე Xcode-ით, @tuist/mastra-sandbox პაკეტის გამოყენებით."
}
---
# Mastra {#mastra}

A [Mastra](https://mastra.ai) აგენტი ასრულებს თავის ბრძანებებს და არედაქტირებს თავის ფაილებს სამუშაო სივრცის [სენდბოქსში](https://mastra.ai/docs/workspace/sandbox). `@tuist/mastra-sandbox` პაკეტი ამ სენდბოქსს გარდაქმნის Tuist <.localized_link href="/guides/features/sandboxes">სენდბოქსად</.localized_link>, Linux-ზე ან Mac-ზე Xcode-ით, რათა Mastra აგენტს შეეძლოს Apple-ის პლატფორმის კოდის აგება და ტესტირება.

## ინსტალაცია {#install}

```bash
npm install @tuist/mastra-sandbox @mastra/core
```

პაკეტს სჭირდება Node.js 22.13 ან უფრო ახალი ვერსია და `@mastra/core` 1.80 ან უფრო ახალი ვერსია.

## ავთენტიფიკაცია {#authenticate}

შექმენით <.localized_link href="/guides/server/authentication#account-tokens">ანგარიშის ტოკენი</.localized_link> `account:sandboxes:write` წვდომით და დააყენეთ იგი თქვენი ანგარიშის ჰენდლთან ერთად:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name mastra
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

დაამატეთ ქეშის წვდომები, როგორიცაა `ci`, ტოკენს, როდესაც სენდბოქსში ბრძანებებმა უნდა გამოიყენონ თქვენი ანგარიშის <.localized_link href="/guides/features/cache">ქეში</.localized_link>.

## მიეცით აგენტს სენდბოქსი {#agent}

შექმენით `TuistSandbox`, გამოიყენეთ იგი როგორც სამუშაო სივრცის სენდბოქსი და ფაილური სისტემა, და გადაეცით სამუშაო სივრცე თქვენს აგენტს:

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

აგენტი იღებს Mastra-ს სამუშაო სივრცის ინსტრუმენტებს, რომლებიც სენდბოქსში გაეშვება: ბრძანებებს, ფონურ პროცესებს, რომლებშიც შეუძლია ჩაწეროს და გააჩეროს, და ფაილურ ოპერაციებს.

## აირჩიეთ Linux ან macOS {#platforms}

სენდბოქსები გაეშვება Linux-ზე, თუ არ დააყენებთ `platform: "darwin"`. Xcode-ის ან macOS-ის ვერსიის მითითება ასევე ირჩევს macOS-ს:

```ts
const sandbox = new TuistSandbox({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

იხილეთ <.localized_link href="/guides/features/sandboxes#xcode">აირჩიეთ Xcode</.localized_link> და <.localized_link href="/guides/features/sandboxes#macos-version">აირჩიეთ macOS-ის ვერსია</.localized_link> ხელმისაწვდომი ვერსიებისთვის. Mac-ზე, `repository` იტვირთება ამ რეპოზიტორიის <.localized_link href="/guides/features/sandboxes#ready-macs">წინასწარ აგებული</.localized_link> ვერსიიდან; მიანიჭეთ ტოკენს `ci` წვდომაც, რათა წინასწარ აგებულმა ვერსიამ შეძლოს თქვენი ქეშის გამოყენება.

## სერვერთან წვდომა სენდბოქსში {#ports}

macOS-ზე, `sandbox.forwardPort(port)` აბრუნებს ლოკალურ URL-ს, რომლის გამოძახებაც თქვენს კოდს შეუძლია აგენტის მიერ გაშვებულ სერვერთან წვდომისთვის, ხოლო `sandbox.networking.getPortUrl(port)` აბრუნებს URL-ს, რომლის გახსნაც თქვენი ანგარიშის წევრებს ბრაუზერში შეუძლიათ.

## სენდბოქსის შენარჩუნება გაშვებებს შორის {#resume}

სენდბოქსი ნაგულისხმევად ორი საათით ცოცხლობს; დააყენეთ `lifetimeSeconds` ერთ დღემდე. `stop()` აჩერებს მას და ინახავს მის ფაილებს. მოგვიანებით ხელახლა გამოსაყენებლად, შეინახეთ `sandbox.sandboxId` და გადაეცით ის უკან:

```ts
const sandbox = new TuistSandbox({ sandboxId })
```

`destroy()` შლის სენდბოქსს და მის ფაილებს. როდესაც ყველა ჰოსტი დაკავებულია, `capacityWaitMs` აყენებს, თუ რა დროის განმავლობაში უნდა სცადოს ერთის მოთხოვნა, სანამ შეეშვება.
