---
{
  "title": "クラウドシミュレータ",
  "titleTemplate": ":title · 機能 · ガイド · Tuist",
  "description": "Tuistのマシン上でiOSシミュレータとAndroidエミュレータを起動し、ダッシュボード、CLI、API、またはMCP経由のエージェントから操作して、Previewsをインストールします。"
}
---
# クラウドシミュレータ {#cloud-simulators}

クラウドシミュレータは、あなたのマシンではなくTuistのマシン上で動作するiOSシミュレータまたはAndroidエミュレータです。デバイスを要求するとTuistがそれを起動し、あなたやコーディングエージェントがどこからでも操作できます。タップ、タイプ、スワイプ、アクセシビリティツリーの読み取り、スクリーンショットの撮影、画面の録画、アプリのログの読み取り、またはブラウザでのライブ視聴が可能です。

実行マシンの作成や管理は不要です。Tuistは、アカウントのiOSシミュレータを1台のMacに最大4つ配置し、各Androidエミュレータには専用のLinuxマシンを割り当て、使用後に削除します。各シミュレータの利用料金は分単位で課金されます。

クラウドシミュレータでは、アプリを<.localized_link href="/guides/features/previews">Preview</.localized_link>として、または自分でビルドしたアプリとして実行します。Macなしでプルリクエストのビルドを試したり、エージェントに自身の変更をチェックさせたり、チームメイトにバグを見せたりするために使用できます。

## シミュレータの作成 {#create}

アカウントのメンバーは誰でもシミュレータを作成できます。Viewerはシミュレータを閲覧できますが、作成や使用はできません。

| | iOSシミュレータ | Androidエミュレータ |
| --- | --- | --- |
| 実行環境 | Mac、1台あたり最大4つ | 専用Linuxマシン |
| デバイス | iPhoneとiPad | `pixel_7` |
| デフォルトデバイス | `iPhone 18 Pro` | `pixel_7` |
| OS | iOS 27.3 (デフォルト)、27.2、27.0 | Android 14 (API 34) |
| 準備時間 | 最大約1分 | 約25秒 |

Tuistはデフォルトデバイス（`iPhone 18 Pro`と`pixel_7`）を事前に起動した状態で保持しているため、作成時にそれらのいずれかが使用され、約1秒で応答されます。アカウントですでに実行しているMac上の新しいiOSシミュレータは数秒で起動します。ホストがビジー状態の場合、作成に数分かかることがあります。

### ダッシュボードから {#create-dashboard}

サイドバーで **「シミュレータ」** を開き、 **シミュレータを作成**. プラットフォーム、デバイス、およびiOSの場合はランタイムを選択し、 **作成**. シミュレータのページが開き、起動するとすぐにデバイスが表示されます。

Previewを実行するには、それを開いて **実行**, をクリックし、 **ブラウザで**. Tuistは、作成したそのプラットフォームのまだ実行中の最新のシミュレータを使用するか、新しく作成し、そのシミュレータにPreviewをインストールして起動します。

### CLIから {#create-cli}

`tuist simulator`コマンドにはTuist 4.221以降が必要です。ログインし、シミュレータを作成します。

```bash
tuist auth login
tuist simulator create --account <account-handle>
```

コマンドは、準備が完了するとシミュレータのIDを出力します。Androidエミュレータの場合は`--platform android`を、別のデバイスの場合は`--device`（例：`--device "iPad Air 11-inch (M4)"`）を、別のiOSランタイムの場合は`--runtime "iOS 27.2"`を指定します。`--preview <id-or-link>`は、シミュレータの起動後にPreviewをインストールして起動し、`--open`はMacのウィンドウでそれを表示します。

他のすべてのコマンドは、最初の引数としてシミュレータのIDを取ります。`TUIST_SIMULATOR_ID`を設定すると、これを省略できます。

```bash
export TUIST_SIMULATOR_ID=<simulator-id>
tuist simulator list
tuist simulator delete
```

### APIから {#create-api}

