---
{
  "title": "Orca",
  "titleTemplate": ":title · サンドボックス · 機能 · ガイド · Tuist",
  "description": "TuistのmacOSサンドボックス上でOrcaワークスペースを実行し、XcodeとiOSシミュレータをOrcaにストリーミングします。"
}
---
# Orca {#orca}

実行 [Orca](https://orca.dev) ワークスペースをTuistのmacOS<.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link>上で実行します。OrcaはSSH経由でサンドボックスに接続し、ターミナル、ファイルツリー、エージェントをそこで実行するため、エージェントはどのコンピュータからでもXcodeでビルドしたりiOSシミュレータを使用したりできます。Orcaのシミュレータペインにはサンドボックスのシミュレータがデスクトップに表示され、あなたとエージェントがそれを操作できます。

各ワークスペースには専用のサンドボックスが割り当てられます。ワークスペースを一時停止すると、Orcaはサンドボックスを一時停止してファイルを保持します。ワークスペースを再開するとサンドボックスが再び開始され、ワークスペースを削除するとサンドボックスも削除されます。

## 要件 {#requirements}

- Orca 1.4.305以降、および **Cloud VM** がSettings → Experimentalで有効になっていること。
- Orcaを実行するコンピュータにNode.js 22.19以降がインストールされていること。
- リポジトリがHTTPSまたはGitHubリモートを持つGitホストにプッシュされていること。サンドボックスはそれをクローンし、ワークスペースの開始時点のコミットをチェックアウトします。ローカルのチェックアウトと未コミットの変更はコピーされません。
- サンドボックスが有効なTuistアカウント。`tuist auth login`でサインインするか、`TUIST_TOKEN`を`account:sandboxes:write`スコープを持つ<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>に設定します。

## レシピの追加 {#setup}

これをリポジトリのルートにある`orca.yaml`に追加してコミットすると、リポジトリで作業する全員がオプションを利用できるようになります。

```yaml
environmentRecipes:
  - id: tuist-macos
    name: Tuist macOS sandbox
    create: npx --yes @tuist/orca-sandbox create
    suspend: npx --yes @tuist/orca-sandbox suspend
    resume: npx --yes @tuist/orca-sandbox resume
    destroy: npx --yes @tuist/orca-sandbox destroy
```

複数のTuistアカウントに所属している場合は、`create`コマンドに`--account <handle>`を追加するか、`TUIST_ACCOUNT_HANDLE`を設定します。XcodeのバージョンまたはmacOSのリリースを選択するには、`create`に`--xcode <version>`または`--os <macos-NN>`を追加します。Orcaの`orca vm recipe doctor`は、これらのコマンドがリポジトリスクリプトではないことを警告しますが、その警告は無視して構いません。

## ワークスペースの作成 {#workspace}

ワークスペースを作成し、 **Tuist macOSサンドボックス** を **Run on**. 初回実行時、Orcaはリポジトリのレシピを信頼するかどうかを尋ねます。サンドボックスの作成、リポジトリのクローン、および接続には約1分かかります。

レシピは以下の処理を行います:

- macOSサンドボックスを作成し、その中の`~/work/<name>`にリポジトリをクローンします。
- コンピュータ上の`~/.local/state/tuist-orca-sandbox`に保持されるSSHキーを承認します。OrcaはTuistのAPIを通じてTuistの認証情報で接続するため、サンドボックスにパブリックアドレスは必要ありません。
- GitHubリポジトリの場合、そのクローンにのみ渡されるGitHubトークンを使用してクローンを作成します。`GH_TOKEN`, `GITHUB_TOKEN`、またはGitHub CLIのトークンの順であり、他のホストに送信されることはありません。アカウントで **作成者のみのアクセス** （組織の設定 → サンドボックス）の場合、トークンはgithub.com用のサンドボックスのGit認証情報ストアにも保存されるため、エージェントがプッシュできるようになります。そうでない場合、サンドボックスへのキャッシュアクセス権を持つメンバーは誰でも、その中でコマンドを実行したり、スナップショットを取得したりしてトークンを読み取れる可能性があります。この設定がない場合は、エージェントがプッシュする前にサンドボックス内で自身でGitHubにサインインしてください。理想的には、リポジトリに限定されたトークンを使用します。
- Orcaのシミュレータペイン用に [serve-sim](https://www.npmjs.com/package/serve-sim) をインストールします。

## サンドボックスでのエージェントの実行 {#agents}

エージェントはコンピュータ上ではなくサンドボックス内で実行されるため、それぞれをサンドボックス内にインストールし、サインインする必要があります。ワークスペースで新しいタブを開き、 **Install** ClaudeまたはCodexの横で実行し、その後エージェントのターミナルからサインインします。サンドボックスは、ワークスペースを削除するまで、エージェントの認証情報と、保存されている場合はGitHubトークンを保持します。

## iOSシミュレータの使用 {#simulator}

新しいタブを開き、電話アイコンを選択してOrcaのシミュレータペインを開きます。デバイスを選択すると、Orcaがサンドボックス内でそれを起動し、デスクトップにストリーミングします。エージェントは`orca emulator tap`や`orca emulator ax`などの`orca emulator`コマンドで同じシミュレータを操作するため、その動作を確認できます。

## 制限事項 {#limits}

- macOSサンドボックスのみがサポートされています。Linuxサンドボックスは、Orcaに必要なSSH接続を受け付けません。
- Tuistは1時間後に各SSH接続を終了するため、Orcaはワークスペースに再接続する必要があります。
- サンドボックスの有効期間は24時間で、ワークスペースが接続されている間は更新されます。有効期限が切れると、Tuistはサンドボックスを一時停止してアーカイブし、ファイルを保持します。
