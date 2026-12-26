---
{
  "title": "Vercel AI SDK",
  "titleTemplate": ":title · サンドボックス · 機能 · ガイド · Tuist",
  "description": "@tuist/ai-sdk-sandboxパッケージを使用して、Tuist SandboxesでVercel AI SDKのエージェントやツールを、LinuxまたはXcode環境のmacOS上で実行します。"
}
---
# Vercel AI SDK {#ai-sdk}

ここでは [AI SDK](https://ai-sdk.dev) を使用すると、ツールやエージェントがコマンドを実行し、 [サンドボックス](https://ai-sdk.dev/docs/reference/ai-sdk-core/sandbox) 内で実行できるようにします。`@tuist/ai-sdk-sandbox` パッケージは、そのサンドボックスを Tuist の <.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link>（Linux または Xcode を搭載した Mac）として機能させ、AI SDK で構築したエージェントが Apple プラットフォームのコードをビルドおよびテストできるようにします。

## インストール {#install}

```bash
npm install @tuist/ai-sdk-sandbox ai
```

このパッケージには Node.js 22.15 以降が必要です。

## 認証 {#authenticate}

`account:sandboxes:write` スコープを持つ <.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link> を作成し、アカウントのハンドルと共に設定します。

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name ai-sdk
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

コード内で `token` および `accountHandle` オプションとして渡すこともできます。サンドボックス内のコマンドでアカウントの <.localized_link href="/guides/features/cache">キャッシュ</.localized_link> を使用させる場合は、トークンに `ci` などのキャッシュスコープを追加してください。.

## ツールにサンドボックスを割り当てる {#tools}

セッションを作成し、`experimental_sandbox` として `generateText` または `streamText` に渡し、完了したら破棄します。次の例では、モデルが Mac 上で AI SDK の bash ツールを使用できるようにしています。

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

`session.restricted()` は、ツールにサンドボックスのコマンドとファイルのみにアクセスする権限を与えます。セッション自体は独自のコード内に保持し、サンドボックスの一時停止、再開、または削除を行ってください。

## エージェントハーネスを実行する {#harness}

`HarnessAgent` は、AI SDK を介して確立されたコーディングエージェントを実行します。Tuist セッションをサンドボックスとして渡します。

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

## Linux または macOS を選択する {#platforms}

セッションは `platform: "darwin"` を設定しない限り Linux 上で実行されます。Xcode または macOS のバージョンを指定すると、macOS も選択されます。

```ts
const session = await createTuistNetworkSandboxSession({
  xcodeVersion: "26.1.1",
  osVersion: "macos-27",
})
```

利用可能なバージョンについては、<.localized_link href="/guides/features/sandboxes#xcode">Xcode の選択</.localized_link> および <.localized_link href="/guides/features/sandboxes#macos-version">macOS バージョンの選択</.localized_link> を参照してください。`vcpus`, `memoryMb` および `workspaceGb` は、<.localized_link href="/guides/features/sandboxes#platforms">Linux と macOS</.localized_link> と同様にサンドボックスのサイズを決定します。.

## 実行間でサンドボックスを保持する {#resume}

サンドボックスのデフォルトの有効期間は 2 時間です。`lifetimeSeconds` を設定すると、最大 1 日間保持できます。`session.stop()` はサンドボックスを一時停止し、ファイルを保持します。後で別のリクエストなどで再開する場合は、`session.id` を保存して再開してください。

```ts
import { resumeTuistNetworkSandboxSession } from "@tuist/ai-sdk-sandbox"

const session = await resumeTuistNetworkSandboxSession({ sandboxId })
```

`session.destroy()` はサンドボックスとそのファイルを削除します。
