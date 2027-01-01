---
{
  "title": "リモートビルド",
  "titleTemplate": ":title · 機能 · ガイド · Tuist",
  "description": "Linuxやクラウドエージェントなど、あらゆるマシンから、コードをプッシュせずにTuistのランナーでアプリをビルドおよびテストします。"
}
---
# リモートビルド {#remote-builds}

リモートビルドは、あなたが自分のマシンにいる間に、アカウントの<.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>のいずれかでビルドまたはテストを実行します。CLIはチェックアウトをそのまま（未コミットの変更を含めて）送信するため、事前にプッシュする必要はありません。その後、ログをターミナルにストリーミングし、クラウドシミュレーターで試すアプリなど、ビルドが生成した成果物を返します。

主な用途:

- **エージェント** Linuxコンテナ内のコーディングエージェントが、Macやツールチェーンを所有せずにコードを変更し、アプリをビルドして試します。
- **ローカルマシンで実行できないビルド** LinuxからiOSアプリをビルドしたり、インストールしていないバージョンのXcodeでビルドしたりできます。
- **マシンの解放** ビルドが別の場所で実行されている間、自分のコンピュータを他の作業に使えるようにします。

<.home_cards>
  <.home_card
    title="Xcode"
    details="Build and test an Apple project on macOS runners with tuist xcodebuild --remote, and install the app on a cloud simulator."
    link="/guides/features/remote-builds/xcode"
/>
  <.home_card
    title="Gradle"
    details="Run Gradle tasks of an Android project on Linux runners with tuist gradle --remote, and get the APK back as a Preview."
    link="/guides/features/remote-builds/gradle"
/>
</.home_cards>

チェックアウトに対して `tuist exec -- npm test` などの他のコマンドを実行する場合は、代わりに<.localized_link href="/guides/features/sandboxes#cli-run-checkout">サンドボックス</.localized_link>を使用してください。

## リモートビルドの実行方法 {#how-it-runs}

各リモートビルドは、アカウントの新しいランナーで実行されるジョブです。

