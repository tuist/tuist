---
{
  "title": "Devin",
  "titleTemplate": ":title · サンドボックス · 機能 · ガイド · Tuist",
  "description": "TuistのmacOSおよびLinuxサンドボックスでDevinセッションを実行し、DevinがXcodeでAppleアプリのビルドとテストを行えるようにします。"
}
---
# Devin {#devin}

実行 [Devin](https://devin.ai) セッションをTuistの<.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link>で実行します。Devinはエージェントループを実行し続け、プランニング、コンテキスト、推論はDevinのクラウド上に保持されます。各セッションのシェルコマンド、ファイル編集、リポジトリへのアクセス、ビルド、テスト実行は、macOSまたはLinuxの専用Tuistサンドボックス内で実行されます。macOSでは、DevinがXcodeとiOS Simulatorを使用してAppleアプリのビルドとテストを行います。

この統合には [Devin Outposts](https://docs.devin.ai/cloud/outposts/overview)を使用します。DevinをTuistアカウントに一度接続すれば、あとはTuistが処理します。Outpostでセッションが開始されると、Tuistはサンドボックスを作成し、その中でDevin専用のワーカーを実行します。これにより、エディタを含むDevinのツールがサンドボックス内のファイルを操作できます。セッションがスリープ状態になると、サンドボックスはファイルとともに一時停止し、終了するとサンドボックスは削除されるため、すべてのセッションはクリーンな環境から開始され、終了後に実行が残りません。ホストする必要のあるインフラはありません。

## 要件 {#requirements}

- Outpostsを利用できるDevinアカウント: Pro、Max、Teamsアカウントで利用可能です。Dedicated Tenantデプロイメントでは、Devinアカウントのチームが有効化します。
- サンドボックスを利用できるTuistアカウント、およびDevinを接続するそのアカウントの管理者。

## 1. サービスユーザーの作成 {#service-user}

Devinで **Settings → Devin API → Service users** を開き、次の権限を持つロールのサービスユーザーを作成します。 **Outposts write** 権限を付与します。`cog_` で始まるトークンをコピーしてください。個人用APIキーは機能しません。

## 2. DevinとTuistの接続 {#connect}

Tuistでアカウントの **Settings → Integrations**, を開き、 **Connect** Devinカードのボタンをクリックし、トークンを貼り付けます。

Tuistは保存前にDevinとトークンを検証するため、誤ったトークンの場合はここで失敗します。トークンは暗号化して保存され、二度と表示されません。その後、Devinアカウントに2つのOutpostを作成するか、既存のものがあれば再利用します:

| Outpost | セッション実行環境 |
| --- | --- |
| `tuist-macos` | Xcode搭載macOS、8 vCPU、8 GiB RAM、30 GBワークスペース |
| `tuist-linux` | Linux、4 GiB RAM、10 GBワークスペース |

Tuistが提供を開始すると、カードに両方のOutpostがリストされます。1つのTuistアカウントは1つのDevinアカウントに対応し、1つのDevinアカウントは1つのTuistアカウントに対応します。そのDevinアカウントでセッションを開始できるユーザーは誰でも、接続されたTuistアカウント上でセッションを実行し、その課金もそのTuistアカウントに行われます。停止するには、 **Disconnect** カードのボタンをクリックします。Tuistは実行中およびスリープ状態のセッションのサンドボックスを削除します。別のDevinアカウントに切り替えるには、先に接続を解除してください。

APIを通じて接続することもできます。Tuistアカウントの管理者として `tuist auth login` で認証し、トークンを送信します:

```bash
export TUIST_TOKEN=$(tuist auth token)
curl -X PUT "https://tuist.dev/api/accounts/my-org/sandboxes/devin-integration" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "api_token": "<service user token>" }'
```

## 3. セッションの実行 {#run}

Devinで新しいセッションを開き、 **Settings**, を展開し、 **Virtual environments** を選択し、 **tuist-macos** または **tuist-linux**. タスクを送信する前に環境を選択してください。一度送信したセッションを別の環境に移動することはできません。Devin にタスクを与えます。例:

```text
Build the app for the iOS Simulator and run its unit tests.
```

Slack から、`!outpost` でアウトポストに名前を付けます:

```text
@Devin !outpost tuist-macos run the snapshot tests and fix the ones that fail
```

デフォルトで Tuist 上で新しいセッションを実行するには、Devin 管理者が以下でアウトポストを選択します: **設定 → Devin → デフォルトプラットフォーム**.

## エージェントによる接続 {#agents}

<.localized_link href="/guides/features/agentic-coding/mcp#devin">Tuist MCP サーバー</.localized_link> に接続されたエージェントは、`connect_devin` で Devin を接続し、`get_devin_integration` で接続を確認し、`disconnect_devin` で接続を解除できます。サービスユーザートークンの作成は Devin 管理者のみ可能なため、接続時にトークンの入力を求められます。

## Tuist ログイン {#tuist-login}

セッションは接続された Tuist アカウントに自動的にサインインするため、アカウントの<.localized_link href="/guides/features/cache">キャッシュ</.localized_link>を使用し、CI と同様にビルドとテスト実行を報告します。Tuist CLI または Gradle プラグインがサインインしていない場合、セッションの Devin ID を Tuist セッションと交換します。セッションはアカウントのプロジェクトに対する CI アクセス権を取得しますが、サンドボックスの作成やリモートビルドの開始はできません。<.localized_link href="/guides/server/authentication#devin-sessions">Devin セッション</.localized_link>を参照してください。.

## ネットワークポリシー {#network-policy}

Devinの [セキュリティプロファイルが](https://docs.devin.ai/product-guides/security-profiles) セッションのネットワークを制限する場合、TuistはそのセッションのLinuxサンドボックスに対して許可リストを適用します。この許可リストは、TuistアカウントでDevin用に選択した<.localized_link href="/guides/features/sandboxes#egress-agents">エグレスポリシー</.localized_link>を置き換えます。ポリシーが設定されていないセッションには、そのポリシーまたはアカウントのデフォルトが適用されます。また、サンドボックスはDevinのワーカーが必要とする`*.devin.ai`とTuistにも常にアクセスできます。

- **これはセッションの開始時と再開時に適用されます。** セッション実行中に承認した宛先は、次回の再開時にアクセス可能になります。制限なしで再開されるセッションは、既存の許可リストをそのまま保持します。
- **名前は完全一致、または`*.`で始まるものでマッチします。.** `*.example.com`は`example.com`も許可します。`api-*.example.com`のように先頭以外に`*`が含まれるエントリはブロックされたままとなり、セッションではブロック対象のエントリが表示されます。
- **macOSセッションはまだ制限されていません。** インターネットアクセスが開放された状態で開始され、セッション上にその旨が表示されます。

## オプション {#options}

API 経由で接続する際に、トークンとともにこれらを送信します:

| フィールド | 説明 |
| --- | --- |
| `xcode_version` | `tuist-macos` セッションの<.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>。 |
| `max_sessions` | 同時に実行されるセッション数。1 から 100 まで。デフォルトは 10。 |

`GET /api/accounts/my-org/sandboxes/devin-integration` で接続状況を確認できます。Tuist が Devin に到達できない場合や、サービスユーザが削除された後などで Devin がトークンを拒否した場合は、`last_error` が表示されます。`DELETE /api/accounts/my-org/sandboxes/devin-integration` は Devin を接続解除し、そのセッションのサンドボックスを削除します。

## 仕組み {#how-it-works}

Devin はオーケストレーション（エージェントループ、プランニング、コンテキスト管理、推論）を実行します。Tuist は実行（シェルコマンド、ファイル編集、リポジトリアクセス、ビルド、テスト実行）をサンドボックス内で処理します。Tuist は Devin の [オーケストレーション契約](https://docs.devin.ai/cloud/outposts/orchestration):

1. Tuist はアウトポストを監視し、数秒以内にすべての新しいセッションを確保します。
2. 各確保に対して、Tuist はアウトポストのプラットフォーム上にサンドボックスを作成するか、再開されたセッションにファイルとともに独自のサンドボックスを返します。
3. Tuist はサンドボックス内で Devin のワーカーである `devin-remote` をダウンロードし、チェックサムを確認して、Devin がセッションのリポジトリをクローンする `~/devin` から起動します。ワーカーは Devin へのアウトバウンド接続を開くため、サンドボックスにパブリックアドレスは不要です。サンドボックスが取得するのは、自身のセッションにのみ提供されるトークンであり、サービスユーザのトークンが使用されることはありません。
4. セッションが動作している間、Tuist はサンドボックスを維持します。Devin がセッションをスリープ状態にすると、Tuist はサンドボックスを一時停止し、セッションが終了するとサンドボックスを削除します。
5. 利用可能な Mac がないなどの理由で Tuist がサンドボックスを作成できない場合、セッションを Devin のキューに戻し、セッション内にバナーとして理由を表示し、約 1 分後に再試行します。

サンドボックスにはセッションのトークンが保持されているため、Tuist アカウントの管理者のみがこれらのサンドボックス内部にアクセスできます。

## 制限 {#limits}

- 一度に最大 `max_sessions` 個のセッションが実行されます。それ以降のセッションは、いずれかが終了するまで Devin のキューで待機します。
- Devin のブラウザおよびコンピュータ操作ツールはサンドボックス内では設定されていません。Devin はシェルとエディタを通じて動作し、`xcrun simctl` で iOS シミュレータを操作できます。.
- 各セッションのサンドボックスは、他のサンドボックスと同様に Tuist アカウントの課金対象となります。<.localized_link href="/guides/features/sandboxes#pricing">料金</.localized_link>を参照してください。.
