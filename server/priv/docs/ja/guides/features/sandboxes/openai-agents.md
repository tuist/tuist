---
{
  "title": "OpenAI Agents SDK",
  "titleTemplate": ":title · サンドボックス · 機能 · ガイド · Tuist",
  "description": "@tuist/openai-agents-sandboxパッケージを使用して、Tuist Sandboxesで、LinuxまたはXcodeを搭載したmacOS上でOpenAI Agents SDKのサンドボックスエージェントを実行します。"
}
---
# OpenAI Agents SDK {#openai-agents}

`SandboxAgent` は [OpenAI Agents SDK](https://developers.openai.com/api/docs/guides/agents/sandboxes) シェルコマンドの実行やファイルの編集は、サンドボックスクライアントが作成するサンドボックス内で行われます。`@tuist/openai-agents-sandbox` パッケージは、Linux または Xcode を搭載した Mac 上の Tuist <.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link> を利用するクライアントを提供し、サンドボックスエージェントによる Apple プラットフォーム向けコードのビルドとテストを可能にします。

## インストール {#install}

```bash
npm install @tuist/openai-agents-sandbox @openai/agents
```

このパッケージには Node.js 22.13 以降と `@openai/agents` 0.23 以降が必要です。

## 認証 {#authenticate}

`account:sandboxes:write` スコープを持つ <.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link> を作成し、アカウントのハンドルとともに設定します。

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name openai-agents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

コード内で `token` および `accountHandle` オプションとして渡すこともできます。サンドボックス内のコマンドでアカウントの <.localized_link href="/guides/features/cache">キャッシュ</.localized_link> を使用する場合、トークンに `ci` などのキャッシュスコープを追加します。.

## エージェントにサンドボックスを割り当てる {#agent}

ランのサンドボックスクライアントとして `TuistSandboxClient` を渡します。ランナーはエージェントのマニフェストからサンドボックスを作成し、ラン終了時に削除します。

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

エージェントは SDK のサンドボックスツールを利用でき、それらはすべてサンドボックス内で実行されます。これには、書き込み可能な長時間実行や対話型のシェルコマンド、ファイルの編集、画像の表示が含まれます。`local_file` や `local_dir` でローカルマシンからコピーされたものを含むマニフェストのファイルとディレクトリは、ラン開始前にサンドボックスへ書き込まれます。

## Linux または macOS を選択する {#platforms}

`platform: "darwin"` を設定しない限り、サンドボックスは Linux で実行されます。Xcode または macOS のバージョンを指定した場合も macOS が選択されます。

```ts
const client = new TuistSandboxClient({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

利用可能なバージョンについては、<.localized_link href="/guides/features/sandboxes#xcode">Xcode の選択</.localized_link> と <.localized_link href="/guides/features/sandboxes#macos-version">macOS バージョンの選択</.localized_link> を参照してください。Mac 上では、`repository` はそのリポジトリの <.localized_link href="/guides/features/sandboxes#ready-macs">プリビルド</.localized_link> からブートします。プリビルドがキャッシュを利用できるように、トークンに `ci` スコープも付与してください。Mac 上のエージェントのワークスペースは `/Users/runner/work` です。.

## サンドボックス内のサーバーにアクセスする {#ports}

macOS では、コードに必要なポートを `exposedPorts` にリストアップします。. `session.resolveExposedPort(port)` は、エージェントがそのポートで起動したサーバーにアクセスできるローカルアドレスを返します。

```ts
const client = new TuistSandboxClient({ platform: "darwin", exposedPorts: [8080] })
const session = await client.create({ manifest: new Manifest() })

// After the agent starts a server on port 8080:
const { host, port } = await session.resolveExposedPort(8080)
const response = await fetch(`http://${host}:${port}/`)
```

## ラン間でサンドボックスを保持する {#resume}

サンドボックスのデフォルトの有効期間は2時間です。`lifetimeSeconds` を設定すると、最大1日間保持できます。`pauseOnExit: true` を指定すると、セッションを閉じてもサンドボックスは一時停止され、ファイルが保持されます。セッションの状態を保存しておけば、同じプロセスまたは別のプロセスで後から再開できます。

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

保存された状態には認証情報は含まれていません。再開するクライアントは独自のトークンを使用します。サンドボックスがすでに存在しない場合、`resume` は保存されたマニフェストから新しいサンドボックスを作成します。`commandTimeoutMs` は、エージェントが実行するコマンドが停止されるまでの最大時間を設定します。
