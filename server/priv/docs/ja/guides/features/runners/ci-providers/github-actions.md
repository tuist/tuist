---
{
  "title": "GitHub Actions",
  "titleTemplate": ":title · CIプロバイダー · Runners · 機能 · ガイド · Tuist",
  "description": "Tuist Runnersで最初のGitHub Actionsジョブを実行します。GitHubを接続し、runs-onをTuistのプロファイルに向け、ダッシュボードで監視しましょう。"
}
---
# GitHub Actions {#github-actions}

> [!IMPORTANT]
> **GitHub Organizationのみ**
>
> Tuist Runnersは、個人アカウントではなく、GitHub Organizationが所有するリポジトリのジョブのみを実行します。

フリートでジョブを実行するには、3つの変更が必要です。GitHubを接続し、`runs-on`をTuistの<.localized_link href="/guides/features/runners/profiles">プロファイル</.localized_link>に向け、プッシュします。

1. **GitHubを接続する** プロジェクトが<.localized_link href="/guides/integrations/gitforge/github">GitHub Organizationに接続されている</.localized_link>ことを確認してください。TuistはそのOrganizationの`workflow_job`イベントを受信し、一致するジョブをフリートにディスパッチします。この接続がないと、ジョブはランナーに届きません。
2. **`runs-on`をTuistのプロファイルに向ける** 有効化されたすべてのアカウントには、すぐに使用できる2つの<.localized_link href="/guides/features/runners/profiles">プロファイル</.localized_link>が付属しています: `linux`と`macos`です。`tuist-`プレフィックスを使用して参照します。

   ```yaml
   jobs:
     build:
       runs-on: tuist-macos # or tuist-linux
       steps:
         - uses: actions/checkout@v4
         - run: tuist test
   ```

   > [!IMPORTANT]
   > **ランナープロファイルでXcodeを選択**
   >
   > macOSランナーイメージには単一のXcodeバージョンが含まれており、Tuistはジョブ開始前にプロファイルに基づいてこれを選択します。GitHubホストのランナーから移行する場合は、`xcode-select --switch`（または`xcode-select -s`）を使用するステップや、Xcodeバージョンを切り替える他のツールやアクションを削除してください。これらのステップは一般的にGitHubホストイメージ固有のXcodeインストールを参照しており、Tuist Runnersでは失敗する可能性があります。
   >
   > 別のXcodeバージョンを使用するには、そのバージョンで<.localized_link href="/guides/features/runners/profiles#creating-a-profile">プロファイルを作成または選択</.localized_link>し、`runs-on`を更新します。例: `runs-on: tuist-xcode-26-4`. `xcodebuild`, これにより、`xcrun`と`swift`は、ワークフロー内の追加設定なしに、プロファイルで選択されたXcodeを使用します。

3. **プッシュして監視する** ジョブはキューに入れられ、ランナーによって取得され、 **ランナー** Tuistダッシュボードのセクションにストリーミングされます。ここでログ、ステップ、マシンのメトリクスを追跡できます。

## キャッシュボリューム {#cache-volumes}

<.localized_link href="/guides/features/runners/cache-volumes">キャッシュボリューム</.localized_link>を使用して、ジョブ間でXcode、モジュール、Gradleのキャッシュおよびその他のディレクトリを保持します。これらはチェックアウト後、それらを使用するコマンドの前に追加してください。

ジョブ開始時にキャッシュボリュームとキャッシュされたチェックアウトがすぐにアタッチされるように、ジョブに`id-token: write`を付与します。これがない場合、ランナーはGitHubが実行中のジョブを報告するのを待ち、GitHubが遅れて報告したジョブは空のキャッシュで開始されます。OpenID ConnectでTuistにログインするワークフローは、すでにこれを付与しています。

```yaml
permissions:
  contents: read
  id-token: write
```
