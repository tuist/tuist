---
{
  "title": "smolagents",
  "titleTemplate": ":title · サンドボックス · 機能 · ガイド · Tuist",
  "description": "tuist-smolagentsパッケージを使用して、smolagentsのCodeAgentが記述したコードを、LinuxまたはXcodeを搭載したmacOS上のTuistサンドボックスで実行します。"
}
---
# smolagents {#smolagents}

[smolagents](https://huggingface.co/docs/smolagents) はHugging Faceのエージェントライブラリです。`CodeAgent`は各アクションをPythonコードとして記述し、 [コードエグゼキュータ](https://huggingface.co/docs/smolagents/tutorials/secure_code_execution) がそのコードの実行場所を決定します。`tuist-smolagents`パッケージは、これをTuistの<.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link>（LinuxまたはXcodeを搭載したMac）で実行するため、`CodeAgent`はAppleプラットフォームのコードをビルドおよびテストできます。モデル自体は引き続きあなたのマシンで実行され、エージェントのコードとその出力のみがサンドボックスとの間でやり取りされます。

## インストール {#install}

```bash
pip install tuist-smolagents
```

このパッケージにはPython 3.10以降と`smolagents` 1.25.0以降が必要です。

## 認証 {#authenticate}

`account:sandboxes:write`スコープを持つ<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>を作成し、アカウントのハンドルと共に設定します。

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name smolagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

コード内で`token`と`account_handle`として渡すこともできます。.

## サンドボックスでCodeAgentを実行する {#agent}

エージェントに`executor`として`TuistExecutor`を渡します。エージェントをコンテキストマネージャとして使用すると、エージェントの終了時にサンドボックスが削除されます。このエージェントはMac上のSwiftツールチェーンをチェックします。

```python
from smolagents import CodeAgent, InferenceClientModel
from tuist_smolagents import TuistExecutor

executor = TuistExecutor(platform="darwin", additional_imports=["subprocess"])
with CodeAgent(
    model=InferenceClientModel(),
    tools=[],
    executor=executor,
    additional_authorized_imports=["subprocess"],
) as agent:
    agent.run("Which Swift version is installed? Run `xcrun swift --version`.")
```

サンドボックスはエージェント用に1つのPythonプロセスを維持するため、smolagentsの他のエグゼキュータと同様に、変数とインポートが次のステップに引き継がれます。各ステップのログには、`xcodebuild`や`swift test`など、開始したプロセスの出力が含まれるため、エージェントはコンパイラエラーを確認できます。コンテキストマネージャを使用しない場合は、`agent.cleanup()`または`executor.cleanup()`を呼び出してサンドボックスを削除します。

`additional_imports`は、サンドボックス内で`pip install`するパッケージの一覧です。smolagentsは、エージェントの`additional_authorized_imports`を自分で作成したエグゼキュータに渡さないため、両方にリストする必要があります。`subprocess`などの標準ライブラリモジュールはスキップされます。

## LinuxまたはmacOSを選択する {#platforms}

`platform`を`darwin`に設定しない限り、サンドボックスはLinuxで実行されます。. `create_kwargs`は、サンドボックスのライフタイム、サイズ、Xcodeなど、他の任意のフィールドを受け取ります。

```python
executor = TuistExecutor(
    platform="darwin",
    create_kwargs={"xcode_version": "26.1.1", "lifetime_seconds": 3600},
)
```

利用可能なバージョンとサイズについては、<.localized_link href="/guides/features/sandboxes#xcode">Xcodeの選択</.localized_link>と<.localized_link href="/guides/features/sandboxes#platforms">LinuxとmacOS</.localized_link>を参照してください。サンドボックスのデフォルトの存続時間は2時間です。`lifetime_seconds`で最大1日まで設定できます。

すべてのホストがビジー状態の場合、エグゼキュータは最大5分間サンドボックスを要求し続けます。`capacity_wait_seconds`で待機時間を変更できます。

## 制限事項 {#limits}

smolagentsの他のリモートエグゼキュータと同様に、`TuistExecutor`はマネージドエージェントをサポートしていません。エージェントが返す値はJSONとして送信されます。`allow_pickle=True`を設定すると、pickleでのみ送信可能な値も受け入れられますが、unpicklingで任意のコードが実行される可能性があるため、サンドボックス内のコードを信頼できる場合にのみ使用してください。
