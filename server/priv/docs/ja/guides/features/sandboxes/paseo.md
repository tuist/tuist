---
{
  "title": "Paseo",
  "titleTemplate": ":title · サンドボックス · 機能 · ガイド · Tuist",
  "description": "PaseoでLinuxおよびmacOSワークスペースを開き、Tuistサンドボックス内でCodexを実行したり、iOS Simulatorとやり取りしたりできます。"
}
---
# Paseo {#paseo}

Tuistプラグインは、リモートワークスペースを [Paseo](https://paseo.sh)に追加します。Linuxを選択するとシェル、Git、Codexが利用でき、macOSを選択するとXcodeでAppleアプリのビルドとテストが行えます。各<.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link>は、Paseo内で接続されたホストとして表示されます。

## Tuistアカウントの接続 {#connect}

Paseoデーモンを実行しているマシンには、Paseo 0.23以降、Node.js 24、およびnpmを使用してください。Tuist CLIでサインインし、`TUIST_ACCOUNT_HANDLE`をコンピューティングリソースの支払いに使用するアカウントに設定します。たとえば、スタンドアロンデーモンを起動するには:

```bash
tuist auth login
TUIST_ACCOUNT_HANDLE=your-account paseo daemon run
```

デーモンがすでにサービスとして実行されている場合は、その環境変数に`TUIST_ACCOUNT_HANDLE`を設定して再起動します。CLIセッションの代わりに、デーモンに`account:sandboxes:write`権限を持つ`TUIST_TOKEN`を付与することもできます。信頼できるデーモンのみを使用してください。デーモンを管理できるユーザーは、サンドボックスも操作できてしまいます。

## プラグインのインストール {#install}

プラグインを有効にする: **設定 → プラグイン**. デーモンマシン上の2つ目のターミナルで、次のコマンドを実行します:

```bash
paseo plugin add npm:@tuist/paseo-sandbox
```

Paseoでプラグインを許可します。 **Tuist Sandboxes** をサイドバーで開き、 **作成** の横にあるボタンをクリックします。プラグインは、サンドボックス内にnpmからPaseoとCodexをインストールし、Paseoの暗号化リレー経由で接続します。どちらのマシンもリレーへのアウトバウンドアクセスが必要です。

## セッションの開始 {#session}

サンドボックスが **オンライン**, と表示されたら、 **ワークスペースを開く**. ワークスペースは空の状態で開始されます。ターミナルでリポジトリをクローンし、Codexにサインインします:

```bash
git clone https://github.com/your-org/your-repo.git .
codex login --device-auth
```

Paseoでチャットを開始し、Codexにテストの実行を依頼します。ファイル、エージェントの履歴、プロバイダーの認証情報はサンドボックス内に保存されます。プラグインはローカルのチェックアウトをコピーしたり、ローカルのモデル認証情報を転送したりしません。

## iOS Simulatorの使用 {#simulator}

macOS行の **Simulator** を選択します。プラグインは実行中のiPhoneを再利用するか、新規に起動し、npmから`serve-sim`を起動します。ワークスペースからそのデバイス上でアプリを実行します。Paseoのデスクトップブラウザパネルまたは外部ブラウザのプレビューでタップや入力操作が可能です。プレビューURLにはアクセス認証情報が含まれているため、非公開にしてください。

## コンピューティングリソースの課金停止 {#pause}

各Paseoデーモンにつき、アカウントごとに1つのLinuxサンドボックスと1つのmacOSサンドボックスを保持できます。セッションはPaseoを閉じても最大6時間実行されます。シミュレーターのプレビューを閉じ、 **一時停止** を選択して課金を停止します。 **再開** を選択するとファイルは保持されますが、アーカイブ後にプロセスを再起動する必要がある場合があります。

サンドボックス、そのファイル、エージェントの履歴を完全に削除するには、 **削除** を選択します。プラグインをアンインストールしても、Tuist内にサンドボックスは残ります。
