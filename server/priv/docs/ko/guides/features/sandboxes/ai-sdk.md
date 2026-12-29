---
{
  "title": "Vercel AI SDK",
  "titleTemplate": ":title · 샌드박스 · 기능 · 가이드 · Tuist",
  "description": "@tuist/ai-sdk-sandbox 패키지를 사용하여 Linux 또는 Xcode가 설치된 macOS의 Tuist Sandboxes에서 Vercel AI SDK 에이전트와 도구를 실행합니다."
}
---
# Vercel AI SDK {#ai-sdk}

해당 [AI SDK는](https://ai-sdk.dev) 도구와 에이전트가 사용자가 선택한 [샌드박스에서](https://ai-sdk.dev/docs/reference/ai-sdk-core/sandbox) 명령을 실행하고 파일을 수정할 수 있게 해줍니다. `@tuist/ai-sdk-sandbox` 패키지는 해당 샌드박스를 Linux 또는 Xcode가 설치된 Mac의 Tuist <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>로 만들어, AI SDK로 구축한 에이전트가 Apple 플랫폼 코드를 빌드하고 테스트할 수 있도록 합니다.

## 설치 {#install}

```bash
npm install @tuist/ai-sdk-sandbox ai
```

이 패키지에는 Node.js 22.15 이상이 필요합니다.

## 인증 {#authenticate}

`account:sandboxes:write` 범위를 가진 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 생성하고, 계정 핸들과 함께 설정하세요:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name ai-sdk
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

코드에서 `token` 및 `accountHandle` 옵션으로 전달할 수도 있습니다. 샌드박스의 명령이 계정의 <.localized_link href="/guides/features/cache">캐시</.localized_link>를 사용해야 하는 경우 토큰에 `ci`와 같은 캐시 범위를 추가하세요..

## 도구에 샌드박스 제공 {#tools}

세션을 생성하고 `experimental_sandbox`로 `generateText` 또는 `streamText`에 전달한 다음, 작업이 완료되면 세션을 삭제하세요. 이 예시에서는 모델이 Mac에서 AI SDK의 bash 도구를 사용할 수 있도록 합니다:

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

`session.restricted()`는 도구가 샌드박스의 명령과 파일에만 접근할 수 있도록 합니다. 샌드박스를 일시 중지, 재개 또는 삭제하려면 자체 코드에서 세션을 유지하세요.

## 에이전트 하네스 실행 {#harness}

`HarnessAgent`는 AI SDK를 통해 널리 사용되는 코딩 에이전트를 실행합니다. Tuist 세션을 샌드박스로 전달하세요:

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

## Linux 또는 macOS 선택 {#platforms}

`platform: "darwin"`을 설정하지 않는 한 세션은 Linux에서 실행됩니다. Xcode 또는 macOS 버전을 지정하면 macOS가 선택됩니다:

```ts
const session = await createTuistNetworkSandboxSession({
  xcodeVersion: "26.1.1",
  osVersion: "macos-27",
})
```

사용 가능한 버전은 <.localized_link href="/guides/features/sandboxes#xcode">Xcode 선택</.localized_link> 및 <.localized_link href="/guides/features/sandboxes#macos-version">macOS 버전 선택</.localized_link>을 참조하세요. `vcpus`, `memoryMb` 및 `workspaceGb`는 <.localized_link href="/guides/features/sandboxes#platforms">Linux 및 macOS</.localized_link>에서와 같이 샌드박스의 크기를 결정합니다..

## 실행 간 샌드박스 유지 {#resume}

샌드박스는 기본적으로 2시간 동안 유지됩니다. 최대 하루까지 유지하려면 `lifetimeSeconds`를 설정하세요. `session.stop()`은 샌드박스를 일시 중지하고 파일을 유지합니다. 나중에 다른 요청에서 다시 사용하려면 `session.id`를 저장하고 재개하세요:

```ts
import { resumeTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"

const session = await resumeTuistNetworkSandboxSession({ sandboxId })
```

`session.destroy()`는 샌드박스 및 해당 파일을 삭제합니다.
