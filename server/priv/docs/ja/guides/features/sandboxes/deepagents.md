---
{
  "title": "LangChain Deep Agents",
  "titleTemplate": ":title · サンドボックス · 機能 · ガイド · Tuist",
  "description": "langchain-tuistおよび@tuist/deepagents-sandboxパッケージを使用して、LinuxまたはXcodeを搭載したmacOS上のTuist SandboxesでLangChain Deep AgentsおよびLangGraphグラフを実行します。"
}
---
# LangChain Deep Agents {#deepagents}

[Deep Agents](https://docs.langchain.com/oss/python/deepagents/overview) はLangChainのエージェントハーネスです。エージェントのコマンドとファイルツールを [サンドボックスバックエンド](https://docs.langchain.com/oss/python/deepagents/sandboxes) で実行できます。Python用の`langchain-tuist`パッケージとJavaScript用の`@tuist/deepagents-sandbox`パッケージにより、そのバックエンドをTuistの<.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link>（Linux、またはXcodeとiOS Simulatorを搭載したMac）として機能させ、Deep AgentがAppleプラットフォームのコードをビルドおよびテストできるようにします。

## インストール {#install}

::: code-group

```bash [Python]
pip install langchain-tuist
```

```bash [JavaScript]
npm install @tuist/deepagents-sandbox deepagents
```

:::

Pythonパッケージには、Python 3.11以降と`deepagents` 0.7.25以降が必要です。

## 認証 {#authenticate}

`account:sandboxes:write`スコープを持つ<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>を作成し、アカウントのハンドルとともに設定します。

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name deepagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

コード内で直接渡すこともできます。Pythonでは`token`と`account_handle`、JavaScriptでは`token`と`accountHandle`を指定します。

## サンドボックスでDeep Agentを実行する {#agent}

サンドボックスを作成し、それをエージェントの`backend`として渡し、完了したら削除します。このエージェントはMac上でSwiftパッケージをビルドして実行します。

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

エージェントの`execute`, `read_file`, `write_file`, `edit_file`, `ls`, 、`grep`および`glob`ツールはすべてサンドボックス内で実行されます。コマンドは最大6時間実行でき、その全出力を返します。`kill()`はサンドボックスとそのファイルを削除します。

サンドボックスにファイルを事前配置したり、エージェントが生成した成果物を収集したりするには、`upload_files()`と`download_files()` (（JavaScriptでは`uploadFiles()`と`downloadFiles()`）。これらは任意のサイズの生バイト列を転送します。

## LinuxまたはmacOSを選択する {#platforms}

サンドボックスは、`platform`を`darwin`に設定しない限りLinux上で実行されます。XcodeまたはmacOSのバージョンを指定すると、macOSが選択されます。

```python
sandbox = TuistSandbox.create(xcode_version="26.1.1", os_version="macos-27")
```

利用可能なバージョンについては、<.localized_link href="/guides/features/sandboxes#xcode">Xcodeの選択</.localized_link>と<.localized_link href="/guides/features/sandboxes#macos-version">macOSバージョンの選択</.localized_link>を参照してください。`vcpus`, 、`memory_mb`および`workspace_gb`は、<.localized_link href="/guides/features/sandboxes#platforms">LinuxとmacOS</.localized_link>と同様にサンドボックスのサイズを決定します。.

macOSでは、`/`は読み取り専用のシステムボリュームです。Deep Agentsは大きなツール結果と会話履歴を`/large_tool_results/`と`/conversation_history/`に保持するため、バックエンドはこれらのパスを`/tmp/deepagents`以下に保存し、エージェントのファイルツールはそこでそれらを見つけます。

## LangGraphスレッドごとにサンドボックスを保持する {#langgraph}

サンドボックスのデフォルトの有効期間は2時間です。`lifetime_seconds` (（`lifetimeSeconds`）を最大1日まで設定でき、`extend()`で再び有効化します。有効期間が終了すると一時停止されてアーカイブされますが、ファイルは保持されます。`TuistSandbox.connect(sandbox_id)`はサンドボックスを再接続し、一時停止中であれば再開し、アーカイブ済みであれば復元します。

これにより、LangGraphグラフはターンをまたいでスレッドごとに1つのサンドボックスを保持できます。スレッドのサンドボックスIDをスレッドとともに保存し、グラフファクトリでそれに接続します。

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

`pause()`はサンドボックスを即座に一時停止し、そのファイルを保持します。次のコマンドで再開されます。

## Deep Agents Codeを使用する {#deep-agents-code}

Pythonパッケージは、`tuist`サンドボックスプロバイダーを [Deep Agents Code](https://docs.langchain.com/oss/python/deepagents/cli)、LangChainのコーディングエージェントCLI用に登録します：

```bash
pip install 'langchain-tuist[code]'
dcode --sandbox tuist
```

Macの場合、Deep Agents Code はそこで宣言されたプロバイダーにのみ `params` を渡すため、`~/.deepagents/config.toml` で `class_path` を指定してプロバイダーを宣言します:

```toml
[sandboxes.providers.tuist]
class_path = "langchain_tuist.provider:TuistProvider"

[sandboxes.providers.tuist.params]
platform = "darwin"
```

`--sandbox-id` は既存のサンドボックスにアタッチします。Deep Agents Code 0.1.88 では、非対話型実行 (`dcode -n`) 終了時に作成したサンドボックスは削除されず、アイドル状態になると一時停止し、ライフタイム終了時にアーカイブされます。この期間を短縮するには、`params` で `lifetime_seconds` を設定してください。
