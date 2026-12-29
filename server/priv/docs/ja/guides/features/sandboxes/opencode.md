---
{
  "title": "OpenCode",
  "titleTemplate": ":title · サンドボックス · 機能 · ガイド · Tuist",
  "description": "LinuxまたはXcodeを搭載したmacOSのTuistサンドボックスで、OpenCodeのコーディングツールを実行します。"
}
---
# OpenCode {#opencode}

Tuistの<.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link>を、 [OpenCode](https://opencode.ai). OpenCodeは、インターフェース、会話、モデルの認証情報を手元のマシンに保持します。コーディングツールは、LinuxまたはmacOSのサンドボックス内でファイルの読み取り、編集、検索、およびコマンドの実行を行います。ほとんどのプロジェクトにはLinuxサンドボックスを使用し、Xcodeとシミュレーターを含むmacOSサンドボックスを使用して、任意のマシンからAppleプラットフォーム向けアプリのビルド、テスト、実行を行います。

## プラグインのインストール {#install}

このプラグインは OpenCode 1.18.29 以降および OpenCode 2 で動作します。グローバルの `~/.config/opencode/opencode.json` の plugins に `@tuist/opencode-sandbox` を追加するか、特定のプロジェクトでのみサンドボックスを使用する場合は、そのプロジェクトの `opencode.json` に追加してください。

OpenCode 2の場合:

```json
{
  "plugins": [{ "package": "@tuist/opencode-sandbox" }]
}
```

OpenCode 1の場合:

```json
{
  "plugin": ["@tuist/opencode-sandbox"]
}
```

OpenCodeを起動し、`uname -a`の実行を指示します。最初のツール呼び出しでLinuxサンドボックスが作成され、数秒かかります。

デフォルトでmacOSサンドボックスを使用するには、`platform`オプションを設定します。起動には最大1分ほどかかります。

```json
{
  "plugins": [
    { "package": "@tuist/opencode-sandbox", "options": { "platform": "macos" } }
  ]
}
```

OpenCode 1では、エントリは`["@tuist/opencode-sandbox", { "platform": "macos" }]`です。いずれの場合も、`/tuist-sandbox macos`または`/tuist-sandbox linux`でセッションを切り替えることができます。

## サインイン {#sign-in}

このプラグインの認証方法はTuist CLIと同じです。

- **OpenCodeからサインインする。** `tuist auth login`を実行済みの場合、OpenCodeはそのセッションを使用し、CLIと競合することなく更新します。未実行の場合、最初のツール呼び出しでブラウザが開き、サインインを求められます。OpenCode 2では、セッション内にリンクと確認コードを含むサインインプロンプトが表示されます。これを閉じるとサインインがキャンセルされます。OpenCode 1では、コードが通知とツールのタイトルに表示されます。OpenCode 2では、`/tuist-login`で事前にサインインできます。セッションはTuist CLIと共有されるため、一度のサインインで両方を利用できます。
- **アカウントトークンを使用する。** CIの場合、`account:sandboxes:write`スコープを持つ<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>を作成し、`TUIST_TOKEN`にそのトークンを、`TUIST_ACCOUNT_HANDLE`にそのアカウントを設定します。`TUIST_TOKEN`は保存されたセッションより優先されます。

複数の組織に所属している場合、OpenCode 2はセッションのサンドボックスを所有するアカウントを尋ねます。OpenCode 1の場合、またはこの質問をスキップするには、`account`オプションまたは`TUIST_ACCOUNT_HANDLE`を設定します。.

## サンドボックス内で実行されるもの {#tools}

このプラグインは、OpenCodeの組み込みツールをサンドボックスを使用するバージョンに置き換えます。`read`、, `write`, `edit`, `glob`, あらゆる環境で `grep` とシェルを利用でき、OpenCode 2 では `patch` に対応し、`apply_patch` も利用できます。,  `multiedit`、`list`がOpenCode 1で置換されます。サブエージェントは親セッションのサンドボックスを使用します。OpenCode自体、Webフェッチ、スキル、MCPサーバーは引き続きローカルマシンで実行されます。

ローカルのチェックアウトはマウントされません。`repository`オプションを使用して、接続されたGitHubリポジトリをチェックアウトした状態でmacOSサンドボックスを起動するか、OpenCodeにサンドボックス内でクローンさせます。

## サンドボックスの切り替えまたは再開 {#switch}

各OpenCodeセッションは独自のサンドボックスを保持します。後でセッションを再開すると、プラグインは同じサンドボックスに再接続し、一時停止されていた場合は再開します。プラグインは、ツール呼び出しがなく15分経過した時点と、OpenCode終了時に、作成したサンドボックスを一時停止してファイルを保持します。

`/tuist-sandbox`を実行して、セッションのサンドボックスを選択します。OpenCode 2では、現在のサンドボックス、新しいmacOSまたはLinuxサンドボックス、アカウントの最近のサンドボックス、および任意のサンドボックスIDを入力するフィールドを含むピッカーが開きます。OpenCode 1では、エージェントが同じ選択肢を一覧表示し、どれを使用するかを尋ねます。`/tuist-sandbox macos`, 、`/tuist-sandbox linux`、または`/tuist-sandbox <id>`を使用してピッカーをスキップすることもできます。プラグインはアタッチしたサンドボックスからの切断のみを行い、一時停止は行いません。

## シミュレーター {#simulators}

macOSサンドボックスでは、エージェントが`sim_boot`でiOS、iPadOS、tvOS、watchOS、visionOSの各シミュレーターを操作します, `sim_screenshot`,  `sim_describe`（アクセシビリティツリー）、`sim_tap`、, `sim_swipe`, `sim_type`, `sim_button`と`sim_launch`. `sim_boot`は`Apple TV 4K (3rd generation)`や`Apple Vision Pro`などのデバイス名を受け取り、そのプラットフォームの最新のランタイムで起動します。デバイス名が指定されていない場合は、最新のPro iPhoneを起動します。スクリーンショットは画像としてモデルに渡されます。シミュレーターツールにはmacOSサンドボックスが必要であり、Linuxサンドボックスでは切り替えを求められます。

OpenCodeのターミナルインターフェースではシミュレータを描画できないため、`sim_boot`はブラウザにライブ表示するリンクを返します。このリンクからタップや入力も可能です。このリンクは、Tuist APIがサンドボックスにフォワードするローカルマシンのポートを指しており、OpenCodeの実行中に機能します。`/tuist-sim`を実行してシミュレータを起動し、そのリンクを取得します。リンクを無効にするには、`simulatorView`オプションを`false`に設定します。

## オプション {#options}

| オプション | 環境変数 | 目的 |
| --- | --- | --- |
| `platform` | `TUIST_SANDBOX_PLATFORM` | 新しいサンドボックスの`macos`または`linux`。デフォルトはLinuxです。 |
| `account` | `TUIST_ACCOUNT_HANDLE` | サンドボックスを所有するTuistアカウント。 |
| `xcodeVersion` | `TUIST_SANDBOX_XCODE_VERSION` | macOSサンドボックスの正確なXcodeバージョン（例: `26.1.1`）。. |
| `repository` | | macOSサンドボックスの`~/work/app`にチェックアウトされる、`acme/app`などの接続されたGitHubリポジトリ。 |
| `sandboxId` | `TUIST_SANDBOX_ID` | 新しいサンドボックスを作成する代わりに、このサンドボックスに新しいセッションをアタッチします。 |
| `cwd` | `TUIST_SANDBOX_CWD` | サンドボックス内の作業ディレクトリ。 |
| `idleMinutes` | | ツール呼び出しがない状態が続き、作成済みサンドボックスが一時停止するまでの時間（分）。デフォルトは15です。`0`を指定すると停止しません。 |
| `simulatorView` | | `sim_boot`がライブビューリンクを返すかどうか。デフォルトは`true`です。. |

環境変数はオプションよりも優先されます。
