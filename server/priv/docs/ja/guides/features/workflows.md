---
{
  "title": "ワークフロー",
  "titleTemplate": ":title · 機能 · ガイド · Tuist",
  "description": "すべてのプルリクエストをテストし、すべてのプッシュをデプロイします。Struoで記述し、Tuistのランナーで実行します。"
}
---
# ワークフロー {#workflows}

ワークフローは、コードが変更されたときにテスト、ビルド、デプロイを行います。記述には [Struo](https://struo.run?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-workflows) を使用し、リポジトリのルートにある `struo.star` 内の `trigger` で実行内容を宣言します。誰かがプッシュするかプルリクエストを開くと、Tuistは一致するトリガーが名前を指定するターゲットを、それぞれ独自の <.localized_link href="/guides/features/runners">Tuist Runner</.localized_link> で実行し、結果をGitHubチェックとして報告します。

> [!NOTE]
> ワークフローはアーリーアクセス中です。アカウントで有効にするには、お問い合わせください。

## 要件 {#requirements}

- 組織にインストールされ、リポジトリへのアクセス権を持つTuistのGitHubアプリ。
- すべての実行が計画されるLinuxランナープロファイルと、ターゲットが必要な場合のmacOSプロファイルを備えた <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>。
- `push` および `pull_request` イベントを受信し、リポジトリのコンテンツを読み取れるGitHubアプリ。詳細は <.localized_link href="/guides/integrations/gitforge/github#github-app-workflows">ワークフローのアプリ権限</.localized_link> を参照してください。.

## クイックスタート {#quick-start}

ルートの `struo.star` でターゲットと、それを実行するトリガーを宣言します。:

```python
LINUX = {"os": "linux", "arch": "x86_64", "tokens": []}

genrule(
    name = "checks",
    srcs = ["checks.sh"] + glob(["lib/**", "test/**"]),
    outs = ["checks.log"],
    cmd_bash = "bash $(location checks.sh) && touch $@",
)

trigger(
    id = "pull-requests",
    on = {"event": "vcs.change_proposed", "refs": ["refs/heads/main"]},
    invoke = [{"target": "checks", "verb": "build", "configuration": LINUX}],
)
```

それをデフォルトブランチにマージします。次のプルリクエストで `checks` が実行されます。有効化の操作は不要です。`struo.star` が実行するものを決定し、それがないコミットは何も実行しません。

ワークフローは組織に属します。GitHubアプリがアクセスできるすべてのリポジトリは、Tuistプロジェクトの有無にかかわらずワークフローを持てます。すべての実行は組織の **ワークフロー** ページに表示されます。

## イベント {#events}

| イベント | 開始条件 | `refs` の一致対象 |
| --- | --- | --- |
| `vcs.change_proposed` | プルリクエストが作成、再作成、新しいコミットの追加、または別のマージ先ブランチへの変更が行われたとき | マージ先のブランチ |
| `vcs.ref_changed` | ブランチまたはタグがプッシュされたとき | そのブランチまたはタグ |
| `manual` | APIまたはMCPサーバーへの呼び出し | 実行するref。特に指定がない場合はデフォルトブランチ |
| `schedule` | `schedule` イベントの場合も同じ | 同じ |

Tuistにはまだ独自のスケジューラがないため、`schedule` トリガーには適切なタイミングでAPIを呼び出す外部の仕組みが必要です。

## マシン {#machines}

1つのイベントが1回の実行を開始します。Tuistは `invoke` の各エントリをそれぞれ新しいランナーで実行するため、1回の実行でLinuxとmacOSの両方で同時にビルドできます。エントリは同時に開始され、互いを待つことはできません。すべてのエントリがパスすると、実行全体がパスします。1つのエントリには最大60分かかることがあります。

`"affected": True` と `test` 動詞を持つエントリは、変更の影響を受けるテストのみを実行します。Tuistが変更内容を特定できない場合（新しいブランチなど）、すべてのテストを実行します。

ランナーはLinux `x86_64` またはmacOS `aarch64` であり、エントリの `configuration` で指定されます。

## 実行をリアルタイムで追跡する {#graph}

実行のページは、イベントが開始したすべてを1つのターゲットグラフとして描画し、開始、キャッシュヒット、パス、または失敗するにつれて更新します。トリガーが要求するターゲットは最初から表示されており、マシンを待っている間も表示されます。最初に実行されるものは左側に、要求したターゲットは右側に配置されます。ターゲットをポイントすると、それが待っているものと、それを待っているものが表示されます。

同じ依存関係を必要とするエントリはグラフ内でそれを共有し、それをビルドしたマシンが表示されます。LinuxとmacOSの両方でビルドされたターゲットは、システム名を冠してそれぞれ1回ずつ描画されます。

実際のビルドのほとんどのターゲットは、パッケージマネージャーが取り込む依存関係です。ターゲットが40を超えると、グラフは各ターゲットが生成したもの（Cargoのすべてのクレートなど）を、その進捗と失敗の有無を示す1つのグループとして描画します。独自のターゲットがまだ多すぎる場合は、要求したターゲットから最も遠いものをフォルダごとにグループ化します。

切り替え **タイムライン** 各ターゲットの実行タイミング、同時に実行されたタスク、および実行を阻害した要因を確認するために。

### ログ {#logs}

グラフ、タイムライン、またはテーブルでターゲットを選択すると、実行中に出力された内容をリアルタイムで確認できます。失敗した実行では、エラーが発生したターゲットの画面が開きます。グラフでターゲットがグループの一部としてのみ描画される場合、名前の下にあるパスは、要求したターゲットからそのターゲットへの経路を示します。20行を超えるログには、一致する行を表示する検索機能があります。

Tuistはログを90日間、かつ各ターゲットにつき最大16 MiBまで保持します。 **完全なログ**, ターゲット名の横にある完全なログには、`prepare`スクリプトの出力など、マシンが出力したすべての内容が含まれます。Struoはターゲットが宣言したシークレットを秘匿し、Tuistは独自のトークンとジョブに付与したシークレットをマスクします。ターゲットが出力したその他のすべての内容が保存されるため、認証情報を出力しないでください。

ログを読み取れるのは組織のメンバーのみです。組織が公開されている場合、Tuistにサインインしている誰でも、各実行開始時にGitHubによって公開と識別されたリポジトリの実行とターゲットを確認できます。リポジトリの可視性の変更は、今後の実行にのみ影響します。可視性レコードのない実行は非公開のままです。

### すべてのターゲット {#targets}

グラフの下にあるテーブルには、失敗したものと最初に実行されるものを含め、すべてのターゲットが一覧表示されます。検索するかステータスでフィルタリングし、ターゲットを選択してそのログを開きます。大規模なグラフでは、一部のターゲットがグループとして描画されます。グループを選択すると、そのグループに属するターゲットのみが一覧表示されます。ページのURLには選択内容が保持されるため、共有できます。

グラフを表示するには、リポジトリが [Tuistプロジェクトに接続されている必要があります](#cache)。Struoはそこで進捗を報告します。接続されていない場合、グラフにはトリガーが要求するターゲットのみが表示され、その出力は完全なログに記録されます。

## ランナーの準備 {#prepare}

Struoは自動的にインストールされます。ターゲットに必要な他のツールをインストールするスクリプトを、リポジトリの`tuist.toml`で指定します。:

```toml
[workflows.linux]
    prepare = "scripts/prepare"
    profile = "linux-large"

[workflows.macos]
    prepare = "scripts/prepare-macos"
```

`prepare`は、リポジトリのルートからの相対パスで指定される実行可能スクリプトで、ターゲットの前に実行されます。`profile`はランナープロファイルの名前を指定します。指定がない場合、Tuistはアカウントの最初のプロファイル（Tuistのイメージを使用するもの）を名前で取得します。どちらもデフォルトブランチから読み取られます。

Struoアクションの結果はその入力に基づいてキャッシュされますが、これには`prepare`がインストールするツールは含まれません。バージョンを固定するファイルを入力として指定することで、新しいバージョンが使用されたときにアクションが再実行されるようにします。

ランナーは空の状態から開始され、Struoはキャッシュされたターゲットの出力を実行せずに復元します。ターゲットがホームディレクトリなど別の場所にインストールしたツールは欠落しているため、それを必要とする後続のターゲットは失敗します。`prepare`でツールをインストールするか、そのツールをインストールするターゲットの出力として定義してください。

```python
genrule(
    name = "prettier",
    srcs = ["prettier-version.txt"],
    outs = ["prettier"],
    cmd_bash = "npm install --global --prefix $@ prettier@$$(cat $<)",
)

genrule(
    name = "format",
    srcs = glob(["src/**/*.js"]),
    tools = ["prettier"],
    outs = ["format.log"],
    cmd_bash = "$(location prettier)/bin/prettier --check $(SRCS) > $@",
)
```

Struoアクションはランナーの環境を継承しません。`genrule`に必要なものを`env`で設定するか、スクリプト内でツールを検索するようにします。

## シークレット {#secrets}

パッケージの公開やデプロイを行うワークフローには認証情報が必要です。認証情報は<.localized_link href="/guides/features/remote-builds#secrets">ボールト</.localized_link>に保管し、そのボールトをリポジトリのワークフローに接続します。接続先は **設定 > ボルト**, 、またはCLIを使用して行います。

```bash
tuist secret vault create releases
tuist secret set NPM_TOKEN --vault releases
tuist secret vault connect releases --repository acme/app
```

シークレットを受け取れるのは、 **デフォルトブランチへのプッシュによって** 開始されたマシンだけです。シークレットは環境変数として渡されます。プルリクエスト、他のブランチ、タグ、およびAPIまたはMCPサーバー経由で開始された実行がシークレットを受け取ることはなく、そのログにもその旨が記録されます。このようなプッシュを再実行する場合も同じコミットを実行するため、シークレットを受け取ります。

デフォルトブランチにプッシュできるユーザーは、ワークフローの実行内容を変更でき、したがってシークレットを読み取ることもできます。ボールトを接続する前に、ブランチを保護し、レビューを必須にしてください。

ターゲットはランナーの環境を参照できません。シークレットはターゲットの種類で宣言し、それを必要とする唯一のアクションに渡します。これを`release/publish.star`として保存します。:

```python
npm_token = secret("npm", source = secret_from_env("NPM_TOKEN"))

def _publish_impl(ctx):
    run_action(
        argv = ["bash", ctx["attr"]["script"]],
        inputs = [ctx["attr"]["script"]],
        secrets = {"NPM_TOKEN": npm_token},
        cacheable = False,
    )
    return {"label_id": ctx["label"]["id"]}

publish_script = target_kind(
    docs = "Runs a script that publishes a release.",
    attrs = [attr("script", "string", required = True, docs = "Path of the script from the workspace root.")],
    verbs = [verb("run", ["default"])],
    impl = _publish_impl,
)
```

次に、デフォルトブランチが変更されたときにこれを実行します。

```python
load("release/publish.star", "publish_script")

publish_script(name = "publish", script = "scripts/publish.sh")

trigger(
    id = "publish",
    on = {"event": "vcs.ref_changed", "refs": ["refs/heads/main"]},
    invoke = [{"target": "publish", "verb": "run", "configuration": LINUX}],
)
```

シークレットがない場合、アクションは実行されずに失敗するため、このようなターゲットをプルリクエストのトリガーから呼び出さないでください。

シークレットを宣言することで、誤って他のターゲットに漏洩するのを防ぎます。ただし、これはターゲット間の完全な壁ではありません。同じ`invoke`エントリのすべてのターゲットとその`prepare`スクリプトは、同じマシン上で同じユーザーとして実行されます。TuistとStruoはログ内の値をマスクしますが、ターゲットが書き込むファイル内の値はマスクしません。

同じリポジトリに接続された2つのボールトは、同じ名前のシークレットを保持できません。すべての配信は、それを受け取ったランナージョブとともに、ボールトの<.localized_link href="/guides/features/remote-builds#secrets-access">ログ</.localized_link>に記録されます。GitHubでリポジトリ名が変更された場合、接続はリポジトリに追従し、古い名前を使用する別のリポジトリは何も受け取りません。

## プルリクエストとセキュリティ {#security}

- プルリクエストのトリガーはそのベースコミットから読み取られるため、プルリクエストが自身のワークフローを変更することはできません。`struo.star`のトリガーへの変更は、マージされた後に有効になります。
- フォークからのプルリクエストは実行を開始しません。
- デフォルトブランチへのプッシュのみが、そのリポジトリに接続されたプロジェクトのキャッシュに書き込むことができます。その他のすべての実行はキャッシュを読み取ります。
- デフォルトブランチへのプッシュのみが<.localized_link href="/guides/features/workflows#secrets">シークレット</.localized_link>を受け取ります.
- プルリクエストの新しいコミットは、古いコミットの実行をキャンセルします。

ワークフローがパスするまでマージをブロックするには、`main`ブランチの場合は`tuist/workflows/main`のように、そのブランチの保護ルールで`tuist/workflows/<branch>`チェックを必須にします。各ベースブランチには独自のチェックがあるため、同じコミットで別のブランチへのプルリクエストを作成しても、そのチェックをパスすることはできません。プッシュにも独自のチェック（`tuist/workflows (push to main)`など）があります。トリガーを開始しないプルリクエストはスキップされたものとして報告され、GitHubはこれを許可します。

## キャッシュを使用する {#cache}

リポジトリをTuistプロジェクトに接続し、`struo.star`でプロジェクト名を指定します。これにより、マシンと実行が互いの結果を再利用できます。

```python
infrastructure(name = "tuist", kind = "tuist", account = "acme", project = "app")
use_infrastructure(cache = {"provider": "tuist"})
```

ランナーは、関連付けられたリポジトリに接続されているプロジェクトにのみサインインし、リポジトリが関連付けられていない場合はどのプロジェクトにもサインインしません。

## APIとMCP {#api}

The [API](https://tuist.dev/api/docs) 実行の開始、一覧表示、読み取り、キャンセル、再実行を行います。<.localized_link href="/guides/features/agentic-coding/mcp">MCPサーバー</.localized_link>には、それぞれの操作に対応するツールが用意されています。実行の`jobs`は`invoke`エントリです。各エントリには`workflow_job_id`が含まれており、Runner APIと`tuist runner job logs`はこれを受け取ってログを返します。

## 制限事項 {#limitations}

ワークフローでは、`invoke`エントリ間の依存関係、パスフィルター、サービスコンテナー、アップロードされたアーティファクト、マージキュー、および`schedule`のタイムテーブルはまだサポートされていません。
