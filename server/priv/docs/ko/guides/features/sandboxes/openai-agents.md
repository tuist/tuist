---
{
  "title": "OpenAI Agents SDK",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "@tuist/openai-agents-sandbox 패키지를 사용해 Linux 또는 Xcode가 설치된 macOS의 Tuist Sandboxes에서 OpenAI Agents SDK 샌드박스 에이전트를 실행하세요."
}
---
# OpenAI Agents SDK의  {#openai-agents}

`SandboxAgent`는  [OpenAI Agents SDK의 ](https://developers.openai.com/api/docs/guides/agents/sandboxes) 샌드박스 클라이언트가 생성한 샌드박스에서 셸 명령을 실행하고 파일을 수정합니다. `@tuist/openai-agents-sandbox` 패키지는 Tuist <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>를 제공하는 클라이언트를 제공하며, Linux 또는 Xcode가 설치된 Mac에서 실행되어 샌드박스 에이전트가 Apple 플랫폼 코드를 빌드하고 테스트할 수 있도록 합니다.

## 설치 {#install}

```bash
npm install @tuist/openai-agents-sandbox @openai/agents
```

이 패키지에는 Node.js 22.13 이상 및 `@openai/agents` 0.23 이상이 필요합니다.

## 인증 {#authenticate}

`account:sandboxes:write` 범위를 가진 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 생성하고, 계정 핸들과 함께 설정하세요:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name openai-agents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

코드에서 `token` 및 `accountHandle` 옵션으로 전달할 수도 있습니다. 샌드박스 내 명령이 계정의 <.localized_link href="/guides/features/cache">캐시</.localized_link>를 사용해야 하는 경우 토큰에 `ci`와 같은 캐시 범위를 추가하세요..

## 에이전트에 샌드박스 할당 {#agent}

실행의 샌드박스 클라이언트로 `TuistSandboxClient`를 전달하세요. 러너는 에이전트의 매니페스트에서 샌드박스를 생성하고, 실행이 종료되면 삭제합니다:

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

에이전트는 샌드박스에서 실행되는 SDK의 샌드박스 도구를 얻습니다. 여기에는 장시간 실행 및 대화형 명령을 포함한 셸 명령, 파일 편집, 이미지 보기가 포함됩니다. 매니페스트 파일 및 디렉터리(`local_file` 및 `local_dir`을 사용하여 로컬 머신에서 복사된 것 포함)는 실행이 시작되기 전에 샌드박스에 기록됩니다.

## Linux 또는 macOS 선택 {#platforms}

`platform: "darwin"`을 설정하지 않는 한 샌드박스는 Linux에서 실행됩니다. Xcode 또는 macOS 버전을 지정하면 macOS가 선택됩니다:

```ts
const client = new TuistSandboxClient({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

사용 가능한 버전은 <.localized_link href="/guides/features/sandboxes#xcode">Xcode 선택</.localized_link> 및 <.localized_link href="/guides/features/sandboxes#macos-version">macOS 버전 선택</.localized_link>을 참조하세요. Mac에서 `repository`는 해당 저장소의 <.localized_link href="/guides/features/sandboxes#ready-macs">사전 빌드</.localized_link>로 부팅됩니다. 토큰에 `ci` 범위도 부여하여 사전 빌드가 캐시를 사용할 수 있도록 하세요. Mac에서 에이전트의 작업 공간은 `/Users/runner/work`입니다..

## 샌드박스 내 서버 연결 {#ports}

macOS에서는 `exposedPorts`에 코드에 필요한 포트를 나열하세요. `session.resolveExposedPort(port)`는 에이전트가 해당 포트에서 시작한 서버에 연결하는 로컬 주소를 반환합니다:

```ts
const client = new TuistSandboxClient({ platform: "darwin", exposedPorts: [8080] })
const session = await client.create({ manifest: new Manifest() })

// After the agent starts a server on port 8080:
const { host, port } = await session.resolveExposedPort(8080)
const response = await fetch(`http://${host}:${port}/`)
```

## 실행 간 샌드박스 유지 {#resume}

샌드박스는 기본적으로 2시간 동안 유지됩니다. `lifetimeSeconds`를 설정하면 최대 하루까지 유지할 수 있습니다. `pauseOnExit: true`를 사용하면 세션을 닫을 때 샌드박스가 일시 중지되고 파일이 유지됩니다. 세션의 상태를 저장하면 동일한 프로세스나 다른 프로세스에서 나중에 다시 시작할 수 있습니다:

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

저장된 상태에는 자격 증명이 포함되어 있지 않으며, 상태를 복원하는 클라이언트는 자체 토큰을 사용합니다. 샌드박스가 더 이상 존재하지 않는 경우 `resume`은 저장된 매니페스트에서 새 샌드박스를 생성합니다. `commandTimeoutMs`는 에이전트가 실행하는 명령이 중지되기 전까지 걸릴 수 있는 최대 시간을 설정합니다.
