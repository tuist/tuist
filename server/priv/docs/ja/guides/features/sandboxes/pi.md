---
{
  "title": "Pi",
  "titleTemplate": ":title · サンドボックス · 機能 · ガイド · Tuist",
  "description": "Linux または Xcode を搭載した macOS 上の Tuist サンドボックスで、Pi および Pi Durable コーディングツールを実行します。"
}
---
# Pi {#pi}

Tuist の<.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link>を、 [Pi](https://github.com/earendil-works/pi) または [Pi Durable](https://github.com/earendil-works/pi/tree/main/packages/durable)のワークスペースとして使用します。Pi は会話とモデルの認証情報をマシンまたはワーカー上に保持します。コーディングツールはサンドボックス内でファイルの読み書きやコマンドの実行を行います。macOS サンドボックスには Xcode が含まれているため、Pi は Linux ホストから Apple プラットフォーム向けコードのビルドとテストが可能です。

## アダプターのセットアップ {#setup}

アダプタにはNode.js 22.19以降が必要です。認証はTuist CLIと同じ方法で行われます。

- **Piからサインインする** セッション内で`/tuist-login`を実行するか、`--tuist-login`フラグを付けてPiを起動します。Piはブラウザで承認用の短いコードを表示します。セッションはTuist CLIと共有されるため、Pi、`tuist auth login`、または`mix tuist.login`のいずれかでサインインすればすべてが認証され、競合することなくトークンが更新されます。サンドボックスを初めて使用する際、Piは利用するアカウントを尋ね、その選択を会話中に記憶します。
- **アカウントトークンを使用する** CIまたはPi Durable workerで利用する場合は、`account:sandboxes:write`スコープを持つ<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>を作成し、`TUIST_TOKEN`にそのトークンを、`TUIST_ACCOUNT_HANDLE`に対応するアカウントを設定します。`TUIST_TOKEN`は保存済みのセッションより優先されます。

アダプタは、ホストの環境変数や認証情報をPiのリモートシェルに渡しません。

## Mac サンドボックスで Pi を実行する {#cli}

Pi 1.9 がインストールされ、npm で `@tuist/pi-sandbox` 0.1.0 以降が利用可能な場合、Pi パッケージを一度インストールしてから、サンドボックスセッションを開始します。

```bash
pi install npm:@tuist/pi-sandbox
pi --tuist-login --tuist-sandbox macos
```

サインイン後は`--tuist-login`を省略できます。Piに`xcodebuild -version`の実行を指示します。Piの`bash`, `read`, `write`および`edit`ツール、ならびに`!`および`!!`シェルコマンドはサンドボックス内で実行されます。Linux環境では`--tuist-sandbox linux`を使用するか、通常の`pi`を起動して`/tuist-sandbox`コマンドで実行時にサンドボックスを選択します。モデルがシミュレータのスクリーンショットなど、サンドボックス内のPNG、JPEG、GIF、またはWebPファイルを読み取ると、Piはそれを画像としてモデルに渡し、画像表示に対応したターミナルではインラインで表示します。

他の拡張機能や MCP ツールも引き続きホスト上で実行できます。この拡張機能のみを読み込み、MCP を無効にするには、次のコマンドを実行します。

```bash
pi --no-extensions --no-mcp -e npm:@tuist/pi-sandbox \
  --tuist-sandbox macos
```

## サンドボックスの切り替えまたは再開 {#switch}

`/tuist-sandbox` を実行して新しい Mac または Linux サンドボックスを作成するか、記憶しているサンドボックスに再接続、あるいはアカウントまたは ID で最近のサンドボックスにアタッチします。Pi は会話とともにサンドボックス ID と作業ディレクトリを保存します。会話を再開すると、Pi は最初のツール呼び出し時に再接続します。サンドボックスが利用できなくなった場合は、`/tuist-sandbox` を使用して別のものを選択します。

拡張機能は、切り替えまたは終了時に作成したサンドボックスを一時停止し、そのファイルを保持します。アタッチしたサンドボックスからの切断のみを行います。Pi を開始する前に `TUIST_SANDBOX_ID` と `TUIST_SANDBOX_CWD` を設定することもできます。ローカルのチェックアウトはマウントされないため、リポジトリがすでにチェックアウトされているサンドボックスを使用するか、Pi にそこにクローンさせます。

## サンドボックスで Pi Durable ツールを実行する {#durable}

0.1.0 が利用可能になったら、Pi Durable アプリで `npm install @tuist/pi-sandbox` を実行します。ソースから試すには、アダプターディレクトリで `npm pack` を実行し、代わりに tarball をインストールします。サンドボックスの `env` をモデルカタログおよび Durable ストレージとともに `Harness.open` に渡します。

```ts
import { BACKGROUND_CONTEXT } from "@earendil-works/chord/context"
import { createRegistry, Harness } from "@earendil-works/pi-durable"
import { CodingTools } from "@earendil-works/pi-durable/tools"
import { createTuistPiSandbox } from "@tuist/pi-sandbox"

const sandbox = await createTuistPiSandbox({ platform: "darwin" })
const registry = createRegistry()
registry.install(CodingTools)

const harness = await Harness.open(storage, {
  models,
  registry,
  env: () => sandbox.env,
}, BACKGROUND_CONTEXT)
```

この例では、サンドボックスをハーネス内のすべての会話で共有しています。各会話に独自のサンドボックスを持たせるには、その会話とともにサンドボックス ID と作業ディレクトリを保存し、`env` でそれらを参照させます。ワーカーの再起動後に同じファイルに再接続するには、`resumeTuistPiSandbox({ sandboxId, cwd })` を使用します。古い接続で実行されていたコマンドは再開されません。

ワーカーがシャットダウンするときは、まずハーネスを閉じます。切断するには `sandbox.close()` を、VM を一時停止してディスクを保持するには `sandbox.stop()` を、会話がそれを必要としなくなったときに削除するには `sandbox.destroy()` を呼び出します。
