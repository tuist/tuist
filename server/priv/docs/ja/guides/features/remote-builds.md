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

エージェントは、あなたと同じように `tuist xcodebuild --remote` または `tuist gradle --remote` を使用してリモートビルドを開始します。ビルドを開始するには、アカウント管理者権限または `account:remote_builds:write` スコープが必要です。このスコープでは、ランナープロファイル、シークレット、ボリュームを管理することなく、アカウントのリモートビルドの開始、追跡、キャンセルが可能です。一部のプロジェクトに限定されたトークンの場合、そのプロジェクトのビルドの追跡とキャンセルのみを行うことができます。エージェントが開始するビルドには、アカウントの [ビルドシークレット](#secrets). アカウントに接続された環境の <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link> および <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code sessions</.localized_link> はサインイン時にそれを取得できるため、独自のトークンは不要です。

他のツールもCLIと同じエンドポイントを使用できます。`createRemoteBuild`はビルドをキューに入れ、`getRemoteBuild`はそのジョブとPreviewを返します。詳細は [APIリファレンス](https://tuist.dev/api/docs).

<.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link>の`start_remote_build`ツールは、プロジェクトの接続済みリポジトリにすでにプッシュされているコミットをビルドまたはテストします。未コミットの変更を送信することはできません。接続されたAmp orbsおよびClaude Code sessions内のエージェントは、独自のIDトークンを使用してこれを呼び出せます。ビルドは`get_runner_job`および`list_runner_job_logs`で追跡します。この方法で開始したGradleビルドは、生成されたAPKを最新のTuistリリースと共有します。

## ビルドシークレット {#secrets}

プライベート依存関係には、プライベートパッケージリポジトリのトークンなどの認証情報が必要です。これらはアカウントのビルドシークレットとして保存され、リモートビルドでは環境変数として受け取られます。

```bash
tuist runner secret set GITHUB_TOKEN          # prompts for the value without echoing it
printf %s "$TOKEN" | tuist runner secret set GITHUB_TOKEN
tuist runner secret list                      # names only; values never leave Tuist
tuist runner secret delete GITHUB_TOKEN
```

ビルドがシークレットを受け取れるのは、開始したユーザーがそれらを管理できる場合、つまりアカウント管理者、または `account:runners:write` スコープを持ちすべてのプロジェクトにアクセスできるトークンである場合に限られます。シークレットはアカウント全体に属するため、特定のプロジェクトのみに限定されたトークンがそれらを受け取ることはありません。ビルドは開始者が送信したスクリプトを実行するため、シークレットを渡してビルドを開始できるユーザーは、誰でもそれらのシークレットを読み取れる可能性があります。`account:remote_builds:write` を使用してエージェントが開始するビルド（Amp orbs や Claude Code のセッションなど）は、シークレットなしで実行されます。アカウントが公開設定の場合でも、シークレット名を一覧表示できるのはアカウントのメンバーのみです。

シークレットの値はジョブのログでマスクされます。名前は文字またはアンダースコアで始まり、文字、数字、アンダースコアのみを含み、Tuist自身が設定する`TUIST_`で始まることはできません。値は最大32KBまで保持でき、アカウントは最大100個のシークレットを保持できます。
