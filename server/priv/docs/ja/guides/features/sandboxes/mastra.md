---
{
  "title": "Mastra",
  "titleTemplate": ":title · サンドボックス · 機能 · ガイド · Tuist",
  "description": "@tuist/mastra-sandbox パッケージを使用すると、Tuist Sandboxes 上で、Linux または Xcode を搭載した macOS 環境にて、Mastra エージェントのコマンドとファイルを実行できます。"
}
---
# Mastra {#mastra}

ある [Mastra](https://mastra.ai) エージェントは、ワークスペースの [サンドボックス](https://mastra.ai/docs/workspace/sandbox)でコマンドを実行し、ファイルを編集します。`@tuist/mastra-sandbox`パッケージは、そのサンドボックスをTuistの<.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link>（LinuxまたはXcodeを搭載したMac）として機能させ、MastraエージェントがAppleプラットフォームのコードをビルドおよびテストできるようにします。

## インストール {#install}

```bash
npm install @tuist/mastra-sandbox @mastra/core
```

このパッケージには、Node.js 22.13以降および`@mastra/core` 1.80以降が必要です。

## 認証 {#authenticate}

`account:sandboxes:write`スコープを持つ<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>を作成し、アカウントのハンドルで設定します。

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name mastra
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

サンドボックス内のコマンドでアカウントの<.localized_link href="/guides/features/cache">キャッシュ</.localized_link>を使用する場合は、トークンに`ci`などのキャッシュスコープを追加します。.

## エージェントにサンドボックスを割り当てる {#agent}

`TuistSandbox`を作成し、それをワークスペースのサンドボックスおよびファイルシステムとして使用して、ワークスペースをエージェントに渡します。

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

エージェントは、サンドボックス内で実行されるMastraのワークスペースツール（コマンド、書き込みや停止が可能なバックグラウンドプロセス、ファイル操作）を利用できます。

## LinuxまたはmacOSを選択 {#platforms}

`platform: "darwin"`を設定しない限り、サンドボックスはLinuxで実行されます。XcodeまたはmacOSのバージョンを指定した場合もmacOSが選択されます。

```ts
const sandbox = new TuistSandbox({ xcodeVersion: "26.1.1", osVersion: "macos-27" })
```

利用可能なバージョンについては、<.localized_link href="/guides/features/sandboxes#xcode">Xcodeの選択</.localized_link>および<.localized_link href="/guides/features/sandboxes#macos-version">macOSバージョンの選択</.localized_link>を参照してください。Macでは、`repository`はそのリポジトリの<.localized_link href="/guides/features/sandboxes#ready-macs">プリビルド</.localized_link>から起動します。プリビルドでキャッシュを使用できるように、トークンに`ci`スコープも付与してください。

## サンドボックス内のサーバーにアクセス {#ports}

macOSでは、`sandbox.forwardPort(port)`はエージェントが起動したサーバーにアクセスするためにコードから呼び出せるローカルURLを返し、`sandbox.networking.getPortUrl(port)`はアカウントのメンバーがブラウザで開けるURLを返します。

## 実行間でサンドボックスを保持 {#resume}

サンドボックスのデフォルトの有効期間は2時間です。`lifetimeSeconds`を設定すると、最長1日間保持できます。`stop()`はサンドボックスを一時停止し、ファイルを保持します。後で再開するには、`sandbox.sandboxId`を保存して再度渡します。

```ts
const sandbox = new TuistSandbox({ sandboxId })
```

`destroy()`はサンドボックスとそのファイルを削除します。すべてのホストがビジー状態の場合、`capacityWaitMs`は諦める前にホストを要求し続ける時間を設定します。
