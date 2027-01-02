---
{
  "title": "サンドボックス",
  "titleTemplate": ":title · 機能 · ガイド · Tuist",
  "description": "コーディングエージェント向けのLinuxおよびmacOS仮想マシン。Tuistサンドボックスはアイドル状態になると一時停止し、ファイル、ビルド成果物、ツールをそのまま保持した状態で再開します。"
}
---
# サンドボックス {#sandboxes}

サンドボックスは、コーディングエージェントがコマンドを実行し、ファイルを編集する仮想マシンです。各エージェントセッションは専用のサンドボックスを持ち、セッションの存続期間中、チェックアウト、ビルド成果物、インストール済みツールを保持します。エージェントがアイドル状態になるとサンドボックスは一時停止し、次のメッセージで中断した場所から再開されます。

サンドボックスは<.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>と同じフリートで、チームの<.localized_link href="/guides/features/cache">キャッシュ</.localized_link>の隣で動作するため、エージェントのビルドはCIやローカルマシンと同じキャッシュされた成果物を利用できます。

LinuxおよびmacOSサンドボックスは、すべてのTuistアカウントで利用できます。次の場所から使用できます。

- **<.localized_link href="/guides/features/sandboxes/amp">Amp</.localized_link>**: Tuist上でAmpワークスペースのorbを実行するか、<.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Macプラグイン</.localized_link>を使用して任意のAmpスレッドにXcodeビルド用のMacを提供します.
- **<.localized_link href="/guides/features/sandboxes/claude">Claude</.localized_link>**: Tuist上でClaude Managed AgentsセッションおよびClaude Codeクラウドセッション（claude.ai、デスクトップおよびモバイルアプリ、`claude --cloud`）を実行します
- **<.localized_link href="/guides/features/sandboxes/devin">Devin</.localized_link>**: Devinを一度接続すると、そのセッションはDevin Outpostsを通じてTuist上で実行されるため、DevinがMac上でアプリのビルドとテストを行います。
- **<.localized_link href="/guides/features/sandboxes/gemini">Gemini</.localized_link>**: Tuist上で、LinuxまたはmacOSにてGoogleのGemini Managed Agentsのセルフホスト型環境を実行します。
- **<.localized_link href="/guides/features/sandboxes/pi-roam">Pi Roam</.localized_link>**: MacまたはLinuxのサンドボックスをマシンとして追加し、任意のセッションからそこで作業できます。
- **[Tuist CLI](#cli)**: ターミナルからサンドボックスを作成してコマンドを実行したり、APIを通じて独自のツールから実行したりできます
- **[SSH](#ssh)**: `ssh tuist.run` を使用すると、TuistプロファイルのSSHキーを使ってサンドボックスに接続できます。CLIは不要です。

## CLIの使い方 {#cli}

`tuist sandbox`を使用して、ターミナルからサンドボックスを作成し、その中でコマンドを実行します.

### 1. ログイン {#cli-log-in}

アカウントのメンバーは誰でもサンドボックスの作成と管理ができます:

```bash
tuist auth login
```

### 2. サンドボックスの作成 {#cli-create}

```bash
tuist sandbox create --account <account-handle>
```

`<account-handle>` を、サンドボックスを所有するアカウントのハンドルに置き換えてください。設定済みの完全なハンドルを持つTuistプロジェクトから実行する場合は `--account` を省略できます。その場合、CLIはそのハンドルからアカウントを使用します。

Linuxサンドボックスを作成します。Macの場合は `--platform macos` を指定します。特定のバージョンのMacを指定するには、 `--xcode 26.1.1` のように `--xcode` とバージョンを指定します。 [Xcode](#xcode); `--platform macos`が暗黙的に指定されます。`--vcpus`と`--memory-gb`を指定して、より大きな [シェープ](#platforms), リソースを確保するには`--guaranteed-vcpus`を指定して、Linuxサンドボックスにより多くの [CPU](#guaranteed-cpu), さらに大きなディスクには `--workspace-gb` を指定します。サンドボックスは作成時から2時間、および再開のたびに2時間実行されます。5分から1日の間で実行時間を指定するには `--lifetime-minutes` を渡します。ライフタイムが終了すると、実行中のコマンドはキャンセルされ、サンドボックスは一時停止およびアーカイブされてファイルが保持されるため、放置されたサンドボックスがアカウントのキャパシティを消費し続けることはありません。コマンドはサンドボックスが実行されると戻り値を返し、IDを含む詳細を出力します。CIジョブが共有Macを占有している場合など、すべてのホストがビジー状態のとき、サーバーは25秒間待機してから `fleet_busy` で作成に失敗します。`--wait-timeout 5m` を渡すと、最大5分間（最長1時間）試行を継続し、その理由がstderrに約1分ごとに繰り返されます。

### 3. コマンドの実行 {#cli-exec}

```bash
tuist sandbox exec --account <account-handle> <sandbox-id> -- uname -s
```

コマンドはサンドボックス内で`bash -l`として実行されます。一時停止中の場合はまず再開されます。`tuist`は実行時間に関わらずその出力をストリーミングし、コマンドのステータスで終了します。Ctrl-Cでサンドボックス内のコマンドをキャンセルできます。`--cwd`, 必要に応じて `--env NAME=VALUE` や `--timeout`（最大6時間）を指定します。`--timeout` を指定しない場合、コマンドは1時間で停止します。`tuist sandbox extend` でサンドボックスを延長すると、その期限はサンドボックスの新しい有効期限まで繰り延べられるため、起動したサーバーはサンドボックスが存在する限り実行され続けます。タイムアウトまたはサンドボックスの有効期限切れによって停止したコマンドは、その旨が出力の最後に表示されます。

コマンドは`tuist`から切り離されて実行されるため、接続が切断されても継続します。エージェントのツール呼び出しなど、時間制限のあるツール呼び出しに長時間のビルドを収めるには、`--wait <seconds>`を渡します。最初に指定した秒数が経過すると、`tuist`はコマンドを実行させたまま終了コード75で終了し、停止した場所から出力を継続してコマンドのステータスで終了する`tuist sandbox exec <sandbox-id> --attach <command-id> --stdout-offset … --stderr-offset …`コマンドを出力します。

### チェックアウトに対してコマンドを実行 {#cli-run-checkout}

`tuist exec`は、実行用に作成したサンドボックス内でローカルチェックアウトに対して1つのコマンドを実行します。これにより、サンドボックスを管理することなく、テストスイートやビルドを別の環境で実行できます。

```bash
tuist exec -- npm test
```

引数は入力した通りに渡されます。クォーテーションもそのままです。複数のコマンドやパイプラインを実行するには、`tuist exec -- 'npm ci && npm test'` のように、1つのクォートされた引数として渡します。.

Mac用のLinuxサンドボックス（`--platform macos`）を作成するか、または`--snapshot`からブートします [スナップショット](#snapshots)）からブートします）。Gitワークツリーを`tuist sandbox sync`と同様にミラーリングし、未コミットや未追跡のファイルも含めて、実行元と同じディレクトリでコマンドを実行します。出力はストリーミングされ、`tuist`はコマンドのステータスで終了します。その後、サンドボックスは削除されます。これはコマンドが失敗した場合やCtrl-Cを押した場合も同様です。`--copy-back <path>`を使用すると、テストレポートなど、コマンドが書き込んだファイルやディレクトリを、失敗後でもチェックアウト内の同じパスに持ち戻すことができます。

1つのサンドボックスで繰り返し実行すると高速になります。初回実行時に作成されたサンドボックスを保持するには`--keep`を渡し、以降の実行では`--sandbox <id or name>`を渡します。それぞれの変更されたファイルのみが送信され、以前の実行のビルド成果物は保持されるため、インクリメンタルビルドやテストランナーは停止したところから再開できます。`tuist exec`は、`--sandbox`で渡したサンドボックスを削除することはありません。.

### よくあるタスク {#cli-tasks}

これらの例は、設定済みのTuistプロジェクト内であることを前提としています。そうでない場合は、各コマンドに `--account <account-handle>` を追加してください。

| タスク | コマンド |
| --- | --- |
| サンドボックスの一覧表示 | `tuist sandbox list` |
| 1つ表示 | `tuist sandbox show <id>` |
| 一時停止または再開 | `tuist sandbox pause <id>`, `tuist sandbox resume <id>` |
| 有効期限を過ぎても実行し続ける | `tuist sandbox extend <id> --lifetime-minutes 240` |
| ローカルGitワークツリーのファイルをそこにミラーリングする | `tuist sandbox sync <id>` |
| 実行用に作成したサンドボックスでチェックアウトに対してコマンドを実行 | `tuist exec -- <command>` |
| 起動したiOS SimulatorまたはmacOSサンドボックスの画面全体のスクリーンショットを撮る | `tuist sandbox screenshot <id> --out shot.png`, `tuist sandbox screenshot <id> --screen --out screen.png` |
| ファイルをコピーインまたはコピーアウトする | `tuist sandbox cp <id>:<path> <local-path>`, `tuist sandbox cp <local-path> <id>:<path>` |
| 削除 | `tuist sandbox delete <id> --yes` |
| 使用状況を確認 | `tuist sandbox analytics` |
| この請求期間のコスト、クレジット、請求額を確認 | `tuist sandbox usage`、または `GET /api/accounts/{handle}/sandboxes/usage` |

マシン読み取り可能な出力を得るには `--json` を追加します。すべてのオプションについては<.localized_link href="/cli/sandbox">CLIリファレンス</.localized_link>を参照してください。代わりにコードからサンドボックスを操作するには、同じ操作を [Tuist API](https://tuist.dev/api/docs) の `/api/accounts/{account_handle}/sandboxes` 経由で使用するか、<.localized_link href="/guides/features/agentic-coding/mcp">MCP</.localized_link>を通じてエージェントに使用させます。.

macOSサンドボックスでビルドを行うエージェントプラグインなど、対話的にログインできないツールは、代わりに `account:sandboxes:write` スコープを持つ<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>で認証できます。これにより、アカウントメンバーと同様の操作（サンドボックスの作成、コマンドの実行、一時停止、再開、アーカイブ、削除）が可能になります。インテグレーションの設定、およびインテグレーションを提供するサンドボックスでのコマンド実行は、アカウント管理者の権限のままとなります。

### ブラウザでHTTPアプリケーションを開く {#https-ports}

HTTPSサンドボックスURLが設定されたサーバーでは、macOSまたはLinuxサンドボックス内でHTTPポートを公開します。

```bash
tuist sandbox expose <sandbox-id> 3200
```

このコマンドは安定したHTTPS URLを出力して終了します。ブラウザでそのURLを開き、Tuistにサインインしてください。各ビューアーは、そのサンドボックスでコマンドを実行する権限を必要とします。URLをコピーしてもアクセスは付与されません。HTTPストリーミングとWebSocketは同じURLを介して動作します。

アプリケーションを個別に起動し、実行し続けてください。ポートを公開しても、一時停止中のサンドボックスが起動したり、再開されたり（ただし、 [永続サンドボックス](#persistent) `wake=true` で公開されたポートを除く）、またはその有効期間が延長されたりすることはありません。有効期間が終了すると、サンドボックスは一時停止し、アプリケーションは停止します。URLには、その発生時期と再開方法が表示されます。`tuist sandbox expose` はサンドボックスの期限が切れるタイミングを出力します。実行し続けるには `tuist sandbox extend` を実行するか、フォワードが実行されている限り延長するには `tuist sandbox port-forward --keep-alive` を実行します。たとえば、インストールした `serve-sim` を `tuist sandbox exec` でフォアグラウンドで起動し、コマンドが実行中のままCLIに戻りたい場合は `--wait` を使用します。serve-sim 自体のリモートアクセス認証は有効にしておきます。`--auth-token` を使用するバージョンでは、HTTPS URL に一致する `#token=…` フラグメントが必要です。Tuist はサインインを通じてこのフラグメントを保持し、アプリケーションの認証ヘッダーとCookieをそのまま渡します。serve-sim の認証を置き換えるものではありません。アプリケーションのシークレットをURLのクエリ文字列に含めないでください。

```bash
tuist sandbox ports <sandbox-id>
tuist sandbox unexpose <sandbox-id> 3200
```

URLを取り消すと、アプリケーションは実行を続けますが、新しいリクエストは拒否され、既存のストリームは45秒以内に閉じられます。そのポートを再度公開すると、異なるURLが生成されます。URLは一時停止や再開後も維持されますが、到達可能なのは実行中で有効期限が切れていないサンドボックスのみです。ブラウザの認証は最大1時間有効です。再度サインインするにはリロードしてください。URLを開くために使用したTuistセッションからログアウトした場合、サンドボックスへのアクセスを失った場合、または組織のSSO/MFA要件が変更された場合も、認証は無効になります。ゲートウェイの再起動後はストリームを再接続する必要があります。これはCLIのTCP転送の再開とは別のものです。

プログラムはサインインする代わりに、公開時に付与されるアクセストークンを使ってURLにアクセスします。`tuist sandbox ports --json`とAPIは、トークンを`tuist_port_token`クエリパラメータとして含むURLである`access_url`とともに、そのトークンを`access_token`として返します。トークンを`X-Tuist-Port-Token`ヘッダーとして送信するか、`access_url`を開きます。後者をブラウザで開くと、トークンは1時間クッキーに保持されます。Tuistは、リクエストがアプリケーションに到達する前にトークンを削除します。各トークンはポートを一覧表示または公開したユーザーに帰属し、そのユーザーがサンドボックスにアクセスできる間のみ有効です。組織からの離脱、作成者専用アクセスへの変更、またはより制限されたゲスト権限への変更が行われると、トークンは直ちに無効になります。OAuthアプリ、エージェント登録、Ampワークスペース接続、Claude Code環境、またはワークロード信頼ポリシーを介して取得したトークンも、それらが取り消されるか切断されると無効になります。OAuthアプリの場合は30秒以内に無効になります。トークンまたは`access_url`を持つ誰でもポートにアクセスできるため、これらは秘密として扱ってください。`rotate_token=true`を指定してポートを再度公開すると、すべてのトークンが無効になります。ポートの公開を解除することでもトークンは無効になります。

サインインやトークンなしで、URLを持つ誰でもアプリケーションを共有できるようにするには、`visibility=public`で公開します。再度プライベートにするには、`visibility=members`で公開します。公開URLはインターネット上の誰でもアクセスできるため、アプリケーションが独自の認証を持っているか、プライベートな情報を何も保持していない場合にのみ公開してください。

Tuistは、別のウェブサイトのスクリプトやデスクトップアプリのウィンドウなど、異なるオリジンからのサンドボックスURLへのリクエストを拒否します。クライアントが異なるオリジン上にあるパブリックURLを公開する場合は、`cross_origin=true`を指定します。 (`PUT .../ports/{port}?visibility=public&cross_origin=true`、または`expose_sandbox_port`で`cross_origin: true`を指定します）。これらのリクエストは、Tuistへのサインインやトークンなしでアプリケーションに到達し、他のオリジンが読み取れる内容はアプリケーション自身のCORSヘッダーによって決定されます。メンバー向けURLではこれらを一切受け付けません。

構造化された結果には`--json`を使用します。APIは`PUT`（オプションの`visibility`および`rotate_token`クエリパラメータ付き）、`DELETE /api/accounts/{account_handle}/sandboxes/{sandbox_id}/ports/{port}`、および`GET .../ports`を提供します。MCPは`expose_sandbox_port`を提供します, `list_sandbox_ports`、および`unexpose_sandbox_port`。これらのURLはAmpのポータルを置き換えるものではなく、iframeに埋め込むこともできません。Service Workerはサポートされていません。

### サンドボックス内のTuist {#tuist-in-sandbox}

macOSサンドボックスにはTuist CLIが同梱されています。プロジェクトがmiseを通じてTuistを固定している場合（`mise.toml` または `.tool-versions`), 、`tuist` は代わりにそのバージョンを実行します。これは、コマンドで初めて必要とされた際にインストールされます。`tuist sandbox exec` で開始するすべてのコマンドでは、miseのシム（`$HOME/.local/share/mise/shims`）が `PATH` の最初に来るように設定され、イメージのTuistは最後になります。これにより、`tuist` やその他のmiseツールが、コマンド内やXcodeのビルドフェーズ（スキーマのポストアクションなど）で実行されます。各Macには、そのイメージから生成されたコーディングエージェント向けガイドが `/opt/tuist/agent-guide.md` として含まれています。これには、Xcodeとシミュレータ、リポジトリの場所、準備されたスナップショットの内容が記述されています。Mac上で動作するClaude Code、Codex、Ampは、それぞれの指示ファイルからこれを見つけて利用します。

`tuist sandbox exec` で開始するすべてのコマンドは、Tuistランナーと同じものを取得するため、サンドボックス内のビルドは資格情報を渡さなくてもアカウントの<.localized_link href="/guides/features/cache">キャッシュ</.localized_link>を使用できます。

- `TUIST_URL`、およびサンドボックスのホストが到達できる場合（macOSなど）、同じラック内のキャッシュの `TUIST_CACHE_ENDPOINT`。
- `TUIST_OIDC_TOKEN`、そのコマンド用の短命なIDトークン。Tuist CLI 4.218.0以降はこれを使用して自動的にサインインします。4.215.0から4.217.xでは、同じコマンド内で最初に `tuist auth login` を実行します。

トークンは各コマンドに対して発行され、そのコマンドの実行中にのみTuistトークンと交換できるため、サンドボックスが長期有効な資格情報を保持することはありません。これは、コマンドを開始した人物またはトークンがキャッシュに対して行える以上の権限を付与することはありません。キャッシュへの書き込みがトークンのみで許可されているアカウントのメンバーは読み取り専用アクセスとなり、アカウントトークンがサンドボックスでキャッシュを使用するには、`account:sandboxes:write` に加えて `ci` などのキャッシュスコープが必要です。`--env` で渡した変数が優先されます。

## SSHで接続 {#ssh}

通常の `ssh` とTuistプロファイルのSSHキーを使用してサンドボックスに接続します。Tuist CLIは不要です。

```bash
ssh tuist@tuist.run
```

初回接続時は、SSHがホストキーのフィンガープリント `SHA256:6VIg9iEeqjM+pdowZfik8EWTGog+OE4N5V8KL7m6DBQ` を表示していることを確認してから承認してください。まだキーがプロファイルにない場合、ターミナルにリンクとコードが表示されます。リンクを開いてTuistにサインインし、ページに同じコードが表示されていることを確認して承認します。その後、ページに確認コードが表示されるので、それをターミナルに入力すると、同じSSHセッションが継続します。自分のターミナルが表示したリンクのみを開き、確認コードは絶対に共有しないでください。キーの追加は以下の場所からも行えます: **個人設定 > SSHキー**, から削除できます。また、`ssh-key rm` コマンドでも削除可能です。セキュリティキー（`sk-` キー）はサポートされていません。

`ssh tuist@tuist.run` を使用してサンドボックス管理プロンプトを開きます。`ssh tuist.run` はローカルユーザー名を送信するため、リンク済みの個人アカウントがあればサンドボックスを選択できます。プロンプトで `ls` を実行し、組織のハンドルとサンドボックス名を確認します。

| コマンド | できること |
| --- | --- |
| `ls` | 所属するすべてのアカウントのサンドボックスを一覧表示 |
| `new --account my-org` | `my-org` にLinuxサンドボックスを作成する |
| `ssh my-org+my-app` | `my-org` の `my-app` でシェルを開く |
| `whoami` | キーでサインインしているユーザーを表示 |
| `ssh-key ls`, `ssh-key rm <fingerprint or name>` | プロファイルのSSHキーを一覧表示または削除 |
| `help` | コマンドを一覧表示 |

ターミナルからサンドボックスの一覧表示や作成も可能です。例: `ssh tuist@tuist.run ls --json` や `ssh tuist@tuist.run new --account my-org --macos`.

`brisk-otter` のような自動生成名ではなく任意の名前を指定するには `--name my-app` を使用します。その組織のプロジェクトに接続されたリポジトリを指定するには `--repository <owner/name>` を追加します。Linuxサンドボックスはリポジトリの `[sandbox.linux]` プリビルドから開始され、チェックアウトは `/workspace/amp/repo` に配置されます。`--macos` を指定すると、 [準備済みのMac](#ready-macs) チェックアウトは `~/work/<name>` に配置されます.

直接接続するには、`+` の前に組織のハンドルを、後にサンドボックス名、ID、または一意のIDプレフィックス（4文字以上）を配置します。リンク済みの個人アカウントがない場合、名前だけを指定するとサンドボックスの選択ではなく管理プロンプトが開きます。スクリプト内では、`ls` と共にターゲット名だけを指定すると、ファイルではなくサンドボックスが一覧表示されます。

```bash
# Open a shell, resuming the sandbox if paused
ssh my-org+my-app@tuist.run

# Run one command and return its exit status
ssh my-org+my-app@tuist.run make test
```

Linuxでは`/workspace`内の`user`としてサインインします。macOSでは、サンドボックスコマンドの実行ユーザーとしてサインインします。接続中はサンドボックスがアクティブな状態を維持します。アクセス権限はCLIと同じルールに従います。サンドボックスでコマンドを実行するには権限が必要であり、キーの削除、組織からの離脱、あるいは組織のSSOまたは二要素認証要件の変更が行われた場合、開いているセッションは2分以内に閉じられます。`scp`と`sftp`はまだサポートされていません。

開発サーバーのポートなど、サンドボックスのポートをローカルコンピュータで開くには、`-L`オプションを使用してフォワードします。:

```bash
ssh -L 3000:localhost:3000 my-org+my-app@tuist.run
```

次に `http://localhost:3000` を開きます。フォワードできるのはサンドボックスのポートのみです。Linuxでは、フォワードされた接続は1時間後に切断され、クライアントが新たな接続を開きます。

Macで自分のSSHキーを使用してプライベートリポジトリをクローンするには、`ssh -A` で接続します。接続中、サンドボックスは秘密鍵をローカルマシンから外に出すことなくSSHエージェントを利用するため、`git clone git@github.com:owner/repo.git` が正常に動作します。そのサンドボックスでコマンドを実行できるユーザーは接続中にあなたのエージェントを利用できてしまうため、信頼できるサンドボックスにのみフォワードしてください。Linuxサンドボックスはまだエージェントフォワーディングに対応していません。ファイルをコピーするには、`ssh my-org+my-app@tuist.run 'cat > notes.txt' < notes.txt` のようにコマンドにパイプして渡します。.

OpenSSH 10以降では、`ssh <name>.tuist.run` で接続することもできます。SSHは入力したホスト名をサーバーに伝えないため、`User` を設定する `Host *` ブロックより上に、ホスト名をユーザー名として送信するルールを1つ追加します。:

```bash
tuist sandbox ssh-config >> ~/.ssh/config
ssh my-app.tuist.run
```

このルールは、今後作成するサンドボックスを含め、すべてのサンドボックスに適用されます。バージョンは `ssh -V` で確認できます。.

複数のSSHキーを持っている場合、sshはそれらを順番に提示し、Tuistはプロファイルにある最初のキーでサインインさせます。特定のキーを選択するには、`~/.ssh/config` に追加します。:

```text
Host tuist.run *.tuist.run
  IdentitiesOnly yes
  IdentityFile ~/.ssh/id_ed25519
```

## コーディングエージェント用Macサイドカー {#coding-agents}

クラウドエージェントセッションなどLinux上で動作するコーディングエージェントは、実行環境でファイルの編集を継続しながら、macOSサンドボックス上でAppleプラットフォーム向けコードのビルド、テスト、実行が可能です。これを *Macサイドカー*: と呼び、エージェントは自身の成果を確認するためにのみMacを利用します。Ampでは、<.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Macプラグイン</.localized_link>をインストールします。Claude CodeやCursorなど他のエージェントの場合は、以下の手順に従います。

1. エージェントをTuistの<.localized_link href="/guides/features/agentic-coding/mcp">MCPサーバー</.localized_link>に接続します。その `create_sandbox` ツールが、エージェントに対してMacを操作する方法を指示します。
2. エージェントが動作する環境にTuist CLIをインストールします。たとえば、環境のセットアップスクリプトで `mise use -g tuist@latest` を実行するか、`curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist` を実行します。 (（ARMの場合は `tuist-linux-aarch64`）。
3. CLIを認証します。MCPサーバーのサインインは引き継がれないため、アカウントメンバーとして `tuist auth login` を実行するか、`TUIST_TOKEN` を `account:sandboxes:write` スコープを持つ<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>に設定します。
4. 環境でネットワークアクセスが制限されている場合は、`tuist.dev` を許可してください。CLIはこれを通じてMacにファイルをアップロードするため、他のドメインは必要ありません。
5. オプションで、エージェントが毎回確認せずにMacを作成・削除できるようにします。エージェントは `create_sandbox` を呼び出す前に確認します（Macがアカウントの制限にカウントされるため）。また、`delete_sandbox` の前にも確認します（元に戻せないため）。Claude Codeでは、MCPサーバーを登録した名前（ここでは `tuist`）を使用して、`.claude/settings.json` で両方を許可します。

   ```json
   {
     "permissions": {
       "allow": ["mcp__tuist__create_sandbox", "mcp__tuist__delete_sandbox"]
     }
   }
   ```

エージェントにセットアップを行わせるには、次のプロンプトを与えます。

```text
Set up this environment so you can build and test this project on a Tuist macOS sandbox.

Read https://tuist.dev/en/docs/guides/features/sandboxes#coding-agents and follow its "Mac sidecar for coding agents" section. It's the current Tuist guide for this, so prefer it over anything you remember about Tuist.

You're done when you have created a Mac with create_sandbox, synced this repository to it with tuist sandbox sync, run the project's build there with tuist sandbox exec, and deleted the Mac.

Ask me before anything that needs my login or approval, such as tuist auth login. If a step fails or is blocked, stop and tell me which step you reached and the exact error, without secrets.
```

エージェントはタスクごとに1台のMacを作成し、プロジェクトがピン留めしている [Xcode](#xcode) を使用します。`create_sandbox` は選択可能なXcodeの一覧を表示し、エージェントに `.xcode-version` などのプロジェクトのピンを読み取るよう指示します。各コマンドの実行前に `tuist sandbox sync` を実行します。Gitに無視されていないファイル（コミット済みかどうかに関わらず）をコピーし、その後は変更されたファイルのみをコピーします。Macにはすでに [Tuist](#tuist-in-sandbox)、プロジェクトがピン留めしているバージョン（ピン留めしている場合）、アカウントのキャッシュへのサインイン状態がすでにあり、エージェントはMacのガイドを一度読み取ります。その後、エージェントは `tuist sandbox exec` を使用して `xcodebuild` などのコマンドを実行し、Simulatorでアプリを起動してMCPサーバーの `get_sandbox_screenshot` または `tuist sandbox screenshot` で表示し、ビルド済みアプリなどの成果物を `tuist sandbox cp` でコピーバックし、タスクが完了したらMacを削除します。Macは最後のコマンド実行後10分間稼働し続けるため、次のコマンドはすぐに開始できます。`tuist sandbox pause` を使うとさらに早く返却できます。放置されたMacはその後一時停止し、2時間の有効期限が切れるとアーカイブされ、14日後に削除されます。エージェントは長時間のビルドの前に有効期限を延長します。

MCPサーバーのみを持ち、Tuist CLIを持たないエージェントでも、`start_sandbox_command` でMac上でコマンドを実行し、`read_sandbox_command` でその結果を確認できます。MCPツールはエージェントのローカルファイルにアクセスできないため、Macがすでに保持しているもののみをビルドします。つまり、アカウントがそのリポジトリ用にMacを準備しており、かつMacが `repository` とともに作成された場合はリポジトリのデフォルトブランチを、それ以外の場合は何も持たないため、エージェントは必要なものをクローンします。

## リポジトリ用のMacの準備 {#ready-macs}

リポジトリ用に作成されたMacは、ビルドの準備が整った状態で起動できます。デフォルトブランチが `~/work/<name>` にクローンされ、事前ビルドスクリプトがそこで実行され、そのビルド成果物が配置されます。MCPサーバーの `repository` を指定した `create_sandbox`、Amp用の <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Macプラグイン</.localized_link>、または `tuist sandbox create --repository owner/name` のいずれを使用しても、リポジトリを指定してMacを要求するエージェントにはMacが提供されます。.

1. Tuistにリポジトリへのアクセス権を付与:
   - **GitHub**: リポジトリをTuistプロジェクトのいずれかに接続します（Project settings → Integrations）。TuistはGitHub Appのインストールを使用して、リポジトリの読み取りとクローンを行います。
   - **GitLab** （GitLab.comまたはセルフマネージド）：アカウントの<.localized_link href="/guides/features/runners/ci-providers/gitlab-ci">GitLab CI接続</.localized_link>（Settings → Integrations）にAPIアクセストークンを追加します。GitLabでプロジェクトまたはグループアクセストークンとして作成し、 **Reporter** ロールと`read_api`および`read_repository`スコープを付与します。Tuistは`tuist.toml`を読み取り、ビルダーMacはそのトークンを使用してデフォルトブランチをクローンします。詳細は [GitLabリポジトリ](#gitlab-repositories).
2. スクリプトをコミットし、リポジトリのデフォルトブランチのルートにある <.localized_link href="/references/tuist-toml#sandbox">`tuist.toml`</.localized_link> でそれらの名前を指定します。

   ```toml
   [sandbox.macos]
   prebuild = "scripts/sandbox-prebuild"
   boot = "scripts/sandbox-boot"
   ```

   どちらのパスもリポジトリのルートからの相対パスであり、実行可能である必要があります。どちらか一方を省略することもできます。
3. オプションで、リポジトリのMacが起動する [XcodeとmacOS](#repository-toolchain) をピン留めします。

**`prebuild`** がMacを準備します。Tuistはこれを、デフォルトブランチのクローン内でアイドル状態のビルダーMac上で実行します。`TUIST_SANDBOX_SNAPSHOT=1` を設定し、アカウントの <.localized_link href="/guides/features/cache">キャッシュ</.localized_link> にサインインした状態で、最大1時間実行した後、Macのディスクを保存します。ここでツールや依存関係をインストールし、プロジェクトを生成してビルドします。

```bash
#!/usr/bin/env bash
set -euo pipefail
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App \
  -destination "platform=iOS Simulator,name=iPhone 18 Pro"
```

イメージの最新のPro iPhone（Xcode 27.2のiPhone 18 Pro）用にビルドします。準備された各Macは、実行されるとすぐにその起動を開始します。事前ビルドにシークレットを含めないでください。スクリプトがディスク上に残したものが保持されます。

**`boot`** は、リポジトリ用に作成されたすべてのMac上で、そのMacを使用するユーザーまたはエージェントとして、最初のコマンドの前に、そしてコールドブート後にのみ再度実行されます（一時停止中のMacはメモリを保持します）。ここでサービスを開始し、ユーザー自身の認証情報が必要なものにサインインします。これは最大2分間実行され、その出力は最初のコマンドの出力の前に表示されます。

`prebuild` が残すスナップショットは、リポジトリの **prebuild**. リポジトリ用に最初に作成されたMac、またはまだ事前ビルドが存在しないXcode用のMacは、何も含まない状態で起動します。デフォルトブランチをクローンし、ビルダーMacがその後のMac用の事前ビルドを実行している間に、自身で `prebuild` を実行します。`tuist sandbox sync` を含むそのコマンドは、それが完了するのを待機し、スクリプトの出力を表示します。

準備されたMacへの最初の `tuist sandbox sync` は、事前ビルドのコミットと異なるファイルのみを送信するため、Xcodeはそれらが変更したもののみをリビルドします。Tuistは、事前ビルドが存在しない場合（新しい `prebuild` パス、新しいXcode、または新しいイメージ）、およびリポジトリ用にMacが作成されている間にデフォルトブランチへのコミットで `prebuild` スクリプトが変更された場合に、自動的に事前ビルドを実行します。デフォルトブランチが移動したからといって実行することはありません。Macをデフォルトブランチに近づけるには、<.localized_link href="/guides/features/sandboxes#prebuilds-from-ci">CIから事前ビルドを実行する</.localized_link> か、<.localized_link href="/guides/features/sandboxes#prebuild-schedule">スケジュールを設定する</.localized_link> を使用してください。 **サンドボックス → プリビルド** 各リポジトリの事前ビルドスクリプト、最新の事前ビルドのコミット、および出力、期間、Macの準備にかかった時間を含むすべての事前ビルドを一覧表示します。

各事前ビルドはビルダーMac上で実行され、通常5〜10分かかります。リポジトリ用に作成されたMacと同様に、通常のmacOSサンドボックス分として課金されます。

### GitLabリポジトリ {#gitlab-repositories}

GitLabプロジェクトは、ホストとパス（`gitlab.com/group/subgroup/app`や`gitlab.example.com/ios/app`など）またはクローンURLで指定します。ホストは、アカウントのGitLab CI接続のものと同じである必要があります。Tuistがプロジェクトを読み取るには接続のAPIアクセストークンが必要ですが、GitLab runner自体は関与しません。

GitHubとは異なる点:

- **トークンはビルダーMacにのみ渡されます。** これは読み取り可能なすべてのプロジェクトに対して長期間有効な認証情報であるため、Tuistはこれをプリビルドを実行するビルダーMac（アカウント管理者のみがアクセス可能）に渡し、ユーザーやエージェント用に作成されたMacには決して渡しません。準備するプロジェクトに限定されたプロジェクトまたはグループアクセストークンを使用することで、この露出を最小限に抑えられます。
- **プリビルドのないMacは、クローンなしで起動します。** `tuist sandbox sync`がチェックアウトを送信した後でも`boot`は実行されますが、`prebuild`自体は実行されません。事前にCIなどからプリビルドを実行しておいてください。
- **プリビルドのスケジュールはありません。** GitLabプロジェクトはTuistプロジェクトに接続されないため、プリビルドは [CIから](#prebuilds-from-ci)実行します。例えば、スケジュールされたパイプラインから実行します。`prebuild`スクリプトが変更された場合でも、Tuistはプリビルドを実行します。

### CIから事前ビルドを実行する {#prebuilds-from-ci}

都合の良い時にCIから事前ビルドを実行します。デフォルトブランチへのマージ後、毎晩、または事前ビルドスクリプトの変更後などです。`--wait` を使用すると、ジョブは事前ビルドスクリプトの出力を出力し、事前ビルドが失敗したときにジョブも失敗するため、壊れたスクリプトは失敗したCIジョブとして表示されます。たとえば、GitHub Actionsで、`account:sandboxes:write` スコープを持つアカウントトークンを使用する場合。

```yaml
name: Sandbox prebuild
on:
  push:
    branches: [main]
  schedule:
    - cron: "0 3 * * *"
jobs:
  prebuild:
    runs-on: ubuntu-latest
    steps:
      - uses: jdx/mise-action@v2
        with:
          mise_toml: |
            [tools]
            tuist = "latest"
      - run: tuist sandbox prebuilds create ${{ github.repository }} --account my-account --xcode 27.2 --wait
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```

GitLab CIでは、`$CI_SERVER_HOST/$CI_PROJECT_PATH`を使用してプロジェクトを指定し、デフォルトブランチでジョブを実行します。例えば、スケジュールされたパイプラインから実行します。

```yaml
# .gitlab-ci.yml
sandbox-prebuild:
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    - tuist sandbox prebuilds create "$CI_SERVER_HOST/$CI_PROJECT_PATH" --account my-account --xcode 27.2 --wait
```

`TUIST_TOKEN`をマスクされたCI/CD変数として設定します。Buildkiteでは、パイプラインのリポジトリURLを渡します。これはGitHubとGitLabのどちらのリポジトリでも機能します。

```yaml
# .buildkite/pipeline.yml
steps:
  - label: "Sandbox prebuild"
    if: build.branch == pipeline.default_branch
    command: tuist sandbox prebuilds create "$BUILDKITE_REPO" --account my-account --xcode 27.2 --wait
```

`tuist sandbox prebuilds`および`tuist sandbox create --repository`にはTuist 4.220以降が必要です。これらのGitLab CIおよびBuildkiteの例のようにGitLabプロジェクトまたはクローンURLを指定するには、Tuist 4.221以降が必要です。アカウントのメンバーおよび`account:sandboxes:write`スコープを持つアカウントトークンは、どこからでもプリビルドを開始できます。

| 対象 | 方法 |
| --- | --- |
| CLI | `tuist sandbox prebuilds create owner/name`または`gitlab.com/group/app` (`--xcode 27.2`, `--os macos-26`, `--wait`) |
| API | `POST /api/accounts/<account>/sandboxes/prebuilds`に`{"repository": "owner/name", "platform": "darwin"}`（またはGitLabの`<host>/<path>`）を指定し、オプションで`"xcode_version"`と`"os_version"`を指定します。 |
| MCP | `create_prebuild` |

リポジトリがXcodeやmacOSを指定していない場合、プリビルドはリポジトリが [固定している](#repository-toolchain)ペア、または何もピン留めされていない場合はデフォルトのXcodeのものです。明示的なプリビルドは、最新のものが新しい場合や過去1時間以内に失敗した場合でも実行されます。同じスクリプトとイメージのプリビルドが実行中の場合、コード`409`と`prebuild_in_progress`を返します。スクリプトの出力を含むプリビルドの追跡は、 **サンドボックス → プリビルド**, `tuist sandbox prebuilds list`および`show <id>`、または`GET /api/accounts/<account>/sandboxes/prebuilds/<id>`で確認できます。.

### スケジュールによるプリビルド {#prebuild-schedule}

代わりにTuistにプリビルドを最新の状態に保たせるには、リポジトリに接続されたプロジェクトの設定を開き、 **サンドボックスプリビルド** のスケジュール（6時間ごと、毎日、または毎週）を選択します。リポジトリ用にMacが使用されている間、Tuistは最新のプリビルドがその期間経過し、かつデフォルトブランチが変更されている場合に新しいプリビルドを実行します。リポジトリが [固定している](#repository-toolchain) XcodeとmacOSのプリビルドは、アカウントでいずれかのMacが使用されている限り最新に保たれます。他のXcodeのプリビルドは、そのリポジトリとイメージがMacで使用されている間のみ更新されます。すべてのプリビルドは課金対象となるため、スケジュールはデフォルトでオフになっています。アカウントの複数のプロジェクトがリポジトリに接続されている場合、最も頻度の高いスケジュールが適用されます。 **サンドボックス → プリビルド** には各リポジトリのスケジュールが表示され、それを設定したプロジェクトへのリンクが示されます。

プロジェクトの更新権限を持つユーザーとエージェントは、次の方法でもスケジュールを変更できます。

| UI | 日次スケジュール |
| --- | --- |
| CLI | `tuist project update account/project --sandbox-prebuild-interval-hours 24` |
| API | `PUT /api/projects/account/project`に`{"sandbox_prebuild_interval_hours": 24}`を指定 |
| MCP | `update_project`に`account_handle`, 、`project_handle`、および`sandbox_prebuild_interval_hours: 24`を指定 |

6時間ごとには`6`、毎日には`24`、毎週には`168`、スケジュールされたリビルドを無効にするには`0`を使用します。フィールドを省略すると、スケジュールは変更されません。このスケジュールは、接続されたリポジトリのLinuxおよびmacOSのプリビルドに適用されます。APIのプロジェクトレスポンスまたはMCPの`get_project`で確認できます。無効化されたスケジュールは`null`として返されます。スケジュールされたプリビルドには、通常のサンドボックス使用料金が課金されます。

自動macOSプリビルドは、アカウントでMacが作成またはアクティブになってから24時間経過すると一時停止し、Macの使用が再開されると再度有効になります。Linuxサンドボックスの使用は、macOSのスケジュールをアクティブに保ちません。プリビルドワーカーとリモート実行はサンドボックスの使用としてカウントされないため、プリビルドは独自のスケジュール実行を維持できません。Linuxプリビルドはバックグラウンドスケジュールではなく、サンドボックスの使用に応じてオンデマンドでトリガーされます。CIジョブを含む明示的なプリビルドリクエストは、非アクティブであっても実行されます。その課金を停止するには、それらのCIジョブを個別に無効にしてください。

### XcodeとmacOSのピン留め {#repository-toolchain}

リポジトリのMacが起動する各XcodeとmacOSには、それぞれ独自のプリビルドがあります。1つのペアをリポジトリのものにするには、同じテーブルに追加します。

```toml
[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
xcode = "27.2"
os = "macos-26"
```

`xcode`は正確な [Xcode](#xcode) のバージョン、`os`は [macOSリリース](#macos-version)の値であり、`xcode_version`と`os_version`が受け取ります。どちらも省略可能です。`xcode`がない場合、MacはデフォルトのXcodeを起動し、`os`がない場合、そのXcodeのイメージが実行するmacOSを起動します。

- **XcodeやmacOSを指定せずにリポジトリ用に作成されたMacはピン留めされたペアを起動し、**, 同様に、`tuist sandbox prebuilds create owner/name`のように指定せずに開始されたプリビルドも同じペアを使用します。.
- **独自のXcodeまたはmacOSを指定するMacは、指定されたものを取得します。** そのペアのプリビルドが存在する場合はそこから起動し、存在しない場合は最初のコマンドの前にプリビルドスクリプト自体を実行します。
- **Tuistが提供していないペアは拒否され、**, 別のツールチェーンを起動することはありません。リポジトリのMacまたはプリビルドの作成は、ピン留めが変更されるまで、選択可能なペアを表示して失敗します。

リポジトリの`[sandbox.macos]`設定は、そのリポジトリに対するClaude Code環境の<.localized_link href="/guides/features/sandboxes/claude#remote-mac-snapshots">macOSセットアップスクリプト</.localized_link>を置き換えます。プリビルドは通常のmacOSサンドボックス時間を使用します。

## LinuxとmacOS {#platforms}

**Linux** サンドボックスはUbuntu 24.04で動作します。各Linuxサンドボックスは16 vCPUを持ち、実行マシンのアイドルコアへとバーストするため、その形状によってメモリが決定されます。

- 2 GiB RAM (`--vcpus 1 --memory-gb 2`)
- 4 GiB RAM (`--vcpus 2 --memory-gb 4`、デフォルト)
- 8 GiB RAM (`--vcpus 4 --memory-gb 8`)
- 16 GiB RAM (`--vcpus 8 --memory-gb 16`)
- 32 GiB RAM (`--vcpus 16 --memory-gb 32`)
- 44 GiB RAM (`--vcpus 16 --memory-gb 44`)

**macOS** サンドボックスはXcodeを搭載したAppleシリコンで動作します。

- 8 vCPU、8 GiB RAM (デフォルト)
- 8 vCPU、16 GiB RAM
- 8 vCPU、24 GiB RAM

### CPU保証 {#guaranteed-cpu}

Linuxサンドボックスは、メモリ1 GiBあたりvCPUの4分の1（8 GiBの場合は2 vCPUなど）が保証され、マシンに空きがある場合は最大16 vCPUまで追加で使用できます。これは、主に待機し、バースト的にビルドを行うエージェントに適しています。ビジーなマシンでも安定したCPUが必要なビルドの場合は、サンドボックス作成時に1、2、4、または8 vCPUを保証してください。指定された値とメモリに基づく保証値の大きい方が適用されます。

| 対象 | 方法 |
| --- | --- |
| CLI | `tuist sandbox create --guaranteed-vcpus 4` |
| APIおよびMCP `create_sandbox` | `"guaranteed_vcpus": 4` |

- **保証は下限であり、上限ではありません。** 4 vCPUが保証されたサンドボックスでも、コアに空きがあれば16までバーストします。競合が発生した場合、各サンドボックスは保証値に比例してCPUを取得します。
- **最低保証として課金されます。** 実行中のサンドボックスは使用したCPUに対して課金されますが、保証値を下回ることはありません。
- **サンドボックスの保証は存続期間中変更できません。** 変更する場合は、新しいサンドボックスを作成してください。
- **macOSサンドボックスは常に形状全体が割り当てられるため、**, CPU保証の対象外です。

### メモリバースト {#memory-bursting}

Linuxサンドボックスのシェイプは保証されるメモリ量です。プロセスがより多くのメモリを必要とする場合、サンドボックスはマシンの空き容量がある間、最大16 GiBまで拡張され、バースト終了後約25秒以内にメモリをマシンに返却します。この上限は変更できません。

- **課金は、シェイプのメモリ量と実際の使用量のうち大きい方が対象となります**, これはVMが実際に保持しているメモリとして計測されます。アイドル状態のファイルキャッシュは最初に破棄されるため、課金対象にはなりません。
- **実行中のコマンドは、メモリを確保するために一時停止されたり強制終了されたりすることはありません。** マシンのメモリが不足した場合、まずシェイプの割り当てを超えてメモリを保持しているアイドル状態のサンドボックスが一時停止されます。
<!-- TODO: confirm how shapes of 16 GiB and more burst. -->

### Xcodeの選択 {#xcode}

各macOSサンドボックスは、作成時に選択した1つのmacOSリリース上で1つのXcodeを実行します。サンドボックスは<.localized_link href="/guides/features/runners/images#macos">Tuist Runners</.localized_link>と同じイメージを同じデフォルトで提供し、サンドボックスは、そのXcodeとリリースで実行されるランナープロファイルのイメージを起動するため、エージェントはCIと同じツールチェーンとシミュレーターでビルドします。

{{runner_macos_releases_table}}

`xcode_version`で選択 (CLIでの`--xcode`を使用し、ランナープロファイルと同様に正確なバージョンで指定します。

| 対象 | 方法 |
| --- | --- |
| CLI | `tuist sandbox create --xcode 26.1.1` |
| APIおよびMCP `create_sandbox` | `"xcode_version": "26.1.1"` |
| Amp用Tuist Macプラグイン | `xcode`を指定した`tuist_mac_start` |
| Amp orbs | Orbタイプ `macos-xcode-26-1-1`（<.localized_link href="/guides/features/sandboxes/amp#xcode">Amp</.localized_link>を参照) |
| Claude CodeとClaude Managed Agents | 環境の`xcode_version`、またはManaged Agentsセッションごと（<.localized_link href="/guides/features/sandboxes/claude#xcode">Claude</.localized_link>を参照）) |
| Gemini Managed Agents | 環境の`xcode_version`（<.localized_link href="/guides/features/sandboxes/gemini#connect">Gemini</.localized_link>を参照) |

- **バージョンが指定されていない場合**, Macは、ランナープロファイルと同様に、デフォルトのリリース上のデフォルトのXcode、またはそのリポジトリのXcodeを取得します [固定している](#repository-toolchain) Xcodeを取得します。
- **Tuistが提供していないバージョンは拒否され、**, エラーで選択可能なバージョンが一覧表示されるため、現在利用可能なバージョンを確認できます。
- **Tuistはリポジトリの`.xcode-version`を読み取りません。.** バージョンはあなた、またはMacを要求するエージェントが選択するか、リポジトリがその [`tuist.toml`](#repository-toolchain)。MCPツールとTuist Macプラグインは、エージェントにプロジェクトが固定しているバージョンに一致させるよう指示します。
- **サンドボックスは作成後、Xcodeのバージョンを保持し続けます。** 別のXcodeでビルドするには、新しいサンドボックスを作成します。`xcodebuild -version`でMacが実行しているXcodeを確認できます。

### macOSバージョンの選択 {#macos-version}

Xcodeは複数のmacOSリリースで提供される場合があるため、XcodeだけではMacが実行するmacOSは決まりません。リリースは`os_version`で選択します。 (CLIの`--os`）、ランナープロファイルの命名規則に従って、例えばmacOS 26 Tahoeなら`macos-26`、macOS 27 Golden Gateなら`macos-27`のように指定します。

| 対象 | 方法 |
| --- | --- |
| CLI | `tuist sandbox create --xcode 27.2 --os macos-26` |
| APIおよびMCP `create_sandbox` | `"xcode_version": "27.2", "os_version": "macos-26"` |
| リポジトリのMacとプリビルド | その`os` [`tuist.toml`](#repository-toolchain) |

- **リリースが指定されていない場合**, Macは、そのXcodeを提供している場合はデフォルトのリリースを実行し、そうでない場合はそのXcodeを提供する唯一のリリースを実行します。
- **Tuistが提供していないペアは拒否され、**, また、エラーは各リリースとそれが実行するXcodeを、 [上記の表](#xcode) のように一覧表示します。
- **サンドボックスは作成後、macOSのバージョンを保持し続けます。** `sw_vers`でMacが実行しているバージョンを確認できます。

## ネットワークアクセスの制限 {#egress}

Linuxサンドボックスはデフォルトでインターネットにアクセスできます。アクセス先を制限するには、エグレス許可リストを指定します。IPv4アドレスまたはCIDR、およびドメインを指定できます。空の許可リストはTuistのみを許可し、それ以外はすべて拒否されます。ただし、以下の [制限事項](#egress-limits) があります。

| タスク | CLI | API | MCP |
| --- | --- | --- | --- |
| 許可リストを指定してサンドボックスを作成する | `tuist sandbox create --egress-allow api.github.com --egress-allow '*.githubusercontent.com' --egress-allow 203.0.113.0/24`、または `--no-internet` | `POST .../sandboxes` に `"egress": {"domains": ["api.github.com", "*.githubusercontent.com"], "cidrs": ["203.0.113.0/24"]}` または `"egress": {}` を指定 | `egress` を指定した `create_sandbox` |
| サンドボックスの許可リストを変更する | `tuist sandbox egress set <sandbox-id> --allow github.com`（または `--no-internet`) | `PUT .../sandboxes/{sandbox_id}/egress` に `{"egress": {...}}` を指定 | `update_sandbox_egress` |
| サンドボックスのインターネットアクセスを開放する | `tuist sandbox egress open <sandbox-id>` | `DELETE .../sandboxes/{sandbox_id}/egress` | `egress: null` を指定した `update_sandbox_egress` |
| アクセス先を確認する | `tuist sandbox egress log <sandbox-id>` (`--since-hours`, `--new`) | `GET .../sandboxes/{sandbox_id}/egress/log` (`since`) | `get_sandbox_egress_log` |

ダッシュボードでは、 **サンドボックス → ネットワーク** 最大30日間の期間で、許可リストを持つアカウント内のすべてのサンドボックスを対象とします。 **概要** タブでは、アカウントの [ポリシー](#egress-policies)の上部に、結果（ブロック、ブロック予定、許可）ごとの時間経過に伴う試行回数をグラフ表示します。 **宛先** タブにはすべての宛先が1ページあたり25件ずつ表示され、それぞれの宛先について、発生したすべての結果（ブロック、ブロック予定、許可）の試行と、その背後にあるサンドボックスが一覧表示されます。これらは検索、結果によるフィルタリング、および並べ替えが可能です。宛先のページには、結果別の試行のグラフと、そこに到達したサンドボックス、および名前の場合は接続先のアドレスとポートが一覧表示されます。その **ネットワーク** タブには、サンドボックスの許可リストと、新しい順に並んだトラフィックのログが表示されます。これらは検索、結果とタイプによるフィルタリング、および並べ替えが可能です。1行は1回のルックアップまたは1回の接続を表します。15秒以内に数百回の通信を行うサンドボックスの場合、繰り返しは1行に集約され、その回数が次のように表示されます。 **×40**. 許可リストを変更するには、CLI、API、またはMCPを使用します。

- **ドメインは完全一致の名称、または `*.` に続くドメイン名です。** `api.github.com`はそのホスト名のみを許可します。`*.githubusercontent.com`は`githubusercontent.com`および`raw.githubusercontent.com`などのサブドメインを許可します。サンドボックスのホストは各接続が要求するサイト名を確認し、自身でそのサイトに接続するため、許可されたドメインによって同じIPアドレスを共有する他のサイトが開放されることはありません。ドメインの許可では、ポート443でのHTTPSとポート80でのHTTPが許可されます。HTTP/3は拒否されるため、クライアントは代わりにTCP経由のHTTPSを使用します。
- **アドレスまたはCIDRを指定すると、その宛先のすべての通信が許可されます。** TuistはIPアドレスへの接続がどのサイトを要求しているかを確認しないため、複数のサイトが同じアドレスで提供されている場合はドメインでの許可を優先してください。
- **それ以外のホスト名とアドレスは拒否されます。** 許可されていないアドレスやサイトへの接続は即座に失敗します。また、許可されていないホスト名のDNS解決は「名前が存在しない」という応答を返すため、そのホスト名がホスト外に漏れることはありません。
- **Tuistは引き続き動作します** サンドボックスは常にTuistサーバーとアカウントのキャッシュにアクセスできるため、許可リストの設定に関わらず `tuist` コマンドとTuistキャッシュは正常に動作します。 [ポートURL](#https-ports) および [SSH](#ssh) ネットワークではなくホストを通じてサンドボックスにアクセスするため、これらも引き続き動作します。
- **変更は即座に適用されます。** 実行中のサンドボックスは数秒以内に新しい許可リストを適用し、許可されなくなった宛先への既存の接続を切断します。以前に許可リストが設定されていなかった場合、または監視モードだった場合は、すべてのWeb接続が閉じられ、再接続されます。一時停止中またはアーカイブ済みのサンドボックスは、再開時に新しい許可リストが適用されます。許可リストの設定は、一時停止、再開、アーカイブの間も保持されます。
- **[スナップショット](#snapshots) 引き継ぎます。** スナップショットから作成されたサンドボックスは、スナップショット取得時のサンドボックスの許可リストを継承します。また、スナップショットからの作成時に独自の許可リストを渡すことはできません。
- **IPv4のみ。** サンドボックスにはIPv6アドレスがありません。許可リストには最大500件のエントリを登録できます。
- **サンドボックスの許可リストの変更やトラフィックログの読み取りには、コマンドの実行と同じアクセス権が必要です。** 詳細は [アクセス](#security-access). ネットワークページでは、引き続きすべてのメンバーにアカウントの宛先とそこに到達したサンドボックスが表示されます。
- **アカウントは1分あたり最大60回の変更を行えます** サンドボックスの許可リストおよび [ポリシー](#egress-policies) 合わせて1日あたり50MBまで許可されており、非常に長い許可リストでもこの範囲に収まります。これを超えると、変更時に待機時間を示す `rate_limited` エラーが発生します。
- **macOSサンドボックスではまだ許可リストに対応していません。**

### 許可リストで防げないこと {#egress-limits}

Tuistは接続が要求するサイト名を読み取りますが、その後の通信内容を復号化しません。そのため、コードが外部にデータを送信する方法がいくつか残されます。

- **許可されたサイトを経由する** `github.com`へのアクセスが許可されている場合、そのコードは認証情報を持つ任意のリポジトリにプッシュできます。
- **許可されたサイトの背後にあるリソースへ** 一部のCDNは、別のサイト名で確立された接続上で、自社の別サイト宛ての暗号化リクエストを処理することがあります。多くのCDNはこれを拒否しますが、その挙動は各CDNの仕様に依存します。
- **許可されたアドレスまたはCIDRの宛先すべて**

許可リストの設定にかかわらず、コードに渡すべきでないシークレット情報はサンドボックス内に配置しないようにしてください。

### 監視モードで許可リストを作成する {#egress-observe}

パッケージマネージャーやビルドツールは、レジストリやそのCDNなど、予想以上に多くのホストにアクセスします。監視モードはそれらを特定します。サンドボックスはインターネットアクセスを維持し、ログには許可リストによってブロックされたであろうものが記録されます。

1. 許可リストまたは `--no-internet` を指定して、`--egress-observe`（APIおよびMCP: `egress` 内の `"mode": "observe"`）でサンドボックスを作成します。または、実行中のサンドボックスを `tuist sandbox egress set <sandbox-id> --observe` で切り替えます。.
2. 作業を一度実行します。
3. `tuist sandbox egress log <sandbox-id>` を実行します。サンドボックスがルックアップした各名前と接続した各アドレスが、`allowed`、, `would block`または`denied`と表示され、到達したすべてを適用する`tuist sandbox egress set`コマンドが出力されます。APIとMCPはこれを`suggested_egress`として返します。.

- **ログは接続自体を記録し、その内容は記録しません。** 名前またはアドレス、ポート、プロトコル、判定、および回数が保持され、送信された内容が保持されることはありません。
- **ログは、許可リストを持つサンドボックス**, （適用または監視中）を対象とし、30日間保持されます。ルックアップと接続は、発生から約15秒後に表示されます。

### 許可リストをポリシーとして再利用する {#egress-policies}

ポリシーは、アカウント内の任意のLinuxサンドボックスで利用可能な名前付き許可リストです。例えば、CI作業に必要なホストを許可する`ci-github`などがあります。1つのポリシーをアカウントのデフォルトとして設定でき、Linuxサンドボックスは作成時に別のポリシーや独自の許可リストを指定しない限り、このデフォルトが適用されます。Claude、Gemini、DevinのセッションおよびAmp OrbのLinuxサンドボックスにも同様に適用されますが、次の場合は [そのエージェント用に別のポリシーを指定した場合](#egress-agents).

| タスク | CLI | API | MCP |
| --- | --- | --- | --- |
| ポリシーを一覧表示する | `tuist sandbox egress policies list` | `GET .../sandboxes/egress-policies` | `list_sandbox_egress_policies` |
| ポリシーを作成する | `tuist sandbox egress policies create ci-github --allow api.github.com --allow '*.githubusercontent.com'` (`--no-internet`, `--observe`, `--default`) | `name` を指定して `POST .../sandboxes/egress-policies`, `egress` および `default` | `create_sandbox_egress_policy` |
| ポリシーを変更する | `tuist sandbox egress policies update ci-github --allow github.com` (`--default`, `--no-default`, `--name`) | `PATCH .../sandboxes/egress-policies/{policy}` | `update_sandbox_egress_policy` |
| ポリシーを削除 | `tuist sandbox egress policies delete ci-github` | `DELETE .../sandboxes/egress-policies/{policy}` | `delete_sandbox_egress_policy` |
| ポリシーを適用してサンドボックスを作成 | `tuist sandbox create --egress-policy ci-github` | `"egress_policy": "ci-github"` を指定した `POST .../sandboxes` | `egress_policy` を指定した `create_sandbox` |
| サンドボックスのポリシーを切り替え | `tuist sandbox egress set <sandbox-id> --policy ci-github` | `{"egress_policy": "ci-github"}` を指定した `PUT .../sandboxes/{sandbox_id}/egress` | `egress_policy` を指定した `update_sandbox_egress` |

ダッシュボードでは、 **サンドボックス → ネットワーク** ポリシーが一覧表示され、管理者はそこでポリシーの作成、編集、削除を行います。その **ネットワーク** タブには、サンドボックスが従うポリシーが表示されます。

- **サンドボックスはポリシーを適用されると、そのルールをコピーします。** ポリシーを編集しても、その後に作成または切り替えられたサンドボックスにのみ変更が適用されるため、実行中の処理が影響を受けることはありません。ポリシーを削除しても、そのポリシーを使用していたサンドボックスは既存のルールを維持します。
- **スナップショットはポリシーに従います。** ポリシーに従っていたサンドボックスのスナップショットから作成されたサンドボックスは、作成時のポリシーのルールを引き継ぎます。ポリシーが削除された後は、スナップショットにコピーされたルールが使用されます。
- **サンドボックス独自のルールを設定すると、ポリシーとのリンクが解除されます。** サンドボックスの許可リストを直接変更すると、ポリシーに従わなくなります。
- **ポリシーの作成、変更、削除は管理者のみが行えます。** メンバーはポリシーの一覧を表示し、自分のサンドボックスに適用できます。名前は小文字、数字、ハイフンのみで構成され、1つのアカウントで最大100個のポリシーを保持できます。
- **`"egress": null` を指定するとインターネットアクセスが** APIでの作成時に無効に保たれ、アカウントにデフォルトポリシーが設定されていても適用されません。macOSサンドボックスはデフォルトポリシーに従いません。

### エージェントセッションのポリシー {#egress-agents}

接続する各エージェントは、新規セッションのLinuxサンドボックスに対して独自のポリシーを設定できます。管理者は **設定 → 連携**, で、各ClaudeまたはGemini環境の横、Devin、またはAmpのOrbプロバイダー配下から選択します。Claude Code環境の場合は、`PATCH .../sandboxes/agent-environments/{agent_environment_id}`を使用して`egress_policy_id`を設定します。独自のポリシーを持たないエージェントにはアカウントのデフォルトが適用され、設定していたポリシーを削除した場合も同様です。

セッションはポリシーの設定に関わらず、常にTuistおよび各エージェントが必要とするホストにアクセスできます。

| エージェント | 常に許可 |
| --- | --- |
| Claude Code | `api.anthropic.com`（Gitトラフィックもここを経由します） |
| Claude Managed Agents | `api.anthropic.com`、およびセッションでGitHubリポジトリを指定している場合は`github.com` |
| Gemini Managed Agents | `generativelanguage.googleapis.com` |
| Devin | `*.devin.ai`およびDevinがセッションに割り当てるゲートウェイ |
| Amp orbs | `ampcode.com`, `tunnel.ampcode.com`, `static.ampcode.com` および `github.com` |

- **`github.com`はGitHub全体を指します**, セッション対象のリポジトリだけでなく、そこにアクセスできるエージェントは、権限を持つ他のリポジトリにもプッシュできる可能性があります。
- **それ以外はすべてポリシーに含める必要があります**, パッケージレジストリや別のGitホストなどです。 [監視モード](#egress-observe) を使用して、ポリシーを適用する前にセッションのアクセス先を確認できます。
- **Devinは独自のポリシーを設定できます。** セッションの<.localized_link href="/guides/features/sandboxes/devin#network-policy">Devinネットワークポリシー</.localized_link>が設定したポリシーよりも優先されます。
- **既存のセッションは従来のルールを維持します。** 変更はそれ以降に開始されるセッションに適用されます。リポジトリのスナップショットを準備するセットアップスクリプトとプリビルドは、ポリシーなしで実行されます。

## 永続サンドボックス {#persistent}

永続サンドボックスは、保持し続けるLinuxマシンです。有効期限はなく、使用されていない間はスリープし、再び使用する際に起動します。長期間利用する開発環境や、数日間にわたって同じマシンに再接続するエージェント（<.localized_link href="/guides/features/sandboxes/t3-code">T3 Code</.localized_link>など）に使用します。.

| タスク | CLI | API | MCP |
| --- | --- | --- | --- |
| 作成する | `tuist sandbox create --persistent` | `POST /api/accounts/{account_handle}/sandboxes` に `{"persistent": true}` を指定 | `create_sandbox` に `persistent: true` を指定 |
| 1ヶ月スリープ後に削除する | `tuist sandbox create --persistent --retention-days 30` | `{"persistent": true, "retention_days": 30}` | `create_sandbox` に `persistent: true, retention_days: 30` を指定 |
| スリープ状態を維持したままサーバーを実行する | `tuist sandbox exec <sandbox-id> --background -- <command>` | `POST .../sandboxes/{sandbox_id}/commands` に `{"background": true}` を指定 | `background: true` を指定した `start_sandbox_command` |
| URLが開かれたときにウェイクする | `tuist sandbox expose <sandbox-id> <port> --wake` | `PUT .../sandboxes/{sandbox_id}/ports/{port}?wake=true` | `wake: true` を指定した `expose_sandbox_port` |

- **アイドル時にスリープする** 実行中のコマンド、exec、SSHセッションがない場合、他のサンドボックスと同様に一時停止します。数時間一時停止した後、ファイルと（可能な場合は）メモリがオブジェクトストレージに移動するため、スリープ中にホストのディスクを占有しません。
- **任意のコマンドで起動する** 一時停止中のものは1秒以内に再開します。ストレージでスリープしているものは、空きのある任意のホストで復元され、中央値で約15秒、90パーセンタイルで約45秒かかります。メモリが保存されていた場合は実行中のプロセスを維持し、そうでない場合はファイルとともに起動します。
- **バックグラウンドコマンドではサンドボックスをウェイク状態に保ちません。** 開発サーバーやエージェントのサーバーなどの長寿命サーバーを `background: true` で起動します。タイムアウトはなく、24時間の制限でキャンセルされることもなく、サンドボックスがスリープするのを妨げることもありません。プロセスはサンドボックスとともにスリープし、メモリが保存されていれば、ウェイク時に再開されます。Tuistの認証情報は付与されないため、アカウントのキャッシュを使用することはできません。バックグラウンドコマンドは永続サンドボックス専用であり、`timeout_ms` は受け付けません。.
- **公開されたポートでウェイクできます。** `wake=true` でポートを公開すると、そのURLへのリクエストはスリープ中であることを返す代わりにサンドボックスをウェイクします。リクエストは、サンドボックスが再開または復元されるまで待機します。サンドボックスがウェイクしたときにアプリケーションが実行されているように、バックグラウンドコマンドと組み合わせます。URLにアクセスできるユーザーは誰でもサンドボックスをウェイクでき、ポートが公開されている場合はインターネット上の誰でもアクセス可能です。実行中の時間に対して課金されます。
- **非アクティブでも削除されない**, `retention_days` を作成時に設定しない限り、削除されるのはユーザーが手動で削除するかアカウントを削除した時のみです。設定した場合は、その日数だけスリープ状態が続いた後に削除されます。エラーが発生したものは 30 日後に削除されます。
- **1回の稼働は最大24時間** 一時停止せずに24時間稼働し続けた永続サンドボックスは、コマンドがキャンセルされ、Amp Orbと同様にファイルとともに一時停止します。次のコマンドで起動します。
- **1週間使用していない場合はさらに遠くでスリープする** 7日間スリープした後、アーカイブは冗長コピーを含むオブジェクトストレージに移動され、起動にやや時間がかかる場合があります。
- **有効期限はない**, そのため、`lifetime_seconds` は不要で、延長するものもありません。コマンドはそれぞれ独自のタイムアウトを保持します。
- **Linuxのみ** Macのメモリは保存したホストでのみ復元可能なため、macOSサンドボックスは有効期限を保持します。
- **スリープ中のストレージに対して課金される** 詳細は [料金](#pricing).

## スナップショット {#snapshots}

スナップショットはサンドボックスのファイルを保存するため、それらから開始する新しいサンドボックスを作成できます。プロジェクトを一度セットアップし、各エージェントタスクにその新しいコピーを与えます。サンドボックスのディスクを保持しますが、メモリは保持しないため、新しいサンドボックス内のプロセスは最初から開始されます。

| タスク | CLI | API | MCP |
| --- | --- | --- | --- |
| サンドボックスのスナップショットを作成 | `tuist sandbox snapshots create <sandbox-id>` (`--name`, `--expires-in-hours`) | `POST /api/accounts/{account_handle}/sandboxes/{sandbox_id}/snapshots`。オプションで`name`と`expires_in_seconds`を指定します | `create_sandbox_snapshot` |
| スナップショットからサンドボックスを作成 | `tuist sandbox create --snapshot <snapshot-id>` | `{"snapshot_id": "<id>"}`を指定して`POST /api/accounts/{account_handle}/sandboxes`を実行します | `snapshot_id` を指定して `create_sandbox` |
| スナップショットの一覧または詳細を表示 | `tuist sandbox snapshots list`, `show <snapshot-id>` | `GET .../sandboxes/snapshots`, `GET .../sandboxes/snapshots/{snapshot_id}` | `list_sandbox_snapshots`, `get_sandbox_snapshot` |
| スナップショットを削除 | `tuist sandbox snapshots delete <snapshot-id> --yes` | `DELETE .../sandboxes/snapshots/{snapshot_id}` | `delete_sandbox_snapshot` |

- **サンドボックスは動作を続けます。** 実行中のLinuxサンドボックスは、ディスクの保存中に一時的に一時停止され、プロセスは継続されます。実行中のMacは再起動されるため、プロセスは停止します。
- **サンドボックスの実行ホストにスナップショットが保存されます。** そのホストのディスク容量が不足している場合、サーバーは最大25秒かけて空き領域を確保します。それでも空き領域がない場合、リクエストは `host_disk_full` で失敗し、サンドボックスは変更されません。数分後に再試行してください。
- **新しいサンドボックスは、スナップショットのプラットフォーム、イメージ、ディスクサイズ、および [エグレス許可リスト](#egress).** そのshapeとlifetimeは引き続き選択できます。
- **スナップショットから作成されたサンドボックスには、常にすべてのファイルが含まれています。** スナップショットのステータスは、ストレージにアップロードされるまで（通常は数分以内）`saving` となり、どのホストでも復元可能になると `ready` になります。`saving` 中は、保存を行ったホストからのみ利用可能です。そのホストに空き容量がない場合、作成は最大25秒待機した後に `snapshot_host_busy` で失敗します。新しいスナップショットから複数のサンドボックスを作成する場合は、`ready` になるまで待機してください。その他の失敗は `snapshot_restore_failed` として返されます。いずれの失敗の場合も、代わりに空のサンドボックスが作成されることはありません。
- **スナップショットはデフォルトで1週間保持されます。** `expires_in_seconds`を設定して、1時間から30日の間保持します。1つのアカウントは最大20個のスナップショットを保持できます。
- **CLI、API、またはMCPで作成したサンドボックスのみスナップショットを作成できます**, 。これは、それらの中でコマンドを実行できるユーザーによって行われます。スナップショットからサンドボックスを作成するルールは、スナップショットが取得されたサンドボックスの内部にアクセスするのと同じルールに従います。これには、 [作成者のみのアクセス](#creator-only).

## 料金 {#pricing}

サンドボックスの課金は稼働中のみです。一時停止中およびアーカイブされたサンドボックスとそのディスクは無料ですが、 [永続サンドボックス](#persistent) がストレージでスリープしている場合は除きます。スナップショットは現在無料です。

- **macOS**: $1分あたり0.05ドル。これはmacOSランナーの1分あたりの料金と同じで、サンドボックスのシェイプによらず適用されます。1つのMacでホストできるサンドボックスは最大2つであるため、小さいシェイプでも料金は同じです。
- **Linux**: Linuxランナーのレートカードに基づいて課金され、vCPU時間あたり0.048ドル、メモリGiB時間あたり0.006ドルです。Linuxサンドボックスは使用したCPUに対して課金されますが、その [保証](#guaranteed-cpu)、およびそのシェイプのメモリに対して課金されます。VMがより多くのメモリを保持している場合はそれ以上となります。2 vCPU / 8 GiBの1時間は、2 vCPU / 8 GBのLinuxランナーの1時間と同じ0.144ドルです。
- **<.localized_link href="/guides/features/simulators">クラウドシミュレーターとエミュレーター</.localized_link>**: $各iOSシミュレーターまたはAndroidエミュレーターに対して、起動から削除まで1分あたり0.02が課金されます。それが実行されるMacまたはLinuxマシンは課金されません。iOSシミュレーターの1分間は無料のmacOS分0.4分を消費するため、無料のmacOS分100分でシミュレーター250分をカバーできます。エミュレーターの1分間は、無料のLinux分を等価で消費します。「使用量」ページでは、シミュレーターが専用のカードに表示されます。
- **永続サンドボックスのストレージ**: ストレージでスリープしている [あなたの永続サンドボックス](#persistent) のアーカイブは合計10 GiBまで無料であり、それ以降は保存サイズに応じて1 GiB月あたり$0.03課金されます。20 GiBのスリープ中のサンドボックス2つを1ヶ月間保持した場合、(40 − 10) × $0.03 = $0.90となります。

サンドボックスは、アカウントの無料の月間<.localized_link href="/guides/features/runners">ランナー</.localized_link>利用枠（macOS 100分、Linux 2,500分）をランナーと共有します。Macでの1分は、無料のmacOS利用枠を1分消費します。Linuxの利用量は、1分あたり0.0024ドルの換算で、無料のLinux利用枠を消費します。サンドボックスの利用量は、請求書にランナーのコンピュートとして表示され、アカウントの「使用量」ページに月ごとに示されます。

無料アカウントが利用枠を使い切ると、Tuistは次回の使用量チェック時に実行中のコマンドをキャンセルし、サンドボックスを一時停止します。一時停止中のサンドボックスは、通常の [保持期間](#security-retention)。翌月、またはアップグレード後にサンドボックスを再作成して再開できます。

tuist.devでは、無料枠は1人につき1アカウントに限定されています。認証済みのAmpクリエイターは、UTC暦月ごとに、その月で最初にOrbを実行した1つのTuistアカウントでのみ、Orbsを無料で実行できます。その月に他の無料アカウントで実行されたOrbは一時停止され、新規作成や再開はできなくなります。有料アカウントおよび有効なランナートライアルは制限の対象外です。他のアカウントを使用する必要がある場合は、そのアカウントをアップグレードするか、サポートに連絡して請求内容の確認を依頼してください。

各アカウントでは、1分間に最大10個のサンドボックスを作成できます。 [お問い合わせ](mailto:contact@tuist.dev) より高い制限が必要な場合

## メンバーごとのサンドボックス制限 {#member-limit}

組織のサンドボックス制限は、すべてのメンバーの合計に適用されます。1人のメンバーがすべてを使い切らないようにするため、組織管理者は各メンバーが同時に実行できるサンドボックス数にも上限を設定できます。

- **ダッシュボード**: 設定 → サンドボックス。オンにする **メンバーごとの実行中サンドボックスの制限**, 数値を入力して保存します。
- **CLI**: `tuist sandbox settings update --member-limit on --running-per-member 2`. `tuist sandbox settings` で現在の設定を確認できます。
- **APIとMCP**: `member_limit_enabled` と `running_sandboxes_per_member` を指定した `PATCH /api/accounts/{account_handle}/sandboxes/settings`、または `update_sandbox_settings` ツールを使用します。

この制限はLinuxサンドボックスとMacを合算してカウントします。一時停止中およびアーカイブ済みのサンドボックスはカウントされないため、制限に達したメンバーは1つを一時停止または削除して別のものを起動できます。サンドボックスは、ダッシュボード、CLI、APIまたはMCP、Tuistが開始したエージェントセッション、または確認済みメールがアカウントと一致するAmp Orbを通じて、それを作成したメンバーに対してカウントされます。AmpはOrbの開始後約1分経たないと誰が開始したかをTuistに伝えないため、それまで作成者が不明なOrbは1人のメンバーの制限を共有します。起動できないOrbは、組織の制限に達した場合と同様に、空きが出るまで待機します。アカウントトークンで作成されたサンドボックスとClaude Codeセッションはメンバーに紐付けられないため、それらには組織の制限のみが適用されます。制限に達したメンバーには `member_limit` エラーが発生します。制限をオフにすると、その数は次回まで保持されます。

この制限は、各メンバーが同時に実行できるサンドボックスの数を上限とするものです。1ヶ月あたりの支出上限を設定するものではなく、組織全体で1つのアカウントとして支払われます。

## サンドボックスへのアクセスを作成者のみに制限 {#creator-only}

デフォルトでは、組織のメンバーは誰でも組織内の任意のサンドボックスでコマンドを実行できます。組織管理者は、このアクセスを各サンドボックスの作成者のみに制限できます。

- **ダッシュボード**: 設定 → サンドボックス。オンにする **サンドボックスへのアクセスを作成者のみに制限**.
- **CLI**: `tuist sandbox settings update --creator-only on`.
- **APIとMCP**: `creator_only_access` を指定した `PATCH /api/accounts/{account_handle}/sandboxes/settings`、または `update_sandbox_settings` ツール。

この設定が有効な間、サンドボックスを作成したユーザーのみが、コマンドの実行、ファイルの読み書き、ポートの転送や公開、ターミナルを開く、シミュレーターの使用、およびその [許可リスト](#egress) 、CLI、API、MCPのいずれを経由する場合でも、トラフィックログの読み取りが可能です。これには管理者も含まれます。メンバーと管理者は引き続きすべてのサンドボックスの一覧表示、確認、一時停止、再開、アーカイブ、削除を行えますが、他のユーザーが作成したサンドボックスの内部にアクセスすることはできません。アカウントトークンを使用して作成されたサンドボックスには、同じトークンを使用する場合にのみアクセスできます。トークンが記録される前に作成されたサンドボックス、およびAmp orbやClaude Codeセッションが独自の認証情報で作成したサンドボックスには作成者が記録されないため、この設定が有効な間は誰も内部にアクセスできません。インテグレーションを提供するサンドボックスは独自のルールを維持します。管理者のみが内部にアクセスできます。拒否されたリクエストには`forbidden`エラーが返されます。

## セットアップ時間と総コストの測定 {#measure-value}

1つのリポジトリとその通常のビルドまたはテストコマンドから始めます。互換性のある共有キャッシュの有効化や、 [準備済みのMac](#ready-macs)の準備など、1つの変更の前後で、同じコミット、ツールチェーン、マシンシェイプ、コマンドを比較します。以下のケースを個別に記録します。

- **リポジトリスナップショットのない新しいサンドボックス:** キャパシティの待ち時間、ブート、チェックアウト、セットアップ、コンパイルを含む、リクエストから最初のビルド成功までの時間。
- **一致するリポジトリスナップショットを持つ新しいMac:** 同じエンドツーエンドの時間に、スナップショットのコミットと準備のコストを加えたもの。スナップショットがない場合は、代わりに初回使用のパスをたどります。
- **再開されたセッション:** 保持されたファイルとビルド成果物を使用した、再開からビルド成功までの時間。これはコールドスタートの結果ではありません。
- **既存のセッションでのソース変更:** 代表的な編集後の同期およびビルド時間。観察されたキャッシュヒット、キャッシュミス、および転送（利用可能な場合）を含みます。

各ケースを繰り返し、サンプル数、中央値、観測された最遅時間（失敗やキャパシティ拒否を含む）を記録します。スナップショットの状態とキャッシュの状態を明示的に維持します。保持されたビルド成果物、復元されたスナップショットの出力、リモートキャッシュからのダウンロードは、それぞれ異なる形式の再利用です。高速な再ビルドが、高速な初回ビルドを保証するものではありません。

実行中のサンドボックスの使用量、プリビルド、キャッシュトラフィック、および残りのCI料金を含む、同じワークロードの総料金を比較します。 [請求規約](#pricing) とアカウントの「使用量」ページを参照してください。Linux CPU保証は請求の下限でもあります。一時停止中のサンドボックスには実行中のコンピューティング料金は発生しませんが、これだけでは総請求額が安くなるわけではありません。<.localized_link href="/guides/features/cache">キャッシュガイド</.localized_link>からビルドシステム固有の前提条件を維持してください。LinuxまたはmacOS VMであっても、ツールチェーン間の機能同等性が保証されるわけではありません。

## セキュリティ {#security}

### 分離 {#security-isolation}

- 各サンドボックスは独自のカーネルを持つ独立した仮想マシンです。サンドボックス間でファイルシステム、メモリ、プロセスを共有することはありません。また、CIジョブとも共有しません。
- サンドボックスはTuistが管理する専用マシン、つまり<.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>と同じフリート上で実行されます。.
- サンドボックスは、あなたまたはアカウントの [デフォルトポリシー](#egress-policies) を適用しない限り、 [エグレス許可リスト](#egress)を指定します。これにより、Linuxサンドボックスのアクセス先は指定したアドレスとドメイン、またはTuistのみに制限されます。ただし、許可リストには [制限事項](#egress-limits)があるため、エージェントがそこからアクセスできるリソースは、CIジョブからのアクセスと同様に厳重に管理してください。
- サンドボックスは、相互間、実行されているホスト、またはTuistの内部サービスにはアクセスできません。

### 暗号化 {#security-encryption}

- **転送中:** CLI、API、またはMCP経由でサンドボックスに送受信するすべてのデータは、TLS経由で転送されます。
- **ディスクとメモリ:** LinuxおよびmacOSでは、サンドボックスのディスクと一時停止中のサンドボックスのメモリは、各マシン上の暗号化されたボリュームに保存されます。各マシンは独自のキーを持ち、マシンの起動時にTuistのサーバーからそのキーがリリースされます。
- **Linuxのアーカイブとスナップショット** は、アップロード前にマシン上でアカウント用のキーによって暗号化されるため、保存先に関わらず暗号化された状態が保たれます。
- **macOSのアーカイブとスナップショット** は、ストレージ自体の暗号化設定に従います。Linuxと同様、アカウント用のキーも今後提供される予定です。
- **統合認証情報**, AmpプロバイダートークンやClaude、Geminiの環境キーなどは、暗号化されて保存され、二度と表示されることはありません。

アカウントがアーティファクトを独自のS3バケットに保存している場合、サンドボックスのアーカイブも同様に暗号化されてそこに保存され、さらにそのバケット独自の設定が適用されます。

### データ保持 {#security-retention}

- **コマンドの記録** （コマンド、その作業ディレクトリ、ステータス、終了コード）は、完了後7日間保持されます。Tuistはコマンドに渡した環境変数を保存しません。
- **コマンドのstdin、stdout、stderr** はサンドボックス独自のディスクに保持され、サンドボックスの削除時に一緒に削除されます。
- **30 日間一時停止またはエラー状態が続いたサンドボックスは削除されます**, ディスクとアーカイブとともに [永続サンドボックス](#persistent) スリープ状態のものは、期間の長さに関係なく、ユーザーが削除するまで保持されます。エラーが発生したものは 30 日後に削除されます。Amp orb は Amp のルールに従います。Linux orb は Amp によって削除されるまで保持され、macOS orb は 7 日後に削除されます。
- **スナップショットはデフォルトで1週間保持されます。** 詳細は [スナップショット](#snapshots).
- **サンドボックスを削除すると、そのディスク、メモリ、アーカイブも削除されます。** 不要になったサンドボックスは削除して、保持しているデータを早めに削除してください。

### アクセス {#security-access}

- サンドボックスはアカウントに属しており、管理者が [アクセスを作成者のみに制限しない限り](#creator-only)アカウントトークンがコマンドを実行したり出力を読み取ったりするには、`account:sandboxes:write` スコープが必要です。
- Amp orbやClaude Codeセッションなどのインテグレーションを提供するサンドボックスは、そのセッションの作業内容と認証情報を保持します。メンバーはそれらの確認、一時停止、再開、アーカイブ、削除を行えますが、コマンドの実行、ファイルのアップロード、およびその [許可リスト](#egress) 、トラフィックログの読み取りを行えます。インテグレーションを接続できるのは管理者のみです。インテグレーションからのセッションは、そのインテグレーションが接続されているアカウントのサンドボックスにのみアクセスできます。
- インフラストラクチャへのアクセス権を持つ少数のTuistエンジニアが、サービスの運用中または問題の調査中にサンドボックスのデータにアクセスする場合があります。

脆弱性を報告するには、 [incidents@tuist.dev](mailto:incidents@tuist.dev) にメールしてください。その他のセキュリティに関する質問は、 [contact@tuist.dev](mailto:contact@tuist.dev).