- **クローンではなくソースコードそのもの** CLIは現在のコミットと、未追跡ファイルを含む未コミットの変更のパッチをアップロードします。ランナーはリポジトリをクローンしないため、プライベートリポジトリやローカルマシンにのみ存在するコミットでもビルドできます。アップロードされたソースは、ビルドの約1日後に削除されます。
- **CIのキャッシュ（読み取り専用）** ジョブはCIがTuist Runnersに保持しているキャッシュをアタッチするため、ウォームスタートで開始されます。変更はまだレビューされていないため、キャッシュの読み取りのみを行い、保存は行いません。
- **メンバー限定のプレビュー。** ビルドが生成するプレビューには未コミットの変更が含まれるため、プロジェクトが公開されている場合でも、アクセス権を持つメンバーのみがプレビューを開くことができます。
- **環境セットアップ** リポジトリ内のスクリプトがランナーを準備し、アカウントの [ビルドシークレット](#secrets) がプライベート依存関係へのアクセスを可能にします。

ジョブは最大60分間実行でき、アカウントのRunnersダッシュボードにCIジョブと一緒に表示されます。

## 追跡、デタッチ、キャンセル {#jobs}

ビルドコマンドはジョブが終了するまで追跡し、Ctrl-Cでキャンセルします。`--detach`を渡すと、ジョブをキューに入れてダッシュボードのリンクとジョブIDをすぐに返します。その後、どのマシンからでも追跡または停止できます。

| コマンド | 動作 |
| --- | --- |
| `tuist runner job show <job>` | ジョブのステータスと結果を表示 |
| `tuist runner job logs <job> --follow` | ジョブのログを出力し、終了するまで出力を継続 |
| `tuist runner job cancel <job>` | ジョブをキャンセル |

## エージェント、API、MCP {#agents}

エージェントは、あなたと同じように `tuist xcodebuild --remote` または `tuist gradle --remote` を使用してリモートビルドを開始します。ビルドを開始するには、アカウント管理者権限または `account:remote_builds:write` スコープが必要です。このスコープでは、ランナープロファイル、シークレット、ボリュームを管理することなく、アカウントのリモートビルドの開始、追跡、キャンセルが可能です。一部のプロジェクトに限定されたトークンの場合、そのプロジェクトのビルドの追跡とキャンセルのみを行うことができます。エージェントが開始するビルドには、アカウントの [シークレット](#secrets). アカウントに接続された環境の <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link> および <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code sessions</.localized_link> はサインイン時にそれを取得できるため、独自のトークンは不要です。

他のツールもCLIと同じエンドポイントを使用できます。`createRemoteBuild`はビルドをキューに入れ、`getRemoteBuild`はそのジョブとPreviewを返します。詳細は [APIリファレンス](https://tuist.dev/api/docs).

<.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link>の`start_remote_build`ツールは、プロジェクトの接続済みリポジトリにすでにプッシュされているコミットをビルドまたはテストします。未コミットの変更を送信することはできません。接続されたAmp orbsおよびClaude Code sessions内のエージェントは、独自のIDトークンを使用してこれを呼び出せます。ビルドは`get_runner_job`および`list_runner_job_logs`で追跡します。この方法で開始したGradleビルドは、生成されたAPKを最新のTuistリリースと共有します。

## ビルドシークレット {#secrets}

プライベートな依存関係には、プライベートなパッケージリポジトリのトークンなどの認証情報が必要です。これらをVaultにシークレットとして保存し、リモートビルドで環境変数として受け取るプロジェクトにVaultを接続します。どちらの操作も以下から行えます。 **設定 > Vault** またはCLIで実行します。

```bash
tuist secret vault create ios
tuist secret set GITHUB_TOKEN --vault ios            # prompts for the value without echoing it
printf %s "$TOKEN" | tuist secret set GITHUB_TOKEN --vault ios
tuist secret vault connect ios --project app
tuist secret list                                    # the vaults, their secrets and what receives them
tuist secret delete GITHUB_TOKEN --vault ios --yes
```

保存されたシークレットはすべて漏洩のリスクがあるため、保存する数は最小限に抑えてください。ビルドに必要なものだけを読み取れ、かつ有効期限付きの認証情報を優先し、使用されなくなったら削除してください。 **最終使用日** がVaultのページに表示され、どのシークレットが該当するかを示します。

Vaultは接続するまでどのプロジェクトにもアクセスできません。コマンドを再度実行してさらに多くのプロジェクトに接続するか、`--all-projects`を使用して今後追加されるプロジェクトを含むすべてのプロジェクトに接続します。同じプロジェクトに接続する2つのVaultに、同じ名前のシークレットを保持することはできません。

ビルドは呼び出し元がアップロードしたソースを実行するため、ビルドを開始した者は受け取ったシークレットを読み取ることができます。そのため、アカウントのシークレットを管理できる権限を持つサインイン済みユーザーが開始したビルドのみがシークレットを受け取ります。他のメンバー、エージェント、アカウントトークンが開始するビルドはシークレットなしで実行され、その旨がログに記録されます。

シークレットの値はジョブログでマスクされます。名前は英字またはアンダースコアで始まり、英字、数字、アンダースコアのみを含む必要があり、Tuist自身が設定する`TUIST_`で始まることはできません。ビルドの実行内容を変更できる名前（`PATH`など）, `BASH_ENV`や`LD_`で始まるものも拒否されます。値の最大サイズは32 KBで、1つのアカウントあたり最大100個のシークレットを保持できます。

GitHub Actionsジョブはアカウントのシークレットを受け取らず、GitHub独自のシークレットを使用します。一方、<.localized_link href="/guides/features/workflows#secrets">Workflows</.localized_link>は、リポジトリに接続されたボルトからシークレットを利用できます。

### シークレットへのアクセスを制限する {#secrets-reach}

Vaultの外部にある3つの要素も、誰がシークレットにアクセスできるかを決定します。

- リモートビルドは、リポジトリのCIジョブが保存する<.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">キャッシュボリューム</.localized_link>をロードします。どのブランチでも保存できるようにすると、ブランチのコードがシークレットを保持するビルドに混入する可能性があります。デフォルトブランチのみが保存できるようにしてください。
- あなたのマシンであなたのログイン情報を使用してCLIを実行するエージェントは、あなた自身として認識され、そのビルドはあなたのビルドと同じシークレットを受け取ります。エージェントには、接続されたAmpやClaude Code環境、またはアカウントトークンなど、独自のIDを与えてください。
- `[remote.linux] profile`でアカウントのイメージを使用するLinuxビルドは、そのイメージ内の内容を実行します。管理者としてMCPサーバーに接続されたエージェントを含め、イメージやプロファイルを変更できるユーザーは、そこで実行されるビルドのシークレットにアクセスできます。

### アクセスとアクティビティ {#secrets-access}

アカウント管理者、 **シークレットの表示** または **シークレットの管理** 権限を持つロール、および`account:secrets:read`または`account:secrets:write`スコープを持つすべてのプロジェクトのアカウントトークンのみが、アカウントのVaultを閲覧または変更できます。値が再度表示されることはなく、Tuistはアカウント固有のキーでそれらを暗号化します。

ダッシュボードまたはCLIでシークレットを追加したりVaultを接続したりできるのは、サインイン済みのユーザーのみです。環境変数はビルドの実行内容を変更できるため、シークレットを追加できるエージェントや漏洩したトークンは、ビルドの他のシークレットを読み取ることも可能です。ただし、アカウントトークンやMCPクライアントは、既存のシークレットの値の変更（ローテーションなど）、接続解除、削除は引き続き行えます。

Vaultがすべてのプロジェクトに接続されている場合、1つのプロジェクトからの接続を解除しようとすると拒否されるか、そのプロジェクトのビルドがシークレットを受け取り続けることになります。`--all-projects`を使用して接続を解除してから、必要なプロジェクトに再接続してください。

**設定 > Vault** では、各Vaultを変更したユーザー、シークレットを受け取ったジョブ、および拒否されたジョブのログも保持されます。Tuistはジョブがシークレットを受け取る前に配信を記録します。このログはVaultやシークレットが削除されても残存し、`tuist secret events`（スクリプトの場合は`--json`を追加）や`GET /api/accounts/{account_handle}/vault-events`、MCPサーバーからも利用できます。

シークレットを受け取ったジョブのターミナルや画面を開くには、シークレットを変更する権限が必要です。ジョブにアクセスできるユーザーは誰でもシークレットを読み取れるためです。