`POST /api/accounts/{account_handle}/sandboxes/simulators` を使用して、サンドボックスへの書き込み権限を持つアカウントトークンでシミュレーターを作成します。ボディには `platform` を指定します。 (`ios` または `android`), `device`, `runtime`（iOSのみ）、および `wait_seconds` を指定します。他のシミュレーターエンドポイントは `/api/accounts/{account_handle}/sandboxes/simulators/{simulator_id}` 配下にあり、 [APIリファレンス](https://tuist.dev/api/docs) では **サンドボックスシミュレーター**.

`wait_seconds` を指定しない場合、リクエストはシミュレーターの準備が完了するまで待機します。ホストがビジー状態のときは数分かかることがあります。指定すると、その時間内に準備が整わないシミュレーターには `creating` ステータスが返され、バックグラウンドで起動し続けます。シミュレーターが `ready` になるまで、あるいは `error_code` と `error_message` を伴って `failed` になるまで、`GET .../sandboxes/simulators` で一覧を取得して確認します。.

### MCP経由のエージェントから {#create-mcp}

<.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCPサーバー</.localized_link>に接続されたエージェントは、`create_simulator` でシミュレーターを作成し、その `sandbox_id` を取得します。, `session` と `device_id` を取得します。その後、`send_sandbox_device_input` などのサンドボックスデバイスツールを使用して操作します。, `get_sandbox_device_ui` や `get_sandbox_screenshot` にこれら3つの値を渡します。`list_simulators` と `delete_simulator` で一覧取得と削除を行います。

## アプリのインストール {#install}

シミュレーターは、次の2つのソースのいずれかからアプリを実行します。

- **プレビュー** 読み取り権限を持つアカウントのプロジェクトのプレビュー。iOSシミュレーターは `-sdk iphonesimulator` でビルドされたシミュレーター用ビルドをインストールし、AndroidエミュレーターはAPKをインストールします。共有するには <.localized_link href="/guides/features/previews">Previews</.localized_link> を参照してください。
- **ローカルマシンのアプリ**: シミュレーター用の `.app`（またはそれを含む `.zip`）、あるいは `.apk`。CLIがアップロードするため、Tuistがローカルマシンのパスを読み取ることはありません。

インストール方法:

- **ダッシュボード**: クリック **Launch preview** をシミュレーターのページでクリックし、プロジェクトとプレビューを選択します。
- **CLI**: `tuist simulator install --preview <id-or-link> --launch`、または `tuist simulator install MyApp.app --launch`.
- **API**: `POST .../simulators/{simulator_id}/install` に `preview_id` を指定します。または、zip化したアプリをアップロードした `POST .../simulators/{simulator_id}/uploads` の `upload_id` を指定します。`launch: true` でアプリを起動します。
- **MCP**: `install_simulator_app` に `preview_id` と `launch: true` を指定します。.

インストールするとアプリのバンドルIDが返されます。これを `tuist simulator launch --app-id` や `launch_sandbox_app` ツールに渡して、再度起動できます。

## シミュレーターの操作 {#drive}

CLI、API、MCPはいずれも同じ操作を提供します。入力はアクセシビリティ識別子またはラベルで要素を検索できるため、エージェントはスクリーンショットから座標を計算する必要がなく、画面の変化が止まるまで待機して、その内容に応答できます。

| タスク | CLI（`tuist simulator …`）) |
| --- | --- |
| 画面をアクセシビリティツリーとして読み取る | `describe-ui`、または操作対象のみを取得する場合は `describe-ui --short` |
| 要素またはポイントをタップ | `tap --label "Sign in"`, `tap --id login-button`, `tap --x 120 --y 400` |
| テキストフィールドのテキストを置換 | `fill "jane@example.com" --label Email` |
| フォーカスのあるフィールドに入力 | `type "hello"` |
| スワイプ、ピンチ、または回転 | `swipe --x 200 --y 600 --end-x 200 --end-y 200`, `pinch --scale 2`, `rotate left` |
| キーまたはハードウェアボタンを押下 | `key 40` (Return), `button home` |
| Webページまたはディープリンクを開く | `open-url myapp://settings` |
| スクリーンショットを撮る | `screenshot -o screen.png` |
| 画面を録画する | `record start`、次に`record stop -o demo.mp4`を実行します。録画は5分後に自動停止します。 |
| アプリのログとクラッシュ情報を読み取る | `logs --app-id com.example.app`, `crashes` |
| 位置情報を設定し、プッシュ通知を送信する | `location --latitude 52.52 --longitude 13.405`, `push --app-id com.example.app --title Hi` |
| 外観、ステータスバー、クリップボード、権限を変更する | `settings --appearance dark`, `status-bar --time 9:41`, `clipboard --set text`, `privacy --grant photos --app-id com.example.app` |
| インストール済みアプリの一覧を表示する | `apps` |

任意の入力に`--then-describe-ui`を追加すると、スリープして`describe-ui`を呼び出す代わりに、画面が落ち着くのを待って出力します。すべてのコマンドとオプションについては`tuist simulator --help`を実行してください。<.localized_link href="/guides/features/agentic-coding/mcp#sandboxes">MCPツールリスト</.localized_link>に対応するツールがあります。

## シミュレーターをライブで監視する {#view}

各シミュレーターにはダッシュボードにページがあり、 **「シミュレータ」** アカウントのサイドバーに表示されます。ブラウザ内でデバイスをストリーミングし、マウスとキーボードで操作できます。デバイスの横にある **アクティビティ** タイムラインには、エージェントやユーザーがデバイスに対して行った操作、実行者、および時刻が表示されます。このページでは **Launch preview**, アプリのライブ **ログ**, のフルスクリーン表示、 **シミュレーターを削除**.

- **CLI**: `tuist simulator open`を実行すると、Mac上のウィンドウにシミュレーターが表示されます。クリックはタッチとして扱われ、Optionキーで2本指の操作を追加でき、Cmd+VでMacのクリップボードを貼り付けます。
- **APIとMCP**: `POST .../simulators/{simulator_id}/view`と`open_simulator_view`は、独自のプログラム用に画面をストリーミングするWebSocket URLと、シミュレーターのページである`dashboard_url`を返します。エージェントは、そのリンクをTuistにサインインしているユーザーに渡すことができます。

