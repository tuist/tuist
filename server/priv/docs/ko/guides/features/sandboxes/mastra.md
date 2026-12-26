---
{
  "title": "Mastra",
  "titleTemplate": ":title · Sandboxes · 기능 · 가이드 · Tuist",
  "description": "@tuist/mastra-sandbox 패키지를 사용해 Linux 또는 Xcode가 설치된 macOS의 Tuist Sandbox에서 Mastra 에이전트의 명령과 파일을 실행하세요."
}
---
# Mastra {#mastra}

한 [Mastra](https://mastra.ai) 에이전트는 자신의 워크스페이스의 [샌드박스](https://mastra.ai/docs/workspace/sandbox)에서 명령을 실행하고 파일을 수정합니다. `@tuist/mastra-sandbox` 패키지는 해당 샌드박스를 Linux 또는 Xcode가 설치된 Mac의 Tuist <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>로 만들어, Mastra 에이전트가 Apple 플랫폼 코드를 빌드하고 테스트할 수 있게 합니다.

## 설치 {#install}

```bash
npm install @tuist/mastra-sandbox @mastra/core
```

이 패키지에는 Node.js 22.13 이상 및 `@mastra/core` 1.80 이상이 필요합니다.

## 인증 {#authenticate}

`account:sandboxes:write` 스코프가 포함된 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 생성하고, 계정 핸들과 함께 설정하세요:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name mastra
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

샌드박스의 명령이 계정의 <.localized_link href="/guides/features/cache">캐시</.localized_link>를 사용해야 하는 경우 토큰에 `ci`와 같은 캐시 스코프를 추가하세요..

## 에이전트에 샌드박스 할당 {#agent}

`TuistSandbox`를 생성하여 워크스페이스의 샌드박스 및 파일 시스템으로 사용하고, 워크스페이스를 에이전트에 할당하세요:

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

에이전트는 샌드박스에서 실행되는 Mastra의 워크스페이스 도구를 얻게 됩니다. 여기에는 명령, 에이전트가 작성하고 중지할 수 있는 백그라운드 프로세스, 그리고 파일 작업이 포함됩니다.

## Linux 또는 macOS 선택 {#platforms}

`platform: "darwin"`을 설정하지 않는 한 샌드박스는 Linux에서 실행됩니다. Xcode 또는 macOS 버전을 지정하면 macOS가 선택됩니다:

```ts
const sandbox = new TuistSandbox({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

사용 가능한 버전은 <.localized_link href="/guides/features/sandboxes#xcode">Xcode 선택</.localized_link> 및 <.localized_link href="/guides/features/sandboxes#macos-version">macOS 버전 선택</.localized_link>을 참조하세요. Mac에서 `repository`는 해당 저장소의 <.localized_link href="/guides/features/sandboxes#ready-macs">사전 빌드</.localized_link>로 부팅됩니다. 사전 빌드가 캐시를 사용할 수 있도록 토큰에 `ci` 스코프도 부여하세요.

## 샌드박스 내 서버 연결 {#ports}

macOS에서 `sandbox.forwardPort(port)`는 에이전트가 시작한 서버에 연결하기 위해 코드에서 호출할 수 있는 로컬 URL을 반환하며, `sandbox.networking.getPortUrl(port)`는 계정 멤버가 브라우저에서 열 수 있는 URL을 반환합니다.

## 실행 간 샌드박스 유지 {#resume}

샌드박스는 기본적으로 2시간 동안 유지됩니다. `lifetimeSeconds`를 설정하면 최대 하루까지 유지할 수 있습니다. `stop()`은 샌드박스를 일시 중지하고 파일을 보관합니다. 나중에 다시 사용하려면 `sandbox.sandboxId`를 저장했다가 다시 전달하세요:

```ts
const sandbox = new TuistSandbox({ sandboxId })
```

`destroy()`는 샌드박스 및 해당 파일을 삭제합니다. 모든 호스트가 사용 중일 때 `capacityWaitMs`는 포기하기 전에 할당을 계속 요청할 최대 대기 시간을 설정합니다.
