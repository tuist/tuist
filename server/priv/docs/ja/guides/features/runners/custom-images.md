---
{
  "title": "カスタムイメージ",
  "titleTemplate": ":title · ランナー · 機能 · ガイド · Tuist",
  "description": "独自のイメージでLinuxランナージョブ、サンドボックス、エージェントセッションを実行します。パブリックなOCIイメージまたはDockerfileを登録し、ビルドして、プロファイルとエージェント環境で選択します。"
}
---
# カスタムイメージ {#custom-images}

カスタムイメージは、<.localized_link href="/guides/features/runners/images">Tuist Linuxイメージ</.localized_link>を独自のものに置き換えるため、ジョブやエージェントセッションは実行ごとにツールチェーンをインストールするのではなく、すでにインストールされた状態で開始されます。1つのイメージが以下の3箇所で利用できます。

- **Linuxランナープロファイル** プロファイルが実行するすべてのジョブで、このイメージが起動します。
- **Linuxサンドボックス** サンドボックスは、デフォルトのテンプレートの代わりにこのイメージを起動できます。
- **Linuxエージェント環境** Claude、Claude Code、またはGemini環境の新しいセッションで、このイメージが起動します。

> [!NOTE]
> カスタムイメージはアーリーアクセス中です。 [お問い合わせ](mailto:contact@tuist.dev) して、アカウントで有効にしてください。管理にはアカウント管理者の権限が必要です。

## イメージの登録 {#register}

イメージは以下の2つのソースのいずれかから取得されます。

- **パブリックなOCIイメージ** `docker.io` または `ghcr.io` 上で、タグまたは SHA-256 ダイジェスト（例: `ghcr.io/acme/ci:2026-12`）を指定します。認証なしでプル可能であり、`linux/amd64` 向けにビルドされている必要があります。Tuist は登録時にレジストリが返すダイジェストにタグを解決するため、タグが更新されてもイメージが意図せず変更されることはありません。
- **Dockerfile** 最大64 KiBまで。Tuistは隔離された仮想マシンでこれをビルドし、結果を独自のレジストリに保存します。ビルドにはコンテキストがないため、`COPY` や `ADD` でローカルファイルを読み取ることはできません。代わりに `RUN` で必要なものを取得してください。

### 要件 {#requirements}

どちらの方法で作成する場合でも、完成したイメージには Tuist がジョブやセッションを実行するために必要なものが含まれている必要があります。

- `bash`, `git`, `tar`, `sudo`, `runuser`, `umount`, `mkfs.ext4` と `resize2fs`
- ID 1000 のユーザーとグループ
- ディストリビューション標準の `/etc/sudoers.d` をインクルードする `/etc/sudoers`

最小構成のベースイメージにはこれらの一部が欠けている場合があります。標準の `ubuntu:24.04` イメージにはユーザーは含まれていますがツールは含まれていないため、次の Dockerfile が良い出発点になります。

```dockerfile
FROM docker.io/library/ubuntu:24.04
RUN apt-get update && apt-get install -y git sudo e2fsprogs
```

ID 1000 のユーザーが存在しないベースイメージを使用する場合は、`RUN useradd --create-home --uid 1000 user` で追加します。不足しているものがある場合、ビルドは失敗し、何が不足しているかを表示します。

登録元: **Images** アカウントのダッシュボード、またはCLIから登録します。

```bash
tuist runner image register android-tools --source ghcr.io/acme/ci:2026-12
tuist runner image register web-tools --dockerfile ./Dockerfile
```

登録しても何もpullやビルドは行われません。1つのアカウントで最大20個のイメージを保持できます。

## ビルド {#build}

ビルドにより、イメージはランナーやサンドボックスが起動するディスクに変換されます。Dockerfileの場合、Tuistはまず以前のビルドからアカウントのビルドキャッシュを再利用してDockerfileをビルドします。その後、Tuistはコードを一切実行せずにイメージを変換します。

```bash
tuist runner image build <image-id>
```

ビルドには通常数分かかります。イメージの **Builds** タブには、最新のビルドとその状態、所要時間の一覧が表示されます。また、各ビルドの **Log** タブでは、実行中にDockerfileビルドの出力がストリーミングされ、終了後も保持されます。CLIからの操作:

```bash
tuist runner image builds <image-id>
tuist runner image logs <image-id>   # the latest build
tuist runner image logs <image-id> --build <build-id>
```

Dockerfile のビルド失敗、ソースの匿名プル不可、<.localized_link href="/guides/features/runners/custom-images#requirements">要件</.localized_link>の不足、または 8 GiB を超えるサイズの場合、ビルドは失敗します。ビルドの概要画面に失敗理由が表示されます。

## 使用方法 {#use}

変換されたイメージは、以下の場所で選択できます。

- **Linuxランナープロファイル**, のプロファイル設定にある **Image** フィールド、または `tuist runner profile update <profile> --image <image-id>` で指定します。そのプロファイルをターゲットとするジョブは、このイメージを起動します。`--clear-image` を使用すると、プロファイルはTuistイメージに戻ります。
- **Linuxエージェント環境**, のClaudeまたはGemini統合ページ上の各行、または `tuist sandbox environment update <environment-id> --image <image-id>` で指定します。新しいセッションはこのイメージを起動しますが、すでにサンドボックスを持つセッションは既存のものを維持します。`--clear-image` を使用すると、環境はデフォルトのテンプレートに戻ります。`tuist sandbox environment list` で、各環境がどのイメージを起動するかを確認できます。

イメージの **概要** タブでは、そこから起動されたランナージョブとサンドボックスの経時的な推移と、それを使用しているプロファイルおよび環境の数を確認できます。

## 更新する {#update}

イメージを変更するには、新しいものを登録するのではなく、既存のイメージを更新してください。プロファイルと環境は、名前とIDによって引き続きそのイメージを参照します。

```bash
tuist runner image update <image-id> --source ghcr.io/acme/ci:2026-12
tuist runner image update <image-id> --dockerfile ./Dockerfile
tuist runner image update <image-id>   # re-resolve the tag or rebuild
```

更新のビルド中も、イメージは現在のバージョンを実行し続けます。更新が完了すると、新しいジョブとセッションがそれを使用します。更新に失敗した場合は、何も変更されません。 **バージョン** タブ、または `tuist runner image versions <image-id>` コマンドでは、そのイメージが実行してきたバージョンの一覧と、現在のバージョンが表示されます。

初回ビルドの失敗などで一度も変換されなかったイメージは、その場で新しいソースを受け取ります。ダッシュボードでは、 **編集** をクリックしてDockerfileを変更し、再度ビルドします。

## 削除する {#delete}

Tuist は、ビルド中のイメージやランナープロファイル、エージェント環境で使用中のイメージの削除を拒否し、どのリソースが使用中かを明示します。まずそれらのリソースからイメージの利用を解除し、その後ダッシュボードまたは `tuist runner image delete <image-id>` コマンドで削除してください。Tuist は Dockerfile からビルドしたイメージを数時間以内にレジストリから削除します。

## APIとMCP {#api-and-mcp}

上記のすべての操作は、 [Tuist API](https://tuist.dev/api/docs) `/api/accounts/{account_handle}/images` 配下のエンドポイント、および <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCPサーバー</.localized_link> のアカウントイメージツールからも利用できます。イメージの `used_by` フィールドには、そのイメージを選択しているプロファイルと環境の一覧が表示されます。API経由でプロファイルやエージェント環境からイメージを解除するには、空の `account_image_id` を送信します。.
