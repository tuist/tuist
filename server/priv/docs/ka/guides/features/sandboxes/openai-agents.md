---
{
  "title": "OpenAI Agents SDK",
  "titleTemplate": ":title · სენდბოქსები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "გაუშვით OpenAI Agents SDK-ის სენდბოქსის აგენტები Tuist-ის სენდბოქსებში, Linux-ზე ან macOS-ზე Xcode-ით, @tuist/openai-agents-sandbox პაკეტის გამოყენებით."
}
---
# OpenAI Agents SDK {#openai-agents}

`SandboxAgent`-ი [OpenAI Agents SDK](https://developers.openai.com/api/docs/guides/agents/sandboxes) ასრულებს მის shell ბრძანებებს და ცვლის მის ფაილებს სენდბოქსში, რომელსაც სენდბოქსის კლიენტი ქმნის. `@tuist/openai-agents-sandbox` პაკეტი უზრუნველყოფს კლიენტს, რომლის სენდბოქსებიც არის Tuist-ის <.localized_link href="/guides/features/sandboxes">სენდბოქსები</.localized_link>, Linux-ზე ან Mac-ზე Xcode-ით, რათა სენდბოქსის აგენტმა შეძლოს Apple-ის პლატფორმის კოდის აგება და ტესტირება.

## ინსტალაცია {#install}

```bash
npm install @tuist/openai-agents-sandbox @openai/agents
```

პაკეტს სჭირდება Node.js 22.13 ან უფრო ახალი ვერსია და `@openai/agents` 0.23 ან უფრო ახალი ვერსია.

## ავთენტიფიკაცია {#authenticate}

შექმენით <.localized_link href="/guides/server/authentication#account-tokens">ანგარიშის ტოკენი</.localized_link> `account:sandboxes:write` წვდომით და დააყენეთ ის თქვენი ანგარიშის ჰენდლთან ერთად:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name openai-agents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

ასევე შეგიძლიათ გადასცეთ ისინი კოდში როგორც `token` და `accountHandle` ოფციები. დაამატეთ ქეშის წვდომები, როგორიცაა `ci`, ტოკენში, როდესაც სენდბოქსში ბრძანებებმა უნდა გამოიყენონ თქვენი ანგარიშის <.localized_link href="/guides/features/cache">ქეში</.localized_link>.

## მისცით აგენტს სენდბოქსი {#agent}

გადაეცით `TuistSandboxClient` როგორც გაშვების სენდბოქსის კლიენტი. რანერი ქმნის სენდბოქსს აგენტის მანიფესტიდან და შლის მას გაშვების დასრულებისას:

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

აგენტი იღებს SDK-ის სენდბოქსის ინსტრუმენტებს, რომლებიც მთლიანად სენდბოქსში გაშვებადი: shell ბრძანებები, მათ შორის ხანგრძლივი და ინტერაქტიული, რომლებშიც მას შეუძლია ჩაწეროს, ფაილების რედაქტირება და სურათების ნახვა. მანიფესტის ფაილები და დირექტორიები, მათ შორის ისინი, რომლებიც დაკოპირებულია თქვენი მანქანიდან `local_file` და `local_dir`-ის გამოყენებით, ჩაიწერება სენდბოქსში გაშვების დაწყებამდე.

## აირჩიეთ Linux ან macOS {#platforms}

სენდბოქსები გაშვებულია Linux-ზე, თუ არ დააყენებთ `platform: "darwin"`. Xcode-ის ან macOS-ის ვერსიის მითითება ასევე ირჩევს macOS-ს:

```ts
const client = new TuistSandboxClient({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

იხილეთ <.localized_link href="/guides/features/sandboxes#xcode">აირჩიეთ Xcode</.localized_link> და <.localized_link href="/guides/features/sandboxes#macos-version">აირჩიეთ macOS-ის ვერსია</.localized_link> ხელმისაწვდომი ვერსიებისთვის. Mac-ზე, `repository` იტვირთება ამ რეპოზიტორიის <.localized_link href="/guides/features/sandboxes#ready-macs">წინასწარი აგებიდან</.localized_link>; მიანიჭეთ ტოკენს `ci` წვდომაც, რათა წინასწარ აგებულმა შეძლოს თქვენი ქეშის გამოყენება. აგენტის სამუშაო სივრცე Mac-ზე არის `/Users/runner/work`.

## სერვერთან დაკავშირება სენდბოქსში {#ports}

macOS-ზე, ჩამოთვალეთ პორტები, რომლებიც თქვენს კოდს სჭირდება, `exposedPorts`-ში. `session.resolveExposedPort(port)` შემდეგ აბრუნებს ლოკალურ მისამართს, რომელიც უკავშირდება სერვერს, რომელიც აგენტმა გაუშვა ამ პორტზე:

```ts
const client = new TuistSandboxClient({ platform: "darwin", exposedPorts: [8080] })
const session = await client.create({ manifest: new Manifest() })

// After the agent starts a server on port 8080:
const { host, port } = await session.resolveExposedPort(8080)
const response = await fetch(`http://${host}:${port}/`)
```

## შეინახეთ სენდბოქსი გაშვებებს შორის {#resume}

სენდბოქსი ნაგულისხმევად ცოცხლობს ორი საათის განმავლობაში; დააყენეთ `lifetimeSeconds` ერთ დღემდე. `pauseOnExit: true`-ით, სესიის დახურვა აჩერებს სენდბოქსს და ინახავს მის ფაილებს. შეინახეთ სესიის მდგომარეობა, რათა მოგვიანებით ისევ გამოიყენოთ, იგივე პროცესში თუ სხვაში:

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

შენახული მდგომარეობა არ შეიცავს ავთენტიფიკაციის მონაცემებს; კლიენტი, რომელიც მას აღადგენს, იყენებს საკუთარ ტოკენს. თუ სენდბოქსი აღარ არსებობს, `resume` ქმნის ახალს შენახული მანიფესტიდან. `commandTimeoutMs` აყენებს, თუ რამდენი ხანი შეიძლება გაგრძელდეს აგენტის მიერ გაშვებული ბრძანება, სანამ ის გაჩერდება.
