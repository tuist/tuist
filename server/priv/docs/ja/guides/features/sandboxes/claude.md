---
{
  "title": "Claude",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Tuist Sandboxes（Linux または macOS）上で、Claude Managed Agents セッションおよび Claude Code クラウドセッション（claude.ai、デスクトップおよびモバイルアプリ、claude --cloud）を実行できます。"
}
---
# Claude {#claude}

AnthropicがClaudeのエージェントループを実行し、 *セルフホスト環境* がClaudeのツールの実行場所を決定します。これをTuistに接続すると、その中のすべてのセッションは、LinuxまたはmacOS上で独自のTuist <.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link>を得ます。Tuistはそれらの環境に必要なワーカーとランナーを実行するため、お客様側で何かをホストする必要はありません。

環境には2種類あり、それぞれClaudeの製品に対応しています。

- **[Claude Managed Agents](#managed-agents)**: セッションは、Claude APIまたはTuistのagent-sessions APIで開始します。環境（`env_…`）は [Claude Console](https://platform.claude.com/environments)で作成し、各セッションでLinuxまたはmacOSを選択できます。
- **[Claude Code](#claude-code)**: クラウドセッションは、開発者がclaude.ai、Claudeデスクトップおよびモバイルアプリ、および `claude --cloud` から開始します。Claude TeamまたはEnterpriseのオーナーがclaude.aiの管理設定で各プラットフォーム用に1つずつ環境（`ccpool_…`）を作成し、開発者は環境を選択することでLinuxまたはmacOSを選びます。

どちらも、アカウント管理者によってTuist APIを通じて接続されます。`tuist auth login` で認証を行い、次に以下の手順を実行します。

```bash
export TUIST_TOKEN=$(tuist auth token)
```

## Claude Managed Agents {#managed-agents}

### 環境を接続する {#managed-agents-connect}

アカウントの **設定 → 統合 → Claude**. フォームでは、セルフホスト環境と、Tuistがセッションを開始する際に使用する認証情報を求めます。

1. **環境を作成します。** Claude Consoleの [Environments](https://platform.claude.com/environments) ページでセルフホスト環境を作成し、それを開いて **環境キーを生成**. AnthropicはConsoleでのみ環境キーを生成します。
2. **認証情報を選択** フォームの上部にあるセレクターで選択します（下記参照）。
3. **環境IDとキーを貼り付け** 、環境のサンドボックスのプラットフォームとシェイプを選択します。

Tuistは何かを保存する前に認証情報を使用して環境を取得するため、誤った認証情報、ID、またはワークスペースが指定されるとフォームでエラーになります。キーは暗号化して保存され、再度表示されることはありません。1分以内に、Tuistは環境のセッションの提供を開始します。シェイプについては <.localized_link href="/guides/features/sandboxes#platforms">Linux and macOS</.localized_link> を参照してください。

#### APIキーを使用 {#managed-agents-connect-api-key}

デフォルトであり、サンドボックスを最も簡単に試す方法です。環境のワークスペースで開発者ロールを持つAPIキーを貼り付けます。統合機能はAPIキーを使用する環境にマークを付けます。本番で使用する前に、Tuistに長期キーを保持させないよう、代わりにフェデレーションIDで接続してください。

#### フェデレーションIDを使用 {#managed-agents-connect-federated}

TuistはAnthropicの [ワークロードIDフェデレーション](https://platform.claude.com/docs/en/manage-claude/workload-identity-federation)、Anthropic APIキーを渡す必要がなくなります。Anthropic組織の管理者ロールが必要です。

1. **Tuistを信頼する。** フォームにはアカウントのIssuer URLとSubjectプレフィックスが表示されます。Claude Consoleで [Workload identity](https://platform.claude.com/settings/workload-identity-federation)をクリックし、 **Connect workload**, 選択 **Custom OIDC**, スコープ`workspace:developer`で入力します。ウィザードが作成するサービスアカウントを環境のワークスペースに追加します。
2. **IDを入力します。** 組織IDは **Settings → Organization** 、ワークスペースIDは **Settings → Workspaces**. 「Connect workload」が完了すると、サービスアカウントとフェデレーションルールのIDが表示され、「Workload identity」のルールページにも再度表示されます。これらは秘密情報ではありません。AnthropicがTuistのトークンを拒否した場合、コンソールの [認証履歴](https://platform.claude.com/settings/workload-identity-federation?tab=history) に理由が表示されます。

#### APIを使用する {#managed-agents-connect-api}

自動化から接続するには、 [Claude Console](https://platform.claude.com/environments)でセルフホスト環境を作成し、キーを生成して、その両方をTuistに送信します。

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "anthropic_environment_id": "env_...",
    "environment_key": "<environment key>"
  }'
```

TuistのAPIを通じてセッションを開始するには、4つのフェデレーションID（ [APIキーなしで接続する](#managed-agents-federation)を参照）または`anthropic_api_key`のいずれかも送信します。`"platform": "darwin"`を渡さない限り、環境はLinuxで実行されます。; `vcpus`, `memory_mb`と`workspace_gb`はサンドボックスのスペックを変更し、`xcode_version`は [Xcode](#xcode) のmacOSサンドボックスのバージョンを変更します。

### セッションを開始する {#managed-agents-sessions}

各セッションは、セッションから別のプラットフォームが指定されない限り、環境のプラットフォームで実行されます。

**Claude APIを使用する**, 環境のIDを使用して通常通りセッションを作成し、セッションのメタデータ内の`tuist_platform`を`macos`または`linux`に設定します。:

```bash
curl https://api.anthropic.com/v1/sessions \
  -H "x-api-key: $ANTHROPIC_API_KEY" \
  -H "anthropic-version: 2023-06-01" \
  -H "anthropic-beta: managed-agents-2026-04-01" \
  -H "content-type: application/json" \
  -d '{
    "agent": "agent_...",
    "environment_id": "env_...",
    "metadata": {
      "tuist_platform": "macos",
      "repository_url": "https://github.com/my-org/my-app"
    }
  }'
```

`repository_url`、およびオプションで`repository_ref`（ブランチまたはコミット）を指定すると、エージェントの最初のターン前にTuistがパブリックリポジトリをサンドボックスにクローンします。

**Tuistのagent-sessions APIを使用する**, Tuistがエージェントとセッションを自動的に作成し、Tuistアカウントに接続されているプライベートGitHubリポジトリをクローンします。

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-sessions" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "prompt": "Fix the failing snapshot tests",
    "platform": "darwin",
    "repository_url": "https://github.com/my-org/my-app",
    "repository_ref": "main"
  }'
```

アカウントに複数の環境がある場合は、`agent_environment_id`を渡します。`GET /agent-sessions/{id}/events`でセッションを追跡し、`POST /agent-sessions/{id}/messages`で返信し、`POST /agent-sessions/{id}/archive`で終了できます。.

リポジトリはLinuxでは`/workspace`に、macOSでは`/Users/runner/work`にチェックアウトされます。セッションのサンドボックスは、エージェントがターンを完了すると一時停止し、次のメッセージで再開されます。

### セッションのXcodeを選択する {#managed-agents-xcode}

セッションのMacはClaudeがツールを実行する前に起動するため、Claudeが自分でXcodeを選択することはできません。セッションを作成する人が、macOSを選択するのと同じ方法でXcodeを選択します。Tuistは、設定されている以下のうち最初のものを使用します。

1. Tuistのagent-sessions APIで`platform`の隣にある`xcode_version`。Tuistが提供していないバージョンを指定してセッションを作成すると拒否され、選択可能なバージョンのリストが表示されます。
2. Claude APIでセッションを作成する際のセッションメタデータ内の`tuist_xcode_version`:

   ```json
   "metadata": { "tuist_platform": "macos", "tuist_xcode_version": "26.1.1" }
   ```

3. セッションが環境のプラットフォームで実行される場合の、環境の`xcode_version`。
4. デフォルトのXcode。

プラットフォームが指定されていないXcodeはmacOSを要求します。注意点:

- **セッションは割り当てられたXcodeを維持します。** サンドボックスは一度だけ起動し、その後のメッセージやメタデータの変更では移行しません。別のXcodeを使用する場合は、新しいセッションを使用してください。
- **Tuistは最初のターンが届いたときにメタデータを確認します。** もし`tuist_xcode_version`で指定されたXcodeがTuistで提供されていない場合、Tuistはサンドボックスを起動せずにそのターンを停止し、選択可能なバージョンをログに記録します。セッション作成時にエラーを取得するには、Tuistのagent-sessions APIを使用してください。
- **macOS環境では、Tuistは推測するのではなく待機します。** Tuistが新しいセッションのメタデータを読み取れない場合、環境のXcodeを起動する代わりにターンを保留し、再試行します。

> [!WARNING]
> 環境を所有するClaudeワークスペースでセッションを作成できるユーザーは誰でも、あなたのTuistアカウントでセッションを実行でき、セッションメタデータを使用してmacOSとそのXcodeを要求できます。そのワークスペースへのアクセスは適切に制限してください。

### APIキーなしで接続する {#managed-agents-federation}

ダッシュボードで自動的に設定されます。API経由でもTuistは同じように動作します。各アカウントにはTuist上に独自のOpenID Connect発行者`https://tuist.dev/oidc/accounts/<account id>`があり、Anthropicへの各呼び出しに対して短命なトークンに署名し、それを数分間有効なAnthropicアクセストークンと交換します。あなたの発行者を信頼するフェデレーションルールは、Tuistが他のアカウントのために署名したトークンを受け入れることはありません。

- 各エージェント環境のレスポンスには`federation_issuer_url`と`federation_subject`が含まれます (`account:123:agent-environment:456`)。コンソールのカスタムOIDCウィザードでは、発行者URLと、この環境のみを許可する場合はその正確なサブジェクト、またはアカウントのすべての環境を許可する場合は`account:123:*`を使用します。ダッシュボードのセットアップチェックでは`account:123:setup`というサブジェクトが使用されますが、これはプレフィックスのみで許可されます。スコープには`workspace:developer`を使用してください。.
- 組織、ワークスペース、サービスアカウント、およびルールのIDを`anthropic_organization_id`として送信します, `anthropic_workspace_id`, `anthropic_service_account_id`および`anthropic_federation_rule_id`は、作成時または`PATCH /agent-environments/{id}`で指定します。環境にIDとAPIキーの両方が設定されている場合、Tuistはフェデレーションを使用します。

> [!NOTE]
> Anthropicは、パブリックホスト名からポート443のHTTPS経由で発行者のキーを取得します。セルフホストのTuistサーバーがインターネットから到達できない場合は、 **inline** JWKSソースをコンソールで選択し、サーバーが`<issuer>/jwks.json`で提供するキーセットを貼り付けます。Tuistの署名キーが変更されるたびに再度貼り付けてください。これは、サーバーの`TUIST_SECRET_KEY_TOKENS`（未設定の場合は`TUIST_SECRET_KEY_BASE`）が変更されたときに発生します。

## Claude Code {#claude-code}

Claude Codeのクラウドセッションは、開発者が以下から開始するものです: [claude.ai/code](https://claude.ai/code)、Claudeのデスクトップおよびモバイルアプリ、そして`claude --cloud`です。セッションの実行場所は環境によって選択されるため、提供したいプラットフォームごとに1つの環境を接続します。

### 環境を接続する {#claude-code-connect}

1. Claude組織のオーナーが **セルフホスト環境を許可する** を [クラウド環境](https://claude.ai/admin-settings/cloud-environments) 管理ページで有効にします。これにはTeamまたはEnterpriseプランが必要です。Anthropicの [セルフホスト環境](https://code.claude.com/docs/en/self-hosted-environments) ガイドを参照してください。
2. 同じページで、各プラットフォームのセルフホスト環境を作成します。開発者に表示される名前を付けます。たとえば **Tuist Linux** や **Tuist macOS**. 各環境の`ccpool_…` IDと、一度しか表示されない環境キーをコピーします。
3. 各環境を`kind`を`claude_code`に、プラットフォームを指定してTuistアカウントに接続します:

   ```bash
   curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
     -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
     -d '{
       "kind": "claude_code",
       "platform": "darwin",
       "name": "Tuist macOS",
       "anthropic_environment_id": "ccpool_...",
       "environment_key": "<environment key>"
     }'
   ```

   `"platform": "linux"` と他の環境のIDおよびキーで繰り返します。

1分以内に、環境はセッションを受け取る準備が整います。アイドル状態のセッションはサンドボックスを30分間実行し続けた後、一時停止します。次のメッセージで同じサンドボックスが再開されます。待機時間は `max_idle_seconds` で変更できます（最大3600）。

### LinuxまたはmacOSを選択 {#claude-code-choose}

開発者はクラウドセッションを開始する際に環境、ひいてはプラットフォームを選択します。

- **claude.ai、デスクトップおよびモバイルアプリ:** 選択 **Tuist Linux** または **Tuist macOS** を新しいセッションの環境ピッカーで選択します。
- **Claude Code CLI:** `claude` 内で `/remote-env` を実行し、環境を名前で選択します。その後、`claude --cloud "<task>"` でその環境上で実行されます。単一のセッションに対して選択する場合は、IDを渡します: `claude --cloud "<task>" --environment ccpool_...`.
- **チーム全体またはリポジトリ:** Claude Codeの [設定](https://code.claude.com/docs/en/settings)でデフォルト環境のIDを設定します。たとえば、リポジトリの `.claude/settings.json` などです。:

  ```json
  { "remote": { "defaultEnvironmentId": "ccpool_..." } }
  ```

これらの環境のセッションは、通常通り組織のClaude Codeの使用量を利用し、サンドボックスはTuistアカウントの使用量にカウントされます。

### Xcodeを選択 {#xcode}

各macOS環境は1つの<.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>を起動します。`xcode_version` で指定しない限りこれがデフォルトとなります（例: `"xcode_version": "26.1.1"`）。複数のバージョンを提供するには、それぞれに対して環境を接続し、それにちなんで名前を付けます（例: **Tuist macOS · Xcode 26.1.1**. 開発者は環境を選択することでXcodeを選択します。

環境を別のXcodeに移行するには、それを更新します。

```bash
curl -X PATCH "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments/<id>" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "xcode_version": "27.0" }'
```

新しいセッションは新しいXcodeを使用し、すでにサンドボックスを持つセッションは既存のものを保持します。`null` を指定するとデフォルトに戻ります。これはマネージドエージェント環境にも適用され、そのセッションも [独自に選択できます](#managed-agents-xcode).

### セッション開始とビルドの高速化 {#claude-code-caching}

- **Tuistキャッシュ:** セッションは `TUIST_URL` を取得し、アカウントに同じラックのキャッシュがある場合は `TUIST_CACHE_ENDPOINT` も取得します。セッション内のTuist CLIと `tuist_ex` Mixタスクは、セッションのIDトークンを使用して自動的にサインインします。認証ガイドの<.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Codeセッション</.localized_link>を参照してください。
- **キャッシュされたチェックアウト:** アカウントのTuist GitHubアプリがセッションのリポジトリを読み取れる場合、新しいセッションはTuistランナーが使用するのと同じキャッシュされたチェックアウトから開始されるため、クローンを作成する代わりに不足しているコミットのみをフェッチします。セッションが終了すると、デフォルトブランチの最新コミットのオブジェクトを返却するため、TuistでCIを実行しないリポジトリでもキャッシュされたチェックアウトが最新に保たれます。これを更新するのはGitHubがデフォルトブランチに対してレポートするコミットのみであり、セッション独自のブランチが更新することはありません。これを停止するには、サンドボックスを無効にするか、アプリをアンインストールしてください。
- **macOS:** MacはClaude Codeビルドセッションを各VMと共有するため、新しいセッションでそれをダウンロードする必要はありません。

## 任意のClaude CodeセッションからMacサイドカーを利用する {#remote-mac}

Anthropicがホストする環境でのクラウドセッションなど、Linux上で実行されるClaude Codeセッションは、Macサイドカーとして利用するTuist macOSサンドボックス上で、引き続きAppleプラットフォーム向けコードのビルドとテストを行えます。詳細は<.localized_link href="/guides/features/sandboxes#coding-agents">コーディングエージェント用Macサイドカー</.localized_link>を参照してください。とは異なり、 **Tuist macOS** 環境とは異なり、セッションは独自の環境を保持します。

ある **Tuist Linux** 環境では設定は不要です。Tuist CLIとTuist MCPサーバーはすでにインストールされており、セッションのIDでサインインします。

Anthropicがホストする環境のクラウドセッションの場合:

1. セッションでTuist <.localized_link href="/guides/features/agentic-coding/mcp">MCPサーバー</.localized_link>を利用できるようにします: claude.aiで `https://tuist.dev/mcp` をコネクタとして追加し、セッションに対して有効にするか、リポジトリにコミットされている `.mcp.json` で宣言します。.
2. 環境の [セットアップスクリプトに](https://code.claude.com/docs/en/cloud-environments#setup-scripts)、例えば `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist` でインストールします。.
3. <.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>を `account:sandboxes:write` スコープで作成し、環境の [環境変数](https://code.claude.com/docs/en/cloud-environments#set-environment-variables) として `TUIST_TOKEN` に設定します。環境を使用する誰もがこれを読み取れるため、キャッシュも使用する場合を除き、他のスコープは付与しないでください。Mac上のコマンドが得る<.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">キャッシュアクセス</.localized_link>はトークンが持つスコープの範囲内に限定されるため、Mac上でのビルドでキャッシュを読み書きできるようにするには `ci` を追加します。
4. 環境からTuistにアクセスできるようにします。Anthropicのデフォルトの **Trusted** ネットワークアクセスには `tuist.dev` が含まれていないため、 **Custom**, を選択し、デフォルトのドメインを維持したまま `tuist.dev` を **Allowed domains**. に追加します。CLIはセッションのファイルを `tuist.dev` 経由でMacにアップロードするため、他のドメインは必要ありません。

MacにはTuist CLIがインストールされており、miseでバージョンを固定している場合はプロジェクト独自のバージョンを実行します。Tuist 4.218.0以降では、各コマンドで自動的にアカウントのキャッシュにサインインします。

### Ready Macs {#remote-mac-snapshots}

すべてのエージェントで機能し、優先される<.localized_link href="/guides/features/sandboxes#ready-macs">Ready Macs</.localized_link>用に、`[sandbox.macos]` のセットアップをリポジトリにコミットします。あるいは、 **Tuist Linux** 環境でこれらのMacを事前に準備することもできます。API（`PATCH /api/accounts/{account}/sandboxes/agent-environments/{id}` の `macos_setup_script`）を使用して、そのmacOSセットアップスクリプトを次のように設定します。

```bash
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App -destination 'platform=iOS Simulator,name=iPhone 17'
```

ClaudeがTuistプロジェクトのいずれかに接続されたリポジトリ用のMacを作成すると、`create_sandbox` がリポジトリを取得し、MacはそのリポジトリのXcode用スナップショットからブートします。デフォルトブランチが `~/work/<name>` にクローンされ、そこでスクリプトが実行され、ビルド成果物が配置されます。最初の `tuist sandbox sync` はそのコミットから変更されたファイルのみを送信するため、Xcodeは変更部分のみをリビルドします。リポジトリの最初のMacとXcodeはまっさらな状態でブートし、その後のMacのために、最大1時間、アイドル状態のMacでスナップショットをビルドします。スクリプト、Xcode、またはイメージを変更すると、再度ビルドされます。スナップショットはイメージのシミュレータを保持し、スクリプトが作成したシミュレータは破棄します。また、これらの各Macは実行されるとすぐに、イメージの最新のPro iPhone（Xcode 27.2のiPhone 18 Pro）のブートを開始するため、最初のビルドが終了する頃には準備が整います。スクリプト内でもそのシミュレータ用にビルドを行っておくことで、セッション中のそのシミュレータ向けビルドがスナップショットのものを再利用できます。

タスク完了後、ClaudeがMacを削除します。削除されずに残ったMacはアイドル状態になると一時停止し、30日間一時停止状態が続くと削除されます。このようにして作成されたMacは、他のサンドボックスと同様にTuistアカウントの使用量としてカウントされます。
