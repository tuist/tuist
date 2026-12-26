---
{
  "title": "T3 Code",
  "titleTemplate": ":title · サンドボックス · 機能 · ガイド · Tuist",
  "description": "TuistのLinuxおよびmacOSサンドボックスでT3 Codeを実行します。これらはT3 Code内でTuist LinuxおよびTuist macOSとして表示されます。"
}
---
# T3 Code {#t3-code}

実行 [T3 Code](https://t3.codes) Tuistの<.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link>上で実行できるため、エージェントとそのスレッドは、あなたのコンピュータではなく、あなたが管理するマシン上で動作します。T3 Codeでは、これらは **Tuist Linux** および **Tuist macOS**, 自分のコンピュータに加えて、スレッドを開始する際にいずれかを選択します。Linuxサンドボックスは<.localized_link href="/guides/features/sandboxes#persistent">永続的</.localized_link>です。T3 Codeのウィンドウが接続されていない間はスリープし、T3 Codeを再度開くと起動します。MacサンドボックスはXcodeを必要とする作業に使用します。

## 要件 {#requirements}

- コンピュータ上のNode.js 22.19以降。
- T3 Codeデスクトップアプリ、または任意のブラウザ。
- サンドボックス機能を利用できるTuistアカウント。`tuist auth login`でサインインするか、`TUIST_TOKEN`に`account:sandboxes:write`スコープを持つ<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>を設定します。

## デスクトップアプリにサンドボックスを追加する {#ssh}

デスクトップアプリはSSH経由で他のマシンに接続し、Tuistサンドボックスはそのようなマシンとして機能します。次のコマンドを一度実行してください。

```bash
npx --yes @tuist/t3-sandbox ssh --platform all
```

これにより、`t3-code`という名前の永続的なLinuxサンドボックスと`t3-code-macos`という名前のMacサンドボックスが作成され、`tuist-linux`と`tuist-macos`というホストが`~/.ssh/config`に追加され、それぞれに接続して動作確認を行います。初回実行時、`ssh`はホストキーの受け入れを求め、TuistプロファイルにまだSSHキーが登録されていない場合は、SSHキーを追加するためのリンクを表示します。<.localized_link href="/guides/features/sandboxes#ssh">Connect with SSH</.localized_link>に、比較用のフィンガープリントが記載されています。

次に、T3 Codeで **Settings > Environments**, を選択し、 **Add environment > SSH** を選択して`tuist-linux`または`tuist-macos`を選びます。T3 Codeはサンドボックス内にサーバーをインストールして起動し、SSH接続経由でアクセスするため、公開されるものはなく、ペアリングリンクも存在しません。

- **サンドボックスはT3 Codeが接続されている間、起動状態を維持し**, その間は課金されます。切断後は、アイドル状態になると一時停止します。
- **T3 Codeは接続時にサンドボックスを起動します**, 。これはLinuxとmacOSの両方で機能します。しばらくスリープしていたMacは、復元に数分かかる場合があります。
- **T3 Codeを終了すると、サンドボックス内のサーバーと**, そこで実行中のエージェントも停止します。スレッドとファイルは残ります。終了後もエージェントを動作させ続けるには、以下の手順でリンクを使用してT3 Codeを開いてください。

`--platform`, `--name`, `--retention-days`と`--account`は`open`の場合と同様に機能します。別の名前のサンドボックスには、`tuist-linux-my-app`のようなホストが割り当てられます。.

## リンクでT3 Codeを開く {#open}

ブラウザ、スマートフォン、またはT3 Code終了後も動作し続けるエージェントの場合は、サンドボックス内でサーバーを実行し、ペアリングします。

```bash
npx --yes @tuist/t3-sandbox open --platform all
```

初回実行時には、`t3-code`という名前の永続的なLinuxサンドボックスと`t3-code-macos`という名前のMacが作成され、両方にT3 Codeがインストールされてサーバーが起動します。これには約30秒かかります。その後、それぞれとペアリングされたT3 Codeアプリが開きます。代わりにブラウザとペアリングするためのリンクも表示されます。各ペアリングリンクは1回のみ有効です。`--platform linux`（デフォルト）または`--platform macos`を指定すると、どちらか一方のみが開きます。

別のデバイスで再度実行するか、ペアリングを削除した後に再度実行して、再ペアリングを行います。同じサンドボックスとサーバーが再利用され、1、2秒で完了します。

複数のTuistアカウントに所属している場合は、`--account <handle>`を追加するか、`TUIST_ACCOUNT_HANDLE`を設定します。その他のオプション:

- `--name <name>`を使用すると、プロジェクトごとに1つずつなど、別のサンドボックスを使用できます。`--platform all`を指定すると、Macには`-macos`が追加された名前が付けられます。
- `--retention-days <days>`は、指定された日数の間スリープ状態のまま起動しなかった場合に、Linuxサンドボックスを削除します。
- `--restart`は、実行中のT3 Codeサーバーを再起動します。たとえば、新しいエージェント認証情報を渡す場合などに使用します。ペアリングされたクライアントはペアリングされたままです。
- `--no-open`はリンクのみを表示し、`--json`はそれらをJSONとして表示します。

## エージェントにサインインする {#agents}

新しいサンドボックスにはサインイン済みのエージェントがないため、T3 Codeからセットアップを求められます。 **セットアップ** をT3 Codeの設定でClaude、Codex、または他のエージェントの横で選択し、そこからサインインします。これはサンドボックス上でもコンピュータ上と同じように動作します。

`open`でClaude向けのこの手順をスキップするには、`open`を実行する前に`ANTHROPIC_API_KEY`、またはClaudeサブスクリプション用に`claude setup-token`が出力する`CLAUDE_CODE_OAUTH_TOKEN`を設定します。Tuistはそれを起動するT3 Codeサーバーに渡すだけで、保存はしません。すでに実行中のサーバーに渡すには`--restart`を追加します。T3 Codeは独自のCodexのコピーを実行しますが、これは`OPENAI_API_KEY`を無視するため、T3 CodeからCodexにサインインしてください。

## リンクを使用したスリープと起動 {#sleep}

Linuxの場合:

- **T3 Codeを閉じると、サンドボックスはスリープします。** T3 Codeのウィンドウが接続されている間、サンドボックスは稼働し続け、課金が発生します。すべてのウィンドウが閉じられると一時停止し、数時間後にメモリとファイルはストレージに移動します。
- **T3 Codeを開くとウェイクします。** 一時停止中のサンドボックスは1秒未満で応答し、ストレージにあるものは約15秒で応答します。T3 Codeサーバーはどちらの状態でも実行を継続し、スレッドとエージェントは中断した場所から再開されます。
- **一度に実行できるのは最大24時間までです。** 一時停止なく24時間経過すると、T3 Codeが開いていてもサンドボックスは一時停止し、次のリクエストでウェイクします。

macOSの場合:

- **MacはT3 Codeを6時間実行します** `open`がサーバーを起動してからであり、T3 Codeが開いているかどうかにかかわらず、その間ずっと課金されます。
- **その後、ファイルとともにスリープ状態になります。** リポジトリとT3 Codeのスレッドは30日間保持されます。MacはホストをCIと共有するため、実行中のプロセスは保持されません。
- **再開するには`open --platform macos`を実行します。** これには1、2分ほどかかり、T3 Codeサーバーが再度起動します。T3 Codeはペアリングされたままなので、アプリは新しいリンクなしで再接続します。それまで、T3 CodeはTuist macOSをオフラインとして表示します。T3 Codeを開いてもMacは起動しません。

## セキュリティ {#security}

経由: [SSH](#ssh)では、サンドボックスにアクセスできるメンバーのみが接続し、T3 CodeにはURLが存在しません。

`open`を使用すると、T3 CodeアプリはTuistにサインインできないため各サンドボックスのT3 Code URLは公開され、T3 Codeアプリは独自のウィンドウから接続するため他のオリジンからのリクエストも受け入れます。LinuxのURLを知っている誰でもサンドボックスを起動でき、それに対して課金されますが、T3 Codeはワンタイムリンクでペアリングされたクライアントのみを許可します。ペアリングリンクは非公開にし、T3 Codeの設定で不要になったペアリングを削除してください。T3 Codeはペアリングされたすべてのクライアントのアドレスを`127.0.0.1`として表示します。これは、Tuistがサンドボックス内側から接続するためです。

## サンドボックスを削除する {#delete}

```bash
npx --yes @tuist/t3-sandbox delete --platform all
```

これにより、サンドボックス、T3 Codeのスレッド、そこにクローンしたすべてのもの、および`~/.ssh/config`内のホスト設定が削除されます。. `--platform`と`--name`は`open`の場合と同様にサンドボックスを指定します。.