シミュレーターの監視は使用とみなされるため、誰かが監視している間は削除されません。視聴は、最後の視聴者が離れてから5分後に終了します。

## シミュレーターの存続期間 {#lifetime}

- **シミュレーターは10分間使用されない場合、削除されます。** インストールや閲覧など、それに対するあらゆる操作が使用量としてカウントされます。不要になったらご自身で削除し、課金を止めてください。
- **iOSシミュレーターのMacは、最大1日間存続します。** その1日が終了すると、Macとその上のすべてのシミュレーターは、使用中のものも含めて削除されます。Macは最後のシミュレーターが削除されると同時に削除され、次のiOSシミュレーターには新しいMacが割り当てられます。
- **Androidエミュレーターは、起動から6時間後に停止します。** ウォームエミュレーターは、取得する前に最大1時間前に起動している可能性があるため、少なくとも5時間は利用できると見込んでください。その後、新しいエミュレーターを作成してください。
- **作成に失敗したシミュレーターは5分間保持され、** その`error_code`と`error_message`が表示された後、削除されます。5分経っても起動中のシミュレーターは失敗とみなされます。

シミュレーターのアプリとそのデータは、そのシミュレーター上にのみ存在します。削除されると、何も保持されません。

## 制限 {#limits}

- **無料アカウントでは最大4台、ProまたはEnterpriseアカウントでは最大8台のiOSシミュレータを同時に実行できます。** シミュレータは作成から削除まで、起動中も含めてカウントされます。制限を超えて作成しようとすると、HTTPステータス429およびコード`simulator_limit`で即座に失敗します。リトライしても解決しません。不要になったシミュレータを削除するか、未使用のシミュレータが削除されるのを待ってから再度作成してください。制限を引き上げるには、プランをアップグレードするか、contact@tuist.dev までご連絡ください。
- **iOSシミュレータには独自の制限があります。** これらのMacは、アカウントのmacOSサンドボックス制限にはカウントされません。各Androidエミュレータは専用のLinuxマシンで実行され、アカウントのLinuxサンドボックス制限にカウントされます。そのため、制限に達している状態でAndroidエミュレータを作成しようとすると、`account_limit`または`member_limit`エラーが発生します。<.localized_link href="/guides/features/sandboxes#member-limit">サンドボックスの制限</.localized_link>を参照してください。.
- **TuistのSimulatorホストはすべてのアカウントで共有されます。** 作成に必要な新しいMacまたはLinuxマシンの空きがない場合、HTTPステータス503およびコード`fleet_busy`で失敗します。リトライをループさせず、数分後に再試行してください。アカウントの既存のMacに収まるiOSシミュレータは、起動中のものでも新しいMacを必要としないため、このエラーで拒否されることはありません。
- **<.localized_link href="/guides/features/sandboxes#creator-only">サンドボックスへのアクセスを作成者のみに制限する</.localized_link>はSimulatorにも適用されます。** 有効にすると、Simulatorを作成した本人のみが使用、インストール、監視を行えます。

## Androidエミュレーターでまだできないこと {#android}

AndroidエミュレーターはiOS Simulatorと同じコマンド、エンドポイント、ツールで動作しますが、以下の制限があります。

- **1つのデバイスと1つのAndroidバージョン**: Android 14（API 34）上の`pixel_7`。`--runtime`は拒否され、他のハードウェアプロファイルはサポートされていません。
- **回転、シェイク、ピンチ操作はできません。** ライブビューには、回転とシェイクの代わりに、戻る、ホーム、アプリスイッチャーがあります。
- **`fill`は使用できません.** テキストフィールドをタップしてから入力してください。
- **クラッシュリストはありません。** アプリのクラッシュはそのアプリのログ（`tuist simulator logs`）に表示されます。これはエミュレーターのそのアプリ用のlogcatです。
- **位置情報、プッシュ通知、外観、ステータスバー、クリップボード、プライバシー設定は利用できません。**
- **ソフトウェアレンダリング。** エミュレーターはGPUを使用せずに描画するため、アニメーションやゲームは実機やローカルのエミュレーターよりも遅く実行されます。
- **座標はピクセル単位です**, iOSのようなポイントではありません。

## 料金 {#pricing}

各iOS SimulatorまたはAndroidエミュレーターの料金は **1分あたり$0.02**, ブートから削除されるまで課金されます。実行元のMacまたはLinuxマシンは課金対象外です。iOS Simulatorの1分間はアカウントの無料macOS分の0.4を消費するため、100分の無料macOS分で250分のSimulator利用をカバーでき、エミュレーターの1分間は無料Linux分をその価値に応じて消費します。アカウントの使用量ページにはSimulatorが専用のカードで表示されます。無料分とプランについては<.localized_link href="/guides/features/sandboxes#pricing">サンドボックスの料金</.localized_link>を参照してください。

無料プランのアカウントは、無料分を使い切ると翌月までSimulatorを作成できず、`allowance_exhausted`エラーが発生します。
