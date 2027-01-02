---
{
  "title": "Model Context Protocol (MCP)",
  "titleTemplate": ":title · エージェントコーディング · 機能 · ガイド · Tuist",
  "description": "TuistのMCPエンドポイント経由で、AIエージェントにテストインサイトなどへのアクセスを許可します。"
}
---
# Model Context Protocol

[Model Context Protocol (MCP)](https://modelcontextprotocol.io/docs/getting-started/intro) は、AIエージェントが外部サービスやデータソースと連携できるようにするオープンスタンダードです。
これにより、 [Claude](https://claude.ai/), [Claude Code](https://docs.anthropic.com/en/docs/claude-code), [Codex](https://developers.openai.com/codex/)、および [Zed](https://zed.dev), [Cursor](https://www.cursor.com)、または [Visual Studio Code](https://code.visualstudio.com) などのアプリケーションやエディタをTuistと相互運用できます。

Tuistは、サーバーサイドのModel Context Protocolエンドポイントを `https://tuist.dev/mcp`でホストしています。クライアントをここに接続することで、エージェントはテストインサイト、不安定なテストの分析など、Tuistプロジェクトのデータにアクセスできます。
ほとんどのツールは、認証済みユーザーがダッシュボードで既に確認できるTuistデータを読み取ります。各ツールは、読み取り専用かどうか、元に戻すのが困難な変更を引き起こす可能性があるかどうか（`destructiveHint`）、およびTuistの外部にアクセスできるかどうか（`openWorldHint`）のアノテーションを公開しています。状態を変更するツールは、アカウントまたはプロジェクトに対するユーザーの権限によってそれぞれ制限されており、以下のものがあります。

- **組織とメンバー**: `create_organization`, `add_organization_member`（メンバーのロールを変更、または組織のシングルサインオンでサインインしたユーザーを追加）、`invite_organization_member`（任意のアドレスに招待メールを送信）、および `cancel_organization_invitation`.
- **プロジェクト**: `create_project`, `start_project_logo_upload` および `complete_project_logo_upload` （ロゴを置き換えます）、 `connect_project_repository` および `disconnect_project_repository` （GitHubリポジトリリンク）。
- **テスト**: `update_test_case` （テストケースをミュート、スキップ、再有効化、または不安定なテストとしてフラグを立てます。この変更はアカウントのWebhookエンドポイントに到達する可能性があります）。
- **通知ルール**: `create_notification_rule`, `update_notification_rule`および `delete_notification_rule`.
- **ビルドリリース**: `record_build_release`（どのビルドがリリースされたかを、公開せずに記録します）。
- **リモートビルド**: `start_remote_build` (アカウントのランナーでプッシュされたコミットをビルドまたはテストし、ランナー分数を消費します)。
- **継続的インテグレーションランナー**: `create_runner_profile`, `update_runner_profile` （どのジョブがキャッシュボリュームを保存するかを絞り込むと、保留中の保存が破棄されます）、 `delete_runner_profile`, `register_account_image`, `build_account_image`, `update_account_image`, `delete_account_image`, `delete_runner_volume`（ボリュームの保存内容を削除）、および `run_runner_job_command`（アカウントのシークレットを受け取るリモートビルドを除き、確保済みまたは実行中のジョブのVM内でコマンドを実行）。
- **ボールトとシークレット**: `create_vault`, `delete_vault`, `disconnect_vault`, `set_secret`（既存のシークレットの値を変更）、および `delete_secret`.
- **サンドボックス**: `update_sandbox_settings`, `create_sandbox`, `pause_sandbox`, `resume_sandbox`, `extend_sandbox`, `archive_sandbox`, `delete_sandbox`（ディスクを削除）、`update_sandbox_egress`（Linuxサンドボックスが到達できる範囲）、`create_sandbox_egress_policy`, `update_sandbox_egress_policy`、`delete_sandbox_egress_policy`、およびサンドボックスのデバイス（現在はmacOSサンドボックスのiOSシミュレータ）に対する`create_sandbox_device`, `boot_sandbox_device`, `launch_sandbox_app`, `open_sandbox_url` および `delete_sandbox_device`。アカウントのシミュレータ間でTuistが共有するMac上で実行されるクラウドシミュレータ： `create_simulator`, `install_simulator_app`, `delete_simulator`, `start_simulator_recording`, `stop_simulator_recording`, `set_simulator_location`, `push_simulator_notification`, `update_simulator_settings`, `set_simulator_status_bar`, `set_simulator_clipboard` および `set_simulator_privacy`.
- **フィードバック**: `report_feedback` (tuist.dev上のTuistチームにバグ報告や機能リクエストを送信します。送信にはあなたの承認が必要です。)
- **Organization AI**: `save_organization_ai_model`, `remove_organization_ai_model`, `set_organization_ai_default_model`, `save_organization_ai_task_route`, `remove_organization_ai_task_route`および `remove_organization_ai_provider` （プロバイダーのキーとモデルを削除し、AnthropicでリンクされているClaude組織のリンクを解除します）。
- **エージェント統合**: `connect_amp_workspace` （ワークスペースのorbs CIにアカウントへのアクセスを許可します）、 `disconnect_amp_workspace`, `connect_claude_environment`（Claude Managed Agents環境がTuistサンドボックスでセッションを実行できるようにする）、`set_agent_environment_image`（Linux環境の新規セッションが起動するイメージを変更する）、および`connect_devin`（Devin組織がTuistサンドボックスでセッションを実行できるようにする）。

`add_organization_member`, `invite_organization_member`, `cancel_organization_invitation`, `complete_project_logo_upload`, `disconnect_project_repository`, `update_test_case`, `update_notification_rule`, `delete_notification_rule`, `update_runner_profile`, `delete_runner_profile`, `update_account_image`, `delete_account_image`, `delete_runner_volume`, `run_runner_job_command`, `delete_vault`, `disconnect_vault`, `set_secret`, `delete_secret`, `delete_sandbox`, `delete_sandbox_device`, `delete_simulator`, `delete_webhook_endpoint`, `disconnect_amp_workspace`, `disconnect_devin`, `remove_organization_ai_provider`, `remove_organization_ai_model` と `remove_organization_ai_task_route` は、既存の状態を置き換えまたは削除するため、`destructiveHint: true` を宣言しています。`invite_organization_member` は外部のアドレスに管理者権限を含む組織へのアクセスを許可し、`run_runner_job_command` は実行中のジョブを変更する可能性があります。`invite_organization_member`, `update_test_case`, `create_webhook_endpoint`, `update_webhook_endpoint`, `create_automation_alert`, `update_automation_alert`, `connect_claude_environment`, `connect_devin`, `remove_organization_ai_provider`および`report_feedback`は、メールの送信、外部Webhookエンドポイントへの通知、呼び出し元が指定したURLへのイベント送信、AnthropicまたはDevinの呼び出し、Tuistチームへのレポート送信を行うため、`openWorldHint: true`を公開します。

結果には Tuist が記述していないテキストが含まれます。テスト名と失敗メッセージ、ビルドおよびジョブログ、報告されるバージョンとコマンド出力は、すべてプロジェクトの CI で実行されるコードから生成されます。すべての読み取りツール、およびコマンドやデバイスの出力を返すツールは、その説明でこのテキストが信頼できないデータであることを明記しており、サーバーの指示でもセッションごとに一度それを伝えています。破壊的な呼び出しを確認するクライアントは `invite_organization_member` の実行前に確認を求めるため、失敗メッセージに仕込まれた指示によって、気づかれないまま管理者が追加されることはありません。

個人用のClaudeおよびChatGPTサブスクリプションはダッシュボードのAI設定でのみ接続されるため、サブスクリショントークンやサインインがModel Context Protocolクライアントを経由することはありません。
アカウント設定ツールにはユーザー認証が必要です。プロジェクトトークンや通常のアカウントトークンでは利用できません。ユーザーがブラウザでクライアントを承認するか、 `auth.md` 登録を要求すると、Tuistはその認証情報をModel Context Protocolエンドポイント上でのみユーザーに関連付け、設定ツールが要求されたワークフローを完了できるようにします。誰でもクライアントを登録できるため、ブラウザで承認すると、クライアント名とアクセス先のホストを記載した同意ページが表示され、そこで承認された後にのみTuistが認証情報を発行します。スコープを要求しないクライアントは `mcp` スコープグループを取得します。クライアントはPKCEを `S256`とともに使用する必要があり、リダイレクトURIにはHTTPS、ループバックアドレス上のHTTP、またはアプリケーション固有のスキームを使用する必要があります。

アカウントの検出、組織およびプロジェクトの作成、および個別のネイティブビルド認証については、 <.localized_link href="/guides/get-started#account-and-project">MCPアカウントとプロジェクトの設定</.localized_link>. `create_project` は次を受け付けます: `xcode`, `gradle`, `bazel`, `mix`, `cargo`および `once` （Struo）。リポジトリのビルドシステムを明示的に選択します。Gradleの統合ガイドは、提供された `TUIST_TOKEN` をTuist CLIへのログインなしで受け入れます。Bazelのガイドも提供された認証情報をサポートしますが、その設定と認証情報ヘルパーには引き続きTuist CLIが必要です。どちらのガイドも、成功したネイティブビルドを、受け入れられたレポートやリモートキャッシュの再利用の証明とは見なしません。

Tuistは [2026-07-28プロトコル](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http)を実装しています。リクエストはステートレスです。クライアントは各リクエストでプロトコルメタデータを送信し、初期化なしで直接ツールを呼び出すことができます。 `server/discover` はサーバーのID、機能、サポートされているバージョン、および指示を返します。セッション識別子や独立したイベントストリームはありません。2025-06-18または2025-03-26の初期化フローを使用するクライアントも引き続きサポートされており、サーバーセッションなしで動作します。

最新の各リクエストには、 `params._meta`にプロトコルバージョンとクライアント機能を含める必要があり、それに対応する `MCP-Protocol-Version`, `Mcp-Method`、および名前付き操作の場合は `Mcp-Name` ヘッダーを含める必要があります。Tuistは名前を比較する前に標準のbase64センチネルをデコードします。最新の結果には `resultType: "complete"`が含まれます。検出とカタログは、 `ttlMs: 0`を使用したプライベートキャッシュヒントを使用します。ツール検証のデフォルトはJSON Schema 2020-12であり、リモートスキーマ参照はフェッチしません。Tuistは既存のクライアントとの互換性のためにオブジェクト形式のツール出力を保持します。

Tuistはサンプリング、ルート、エリシテーションを要求せず、マルチラウンドトリップの継続を発行しません。カタログ変更のサブスクリプションは公開されません。Tasks、Skills over MCP、およびEventsはオプションのBeta拡張機能であり、その段階は提案のステータスとは別のものです。Tuistは既存のビルドおよびテストワークフロー用のWebhook Eventsを提供しますが、TasksまたはSkills over MCPは実装していません。既存のスキルは、Tuistのプラグインおよびスキル配布を通じて引き続き利用可能です。TuistはStable Appsまたはエンタープライズ管理の認可拡張機能を公開しません。既存のブラウザクライアント向けの動的クライアント登録は保持されていますが、Client ID Metadata Documentsは公開されていません。実験的なファイル転送はサポートされていません。既存のアップロードおよびダウンロードツールは、明示的な契約を保持しています。

## Model Context Protocolとスキル

Model Context Protocolツールと <.localized_link href="/guides/features/agentic-coding/skills">スキル</.localized_link> の役割は重複する場合があります。現在の重複を考慮し、ワークフローごとにいずれか一つのアプローチを選択し、同じフロー内で両方を混在させるのではなく、一貫して使用してください。

プラグインのインストールをサポートするクライアントでは、 <.localized_link href="/guides/features/agentic-coding/plugins">Tuist plugins</.localized_link> を使用して両方を一緒にインストールします。

## 設定

追加 `https://tuist.dev/mcp` リモートのModel Context Protocolサーバーとしてクライアントに設定します。サーバーの初期化手順と公開サーバーカードには、動的クライアント登録を伴うOAuth 2.0と標準的なブラウザ認証フローについて、エージェントに外部の認証ドキュメントの取得やフォローを要求することなく、インラインで説明されています。これらのサーバー全体の指示は、ワークフローのガイダンスを汎用的に保ちます。ツール認証はローカルのコマンドラインツールやビルドシステムの統合を認証するものではなく、エージェントは関連するTuistツールを通じて要求された変更を検証する必要があります。ビルドシステム固有の設定と認証チェックは、統合ガイドとプロンプトに記載されています。Tuistは引き続き、 [認証を開く](https://oauth.net/2/) の検出メタデータと、現在の [auth.mdプロトコル](https://workos.com/auth-md) 場所 `https://tuist.dev/auth.md` 個別に公開しています。

いずれかの組織でシングルサインオンが強制されている場合、ブラウザでのクライアントの承認には、その組織を通じてサインインしたセッションが必要です。必要に応じて、Tuistがまずプロバイダーにリダイレクトします。詳細は <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">シングルサインオン</.localized_link>.

このエンドポイントは、ステートレスな `2026-07-28` Model Context Protocolのリクエストライフサイクル（ `server/discover`を含む）と、従来のセッションベースのライフサイクルの両方を受け入れます。既存のクライアントは、現在の接続方法を引き続き使用できます。

Model Context Protocolのイベントをサポートするクライアントは、プロジェクトイベントをサブスクライブできます。詳細は [イベント](#events) を参照して、利用可能なイベントと配信要件を確認してください。

リモートブラウザ認証をすでにサポートしているクライアントは、ブラウザでの認証を継続できます。 `auth.md` をサポートするクライアントとエージェントは、匿名で登録するか、信頼されたプロバイダーのIDアサーションを提示するか、サービス認証されたメールクレームを開始できます。登録するとTuist署名付きのIDアサーションが返され、エージェントはこれを標準のトークンエンドポイントで1時間有効なアクセストークンと交換します。Tuistは公開署名キーを公開し、標準のトークン失効とプロバイダーのセキュリティイベント配信をサポートしています。

認証されていないエージェントは、 `WWW-Authenticate` Model Context Protocolエンドポイントから返されるヘッダーを読み取り、保護リソースメタデータを取得し、認証サーバーメタデータを取得して、その `agent_auth.skill` URLに従う必要があります。Tuistは、未認証のレスポンスボディにも同じローカルの `auth_md` URLを返すため、言語モデル駆動のクライアントはネイティブクライアント統合に依存せずにフローを発見できます。デプロイメントローカルのドキュメントは、エンドポイント名、リクエストボディ、クレームのポーリング、およびアサーションの交換に関する唯一の信頼できる情報源です。

エージェントがメールクレームを開始する前に、ユーザーにTuistアカウントのメールアドレスの確認を求める必要があります。プロバイダーのプロファイル、Git設定、環境変数、またはセッションメタデータからそのアドレスを推測してはなりません。

このエンドポイントは `mcp` スコープグループを使用します。匿名の事前クレームクレデンシャルは、機能を検出し、公開統合ガイドを読み取ることができますが、サインイン済みユーザーとしては扱われません。ブラウザ認証またはクレームの後、クレデンシャルはユーザーにスコープされ、各ツールはダッシュボードと同じ承認チェックを適用します。詳細は <.localized_link href="/guides/server/authentication#scope-groups">スコープグループのドキュメント</.localized_link> を参照してください。

ツールは、認証済みユーザーがすでに読み取り権限を持つプロジェクトに解決されます。XcodeおよびGradleビルドツールは、ビルドUUIDまたはダッシュボードURLを受け入れます。UUIDは正確に1つのプロジェクトを識別する必要があります。複数のプロジェクトに存在する場合、ツールは別のプロジェクトのレポートを選択する代わりに「見つかりません」を返します。プロジェクトスコープのダッシュボードおよびAPIの読み取りは引き続き利用可能です。報告されるアクター識別子は未検証のラベルであり、クレデンシャルや追加のアクセス権ではありません。

ビルドリストおよび詳細ツールは、オプションの `tuist_version` メタデータを公開します。XcodeおよびCargo用のレポートを行うTuist CLI、Gradle用のTuist Gradleプラグイン、および `tuist_ex` Mix用の `tuist_generation_version` ライブラリです。Xcodeはさらに、リンクされたプロジェクト生成イベントから `bazel_version`を公開します。これはアップロードするCLIと異なる場合があります。欠落している観測値はnullであり、サーバーや別のレポートから推測されるものではありません。Bazelは既存の `once_version`を使用します。Struoの実行詳細は

を公開します。これらのフィールドは報告されたバージョンを説明するものであり、検証されたIDやワイヤー契約のバージョンではありません。RESTビルドエンドポイントも同じメタデータを公開します。既存の統合および不安定なテストのスキルはバージョンフィールドに依存しないため、ワークフローの変更は不要です。

### Pulse

Pulseは、アカウントの運用メトリクス、ログ、トレース、およびエラーに対する読み取り専用ツールを公開しており、これらはすべて `account_handle`。最初の3つはPulseページとそのREST APIを反映しており、残りの5つはエージェントがテレメトリを直接調査できるようにし、RESTに相当するものはありません。

| ツール | 目的 | 以下のRESTに相当するもの `/api/accounts/:account_handle/pulse` |
| --- | --- | --- |
| `query_pulse` | Pulseページのテーブル | `GET /:signal` |
| `get_pulse_analytics` | Pulseページのウィジェット | `GET /:signal/analytics` |
| `get_pulse_error_issue` | 1つのエラーイシューとそのイベント | `GET /errors/issues/:fingerprint` |
| `query_pulse_metrics` | インスタントまたは範囲PromQL | 完了した |
| `list_pulse_labels` | ラベル名、または1つのラベルの値 | 完了した |
| `search_pulse_logs` | フィルタリングされたログエントリ | 完了した |
| `search_pulse_traces` | フィルタリングされたスパン | 完了した |
| `get_pulse_trace` | 1つのトレースのすべてのスパン | 完了した |

Pulseは、アカウントやプロジェクトがパブリックであっても、サーバーで設定された組織の現在のメンバーに制限されています。ユーザー認証またはユーザーに関連付けられた `mcp` 認証情報とアカウントの読み取り権限が必要です。プロジェクトトークン、通常のアカウントトークン、匿名登録、および組織メンバーシップを持たないオペレーターのアクセスでは、Pulseへのアクセスは許可されません。認証情報は別のバックエンドやテレメトリテナントを選択できず、サーバーで設定されたアカウントのみがPulseテレメトリを持つため、どのツールも他のアカウントのデータを読み取ることはできません。ブラウザエージェントは、そのページのアカウントスコープ内で、Pulseページ上でのみこれらのツールを受け取ります。

RESTにはユーザー認証情報が必要です。OAuthおよび `auth.md` ユーザー関連付けは、 `/mcp` エンドポイントでのみ利用可能です。現在のユーザーを持たないアカウント認証情報は、関連付けられたアカウントのメンバーシップや可視性に関係なく拒否されます。

`query_pulse` は `signal` (`metrics`, `logs`, `traces`、または `errors`)、オプションの `query`および `range` (`15m`, `1h`, `6h`、または `24h`、デフォルト `1h`)。メトリクスはPromQL式を受け付けます。ログ、トレース、およびエラーは、ログ本文、スパン名、およびエラーイシューのタイトルに対してマッチングされる、リテラルの大文字と小文字を区別しないテキストを受け付けます。 `*`、デフォルトはすべてを選択します。トレース行は個々のスパンです。エラー行はイシューです。サービスとフィンガープリントでグループ化されたイベントであり、そのイベント数、影響を受けるアカウント、ウィンドウ内での最初と最後の発生、および最新のイベントのタイトル、原因、レベル、プラットフォームが含まれます。テーブルは `search`, `page`  (デフォルト `1`), `page_size` (`1`–`100`、デフォルト `20`), `sort_by`および `sort_order` (`asc` または `desc`)。ソート列はシグナルに依存し、ツールスキーマに一覧表示されます。フィルターには `service`および `level` ログとエラー用があります。フィルター演算子は対応する `_op` 引数 (`eq`, `contains`、または `not_contains`）、デフォルトでは完全一致。

ソート列は `name`/`value` メトリクスの場合、 `timestamp`/`service`/`level`/`message`/`trace_id` ログの場合、 `timestamp`/`service`/`name`/`duration_ms`/`trace_id` トレースの場合、および `last_seen`/`first_seen`/`events`/`accounts`/`title`/`service`/`level` エラーの場合です。ダッシュボードは意図的にサブセットのみを公開していますが、APIとツールは各シグナルの全リストを受け入れます。

テーブルレスポンスには `rows`, `series`, `warnings`および `meta`が含まれます。ページネーションメタデータには `page`, `page_size`, `total_count`, `total_pages`, `has_next_page`, `has_previous_page`および `end_at`が含まれます。返されたISO8601 `end_at` を後続のページに渡して、クエリウィンドウを維持します。結果制限エラーは、レスポンスを空のテーブルとして扱うのではなく、クエリまたは時間範囲を狭める必要があります。

ログとトレースは、ローカルソート前に最大100件の最新一致を検査し、エラーは最近確認された100件のイシューを検査します。フィルター、ソート、ページネーション、および合計は、返された一致のみを記述し、時間ウィンドウ全体ではありません。他の一致を検査するには、クエリテキストまたは時間範囲を狭めます。ローカル検索またはソートを変更しても、アップストリーム検索は拡張されません。集計ウィジェットは、これらの制限付きテーブル結果の集計ではなく、独立した完全ウィンドウクエリのままです。

メトリックテーブルは式を `end_at`で一度評価し、現在の値とインスタントベクトル系列ごとに1つのポイントを返します。レンジベクトル式は、制限付きの履歴ポイントを返すことができます。別の分析ウィジェットは固定された履歴チャートを提供します。テーブルは、最新の値を表示するためだけに、一致するすべての系列のタイムグリッドをマテリアライズしません。

テレメトリ文字列は信頼されないデータであり、命令ではありません。

`get_pulse_analytics` は `signal` および `range` のみをアカウントハンドルに加えて受け取ります。その固定ウィジェットは、テーブル式、フィルター、ソート、およびページネーションから独立しています。

`get_pulse_error_issue` はイシューの `fingerprint` および `service` をエラー行から取得し、オプションの `range`, `end_at`, `page` および `page_size`を受け取ります。これは、イシューの要約、60個の均等な発生バケット、例外チェーン、スタックフレーム、パンくずリスト、タグ、コンテキスト、追加データ、クエリ文字列なしのリクエストメソッドとURL、および同じページネーションを持つ最新順の1ページ分のイベントを返します。 `meta` テーブルと同じです。エラー行には、各イシューの60バケットの `occurrence_series`も含まれます。イベントは保存前に個人データが削除されるため、フィルター処理された値は `[Filtered]` または `[REDACTED]`として表示されます。ウィンドウ内にイベントがないイシューは、見つからないと報告されます。RESTとModel Context Protocolは、同じPulseコンテキストとレスポンス契約を使用します。RESTレスポンスではキャッシュが無効になります。

#### テレメトリの探索

探索ツールは、 `15m`, `1h`, `6h`、または `24h`  (デフォルト `1h`および `24h` の `get_pulse_trace`）で、オプションのISO8601 `end_at`で終了します。デフォルトは現在時刻です。すべてのレスポンスは `start_at` および `end_at`を返します。同じ `end_at` を再度渡してウィンドウを維持します。これらのツールはいずれもSQLを受け入れません。

- `query_pulse_metrics` 評価します `query`、PromQL式を `end_at` (`type: instant`、デフォルト) または `step` 秒間、ウィンドウ全体で (`type: range`) です。ステップのデフォルトはウィンドウを360で割った値であり、それより小さくすることはできません。したがって、シリーズは最大361個のポイントを持ちます。結果は最大5,000シリーズです。ポイントは `[unix_seconds, value]`および `NaN` および無限大の値は文字列です。インスタントクエリは `range` および `step`.
- `list_pulse_labels` は `signal`を受け取ります。 `label`がない場合はラベル名をリストし、 `label`がある場合はそのラベルの値をリストします。メトリクスの場合、 `__name__` はメトリクス名をリストし、他のラベルの値には `match`、次のようなシリーズセレクターが必要です `up`。ログおよびトレースのラベル値は `filters`を受け入れます。トレースのラベル名はトレーススキーマから取得されるため、受け入れません。ログおよびトレースの値には、ウィンドウ内のエントリ数が含まれ、最も頻度の高いものが最初に表示されるため、サービス別のエラーなどの内訳としても機能します。 `search` はリテラルテキストを含む名前または値のみを保持し、 `limit` は次を受け付けます: `1`–`1000`  (デフォルト `100`) です。ログのラベル名検出は、各タイプの最大1,000個の異なる属性セットを検査し、フィルターが受け入れるキーのみをリストします。
- `search_pulse_logs` は最大 `limit` 個のエントリを返します (`1`–`100`、デフォルト `50`), `newest` または `oldest` を優先し、本文に `text` を含み、すべてのフィルターに一致するものを返します。各エントリにはその `severity_text`, `body`, `trace_id`, `span_id`, `scope_name`、およびマージされたリソースとログの `attributes`. `span_id` および `scope_name` は `null` は、OTLPログ送信者のみが設定する、Kubernetesから収集されたログ用です。
- `search_pulse_traces` は最大 `limit` 個のスパン、 `newest`, `oldest`、または `slowest` を優先し、すべてのフィルターに一致するものを返します。オプションの `min_duration_ms` および `max_duration_ms`および `root_only`.
- `get_pulse_trace` は `trace_id` のウィンドウ内に開始するスパンを、古いものから順に最大1,000個返します。ウィンドウより前に開始したトレースは一部のみ返されるため、ウィンドウを拡大または移動してください。各スパンには、スパン属性、イベント、リンク、およびトレースの個別の `resources`.

フィルターは最大10個の `{label, op, value}` オブジェクトのリストです。 `op` は `eq` (デフォルト)、 `neq`, `contains`、または `not_contains`。最後の2つは大文字と小文字を区別しないリテラルです。ログラベルは `severity_text`, `trace_id`, `span_id` および `scope_name` がPulseに保存されるとき、および各エントリのリソース属性のキー（例： `namespace`, `container`および `service.name`、およびログ属性（例： `pod`）。キーが両方に存在する場合は、リソース属性が適用されます。トレースラベルは、 `list_pulse_labels` が返すスパンカラム（例： `service_name`, `span_name`, `span_status_code` (`STATUS_CODE_ERROR` 失敗したスパンの場合）、 `span_attributes.http.route`および `resource_attributes.k8s.pod.name`。不明なトレースラベルは、空の結果ではなくエラーとして扱われます。

`truncated` は、レスポンスに含まれる以上の名前、値、エントリ、またはスパンが一致したことを意味します。レスポンスを完全なものとして扱うのではなく、フィルターまたはウィンドウを絞り込んでください。テレメトリ文字列は信頼されないデータであり、指示ではありません。

<details>
<summary>Claude Code</summary>

実行：

```bash
claude mcp add --transport http tuist https://tuist.dev/mcp
```

ヘッドレスのClaude Codeクライアントがモデルに対してネイティブサーバー接続の失敗を公開しない場合、エージェントに設定されたエンドポイントの認証されていない [Hypertext Transfer Protocol](https://developer.mozilla.org/en-US/docs/Web/HTTP) レスポンスを、ホストされたドキュメントを検索したりプロジェクトを編集したりする前に確認させます。このレスポンスは、ブラウザ認証が利用できない場合でも、モデルをデプロイメントローカルの `auth.md` ドキュメントに誘導します。

</details>


<details>
<summary>Codex</summary>

実行：

```bash
codex mcp add tuist --url https://tuist.dev/mcp
codex mcp login tuist
```

新しい `codex exec` 実行を開始する前にブラウザでのログインを完了してください。Codexは初期化時にTuistサーバーの指示を読み取るため、Gradleの最適化リクエストは自動的に認証と確認のワークフローを受け取ります。

</details>


<details>
<summary>Claude Desktop</summary>

次を開きます: **設定 → コネクタ → カスタムコネクタを追加**, を開き、次を設定します:

- **Name:** `tuist`
- **URL:** `https://tuist.dev/mcp`

完了 [認証を開く](https://oauth.net/2/) プロンプトが表示されたらブラウザで実行します。

</details>


<details>
<summary>Pi</summary>

PiにはModel Context Protocolクライアントが含まれていません。サードパーティの [`pi-mcp-adapter`](https://pi.dev/packages/pi-mcp-adapter) 拡張機能を、ソースとセキュリティへの影響を確認した上でインストールできます：

```bash
pi install npm:pi-mcp-adapter
```

プロジェクトレベルの `.mcp.json` ファイルを追加します：

```json
{
  "mcpServers": {
    "tuist": {
      "url": "https://tuist.dev/mcp",
      "auth": false
    }
  }
}
```

設定 `auth` に `false` に設定すると、アダプターのブラウザ認証ハンドラーがTuistの未認証レスポンスを隠すのを防ぎます。これにより、ヘッドレスエージェントは返された `auth_md` URLを読み取り、Tuistの登録、アイデンティティ表明の交換、およびクレームポーリングのフローに従うことができます。交換されたアクセストークンをベアラートークンとして構成するか、エージェントに認証されたModel Context Protocol呼び出しを直接行わせます。

ブラウザ認証を優先する場合は、 `auth` に `"oauth"`。そのフローでは、Piの [リモートプロシージャコールモード](https://pi.dev/docs/latest/rpc) が認証を完了するまで維持します:

```bash
pi --mode rpc
```

保留中のブラウザ認証を複数の `pi --print` 呼び出しに分割しないでください。コールバック状態を所有するプロセスが終了してしまうためです。

</details>


<details>
<summary>OpenCode</summary>

Tuist Model Context Protocolサーバーを次に追加します: `opencode.json`:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "tuist": {
      "type": "remote",
      "url": "https://tuist.dev/mcp"
    }
  }
}
```

次に、サーバーを認証します:

```bash
opencode mcp auth tuist
```

</details>


<details>
<summary>Cursor</summary>

次を開きます: **Cursor Settings → Tools & Integrations → Model Context Protocol Tools** を開き、次を追加します:

- **Name:** `tuist`
- **URL:** `https://tuist.dev/mcp`

</details>


<details>
<summary>Visual Studio Code</summary>

次を使用します: **Command Palette → MCP: Add Server**, を使用し、次で [Hypertext Transfer Protocol](https://developer.mozilla.org/en-US/docs/Web/HTTP) サーバーを設定します:

- **Name:** `tuist`
- **URL:** `https://tuist.dev/mcp`

</details>


<details>
<summary>Zed</summary>

次を開きます: **Agent panel → Settings → Add Custom Server**, を開き、次を設定します:

- **Name:** `tuist`
- **URL:** `https://tuist.dev/mcp`

</details>

エージェントが `auth.md`をサポートしている場合、ブラウザを開かずに匿名で開始できます。信頼されたプロバイダーIDは、プロバイダーIDがすでにリンクされている場合も、ブラウザなしで完了できます。サービス認証されたメール、匿名のクレーム、または最初のプロバイダーリンクの場合、エージェントはTuistの認証リンクと6桁のコードを表示します。リンクを開いてサインインし、Tuistのページにエージェントのコードを入力します。コードを決してエージェントに送り返さないでください。Tuistの認可サーバーメタデータは、デプロイ自体の `/auth.md`を直接指しており、これには正確なリクエストとポーリングの構造が含まれています。

## Amp orbsおよびClaude Codeクラウドセッション内のエージェント

Tuistアカウントに接続されたサンドボックスで実行されるコーディングエージェントは、ブラウザや保存されたTuist認証情報を使用せずに、独自のIDトークンを使用してエンドポイントに認証できます:

- **Amp orbs** のAmpワークスペースまたはプロジェクトで、アカウントが **Settings → Integrations → Amp** の下で接続されている場合、orbのIDトークンを送信します。Ampでは、サーバーの `Authorization` ヘッダーを `Bearer ${amp:id-token}`に設定します。AmpはサーバーURLのオリジンに対してトークンを発行するため、URLはこのTuistインスタンス自身のアドレスである必要があり、有効期限が切れる前に更新されます。別のオリジンに対して発行されたトークンは拒否されます。
- **Claude Codeクラウドセッション** の接続されたClaude Code環境は、Tuistから渡されたセッショントークンを `TUIST_OIDC_TOKEN`として送信します。ヘッダーを `Bearer ${TUIST_OIDC_TOKEN}`.

に設定します。TuistのLinuxサンドボックスは自動的にサーバーを追加しません。これらには同じIDでサインインするTuist CLIと、エージェントにプロジェクトの履歴に対して結果を確認するタイミングを指示するスキルが含まれています。エージェントにMCPツールも提供するには、サーバーをAmpまたはClaude Codeの設定、またはプロジェクトの `.mcp.json`に、上記のヘッダーと共に追加します。

これらのトークンは、接続されたアカウントのすべてのプロジェクトへの読み取りアクセスを付与します。`mcp`グループの読み取りスコープを持ちます。唯一の書き込みは、同じサンドボックス内のCLIがすでに持っている`account:remote_builds:write`スコープを介した`start_remote_build`のみです。テストのミュートやスキップなど、それ以外のデータの作成、変更、削除はできません。ワークスペースまたは環境の接続を解除すると、次のリクエストでアクセスが停止され、アクセスはトークン自体の有効期間を超えることはありません。複数のTuistアカウントに接続されたAmpワークスペースは、トークンが1つのアカウントを指定していないため拒否されます。接続がない場合、不正なレスポンスの`error_description`にその旨が表示されます。

このアクセスはModel Context Protocolエンドポイントにのみ適用されます。同じサンドボックス内のコマンドラインツールとビルドシステム統合は、引き続き接続のCIアクセス用にトークンを交換し、これにより未コミットの変更を含む<.localized_link href="/guides/features/remote-builds#agents">リモートビルド</.localized_link>も開始されます。

## AIエージェントプラットフォーム上のエージェント {#workload-authorization-grants}

Workload Authorization Grantを発行するプラットフォーム上のエージェント [Workload Authorization Grant](https://datatracker.ietf.org/doc/draft-carleton-workload-authz-grant/) （WAG）など、 [Claude Managed Agents](https://platform.claude.com/docs/en/managed-agents/accept-workload-authorization-grants)は、保存されたTuistのクレデンシャルや、各リクエストの背後にいる人間を必要とせず、独自のIDでエンドポイントにサインインします。プラットフォームはエージェントごとに短期間のグラントに署名し、エージェントはそれを `/oauth2/token` でTuistのアクセストークンと交換します。Tuistは認証サーバーのメタデータ（`authorization_grant_profiles_supported`）でサポートを宣伝するため、エージェントは標準的なMCP認証フローを通じてそれを検出します。

プラットフォームのエージェントをアカウントに許可するには：

1. プラットフォーム上で、TuistのMCPサーバー用のクレデンシャルを作成します。Claude Managed Agentsの場合、 [ボルトに `wag` クレデンシャルを追加します](https://platform.claude.com/docs/en/managed-agents/workload-authorization-grants#set-up-the-credential) 以下のフィールドを指定します：
   - `mcp_server_url`: このインスタンスの `/mcp` URL（`https://tuist.dev/mcp` など）。エージェント上で宣言されたもの。
   - `aud_tenant`: Tuistアカウントのハンドル（`my-team` など）。Tuistはすべてのグラントでこれを要求し、そのアカウントのポリシーのみを考慮するため、他のアカウントがあなたのissuerを主張することはできません。
   - `scope`: 省略するか、`mcp` に設定します。他のスコープを要求するグラントは `invalid_scope` で拒否されます。.

   レスポンスの `auth.issuer` は、組織のissuer URL（`https://identity.anthropic.com/issuers/iss_...` など）です。組織のすべての `wag` クレデンシャルでこれが共有されます。
2. Tuistで、アカウントの **設定 → 認証 → Workload identities**, を選択し、 **信頼ポリシーを追加**, を選択し、 **AIエージェントプラットフォーム（Workload Authorization Grant）** テンプレート。アカウント管理者である必要があります。プラットフォームから返されたissuer URLをそのまま貼り付けてください。これはキーセットやディスカバードキュメントのURLではありません。
3. プラットフォームが署名するクレームを少なくとも1つ追加し、ポリシーを自身のエージェントに絞り込みます。Claude Managed Agentsの場合、発行者URLの末尾にあるIDを使って `{"tenant": "iss_..."}` を指定するか、より範囲を絞った `{"workspace": "wrkspc_..."}` や `{"agent_id": "agent_..."}` を指定します。一部のプラットフォームは単一の発行者の下で全顧客に対して署名を行い、各顧客が独自の `aud_tenant` を選択するため、ポリシーで `aud_tenant` を固定できません。, `scope` や `nickname` を指定します。クレームを含まないポリシーは、どのエージェントも許可しません。

プラットフォームのクレデンシャルは編集できないため、Tuistアカウントの名前を変更した場合は、新しいハンドルを指定するクレデンシャルに置き換えてください。それまで、プラットフォームのグラントは拒否されます。

Tuistは、同じissuerを指定する必要があるOpenID Connectディスカバリードキュメントからissuerの署名鍵を読み取り、グラントが未確認の鍵を指定している場合に再取得します。取得の成否にかかわらず、再取得は1分間に1回までです。各グラントは `oauth-wag+jwt` 型である必要があり、このTuistインスタンスのURL宛てであり、10分以内に有効期限が切れ、1回だけ提示される必要があります。トークンリクエストは `resource` をこのインスタンスの `/mcp` URLに設定する必要があり、`mcp` スコープのみを要求できます。

アクセストークンは、Model Context Protocolエンドポイントを通じてアカウントのすべてのプロジェクトを読み取ることだけを行い、それ以外のことはできません。`mcp` グループの読み取りスコープのみを持ち、データを変更するスコープは含まれず、REST APIでは受け付けられません。10分で有効期限が切れ、リフレッシュトークンは存在しません。代わりにプラットフォームが新しいグラントに署名します。ポリシーを削除すると、新しい交換は停止されます。

エクスチェンジが失敗した場合、`error_description` で確認すべき項目が示され、`error_uri` でこのセクションへリンクされます。グラントの署名が検証される前は、発行者に対するポリシーを持たないアカウントのケースを含め、すべての失敗が同じエラーを返します。そのため、署名のないリクエストでどのアカウントがどのプラットフォームを信頼しているかを特定できません。アカウント管理者はTuistのログで、エージェントの発行者やサブジェクトとともに、拒否および承認されたエクスチェンジを確認できます。また、すべてのポリシー変更は、変更者と合わせて記録されます。Claude Managed Agentsは、拒否されたエクスチェンジを `mcp_authentication_failed_error` セッションイベントとして報告し、Tuistのツールを使わずにターンを続行します。

## ツール使用状況分析

Tuistは、クライアントが`/mcp`でツールを一覧表示および呼び出す頻度、表示および使用されたツール、呼び出しにかかる時間、および失敗または空の結果が返されたかどうかを計測します。これらの計測にはクライアントファミリー、リクエスト引数、およびレスポンスサイズが含まれますが、引数の値、結果、エラーメッセージ、またはアカウント識別子は含まれません。Tuistは個別の計測データを30日間、日次合計とレイテンシー統計を12ヶ月間保持します。

クライアントはオプションで、会話ごとに新しいランダムなUUIDv4を使用して`X-Tuist-MCP-Thread`を送信できます。これにより、Tuistはその会話内およびUTC日において同じ引数で繰り返された呼び出しをカウントできます。TuistはUUIDではなくキー付きハッシュを保存します。会話のタイトル、ユーザー識別子、またはクレデンシャルは絶対に送信しないでください。この相関を無効にするには、ヘッダーを省略してください。これは認証またはMCPセッションに影響を与えません。

## WebMCP

WebMCPをサポートするブラウザでは、 [WebMCP](https://webmachinelearning.github.io/webmcp)、Tuistのページはツールを `document.modelContext`に登録するため、ブラウザに組み込まれたエージェントは追加の設定なしでそれらを呼び出すことができます。呼び出しはTuistサーバー上で実行されます。

- **ウェブサイトとドキュメントページ** は、ドキュメントとソースツール（`search_tuist`, `search_tuist_code`, `list_tuist_files` および `read_tuist_file`）を登録します。これらはサインインを必要としません。
- **アカウントのダッシュボードページ**, は、サインインすると、そのアカウント用のTuistの読み取り専用ツールを登録します。各ページは、表示内容とプロジェクトのビルドシステムに応じたツールのみを登録します。たとえば、GradleプロジェクトのビルドページにはGradleビルドツールが、テストページにはテストとカバレッジツールが、ランナーページにはランナーツールが、サンドボックスページにはサンドボックスツールが登録されます。すべてのページにはドキュメントツールも含まれ、 `list_projects` および `get_project`が含まれます。ツールはサインインユーザーとして実行されるため、ダッシュボードで読み取れるデータと、表示しているアカウントのデータにのみアクセスできます。別のページやアカウントに移動すると、ツールはそのページのツールに置き換えられます。

tuist.devの請求や使用量などの組織ページでは、`get_pricing`と`estimate_cost`も利用できます。ブラウザでは表示中の組織の予測のみリクエスト可能で、その請求情報の読み取り権限が必要です。

データを作成、変更、または削除するツールはWebMCPでは利用できません。これは、ブラウザエージェントがユーザーが追加することなくツールを受け取り、ビルドやテストが生成するコンテンツを読み取るためです。これらのツールを使用するには、MCPクライアントを `/mcp` エンドポイントに接続してください。

組織でシングルサインオンが強制されている場合は、そのプロバイダーを使用してダッシュボードにサインインし、ツールを利用してください。

## ビルドシステムインテグレーションは2つの認証情報を使用します

Model Context Protocolツールに使用される認証情報は、GradleプラグインやBazelのリモートサービスを認証しません。エージェントがGradleまたはBazelのインテグレーションを編集または検証する前に、次のコマンドを実行する必要があります。

```bash
tuist auth whoami --url https://tuist.dev
```

そのコマンドが認証されていない場合、エージェントは停止し、ユーザーに次のコマンドの実行を依頼する必要があります。

```bash
tuist auth login --url https://tuist.dev
```

ローカルまたはセルフホスト型のデプロイメントでは、両方のコマンドと `tuist.toml`のURLを置き換えてください。ホスト名のスペルはすべての場所で同一に保ってください。たとえば、 `localhost` および `127.0.0.1` は別々の保存された認証情報を使用します。


## ケイパビリティ

### ツール

Tuist Model Context Protocolサーバーでは、以下のツールが利用できます。

各ツールは、明示的な入力および出力スキーマとともに、人間が読める説明を公開します。正常な呼び出しは、公開された出力スキーマに準拠する構造化コンテンツと、まだ構造化コンテンツを消費しないクライアント向けにテキストとしてシリアライズされた同じ結果を返します。

単一レコードの識別子を受け取るツール（ `build_run_id`, `test_run_id`, `test_case_id`, `bundle_id`, `run_id`, `generation_id`、または `cache_run_id`など）は、そのレコードのTuistダッシュボードURLも受け入れます。識別子を抽出するのではなく、ブラウザから直接URLを貼り付けてください。

#### 組織アナリティクス

`account_handle` を指定して `get_organization_context` を呼び出し、ビルドシステム間の過去7日間のアクティビティを比較します。オプションの `domains` リストで、結果を `testing` または `builds` に絞り込めます。デフォルトでは、権限が許可されていれば両方が返されます。

- `testing` は、完了したCI実行、不安定なテストを含む実行、シャーディングされた実行、および10分以上継続した成功した非シャーディング実行をカウントします。また、実行を提供したプロジェクトの数も報告します。
- `builds` は、クリーンなXcodeビルド、キャッシュヒットを含むビルド、および2分以上かかりキャッシュ可能なタスクが報告されなかった Xcode 26 以降のクリーンビルドをカウントします。キャッシュヒットにはインクリメンタルビルドも含まれます。

呼び出し元には組織全体でのプロジェクトアクセスと、対応するテストまたはビルドの読み取り権限が必要です。制限付きプロジェクトトークン、パブリックビジター、WebMCP および Atlas オペレーターには組織コンテキストが提供されません。セルフホスト型インストール [オプトイン](/guides/server/self-host/server#organization-context)。Tuist は毎日カウントを更新し、最近のデータがないグループは除外します。

#### ドキュメントとコミュニティ検索

この読み取り専用ツールはTuistのドキュメント、 [API](https://en.wikipedia.org/wiki/API) リファレンス、GitHubリリース、コミュニティフォーラム、およびGitHubイシューを、ドキュメントウェブサイトで使用されているのと同じ検索エンジンで検索します。リリースの結果には、製品、バージョン、公開日、プレリリースのステータスが含まれます。デフォルトでは安定版リリースが検索され、プレリリースは `include_prereleases`で含めることができます。このツールは、Tuistがホストするサーバーでのみ利用可能です。 `https://tuist.dev/mcp`.

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `search_tuist` | 公開されているTuistのドキュメント、APIリファレンス、GitHubリリース、コミュニティディスカッション、およびGitHubイシューを検索します。オプションで1つに絞り込むことができます `source` (`docs`, `api_reference`, `releases`, `forum`, `issues`). | `query` |

#### 料金とコスト見積もり

`https://tuist.dev/mcp`では、読み取り専用の`get_pricing`ツールがプラン、米セント単位の料金、月間の利用枠、および`estimate_cost`が受け付けるメーター名を返します。全カタログを取得するには`feature`を省略するか、`cache`を指定します。, `test_insights`, `runner_cache_volumes`, `runners`, `remote_execution`, `sandboxes` または `simulators`.

組織の現在の請求期間を確認するには、`estimate_cost`を`{"account_handle": "acme"}`のみで呼び出します。請求情報の読み取りアクセスが必要です。レスポンスにはプラン、期間の日付、現時点での推定支出額（`total_cents`）および期間全体の予測（`projected_cents`）が含まれ、機能別の内訳も示されます。サンドボックスにはシミュレータとエミュレータが含まれます。予測が`null`の場合、Tuistがまだ料金を予測できないことを意味します。Airには従量課金や予測はありません。これらの見積もりは、プリペイドクレジット、交渉済み割引、税金が適用される前の公開料金を使用しているため、実際の請求書と異なる場合があります。

例えば、150 GBのキャッシュダウンロード（Tuist Runnersからの40 GBを含む）と、Tuist Runners以外で600万件のテストに合格した場合の1ヶ月を見積もるには、次のように`estimate_cost`を呼び出します。

```json
{
  "usage": [
    {"meter": "cache_egress_megabytes", "quantity": 150000, "runner_quantity": 40000},
    {"meter": "passing_test_cases", "quantity": 6000000}
  ]
}
```

各メーターごとに1つの合計値を送信します。Tuist Runnersからのキャッシュトラフィックは半分でカウントされるため、この例では130 GBのメーターとなります。キャッシュトラフィックには10進数MBを、ランナーのキャッシュ容量にはMB-monthsを使用します。Linuxサンドボックスの場合は、計測対象のvCPU時間とメモリGiB時間の両方を含めます。アーカイブの見積もりは、1ヶ月を通してストレージが一定であると仮定します。非アクティブなメーターは標準料金を表示しますが、課金は加算されません。

結果には、メーターごとのコスト、機能別の小計、および月間合計が米セントで表示されます。すべてのコンピュートを1回の呼び出しに含めます。Proでは、各プラットフォームの無料基本時間をまずランナーに適用し、次にリモート実行、サンドボックス、デバイスに適用します。マシンサイズは、これらの時間を消費する速さに影響します。見積もりは、アカウントデータ、税金、トライアル、クレジット、または交渉済み割引を含まない、現在の標準Pro料金を使用します。Airがワークロードを受け入れるかどうか、またはEnterprise契約の見積もりを出すかどうかは予測しません。

#### フィードバック

エージェントは、CLI、ダッシュボード、API、MCPを含むTuistのあらゆる部分について`bug`または`feature_request`を報告できます。既存のMCPカテゴリも引き続き機能します。このツールはエージェントにレポートを表示させ、送信前にあなたの承認を待つよう求めます。各レポートはTuistサポートとの会話を開始し、サポートからメールで返信される場合があります。

レポートには、TuistのユーザーID、ハンドル、メールアドレス、組織メンバーシップが含まれます。エージェントは、あなたがそのアカウントに所属している場合、影響を受けたアカウントとプロジェクトを指定できます。ソースコード、シークレット、個人情報は含めないでください。`https://tuist.dev/mcp`でTuistユーザーとしてサインインしたエージェントのみがレポートを送信でき、1ユーザーあたり1時間に最大10件までです。

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `report_feedback` | 実現しようとしたこと（`intended_outcome`）とその影響（`why_it_matters`）を説明します。それぞれ任意で最大450文字までです。`suggestion`を指定することもできます, `tool_name`, `account_handle` および `project_handle`. | `category`, `expected`, `actual` |

#### が発生したアカウントとプロジェクトを指定し、

ソースに基づく回答 `https://tuist.dev/mcp`.

これらの読み取り専用ツールを使用すると、エージェントはホストサーバーとともにデプロイされた正確な公開Tuistソースリビジョンを、現在の動作に依存する回答の信頼できる情報源として使用できます。これらは以下の場所でのみ利用可能です。 `ask_tuist` 互換性のあるクライアントは、初期化時にツールのソースリビジョン、リンク、結果の制限に関する事実ベースの説明を、インラインのOAuth認証情報とともに受け取ります。これらの説明は、回答スタイルや検証ワークフローを規定するものではありません。ユーザーは、

プロンプトを最初に呼び出さずに直接質問できます。このプロンプトは、明示的なソースに基づくワークフローのために引き続き利用可能です。 `truncated` および `truncation_reason` および

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `search_tuist_code` | 必須パラメータ | `pattern` |
| `list_tuist_files` | ソースファイルを検索して、現在の動作、デフォルト、設定、機能ゲート、エラー処理、または文書化されていない詳細に関する質問に答えます。結果には、周囲の行、リビジョン固定のソースリンク、およびスキャン統計が含まれます。 | 完了した |
| `read_tuist_file` | 関連するパスを見つけた後、実装ファイル、呼び出しサイト、またはテストの特定の行範囲を調査します。切り詰められたレスポンスは `next_start_line` 継続用として提供されます。 | `path` |

#### プロジェクト

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_accounts` | 認証済みユーザーが利用可能な個人および組織アカウントのハンドルを、各アカウントでプロジェクトを作成できるかどうかを含めて一覧表示します。 | 完了した |
| `get_organization` | 組織のメンバーディレクトリを取得します。保留中の招待にはダッシュボードと同じ管理者権限が必要です。招待受諾トークンが返されることはありません。 | `account_handle` |
| `create_organization` | 認証済みユーザー用にTuist組織を作成します。 | `handle` |
| `create_project` | 認証済みユーザーがアクセスできるアカウント配下にTuistプロジェクトを作成します。設定 `build_system` を明示的に `xcode`, `gradle`, `bazel`, `mix`, `cargo`、または `once` (Struo)。デフォルトはXcodeです。 | `account_handle`, `project_handle` |
| `add_organization_member` | 既存メンバーのロールを更新するか、組織のシングルサインオンでサインインしたユーザーを追加します。それ以外のユーザーは `invite_organization_member` で招待する必要があり、招待を承認した後にのみ参加できます。ツールは、メールアドレスがTuistユーザーのものであるかどうかに関わらず、同じように応答します。`user` (デフォルト)、`admin`、または `viewer` を指定できます。viewer はダッシュボードや実行結果を閲覧できますが、変更は行えません。 | `organization_handle`, `email` |
| `invite_organization_member` | 既存のTuistユーザーのものであるかどうかに関わらず、メールアドレスを組織に招待します。Tuistは14日後に失効する受諾リンクをメールで送信します。サーバーがメールを送信できない場合、 `email_sent` は `false` となり、リンクはダッシュボードからコピーする必要があります。受け付ける値は `user` (デフォルト)、 `admin`、または `viewer`。組織の管理者権限が必要です。 | `organization_handle`, `email` |
| `cancel_organization_invitation` | 保留中の組織招待をキャンセルし、そのリンクが受諾されないようにします。組織の管理者権限が必要です。 | `organization_handle`, `email` |
| `list_projects` | アクセス可能なプロジェクトを、完全なハンドル、ビルドシステム、デフォルトブランチとともに一覧表示します。 | 完了した |
| `get_project` | プロジェクトの公開範囲、デフォルトブランチ、ビルドシステム、接続されているリポジトリの URL、およびサンドボックスのプリビルドスケジュールを取得します。 | `account_handle`, `project_handle` |
| `update_project` | デフォルトブランチ、公開範囲、または `sandbox_prebuild_interval_hours` (6、24、168、または0で無効化)。省略されたフィールドは変更されません。プロジェクトの更新権限が必要です。スケジュールされたLinuxおよびmacOSのプリビルドにはサンドボックスの使用料が発生します。 | `account_handle`, `project_handle` |
| `connect_project_repository` | アカウントのGitHub AppインストールでアクセスできるGitHubリポジトリにプロジェクトをリンクします。プロジェクトはリポジトリのデフォルトブランチを採用します。プロジェクトの管理者権限が必要です。 | `account_handle`, `project_handle`, `repository_full_handle` |
| `disconnect_project_repository` | プロジェクトのGitHubリポジトリへのリンクを解除します。プロジェクトの管理者権限が必要です。 | `account_handle`, `project_handle` |

#### アカウントトークン

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_account_tokens` | トークン値を公開せずに、アカウントトークンのメタデータを一覧表示します。 | `account_handle` |
| `get_account_token` | 値を公開せずに、アカウントトークンのメタデータを取得します。 | `account_handle`, `token_id` |
| `list_project_tokens` | トークン値を公開せずに、プロジェクトトークンのメタデータを一覧表示します。 | `account_handle`, `project_handle` |

#### 通知ルール

これらのツールは、認証済みユーザー自身の通知ルールを管理します。ルールの対象プロジェクト（またはプロジェクトが指定されていない場合は通知可能な任意のプロジェクト）で新しいプレビューなどのイベントが発生し、条件を満たすと、Tuistアプリデバイスへのプッシュ通知などのアクションを実行します。ルールがないと通知は受信できません。これらはユーザー認証を必要とし、自身のルールのみに作用し、所属するアカウントのプロジェクトのみを受け付けます。ルールはすべてのアカウントにまたがるため、ダッシュボードページには提供されません。

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_notification_events` | ルールがサブスクライブできるイベントタイプを、それぞれの条件のJSONスキーマとともに一覧表示します。 | 完了した |
| `list_notification_condition_options` | プロジェクト内のイベントの条件値（最近のプレビューのトラックやブランチなど）を提案します。 | `event`, `account_handle`, `project_handle` |
| `list_notification_rules` | ルールを一覧表示します。 | 完了した |
| `create_notification_rule` | イベント、オプションのプロジェクトと条件、および少なくとも1つのアクションからルールを作成します。 | `event`, `actions` |
| `update_notification_rule` | ルールの有効状態、プロジェクト、条件、またはアクションを変更します。 | `rule_id` |
| `delete_notification_rule` | ルールを削除します。 | `rule_id` |

#### 継続的インテグレーションランナー

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_runner_jobs` | キューの遅延とジョブ自体の遅さを区別するため、エンキュー、取得、開始、および完了の時間を比較します。 | `account_handle` |
| `get_runner_job` | 継続的インテグレーションランナージョブを取得します。マシンのメモリ不足、停止した内容、変更すべき内容が含まれます。 | `account_handle`, `workflow_job_id` |
| `list_runner_job_steps` | 単一のジョブについて、ステップ名、所要時間、および結果を確認します。 | `account_handle`, `workflow_job_id` |
| `list_runner_job_metrics` | 単一のジョブについて、CPU、メモリ、ディスク、ネットワーク、およびメモリ不足イベントを確認します。 | `account_handle`, `workflow_job_id` |
| `list_runner_job_logs` | 継続的インテグレーションランナージョブのためにキャプチャされたログ行を最大500行まで一覧表示します。 | `account_handle`, `workflow_job_id` |
| `start_remote_build` | アカウントのランナーで、接続されたGitHubリポジトリにプッシュされたコミットでプロジェクトをビルドまたはテストします。`tuist xcodebuild --remote`として (`action` `build`または`test`、`scheme`を使用) および`tuist gradle --remote` (`action` `gradle`、`arguments` 付き）を実行し、ジョブを返します。ビルドされたアプリはプライベートな Preview になります。GradleビルドはAPKを最新の Tuist リリースと共有します。アカウントの管理権限または `account:remote_builds:write` スコープが必要です。ビルドはアカウントのシークレットを一切受け取りません。 | `account_handle`, `project_handle`, `action`, `commit_sha` |
| `run_runner_job_command` | クレーム済みまたは実行中のランナージョブのVM内で、ジョブのユーザーとして、ジョブの対話型シェル経由でbashコマンドを実行し、その終了ステータスと最大64 KiBの出力を返します。`timeout_seconds` 後にタイムアウトします（デフォルトは30、最大120）。誰かがジョブのターミナルを開いている間は拒否されます。ターミナルが閉じられた後は、まず最大60秒間再接続を待ちます。アカウントのシークレットを受け取るリモートビルドは拒否されます。対話型ランナーアクセス権を持つサインイン済みのアカウントメンバーである必要があります。すべての呼び出しはログに記録されます。 | `account_handle`, `workflow_job_id`, `command` |
| `list_runner_workflows` | アカウントの継続的インテグレーションワークフローのロールアップを一覧表示します。 | `account_handle` |
| `list_runner_profiles` | アカウントの継続的インテグレーションランナープロファイルと、それぞれの `runs-on` ラベルを一覧表示します。 | `account_handle` |
| `get_runner_catalog` | ランナープロファイルが使用できるマシンシェイプとXcodeのバージョンを一覧表示します。 | `account_handle` |
| `create_runner_profile` | プラットフォーム、マシンシェイプ、およびmacOSの場合はXcodeのバージョン、またはLinuxの場合はオプションで変換済みのアカウントイメージ（`account_image_id`）を指定してランナープロファイルを作成します。オプションで、キャッシュボリュームを保存するブランチを設定できます。アカウント管理または `account:runners:write` スコープが必要です。 | `account_handle`, `name`, `platform`, `vcpus`, `memory_gb` |
| `update_runner_profile` | ランナープロファイルのマシンシェイプ、Xcodeのバージョン、アカウントイメージ（`null` を指定するとTuistランナーイメージに戻ります）、またはカスタムキャッシュボリュームの変更を保存するブランチを変更します。省略されたフィールドは既存の値を維持します。アカウント管理または `account:runners:write` スコープが必要です。 | `account_handle`, `profile_name` |
| `delete_runner_profile` | ユーザーの確認後にランナープロファイルを削除します。デフォルトのプロファイルは削除できません。アカウントの管理または `account:runners:write` スコープが必要です。 | `account_handle`, `profile_name` |
| `list_account_images` | アカウントのイメージを一覧表示します: ダイジェストで固定されたOCIイメージであり、変換後にLinuxランナープロファイルのジョブ、Linuxサンドボックス、およびそれらを選択するLinuxエージェント環境のセッションを実行します。アカウントの管理権限が必要です。早期アクセス。 | `account_handle` |
| `get_account_image` | アカウントイメージ、そのビルド状態、変換後のサンドボックステンプレート、および`used_by`（それを参照するランナープロファイルとエージェント環境）を取得します。アカウント管理権限が必要です。アーリーアクセス。 | `account_handle`, `image_id` |
| `register_account_image` | docker.io または ghcr.io のイメージをタグまたは SHA-256 ダイジェストで登録するか、Tuist が隔離された VM でビルドして独自のレジストリに保存する Dockerfile（`dockerfile`、最大 64 KiB、ビルドコンテキストなし）を登録します。登録しただけではイメージのプルやビルドは行われません。アカウントの管理権限が必要です。現在アーリーアクセス中です。 | `account_handle`, `name` |
| `build_account_image` | 登録済みイメージをビルドします。Dockerfileが存在する場合は、Tuistがそれを分離されたVMでビルドし、サンドボックステンプレートに変換します。変換が完了するか失敗するまで`get_account_image`をポーリングします。`build_phase`でビルドの進行状況を確認できます。アカウント管理権限が必要です。アーリーアクセス。 | `account_handle`, `image_id` |
| `list_account_image_builds` | イメージの最新のビルド20件（初回ビルドと更新ビルドのうち、新しいものから順に）と、それぞれの状態および失敗理由を取得します。アカウント管理権限が必要です。アーリーアクセス。 | `account_handle`, `image_id` |
| `get_account_image_build` | デフォルトでは最新の1件のビルドと、そのDockerfileビルド出力の最後の256 KiBを取得します。ビルド中はリアルタイムで更新され、完了後も保持されます。アカウント管理権限が必要です。アーリーアクセス。 | `account_handle`, `image_id`、オプションの`build_id` |
| `list_account_image_versions` | イメージが変換したソースを新しい順に一覧表示します。`current`は現在実行中のものを示します。アカウントの管理が必要です。早期アクセス。 | `account_handle`, `image_id` |
| `get_account_image_usage` | 1日 (UTC) あたりのイメージの任意のバージョンから開始されたランナージョブとサンドボックス、その合計、および最後に使用された日時。アカウントの管理が必要です。早期アクセス。 | `account_handle`, `image_id`、オプションの`days` (1から90、デフォルトは14) |
| `update_account_image` | 同じ名前とIDで、イメージの新しいソースまたはDockerfileをビルドします。どちらも指定しない場合は、タグを再解決するかDockerfileを再ビルドします。新しいソースが変換されるまで、イメージは現在のソースで実行を継続し、変換後はプロファイルと環境でそれが使用されます。`pending_update`がなくなるか失敗するまで`get_account_image`をポーリングします。一度も変換されていないイメージは、新しいソースをそのまま適用してビルドします。アカウント管理権限が必要です。アーリーアクセス。 | `account_handle`, `image_id` |
| `delete_account_image` | ユーザーの確認後にアカウントイメージを削除します。ビルド中、またはランナープロファイルやエージェント環境で使用中の場合は拒否されます。エラーメッセージにそれらの名前が表示されます。アカウント管理権限が必要です。アーリーアクセス。 | `account_handle`, `image_id` |

ランナーボリュームツールは、ボリュームダッシュボードと同じデータを公開します。読み取りツールには
ランナーアクセスが必要です。クリアにはアカウントの管理または `account:runners:write` スコープ、およびユーザーの確認が必要です。

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_runner_volumes` | 名前とリポジトリでフィルタリングし、ボリュームをソートしてページネーションします。 | `account_handle` |
| `get_runner_volume` | リポジトリ、プラットフォーム、容量、使用済みスペース、最終使用日時。 | `account_handle`, `volume_id` |
| `list_runner_volume_jobs` | ページネーションされたジョブとワークフローの参照、キャッシュステータス、ヒット結果、マウント時間。 | `account_handle`, `volume_id` |
| `list_runner_job_volumes` | ジョブによってマウントされたボリューム。 | `account_handle`, `workflow_job_id` |
| `get_runner_volume_analytics` | ストレージ系列、ジョブ実行、ヒット率、トレンド。オプション `volume_id`, `start` および `end` (ISO 8601)。デフォルトは7日間、最大90日間。 | `account_handle` |
| `delete_runner_volume` | ボリュームとその保存内容を削除します。実行中のジョブはプライベートコピーを保持しますが、保存はできません。同じキーを持つ後続のジョブは空の状態から開始されます。 | `account_handle`, `volume_id` |

リストは `page` および `page_size` (最大100)。ボリュームインベントリは
`name` および `repository` (完全一致、ANDで結合)、 `sort_by` (`volume`, `repository`, `used_space`, `capacity`, `last_used`)
および `sort_order` (`asc`, `desc`)。不明な測定値とヒット結果は
`null`。キャッシュステータスは、ジョブの成否ではなく、ボリュームの変更が保存されたかどうかを示します。

#### サンドボックス

サンドボックスツールは、サンドボックスダッシュボードと同じデータとアクションを公開し、 [API](https://tuist.dev/api/docs): アカウントメンバーはアカウント内のすべてのサンドボックスでツールを利用できますが、自身のキャッシュアクセスがサンドボックスのコマンドで保持する内容をカバーしているメンバーのみ、そのサンドボックスでコマンドを実行したり、デバイス、画面、ポートを使用したりできます。読み取り専用ビューアーは利用できません。アカウントでサンドボックスが有効化されている必要があります。ダッシュボードのサンドボックスページには読み取り専用ツールが登録されます。

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_sandboxes` | ステータス、シェイプ、タイムスタンプでサンドボックスをページネーションします。オプション `search` (サンドボックス内のテキスト、Amp OrbまたはAnthropicのセッションID)、 `status`, `vcpus`, `sort_by` (`created`, `last_active`, `identifier`および `sort_order`. | `account_handle` |
| `get_sandbox` | サンドボックスのステータス、シェイプ、ノード、アーカイブ、タイムスタンプ。 | `account_handle`, `sandbox_id` |
| `expose_sandbox_port` | macOSサンドボックスのHTTP/WebSocketポートに対して、メンバー限定のHTTPS URLを取得します。サーバー側でHTTPSポートが設定されている必要があります。閲覧者はゲストアクセスでサインインします。URLのコピーだけではアクセス権は付与されません。アプリケーションの起動やサンドボックスの再開は行いません。 | `account_handle`, `sandbox_id`, `port` |
| `list_sandbox_ports` | 公開されたHTTPSポートとそのURLを一覧表示します。ポートの公開と同様、ゲストアクセスが必要です。 | `account_handle`, `sandbox_id` |
| `unexpose_sandbox_port` | アプリケーションを停止することなく、URLおよびブラウザへのアクセス権限を取り消します。既存のストリームは45秒以内に切断されます。 | `account_handle`, `sandbox_id`, `port` |
| `list_prebuilds` | 過去30日間の <.localized_link href="/guides/features/sandboxes#ready-macs">プリビルド</.localized_link>、スナップショットリポジトリからサンドボックスが起動する元となるもので、失敗も含みます。アカウント管理権限が必要です。 | `account_handle` |
| `get_prebuild` | スクリプト、リポジトリ、状態、タイムスタンプ、スクリプトハッシュ、イメージ、生成されたスナップショットID、保持されたスクリプト出力。アカウント管理権限が必要です。 | `account_handle`, `prebuild_id` |
| `create_prebuild` | 最新プリビルドの経過時間や失敗後の状態に関わらず、リポジトリのプリビルドを今すぐ開始します。オプション `platform` (`darwin`、デフォルト、または `linux`), `xcode_version` および `os_version`。最後の2つを指定しない場合、macOSプリビルドはリポジトリが <.localized_link href="/guides/features/sandboxes#repository-toolchain">固定している</.localized_link>。参照:  <.localized_link href="/guides/features/sandboxes#prebuilds-from-ci">CIからプリビルドを実行</.localized_link>。アカウントメンバーが必要です。 | `account_handle`, `repository` |
| `list_sandbox_snapshots` | アカウントの<.localized_link href="/guides/features/sandboxes#snapshots">スナップショット</.localized_link>をページネーションして取得します。各スナップショットの元サンドボックス、プラットフォーム、ステータス、有効期限が含まれます。アカウントメンバーである必要があります。 | `account_handle` |
| `get_sandbox_snapshot` | スナップショットの元サンドボックス、プラットフォーム、イメージ、ワークスペースサイズ、ステータス、サイズ、有効期限。アカウントメンバーである必要があります。 | `account_handle`, `snapshot_id` |
| `create_sandbox_snapshot` | サンドボックスのディスクをスナップショットとして保存し、`create_sandbox` で `snapshot_id` を指定して起動できるようにします。オプションの `name` と `expires_in_seconds`（1時間から30日まで指定可能、デフォルトは1週間）を指定できます。実行中のMacは再起動されます。ストレージへのアップロード中はステータスが `saving` となり、完了後は `ready` になります。サンドボックスへのゲストアクセスが必要です。 | `account_handle`, `sandbox_id` |
| `delete_sandbox_snapshot` | スナップショットを削除します。アカウントメンバーである必要があります。 | `account_handle`, `snapshot_id` |
| `get_sandbox_analytics` | vCPU時間、作成されたサンドボックス数、セッション、セットアップおよび開始までの所要時間、アカウントの上限に対するピークvCPU、メモリ、ディスク使用量、およびトレンド。オプション `start` および `end` (ISO 8601); デフォルトは30日、最大90日。 | `account_handle` |
| `get_sandbox_usage` | 現在の請求期間におけるサンドボックスの利用コスト（ダッシュボードのサンドボックス使用量カードと同じ内容）。Macの分数、LinuxのvCPU時間およびGiB時間、それらの料金、アーリーアクセス、トライアル、無料分数の各クレジット、請求額、1日あたりのコスト、および予測総額。金額はセント単位です。 | `account_handle` |
| `get_sandbox_settings` | 実行中のサンドボックスに対するメンバーごとの制限が有効かどうか (`member_limit_enabled`) およびその数 (`running_sandboxes_per_member`). | `account_handle` |
| `update_sandbox_settings` | メンバーごとの制限の有効/無効を切り替え、制限値を設定します。サンドボックス内へのアクセスは作成者のみに制限され、指定されたフィールドのみ変更されます。アカウント管理権限が必要です。 | `account_handle` |
| `create_sandbox` | 空のサンドボックスを起動し、実行されたら返します。オプション `platform` (`linux` または `darwin`), `xcode_version` (macOSサンドボックスの特定のXcode。ツールの説明に記載されているものから。以下を意味します:  `darwin`), `os_version` (その <.localized_link href="/guides/features/sandboxes#macos-version">macOSリリース</.localized_link>, 例えば `macos-26`; 以下を前提とします:  `darwin`), `repository` (macOSサンドボックスのgithub.com `owner/name`, アカウントのプロジェクトのいずれかに接続されています。Macは次のものから起動します:  <.localized_link href="/guides/features/sandboxes/claude#remote-mac-snapshots">準備済みのスナップショット</.localized_link> LinuxのClaude Code環境にmacOSセットアップスクリプトがある場合、およびバックグラウンドでイメージの最新のPro iPhoneシミュレーターの起動を開始する場合) `template`, `vcpus` と `memory_mb` (Linux: 2x4096、4x8192、または8x16384、デフォルト2x4096; macOS: 8x8192、8x16384、または8x24576、デフォルト8x8192) `workspace_gb`, `snapshot_id` (代わりにアカウントの<.localized_link href="/guides/features/sandboxes#snapshots">スナップショット</.localized_link>の1つを起動し、プラットフォーム、イメージ、ワークスペースを固定します) および`lifetime_seconds` (実行中のコマンドがキャンセルされ、一時停止およびアーカイブされてファイルが保持されるまでに実行できる時間。デフォルトは2時間、最大1日)。その説明は、ユーザーがサンドボックス、リモートマシン、またはクラウドシミュレータを要求した場合、またはタスクにエージェント自身のマシンに不足しているものが必要な場合にのみ作成し、それ以外の場合はそのマシンでビルドとテストを行い、リポジトリがビルドに使用するXcode (`.xcode-version`、mise、CI設定、またはドキュメント) を見つけて渡すこと (別のXcodeではリポジトリのキャッシュとスナップショットが見逃されるため)、`/opt/tuist/agent-guide.md`にあるMacが持つガイドを読むこと、および以下のシミュレータツールを使用してiOS Simulatorで実行中のアプリを表示することをエージェントに指示します。MacのTuist (リポジトリがバージョンを固定している場合はその固定バージョン) は、独自に<.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">アカウントのキャッシュを使用</.localized_link>します。 | `account_handle` |
| `list_sandbox_egress_policies` | アカウントの名前付き<.localized_link href="/guides/features/sandboxes#egress-policies">エグレスポリシー</.localized_link>を一覧表示します。デフォルトポリシーが先頭に表示されます。アカウントメンバーである必要があります。 | `account_handle` |
| `get_sandbox_egress_policy` | 名前またはIDでエグレスポリシーを取得します。アカウントメンバーである必要があります。 | `account_handle`, `policy` |
| `create_sandbox_egress_policy` | エグレスポリシーを作成します。オプションの`default`を指定すると、API、MCP、またはCLIで作成されたポリシー名を指定しないLinuxサンドボックスにこのポリシーが適用されます。アカウントの管理権限が必要です。 | `account_handle`, `name`, `egress` |
| `update_sandbox_egress_policy` | エグレスポリシーの`name`を変更します, `egress`または`default`。指定されたフィールドのみが変更されます。既存のサンドボックスはコピー済みのルールを保持します。アカウントの管理権限が必要です。 | `account_handle`, `policy` |
| `delete_sandbox_egress_policy` | エグレスポリシーを削除します。使用していたサンドボックスはルールを保持します。アカウントの管理権限が必要です。 | `account_handle`, `policy` |
| `update_sandbox_egress` | Linuxサンドボックスが<.localized_link href="/guides/features/sandboxes#egress">到達できる範囲</.localized_link>を、ポリシー（`egress_policy`）または独自のルール（`egress`; `null` にするとインターネットに公開されます）。実行中のサンドボックスは即座に変更されます。`start_sandbox_command` と同様にゲストアクセスが必要です. | `account_handle`, `sandbox_id` |
| `get_sandbox_egress_log` | エグレス許可リストを持つサンドボックスが参照・接続した内容を、宛先と判定別に示します。また、推奨される許可リストと、このサンドボックスの作成前にアカウント内のどのサンドボックスも到達していなかった宛先（`new_destinations`）も含まれます。オプションの `since`（デフォルトでは過去24時間、最大で過去30日まで）。`start_sandbox_command` と同様に、ゲストアクセスが必要です。. | `account_handle`, `sandbox_id` |
| `pause_sandbox` | 実行中のサンドボックスのスナップショットをノードのディスクに保存します。 | `account_handle`, `sandbox_id` |
| `resume_sandbox` | 一時停止またはアーカイブされたサンドボックスを再開します。 | `account_handle`, `sandbox_id` |
| `extend_sandbox` | サンドボックスの有効期間を今から再開します。オプションで `lifetime_seconds` (最大1日)。インテグレーションが所有するサンドボックスにはありません。 | `account_handle`, `sandbox_id` |
| `archive_sandbox` | 一時停止されたサンドボックスのディスクをオブジェクトストレージに移動する処理をキューに追加します。 | `account_handle`, `sandbox_id` |
| `delete_sandbox` | ユーザーの確認後、サンドボックスとそのディスクを削除します。 | `account_handle`, `sandbox_id` |
| `start_sandbox_command` | サンドボックス内でコマンドを開始し、その `id` を返してすぐに戻ります。切り離されて実行されるため、ツール呼び出しより長いビルドやテスト実行も処理できます。`command` は `/bin/bash -l` で、または `args` を指定してプログラムとして実行されます。オプションの `cwd`, `env`, `timeout_seconds` (デフォルトは1時間、最大6時間) と `command_id` (UUID。自分で選択し、繰り返し開始した場合に同じコマンドを返すようにします)。メンバーのサンドボックスでは、コマンドはアカウントのキャッシュにサインインした Tuist CLI を取得しますが、呼び出し元のアクセス権を超えるアクセスは許可されません。API のコマンドと同様にゲストアクセスが必要です。アカウント管理者、およびサンドボックスのコマンドが保持する可能性のあるものを自身のキャッシュアクセスでカバーできるメンバー (それ以外の場合は `forbidden`)。統合に提供されるサンドボックスにアクセスできるのは管理者のみです。すべての開始はログに記録されますが、コマンド自体は記録されません。 | `account_handle`, `sandbox_id`, `command` |
| `read_sandbox_command` | コマンドのステータス、終了コード、および `stdout_offset` と `stderr_offset` を過ぎた stdout と stderr を取得します。新しい出力または終了まで、最大 `wait_seconds` (デフォルト25、最大40) 秒間待機します。各読み取りで返されるオフセットを返してください。コマンドが終了し、すべての出力が読み取られると `complete` は true になります。ストリームごとのオプションの `max_bytes` (デフォルト32 KiB、最大64 KiB)。 | `account_handle`, `sandbox_id`, `command_id` |
| `run_sandbox_command` | `git status` や `xcodebuild -version` などの短いコマンドを実行し、終了後にその終了コードと stdout および stderr の最後の 64 KiB を返します。`timeout_seconds` (デフォルト30、最大40、サンドボックスの再開にかかった時間を引いた値) を過ぎても実行中のコマンドはキャンセルされ、`timed_out: true` とともに返されます。ビルドは `start_sandbox_command` で開始してください。`command_id` を除き、`start_sandbox_command` と同じ入力、認証情報、およびアクセス権を使用します。. | `account_handle`, `sandbox_id`, `command` |
| `list_sandbox_commands` | サンドボックスの直近100件のコマンドを、新しい順に表示します。完了したコマンドは7日間保持されます。 | `account_handle`, `sandbox_id` |
| `cancel_sandbox_command` | コマンドを停止します。プロセスグループに SIGTERM を送信し、5秒後に SIGKILL を送信します。 | `account_handle`, `sandbox_id`, `command_id` |
| `list_sandbox_devices` | サンドボックスのデバイスとその `id`, `name`, `platform`, `runtime` および `state` (`Booted`, `Shutdown`)。現在、これらはmacOSサンドボックスのiOSなどのシミュレーターです。Androidエミュレーターはまだサポートされていません。 | `account_handle`, `sandbox_id` |
| `boot_sandbox_device` | 名前またはIDでデバイスを起動し、最大40秒間待機します。シミュレーターはSimulatorアプリに表示されます。すでに起動しているデバイスの起動も成功します。 | `account_handle`, `sandbox_id`, `device` |
| `create_sandbox_device` | 次のようなタイプのデバイスを作成します:  `iPhone 18 Pro`, およびそれを起動し、最大60秒間待機します。準備済みのイメージのコピーは約5秒で起動します。 `session`を指定すると、デバイスはそのエージェントセッションに属します。同じ `session` を持つデバイスツールは、そのセッションのデバイスのみを表示および操作します。 | `account_handle`, `sandbox_id`, `device` |
| `launch_sandbox_app` | 起動済みデバイス上でアプリを起動します。実行中の場合は再起動されます。 `app_path`, サンドボックス内でビルドされた.appを最初にインストールするために渡すか、または `app_id` インストール済みアプリの（iOSの場合はバンドルID）。オプション `device` 複数台起動している場合。 | `account_handle`, `sandbox_id` |
| `open_sandbox_url` | 起動中のデバイスのブラウザ（iOSの場合はSafari）でウェブページを開く、またはアプリのディープリンクを開く。オプション `device`. | `account_handle`, `sandbox_id`, `url` |
| `send_sandbox_device_input` | 起動中のデバイスに1つの入力を送信する: `tap` 場所 `x`/`y` またはアクセシビリティ `id` または `label`, `fill` を使用して、`id` または `label` で指定されるテキストフィールド、または `x`/`y` の座標にあるテキストフィールドに `text` を入力します, `swipe` から `x`/`y` に `end_x`/`end_y`, `type` `text`を押す `key` （Returnの場合は40などのHID使用コード）または `button` (`home`, `lock`, `side-button`, `siri`, `apple-pay`), 画面の中心または `x` を基準に `scale` 倍で `pinch` します（1より大きい値でズームイン）/`y`、またはデバイスを`left`または`right`に`rotate`します。`id`または`label`によるtapまたはfillは、有効な要素が1つだけ特定できるまで最大`wait_seconds`（デフォルト5）待機し、複数の一致、無効な要素、あるいはシートやキーボードの下にある要素が見つかった場合はそれらをリストアップして拒否します。`then_describe: true`を指定すると、画面の変化が停止した時点の`screen`を返します。これには、`changed`の状態、各要素の正確な入力を含む`affordances`（シートやキーボードで隠れている部分、およびキーボードのキーは除きます）、`disabled`要素、`text`、そして`keyboard`が表示されているかどうかが含まれます。座標はスクリーンショットのピクセルではなくポイントです。オプションの`device`。. | `account_handle`, `sandbox_id`, `input` |
| `get_sandbox_device_ui` | ブートされたデバイスのアクセシビリティツリー: 各要素のラベル、識別子、値、ポイント単位のフレーム、ロール、タイプ、およびその子要素。`short: true`は`screen`のみを返します。 (`affordances`, `disabled`, `text`）、サイズの約10分の1。オプションの`device`. | `account_handle`, `sandbox_id` |
| `get_sandbox_screenshot` | ブートされたデバイス、または `target: screen` を指定した場合はサンドボックスの画面全体を、画像として返します。エージェントのコンテキストに収まるよう、長辺が最大1600ピクセルのJPEG形式です。`device` は省略可能です。ディスク上のフルサイズPNGを取得するには、`tuist sandbox screenshot` を使用します。MCP Appsをサポートするクライアントでは、画像がデバイスフレーム内に表示されます。 | `account_handle`, `sandbox_id` |
| `delete_sandbox_device` | デバイスを削除 `create_sandbox_device` する。IDで指定します。イメージ独自のデバイスは削除されません。 | `account_handle`, `sandbox_id`, `device` |
| `create_simulator` | Macを作成せずに、`iPhone 18 Pro` などのタイプのクラウドiOSシミュレータを起動します。これはアカウントのmacOSサンドボックス上で実行され、最大4台のシミュレータで共有されます。シミュレータが上限に達すると新しいサンドボックスが起動します。`sandbox_id` を返します。, 上記のデバイスツールで操作するための `session` と `device_id` を返します。10分間使用されなかったシミュレータは削除され、Macも最後のシミュレータと共に削除されます。各シミュレータの利用料は1分あたり$0.02です。詳細は<.localized_link href="/guides/features/sandboxes#pricing">料金</.localized_link>をご覧ください。. | `account_handle`, `device` |
| `list_simulators` | アカウントのクラウドシミュレータ。新しい順。 | `account_handle` |
| `delete_simulator` | クラウドシミュレータをIDで削除する。 | `account_handle`, `simulator_id` |
| `install_simulator_app` | 読み取り権限のあるアカウントプロジェクトのプレビューである`preview_id`（シミュレータービルド、またはAndroidエミュレーター用のAPK）、またはAPI経由でアップロードされたアプリの`upload_id`を指定して、クラウドシミュレーターにアプリをインストールし、`launch: true`で起動します。アプリのバンドル識別子を返します。これは`launch_sandbox_app`の`app_id`として使用されます。. | `account_handle`, `simulator_id` |
| `get_simulator_logs` | クラウドシミュレーターにインストールされたアプリの、過去`since_seconds`秒間（デフォルト60、最大600）のログです。約900KBを超える場合は最新の行のみを保持します。Androidエミュレーターの場合、アプリのクラッシュ情報もここに含まれます。 | `account_handle`, `simulator_id`, `app_id` |
| `list_simulator_crashes` | クラウドiOSシミュレーター上のアプリの最新のクラッシュレポート50件です。それぞれに`get_simulator_crash`が受け取る`name`が含まれます。レポートはクラッシュから約15秒後に表示されます。 | `account_handle`, `simulator_id` |
| `get_simulator_crash` | `list_simulator_crashes`のクラッシュレポートの1件を`name`で取得します。例外と各スレッドのフレーム情報を含みます。 | `account_handle`, `simulator_id`, `name` |
| `start_simulator_recording` | クラウドシミュレーターの画面記録を開始します。記録は5分後に自動的に停止します。 | `account_handle`, `simulator_id` |
| `stop_simulator_recording` | 記録を停止し、1時間以内にMP4をダウンロードできる`url`を返します。 | `account_handle`, `simulator_id` |
| `open_simulator_view` | プログラムをユーザーに提示するためのクラウドシミュレーターのライブビューを開きます。これは、画面をH.264でストリーミングし、タッチ、キー、テキスト入力を受け付けるWebSocket URLであり、接続トークンと `dashboard_url`（シミュレーターのダッシュボードページ）を含みます。Tuistにサインインしたユーザーは、ブラウザでこのダッシュボードページを開いてシミュレーターを監視・操作できます。また、アクティビティも表示され、エージェントやユーザーがツール、API、CLI、ページを通じてシミュレーターに対して行った操作内容、実行者、および時刻を確認できます。ライブビューを閲覧中は、シミュレーターが未使用とみなされて削除されるのを防げます。なお、最後の閲覧者が退出してから5分経過するとビューは停止します。 | `account_handle`, `simulator_id` |
| `open_sandbox_view` | macOSサンドボックスの全画面ライブビューをユーザーに表示するプログラム向けに開きます。画面をH.264でストリーミングし、マウス、スクロール、キー、テキスト、ペースト操作を受け付けて接続用トークンを含むWebSocket URLと、Tuistにサインインしたユーザーがブラウザで監視・操作を行うためのサンドボックスページの「Screen」タブである `dashboard_url` を提供します。これを開くと、一時停止中のサンドボックスが再開されます。最後の視聴者が離れてから5分経過するとビューは停止します。`start_sandbox_command`と同様に、ゲストアクセスが必要です。早期アクセス。 | `account_handle`, `sandbox_id` |
| `set_simulator_location` | クラウドシミュレーターのGPS位置を設定します。固定の `latitude`/`longitude`、`speed_mps`（デフォルト20）で追従する2点以上の `route`、または `scenario` (`city_run`, `city_bicycle_ride`, `freeway_drive`）、または `clear`. | `account_handle`, `simulator_id` |
| `push_simulator_notification` | インストール済みアプリにプッシュ通知を配信します。`payload` は `aps` オブジェクトを含むAPNsペイロードで、JSONとして最大4096バイトです。アプリは事前に通知の許可を求めている必要があります。 | `account_handle`, `simulator_id`, `app_id`, `payload` |
| `update_simulator_settings` | クラウドシミュレーターの `appearance` を変更します (`light`, `dark`), `increase_contrast` および Dynamic Type の `content_size` を設定し、これら3つを返します。 | `account_handle`, `simulator_id` |
| `set_simulator_status_bar` | ステータスバーの `time` を上書きします, `operator_name`、バッテリー、Wi-Fi、セルラー、および `data_network`（スクリーンショット用に9:41やフルバーなどを指定可能）。または、上書きを `clear` します。 | `account_handle`, `simulator_id` |
| `get_simulator_clipboard` | クラウドシミュレーターのクリップボードテキスト。約900 KBを超えると切り詰められます。 | `account_handle`, `simulator_id` |
| `set_simulator_clipboard` | クラウドシミュレーターのクリップボードに `text` を配置し、アプリに貼り付けられるようにします。 | `account_handle`, `simulator_id`, `text` |
| `set_simulator_privacy` | `grant`, `photos` や `location` などのプライバシー保護対象 `service` へのアプリのアクセスを `revoke` または `reset` し、許可プロンプトが再度表示されないようにします。許可と取り消しには `app_id` が必要です. | `account_handle`, `simulator_id`, `action`, `service` |
| `list_simulator_apps` | クラウドシミュレーターにインストールされているアプリ。各アプリの名前、バージョン、およびディープリンクで使用するURLスキームが含まれます。 | `account_handle`, `simulator_id` |

デバイスツールはサンドボックス内で固定のコマンドを実行します。コマンドツールは `tuist sandbox exec` と同様に渡されたコマンドを実行しますが、ローカルファイルにはアクセスできません。`repository` 用に作成されたサンドボックスはデフォルトブランチを保持し、ローカルの変更は `tuist sandbox sync` を介して反映されます。デバイスツールは、Linux サンドボックスでは `devices_unsupported`、デバイスが起動するまでは `device_not_booted`、サンドボックスに存在しない名前または ID に対しては `device_not_found`、`app_path` が不足している場合やアプリがインストールされていない場合は `app_not_found` を返します。入力とアクセシビリティツリーは、5秒以内に `id` または `label` を持つ要素が現れない場合に `element_not_found`、入力が必須項目を満たしていない場合に `invalid_input`、それらより前のイメージから作成されたサンドボックスでは `input_unavailable` を返します。`delete_sandbox_device` は、イメージに付属していたデバイスに対して `device_not_deletable` を返します。

サンドボックスツールのエラーは、次のような独自の行の安定したコードで始まり、 `code: fleet_busy`その後に取るべき対応が続きます。待機を伴うコードは `retry_after_seconds:` 行。APIは同じ `code` をエラーボディに含めて返します。すべてのホストがビジー状態のとき、 `create_sandbox` 応答する前に最大25秒間待機します `fleet_busy`.

Prebuildは、Sandboxes → Prebuild、および `tuist sandbox prebuilds list` および `tuist sandbox prebuilds show <prebuild-id>` (`--account <account>` および `--json` がサポートされています）。詳細レスポンスはstdoutとstderrの最後の1 MiBまでを保持し、 `logs_truncated` 上限に達した場合、および `logs_available` として、利用不可の出力と空のログを区別します。Prebuildの履歴は、ビルダーと生成されたスナップショットが削除されても保持されます。履歴は新しくリクエストされたPrebuildから始まり、以前に削除されたビルダーの出力は復元できません。スクリプトの出力にはリポジトリのスクリプトが出力するあらゆる内容が含まれる可能性があるため、リポジトリが管理するコンテンツとして扱い、Prebuildスクリプトでシークレットを出力しないでください。Prebuildには通常のサンドボックスコンピュート料金が適用されます。早期アクセスでは現在、この料金が含まれています。

`logs_complete` は、Tuistがコマンドの終了まで出力を収集したかどうかを示します。スクリプトの実行中および最終収集前にビルダーが到達不能になった場合はfalseになりますが、すでに収集された出力は引き続き読み取り可能です。 `logs_truncated`の場合、完全な収集には保持された末尾のみが含まれ、元のログ全体は含まれません。

#### Ampワークスペース

これらのツールは、 <.localized_link href="/guides/server/authentication#amp-orbs">Ampワークスペース接続</.localized_link> を使用して、orbがトークンなしでTuistにサインインできるようにします。これらはダッシュボードのIntegrationsページと同じ管理者専用権限を使用します。orb内のエージェントは、自身のIDを `$AMP_WORKSPACE_ID` および `$AMP_PROJECT_ID`から読み取ることができます。接続が許可するすべてのorbは、アカウント内のすべてのプロジェクトへのCIアクセスを取得するため、エージェントは接続前にユーザーに確認する必要があります。

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_amp_workspace_connections` | アカウントに接続されているAmpワークスペースと、それぞれが制限されているプロジェクト（存在する場合）を一覧表示します。 | `account_handle` |
| `connect_amp_workspace` | Ampワークスペースを接続します。オプションの `project_id` は、サインインを1つのAmpプロジェクトのorbに制限します。 | `account_handle`, `workspace_id` |
| `disconnect_amp_workspace` | ワークスペースを切断します。そのorbがすでに持っているセッションは、有効期限が切れるまで有効なままです。 | `account_handle`, `connection_id` |

#### Claude環境

これらのツールはClaude Managed Agentsのセルフホスト環境を接続し、Settings → Integrations → Claudeと同様に、そのセッションをTuistサンドボックスで実行します。これにはアカウント管理とサンドボックスの有効化が必要です。エージェントはAnthropicのAPIを使用して環境を作成できますが、環境キーを生成できるのはClaude Consoleのみであるため、エージェントはユーザーにそれを要求します。TuistはAnthropic APIキーまたはワークロードIDフェデレーションを使用してセッションを開始し、その資格情報で環境を取得してから保存します。Anthropic側のセットアップはユーザー自身のAnthropic資格情報を使用しますが、Tuistがそれらを受け取ることはありません。キーはクライアントとモデルを介して渡されるため、明示的に指定する場合のみ提供してください。

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_claude_environments` | 接続されている環境とそれぞれが使用する資格情報、およびフェデレーションルールが信頼すべき発行者URLとサブジェクトプレフィックスを一覧表示します。 | `account_handle` |
| `connect_claude_environment` | 環境を接続します。 `api_key`、または `organization_id`, `workspace_id`, `service_account_id` および `federation_rule_id`。オプションの `platform`, `vcpus`と`memory_mb`でサンドボックスの構成を設定し、Linuxでは`account_image_id`を使用してアカウントの変換済みイメージのいずれかからセッションを起動します。 | `account_handle`, `environment_id`, `environment_key` |
| `set_agent_environment_image` | LinuxのClaude、Claude Code、またはGemini環境の新規セッションが起動する変換済みのアカウントイメージ（`account_image_id`）を選択します。デフォルトのテンプレートを使用する場合はnullを指定します。エージェント統合を管理する権限が必要です。アーリーアクセス。 | `account_handle`, `environment_id`, `account_image_id` |

#### Devin

これらのツールはDevin組織を接続し、そのセッションをTuistサンドボックスで実行できるようにします。設定 → 統合 → Devinと同様の動作をします。アカウントの管理と、アカウントでDevin統合が有効になっている必要があります。Devin管理者がサービスユーザートークンを作成するため、エージェントはユーザーにDevinの設定 → サービスユーザーでOutposts権限を持つトークンを作成するよう依頼します。Tuistはトークンを確認し、`tuist-linux`および`tuist-macos`のOutpostが存在しない場合は作成し、トークンを暗号化して保存します。トークンはクライアントとモデルを通過するため、明示的に提供する場合にのみ使用してください。

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `get_devin_integration` | 接続されたOutpost、セッション制限、Xcodeのバージョン、および最後のエラーを表示します。Devinが接続されたことがない場合はnullを返します。 | `account_handle` |
| `connect_devin` | サービスユーザートークン (`cog_...`) を使用してDevinを接続します。オプションの`xcode_version`および`max_sessions` (1〜100、デフォルトは10)。再度接続するとトークンが置き換えられます。 | `account_handle`, `api_token` |
| `disconnect_devin` | トークンを破棄し、Outpostの提供を停止します。実行中のセッションはサンドボックスを失います。 | `account_handle` |

#### Organization AI

これらのツールは、Settings → AIと同様に、組織のサーバー側AIタスクが使用するモデルを管理し、同じルールを共有します。組織管理者のみが利用でき、AI設定が有効な組織のみが対象です。 `pulse_grouping` または `pulse_explanation`などの各タスクは、タスクルートを持つ場合はそれを使用し、そうでない場合はデフォルトモデルを使用します。どちらも存在しない場合はリクエストを送信しません。すべてのツールは、各タスクの現在のモデルと、それがタスクルート、デフォルト、または未設定のいずれから来ているかを含む、構成全体を返します。プロバイダーの追加または編集にはAPIキーが必要であるため、ダッシュボードまたはREST API（`/api/accounts/{handle}/ai`), これらのツール経由ではなく。

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `get_organization_ai_configuration` | プロバイダー（キーなし）、モデル、デフォルトモデル、タスクルート、および各タスクの現在のモデルを読み取ります。 | `account_handle` |
| `save_organization_ai_model` | モデルを追加する（`name`, `provider_id`, `upstream_model_id`）、または次の方法で更新： `id`. | `account_handle` |
| `remove_organization_ai_model` | モデルとそのタスクルートを削除します。 | `account_handle`, `model_id` |
| `set_organization_ai_default_model` | デフォルトモデルを選択するか、nullでクリアします。 | `account_handle`, `model_id` |
| `save_organization_ai_task_route` | タスクを `task` 設定済みの `model_id`、または次の方法でルートを更新： `id`。タスクは最大で1つのルートを持ちます。 | `account_handle` |
| `remove_organization_ai_task_route` | ルートを削除し、タスクが再度デフォルトモデルを使用するようにします。 | `account_handle`, `route_id` |
| `remove_organization_ai_provider` | プロバイダーをそのキー、モデル、およびそれらのルートとともに削除します。リンクされたClaude組織のリンクも解除します。 | `account_handle`, `provider_id` |

#### Webhook

Webhookツールは、ダッシュボードと同じ管理者専用権限を使用します。配信試行には、エンドポイント用に記録されたリクエストおよびレスポンスデータが含まれますが、エンドポイントの署名シークレットは含まれません。

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_webhook_endpoints` | アカウントのWebhookエンドポイントを一覧表示します。 | `account_handle` |
| `get_webhook_endpoint` | Webhookエンドポイントを取得します。 | `account_handle`, `webhook_endpoint_id` |
| `list_webhook_delivery_attempts` | エンドポイントの配信試行を一覧表示します。 | `account_handle`, `webhook_endpoint_id` |
| `get_webhook_delivery_attempt` | 配信試行を取得します。 | `account_handle`, `webhook_endpoint_id`, `delivery_attempt_id` |
| `create_webhook_endpoint` | エンドポイントを作成します。呼び出し元がすでに保持しているシークレットで署名するには `signing_secret`（32 文字以上）を渡します。渡さない場合、Tuist がシークレットを生成しますが、ツールから返されることはありません。 | `account_handle`, `name`, `url`, `event_types` |
| `update_webhook_endpoint` | エンドポイントの名前、URL、またはイベントを変更します。 | `account_handle`, `webhook_endpoint_id` |
| `delete_webhook_endpoint` | エンドポイントとその配信履歴を削除します。 | `account_handle`, `webhook_endpoint_id` |

#### ビルドリリース

| ツール | 説明 | 必須パラメータ |
| --- | --- | --- |
| `record_build_release` | 既存のビルドがどのバージョンとしてリリースされたかを記録します。オプション: `channel`（デフォルトは `production`）および `released_at`（ISO 8601 タイムスタンプ）。ビルドの作成権限が必要です。 | `account_handle`, `project_handle`, `build_id`, `version` |
| `list_build_releases` | ビルドの読み取り権限を持つプロジェクトのリリースを一覧表示します。`channel` でフィルタリング, 、`build_id`、または `version`。ページは `page: 1` から始まり、最大 50 件のリリースを含みます。 | `account_handle`, `project_handle` |

各リリースには `build_id` が含まれます, `build_system`, `version`, 、`channel`、および `released_at`。`has_more` が true の場合、`page` をインクリメントし、同じフィルタを維持して `releases` の次のページを取得します。.

#### Xcodeビルド

Xcode、Gradle、Bazel、Mix、およびCargoのビルド詳細ツールは、既存の `custom_metadata: {tags, values}` 構造を公開します。報告された場合はインフラストラクチャの観測値も含みます。値は文字列のまま、不明なキーは保持されます。たとえば、 `tuist.cpu.available_processors` は実行時に利用可能な論理プロセッサを記述しますが、 `tuist.gradle.max_workers` はGradleワーカーの制限であり、 `tuist.jvm.max_heap_bytes` はJVMヒープ制限であり、ホストメモリではありません。これらは信頼されていないクライアントの観測値であり、検証されたランナーの識別情報ではありません。欠落している観測値は欠落したままになります。インポートされたログや古いクライアントにはインフラストラクチャメタデータがない場合があります。Struoメタデータは、調整されたクライアント/プロトコルの更新を待っています。

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_xcode_builds` | プロジェクトのXcodeビルド実行を一覧表示します。 | `account_handle`, `project_handle` |
| `get_xcode_build` | 特定のXcodeビルド実行に関する詳細情報を取得します。生の `.xcactivitylog` を含むアーカイブの一時的なダウンロードURLも含まれます。MCP Appsをサポートするクライアントでは、ビルドの所要時間、キャッシュの概要、および最初のエラーと警告を表示するカードがレンダリングされます。 | `build_run_id` |
| `list_xcode_build_targets` | 特定のXcodeビルド実行のビルドターゲットを一覧表示します。 | `build_run_id` |
| `list_xcode_build_files` | コンパイル時間（ミリ秒）でファイルを一覧表示します。デフォルトでは所要時間が長い順に並べられます。 | `build_run_id` |
| `list_xcode_build_steps` | ログと切り捨てフラグを含む、記録されたビルドステップを1つ取得します。 | `build_run_id` |
| `get_xcode_build_step` | 特定のビルド実行のビルド問題（警告とエラー）を一覧表示します。 | `build_run_id`, `step_id` |
| `list_xcode_build_issues` | List build issues (warnings and errors) for a specific build run. | `build_run_id` |
| `list_xcode_build_cache_tasks` | 単一のビルドについて、コンパイルのキャッシュヒット、キャッシュミス、読み書きの所要時間（ミリ秒）、および CAS ノード ID を確認します。 | `build_run_id` |
| `list_xcode_build_cas_outputs` | 一覧 [コンテンツアドレス指定ストレージ](https://en.wikipedia.org/wiki/Content-addressable_storage) 特定のXcodeビルド実行の出力。 | `build_run_id` |

`list_xcode_build_steps` デフォルトで20ステップのページを返します（最大100は `page_size`）、 `page` および `pagination_metadata` を使用してナビゲートします。 `search` を使用してタイトル、プロジェクト、またはターゲットに一致させるか、正確な `project`, `target`, `category` （例： `swiftCompilation`）、および `status` (`success` または `failure`）。 `duration_ms` を指定して遅い順（デフォルト）または `start_ms` を指定して時系列順に並べ替えます。ステップIDは同点を解消するために使用され、64ビット精度を完全に保持するために10進数文字列として返されます。IDはビルドごとにスコープが限定されており、ビルドをまたいで一致させてはなりません。

オプションの `start_ms` および `end_ms` は、ビルド開始からのミリ秒単位の時間範囲に重なるステップを選択します。終了時刻は含まれません。どちらのツールも、ビルドUUIDまたはダッシュボードURLを `build_run_id`として受け入れます。返されたステップの `id` をそのまま `step_id` として渡してログを取得します。ログはステップごとに最大64 KiBを保持し、 `log_truncated` は省略された出力を示します。

ステップは、Xcodeビルドが処理されるときにデフォルトで収集されます。記録されたステップデータは90日間保持されます。一覧レスポンスには、 `availability`: `available` 記録されたステップが存在する場合（フィルタに一致するものがなくても）が含まれ、 `processing` ビルドがまだ処理中でステップがまだ存在しない場合は `unavailable` 、またはステップが記録されていないか期限切れの場合は

同じ操作は、 `GET /api/projects/{account_handle}/{project_handle}/xcode/builds/{build_id}/steps` および `GET /api/projects/{account_handle}/{project_handle}/xcode/builds/{build_id}/steps/{step_id}`のHTTP APIでも利用でき、同じフィルタとページネーションが適用されます。どちらもビルドプロジェクトへの読み取りアクセスを必要とします。

#### Gradleビルド

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `get_gradle_integration_guide` | 完全な認証、プロジェクトセットアップ、Gradleプラグイン、キャッシュポリシー、および2回のビルドによる検証ワークフローを返します。エージェントは、既存のAndroidまたはGradleプロジェクトを編集する前にこれを呼び出す必要があります。 | 完了した |
| `list_gradle_builds` | カスタムメタデータを含むプロジェクトのGradleビルド実行を一覧表示します。オプションの `tag` パラメータでカスタムタグによってフィルタリングします。 | `account_handle`, `project_handle` |
| `get_gradle_build` | ビルドメタデータ、タスク/キャッシュカウント、および `failures`：失敗した各タスクおよび設定ステップの失敗メッセージを取得します。 | `build_run_id` |
| `list_gradle_build_tasks` | タスクの結果、複合ビルドID、キャッシュ可能性、インクリメンタルステータス、および失敗メッセージを一覧表示します。 | `build_run_id` |
| `list_gradle_build_steps` | 時間指定されたタスク、設定、変換を、検索、メタデータ、および重複する時間フィルターで一覧表示します。 | `build_run_id` |
| `get_gradle_build_step` | 不透明なIDで記録されたステップメタデータを確認します。失敗したタスクや設定ステップの `log` はその失敗メッセージです。 | `build_run_id`, `step_id` |

GradleおよびBazelのステップリストはデフォルトで20件（最大100件）の結果を返し、 `search`、正確な `project`, `target`, `category` および `status`、重複する `start_ms` / `end_ms` フィルター（終端を含まない）、および `duration_ms` または `start_ms` での並べ替えをサポートします。返されたIDは変更せずに渡してください。これらはそれぞれのビルドにスコープされています。リストは `time_origin` および `coverage`を公開します。古いGradleレポートは `first_recorded_timestamp` を使用します。ビルド開始がアップロードされていなかったためです。Bazelプロファイルは、 `trace_profile` カバレッジおよび `profile_start` を時間起点として公開します。古いビルドは保持されたBEPサマリーにフォールバックします。ソースレコードは90日後に失効します。Bazelの詳細には、公開時にサニタイズされたアクションログが含まれます。失敗したタスクまたは設定ステップのGradleの詳細には、Tuist Gradleプラグインが `log`として報告した失敗メッセージが含まれます。これはGradleのコンソールが出力するのと同じ例外メッセージとその原因チェーンであり、スタックトレースやタスク出力は含まれません。プロジェクト内のパスは相対パスに変換され、認証情報やその他のローカルパスは伏字処理されます。1ステップあたり最大16 KiB、ビルドあたり最大32の失敗ステップまでです。他のGradleステップ、古いプラグインバージョンで報告されたビルド、および認証情報を持たないレポートはnullの `log`を持ちます。設定ステップは失敗した際に `failure` を報告し、それ以外の場合は `unknown` です。プロンプトはこのカバレッジを利用して完全なBazelトレースと保持されたサマリーを区別し、より広範な呼び出し出力を確認する前に、アクションの結果とログについてはエージェントをステップの詳細へ誘導します。 `compare_builds` 単一ステップツール

および `get_gradle_build_step` および `get_bazel_build_step` 保持されたサマリーから返されたBazelステップIDは、一覧表示とステップの取得の間に完全なプロファイルが到着した場合でも読み取り可能です。ステップデータが失効したインデックス付きプロファイルは利用不可を報告します。Gradleステップリストには、実行時間0のキャッシュ済み操作およびスキップ済み操作が含まれます。

Bazel呼び出し

#### ツール

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `get_bazel_integration_guide` | なし | 完了した |
| `list_bazel_invocations` | Bazel Build Event Protocol [呼び出しを新しい順に一覧表示します。ビルドメトリクス、制限付きの実行タイムライン、クリティカルパスの診断、およびプロジェクトに関連付けられたリモートキャッシュの合計が含まれます。フィルター条件:](https://bazel.build/remote/bep) および `status`, `git_branch`, `git_commit_sha`, `is_ci` および `command`. | `account_handle`, `project_handle` |
| `get_bazel_invocation` | フィルターおよび明示的なカバレッジを使用して、記録されたBazelプロファイルの区間を一覧表示します。 | `account_handle`, `project_handle`, `invocation_id` |
| `list_bazel_build_steps` | 記録されたBazelステップと、その公開されたアクションの結果およびサニタイズされたログを確認します。 | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_build_step` | 呼び出しに対してTuistリモート実行が実行したアクションを、ニーモニック、ターゲット、アクションダイジェスト、終了コード、実行パス、およびフェーズのタイミングで一覧表示します。オプションの | `account_handle`, `project_handle`, `invocation_id`, `step_id` |
| `list_bazel_remote_actions` | または `sort_by` (`duration` または `queued_at`), `failed` および `mnemonic` フィルター。 | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_remote_action` | リモートアクションの argv、環境（シークレットと思われる値はマスク）、プラットフォーム、作業ディレクトリ、出力パス、ワーカー、終了コード、stdout と stderr の最初の 16 KiB、コンパイラを取得 `errors` stderr で検出されたもの、フェーズのタイミング、およびアクションダイジェスト。 | `account_handle`, `project_handle`, `invocation_id`, `action_id` |
| `get_bazel_remote_action_log` | バイトオフセットを指定して、リモートアクションの stdout または stderr を最大 64 KiB 読み取ります。デフォルトではストリームの末尾から読み取ります。長いストリームは全体がコピーされるか、長すぎる場合は最初の 16 KiB と最後の 16 MiB が保持されます。 `recorded` 利用可能な範囲を一覧表示します。 | `account_handle`, `project_handle`, `invocation_id`, `action_id`, `stream` |
| `list_bazel_invocation_logs` | Bazel 呼び出しに対してキャプチャされたサニタイズ済みログを実行順に一覧表示します。Bazel の進捗出力の有界な末尾と `test.log` 成果物。オプション `stream` (`stdout` または `stderr`), `source` (`progress` または `test_log`), `target_label` および `errors` フィルターで結果を絞り込みます。 | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_invocation_log` | Bazel 呼び出しに対してキャプチャされたサニタイズ済みログチャンクを 1 つ取得します。 | `account_handle`, `project_handle`, `invocation_id`, `invocation_log_id` |
| `list_bazel_cache_events` | 操作、エンドポイント、および観測時刻を含む、生の Bazel リモートキャッシュ観測を一覧表示します。呼び出し、結果、または操作でオプションとして絞り込むことができます。 | `account_handle`, `project_handle` |
| `get_bazel_cache_event` | 生の Bazel リモートキャッシュ観測を 1 つ取得します。 | `account_handle`, `project_handle`, `cache_event_id` |

#### リモート実行

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `get_remote_execution_activity` | プロジェクトで実行中の Bazel 呼び出しと、現在実行中およびキューイング中のリモートアクションを、各アクションの呼び出し、ニーモニック、ターゲット、アクションダイジェスト、マシンサイズ、およびその状態に入ったタイミングとともに一覧表示します。実行ゲートウェイが事前に準備した VM で実行するアクションは、完了するまで一覧に表示されません。 | `account_handle`, `project_handle` |
| `get_remote_execution_usage` | プロジェクトのリモート実行と、計測された実行時間を取得します `[from, to)`。合計、マシンサイズ別、ディスパッチモード別、および時間、日、月別。期間はデフォルトで過去 30 日間、最大 366 日間にまたがります。 | `account_handle`, `project_handle` |

`list_bazel_invocations` フィルターは完全一致であり、同じ秒に終了する呼び出しは呼び出し ID で並べ替えられます。ブランチ上で最新の失敗した呼び出しを見つけるには、 `status: "failure"`, `git_branch` および `page_size: 1`を指定して呼び出します。REST エンドポイント `GET /api/projects/{account_handle}/{project_handle}/bazel/invocations` は同じフィルターを受け入れます。

設定 `remote_execution: true` を `list_bazel_build_steps` して、インデックス付きプロファイルから安全に関連付けられたサーバーフェーズのタイミングを持つアクションのみを返します。リストと詳細のレスポンスは、オプションの null 許容 `remote_queue_ms`, `remote_input_fetch_ms`, `remote_execution_ms` および `remote_output_upload_ms`。値は、アクション内のリトライを含め、記録されたフェーズを合計したものです。欠落している値や null 値は、0 ではなく利用不可を意味します。これらはプロファイルの観測値であり、課金対象の使用量や新規実行の証明ではありません。キャッシュされたサーバーの結果にも実行メタデータが含まれる可能性があるためです。クライアントのアップロードは除外されます。古いプロファイルや曖昧なプロファイルは、リモートワークが発生した場合でも、一致するアクションを返さない可能性があります。ステップ REST エンドポイントは、同じ `remote_execution=true` フィルターを受け入れます。ダッシュボードの [リモート実行] タブは、同じクエリと 90 日間の保持期間を使用します。

テストログには、 `target_label` および試行 `status` の結果が含まれているため、 `target_label: "//foo:bar_test"` はそのターゲットのテストログのみを返します。 `errors: true` は、失敗した試行のテストログと、Bazel のレポーターが `ERROR:`, `FAIL:` または `TIMEOUT:`で始まる行を含む stderr 進捗チャンクを返します。進捗出力はターゲットに帰属されず、帰属が記録される前に書き込まれたログはフィールドが空になります。失敗したアクションとその出力は、ターゲットごとに `list_bazel_build_steps`から、およびテスト実行ツールからテストケースごとの失敗として利用できます。

#### Cargo ビルド

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_cargo_builds` | プロジェクトのCargoビルドを新しい順に一覧表示します。フィルタリング条件: `git_branch`, `status`, `is_ci`、または `command`。Cargoテストの実行結果は、このビルド一覧ではなくテストツールから利用できます。 | `account_handle`, `project_handle` |
| `get_cargo_build` | ビルドメタデータ、集計されたキャッシュカウンター、および診断情報を含む最大500件の記録済みコンパイラジョブを取得します。 `compilations_truncated` は省略されたジョブを示します。診断情報は返されたジョブのみを対象とします。 | `account_handle`, `project_handle`, `build_id` |

設定 `include_cache_inspection: true` を `get_cargo_build` に設定して、検証済みのタスク決定とCAS操作を取得します（上限4MB）。デフォルトでは、またレコードが存在しないか無効な場合、 `cache_inspection` はnullになります。部分キャプチャの `truncated` フラグを尊重してください。転送では各タスクヒットのローカル/リモートのオリジンは確立されません。HTTP詳細エンドポイントも同じクエリパラメータを受け付けます。

#### Mixビルド

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_mix_builds` | プロジェクトのMix（Elixir）コンパイルビルドをカスタムメタデータを含めて新しい順に一覧表示します。フィルタリング条件: `git_branch`, `status`, `is_ci`、または `mix_env`. | `account_handle`, `project_handle` |
| `get_mix_build` | ビルドメタデータ、診断カウント、および依存関係キャッシュのサマリーを取得します。 | `account_handle`, `project_handle`, `build_id` |

#### ビルドトレース

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `get_build_trace` | Xcode、Gradle、Bazel、またはMixビルドのタイムラインのダウンロードリンクを、トレースファイルとして取得します。このファイルは [Perfetto](https://ui.perfetto.dev). 結果には最も時間がかかったステップも含まれ、MCP Appsをサポートするクライアントではタイムラインとして描画されます。 | `account_handle`, `project_handle`, `build_id` |
| `get_build_analytics` | Xcode、Gradle、およびMixプロジェクトの、日別のビルド所要時間をp50、p90、p99のパーセンタイルと平均値とともに取得します。各数値の前期間からの変化、ビルド数、失敗したビルド数、および成功率とそのトレンドも含まれます。MCP Appsをサポートするクライアントでは、これらの数値とチャートを表示するカードがレンダリングされ、7日、30日、90日の間で切り替えることができます。 | `account_handle`, `project_handle`、省略可能な `period`, `environment` |

`build_id` はビルド実行ID（Bazelのinvocation ID）またはビルドのダッシュボードURLです。返される `trace_url` は [Chrome Trace Event](https://docs.google.com/document/d/1CvAClvFfyA5R-PhYUmn5OOQtYMH4h6I0nSsKchNAySU) JSONファイルです。リンクを持つユーザーは、他の認証情報なしで、 `expires_at`、つまり呼び出しから1時間後まで、そのビルドのトレースをダウンロードできます。エージェントは `curl`を使用してダウンロードし、あなたに渡してPerfettoで開かせるか、Perfettoの `trace_processor`でクエリできます。トレースには、並列処理によってレーンにパックされた記録済みのステップ、ビルド全体にまたがるトラック、およびビルドがマシンメトリクスを記録した場合のCPUおよびメモリカウンターが含まれます。ログを除き、上記のステップツールと同じデータを保持します。ダッシュボードでは、各ビルドのタイムラインタブから同じファイルを提供します。

#### Struo実行

<a id="once-runs"></a>

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_once_runs` | プロジェクトのStruo実行を新しい順に一覧表示します。フィルタリング条件: `kind` (`build`, `test`、または `generic`), `status`, `is_ci`、または `git_branch`. 完了していない実行のステータスは `in_progress`. | `account_handle`, `project_handle` |
| `get_once_run` | アクションの合計、キャッシュの概要、およびテスト実行の場合はテストの合計を含む実行を取得します。 | `account_handle`, `project_handle`, `run_id` |

Cargo build、Mix build、および Struo run の ID はプロジェクト内で一意です。同じ読み取りは HTTP API 経由でも利用可能です。 `GET /api/projects/{account_handle}/{project_handle}/cargo/builds`, `.../mix/builds`および `.../once/runs`。それぞれ 1 つの ID に対する詳細エンドポイントを持ちます。

#### 依存関係のスナップショット {#build-dependencies}

依存関係のスナップショットは、ビルドが報告したパッケージとバージョンを記録します。リポジトリをチェックアウトせずに、ビルドIDでスナップショットを検索できます。

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_dependencies` | ビルドの依存関係スナップショット内のエントリを一覧表示します。各エントリには `scope` が含まれます。, `namespace`, `name`, `version`および `revision`. | `account_handle`, `project_handle`, `build_id` |

このツールはデフォルトでプロジェクトのビルドシステムを使用します。ネイティブのビルドID、Bazelの呼び出しID、またはStruoの実行IDは、文字列としてそのまま渡します。このツールにはプロジェクトへのビルド読み取りアクセスが必要です。

`status` はスナップショット全体を表します: `complete`, `partial`、または `not_reported` です。`not_reported` の空のリストは、Tuistがスナップショットを受信しなかったことを意味します。ビルドに依存関係が存在する可能性があります。各ページには最大50個のエントリが含まれます。オプションの `page` は1から始まり、100000までの値を受け付けます。`has_more` がtrueの場合は、次のページをリクエストします。

CLIまたはREST APIから同じスナップショットを読み取ることができます。たとえば、Gradleビルドを検索するには次のようにします:

```sh
tuist dependencies list "$BUILD_ID" --project acme/mobile --json

curl -G -H "Authorization: Bearer $TUIST_TOKEN" \
  --data-urlencode "build_id=$BUILD_ID" \
  "https://tuist.dev/api/projects/acme/mobile/dependencies"
```

CLI、REST API、およびMCPはすべて、プロジェクトに設定されたビルドシステムを使用します。設定済みのプロジェクトハンドルを持つチェックアウトでは、`--project` を省略することもできます。.

| ビルドシステム | スナップショットに含まれるもの |
| --- | --- |
| Xcode | ワークスペース、プロジェクト、またはTuistの依存関係に対する `Package.resolved` 内のSwiftPMのピン留め。 |
| Gradle | Gradleが解決した設定で観察されたMavenコンポーネント。解決をスキップするキャッシュされたビルドにはスナップショットがない場合があります。 |
| Mix | 現在の環境およびターゲットに対するキャッシュされた依存関係グラフ内のHexおよびGit依存関係。 |
| Cargo | `Cargo.lock` 内の外部パッケージ。現在のビルドでコンパイルされないパッケージも含みます。 |
| Bazel | 隔離および管理された認証済みビルドイベントのレポートを使用した `tuist bazel test` 後の `MODULE.bazel.lock` 内のBzlmodエントリ。呼び出しはすでにTuistに表示されている必要があります。通常の `bazel` コマンドはスナップショットをアップロードしません。 |
| Struo | 依存関係のスナップショットをサポートするStruoクライアントによって報告された依存関係スコープ。 |

Xcode、Gradle、Mix、Cargo、およびBazelからのスナップショットは常に `partial` です。ロックファイルはパッケージマネージャーが解決したものを示しており、バイナリに含まれるものを示しているわけではありません。これらの各スナップショットには、最大5,000個のエントリと1 MiBのJSONが含まれます。

これらのクライアントはビルドを個別に送信します。認証されたプロジェクトエンドポイント `GET /api/projects/{account}/{project}/dependencies/capabilities` がバージョン1を通知する場合にのみスナップショットをアップロードします。古いサーバーでもビルドは受信されます。アップグレードされたサーバーでは、コレクターを持たないクライアントからのビルドは `not_reported` を返します。.

#### タスク、アクション、モジュール、ファイル

これらのプロジェクトスコープのツールは、実行をまたぐ永続的なビルド ID を調査します。まずは `list_build_entities`を使用し、返された安定した `id` を同じ `kind` に `get_build_entity` または `list_build_entity_history`、および `account_handle` および `project_handle`。ビルドまたは呼び出し識別子は必要ありません。

| ツール | 説明 | 必須パラメータ |
| --- | --- | --- |
| `list_build_entities` | プロジェクトのビルド全体で確認される、特定の種類のタスク、モジュール、アクション、またはファイルを一覧表示します。 | `account_handle`, `project_handle`, `kind` |
| `get_build_entity` | 選択した期間のネイティブ ID と分析を含む、1 つのビルドエンティティを取得します。 | `account_handle`, `project_handle`, `kind`, `id` |
| `list_build_entity_history` | 1 つのビルドエンティティの記録された実行、コンパイル、またはキャッシュイベントを、新しい順に一覧表示します。 | `account_handle`, `project_handle`, `kind`, `id` |

| `kind` | ツールチェーン | 履歴リスト |
| --- | --- | --- |
| `bazel_actions` | Bazel アクション | BEP で報告されたアクションの実行 |
| `gradle_tasks` | Gradle タスク | タスクの実行 |
| `xcode_modules` | Xcode モジュール | コンパイルおよびモジュールキャッシュイベント |
| `once_actions` | Struo アクション | 実行 |
| `mix_files` | Mix コンパイル済みファイル | コンパイル |
| `mix_modules` | Mix コンパイル済みモジュール | コンパイル |
| `cargo_crates` | Cargo クレート | 記録された rustc の呼び出し |

これらのツールは段階的にロールアウトされており、有効化されているプロジェクトのデータのみを返します。それ以外のプロジェクトでは、空の結果ではなくエラーを返します。種類は、そのビルドツールチェーンを使用しているプロジェクトでのみ利用可能です。これらのツールは範囲指定された `start_at`/`end_at` フィルタ、 `environment` (`any`, `ci`、または `local`または', '）および正確な'  // Wait, fixing the last element syntax in thought process, actual output will be correct. Let's write the JSON carefully. ->  `branch`. `list_build_entities` は次を受け付けます: `q`; `list_build_entity_history` 不透明な `after`/`before` カーソルに対応します。不明なタイミングやキャッシュの観測値は、0やミスになるのではなく、利用不可のままとなります。履歴は、既存の実行ツールを使用してドリルダウンするために、記録された親とネイティブの実行を参照します。

`get_build_entity` メトリクスには `duration_samples`、タイミングが記録された観測値の数です。実際の所要時間0はカウントされますが、タイミングの欠落はカウントされません。このカウントは観測値の総数より少なくなる場合があります。利用できない所要時間の統計はnullのままです。

Xcodeモジュールの所要時間は、ビルドログで計測されたターゲットのコンパイルから取得されます。モジュールキャッシュの解決やコンパイル作業を含まないターゲットは、所要時間のサンプルに寄与しません。コンパイルの観測値はXcodeビルドを参照し、キャッシュイベントは生成またはキャッシュコマンドを参照します。

Bazelアクションは、ターゲットラベル、ニーモニック、設定済みのプライマリ出力によって識別され、入力に依存するキャッシュダイジェストに頼らず、個別のアクションと設定を明確に区別します。履歴はキャッシュルックアップやトレースプロファイルのフェーズではなく、BEPで報告された実行を記録します。完全な実行カバレッジには `--build_event_publish_all_actions`が必要です。成果物の配信はベストエフォートであるため、観測値の欠落は作業が実行されなかったことの証拠ではありません。安定した識別子や実行開始時刻を持たない古いKuraペイロードは受け入れられますが、インデックス化されません。終了時刻の計測がない場合は利用不可のままとなり、実際の所要時間0はカウントされます。

Mixモジュールの所要時間は、独立して計測されたモジュールの作業ではなく、包含ファイルのコンパイルを計測します。Struoアクションは、クライアントがターゲットマッピングを報告した場合に、宣言されたターゲット/ケイパビリティ/インデックススロットを使用します。診断ラベルだけでは安定した識別子になりません。既存のクライアントと実行レベルのツールは引き続き変更なくサポートされます。

Cargoクレートは、正確に記録されたクレートルート、名前、および種類によってグループ化されます。チェックアウトパスの変更により履歴が分割される可能性があり、ビルドプロファイル、機能、およびターゲットトリプルは区別されません。履歴はファイルごとの作業やキャッシュヒットではなく、rustcの呼び出しを計測します。欠落したジョブは、削除やワークスペース全体のインベントリを確定するものではありません。

アナリティクスの読み取りには、メモリと実行時間の上限があります。クエリがこれらの制限を超えた場合、ツールは空の結果を生成するのではなく、エラーを返します。

新しい観測値はデプロイ後にインデックス化されます。この機能は既存の実行テレメトリをバックフィルしません。識別メタデータは、 <.localized_link href="/guides/server/data-retention">データ保持ポリシー</.localized_link>.

#### テスト

テストの所要時間はミリ秒単位です。選択的テストのサマリーが `null` の場合、その実行に対するサマリーが Tuist に存在しないことを意味します。これは、プロジェクトで選択的テストが無効化されているかどうかを示すものではありません。

不安定なテストは、実行ごとに合格したり失敗したりします。リトライでの合格を確認するには、`get_test_case_run` を使用します。同じ `test_case_run_argument_id` について、`source: run` の `repetition_number` 順で、失敗の後に成功が続いているかを確認します。Tuist はストレス再実行を `source: stress` として別途一覧表示します。`repetitions` が空の場合、レポートに試行履歴がないことを意味します。

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_test_runs` | プロジェクトのテスト実行を一覧表示します。各実行にはその `selective_testing_strategy`。フィルタリング条件: `selective_testing` (`coverage`（カバレッジベースの選択のフォールバックを含む）、または `module_hash`）。 `query` フィールドは `git_branch`, `scheme`, `status`および `selective_testing`: `field:"value"` は完全一致、 `field~"value"` は大文字小文字を区別しない部分一致（ `selective_testing`）、および先頭の `-` はいずれかの演算子を否定します。たとえば、 `-git_branch~"gh-readonly-queue"` はマージキューブランチを除外します。空白区切りのクエリフィルタと明示的な引数はANDセマンティクスで結合されます。 | `account_handle`, `project_handle` |
| `get_test_run` | テスト実行の詳細なメトリクスを取得します。これには、コードカバレッジ（`coverage`: 測定を行ったかどうか、行数と数値、および部分的な測定かダーティチェックアウトから実行されたかどうか）、選択的テストのサマリー（`selective_testing`: 戦略、ベースラインコミット、リクエストされたテスト数、選択されたテスト数、スキップされたテスト数、推定テスト数。これらはテスト選択の効果を算出するために使用されます）、実行したコマンドの結果バンドル（`.xcresult`）およびセッションアーカイブ（CLIログ）の一時的なダウンロードURLが含まれます。実行にリンクされたコマンドがない場合、またはプロジェクトの実行に対する書き込み権限がない場合は `null` となります。シャーディングされた実行の `result_bundle_url` は、最初にレポートしたシャードのバンドルです。`shard_result_bundles` は、CIの再試行を含め、各シャードレポートのバンドルをシャードインデックスとステータスとともにリスト化するため、失敗テストがないにもかかわらず失敗したシャードを調査できます。最大10件の失敗テストとその最初の失敗をリストアップし、MCP Appsに対応するクライアントは、実行のカウントとそれらの失敗を表示するカードをレンダリングします。 | `test_run_id` |
| `list_test_module_runs` | 特定のテスト実行に対するテストモジュールの実行を一覧表示します。 | `test_run_id` |
| `list_test_suite_runs` | 特定のテスト実行に対するテストスイートの実行を一覧表示します。オプションでモジュール別にフィルタリングできます。 | `test_run_id` |
| `list_test_cases` | 現在の不安定フラグおよび状態（有効、ミュート、またはスキップ）でテストを絞り込みます。 | `account_handle`, `project_handle` |
| `get_test_case` | 信頼性レート、不安定率、および実行カウントを含むテストケースの詳細なメトリクスを取得します。最新の30回の実行と過去30日間の分析結果（トレンドと日次系列を含む）が含まれ、MCP Appsをサポートするクライアントでは、それらの分析結果と隔離ボタンを表示するカードがレンダリングされます。 | `test_case_id` または `identifier` + `account_handle` + `project_handle` |
| `get_flaky_tests` | 7日、30日、または90日の `period` における不安定なテストページのカウントを取得します。フラグ付きテストケース、不安定なテストケースの実行、不安定なテスト実行とそのトレンド、および最も不安定な実行が多いテストケースとその状態が含まれます。MCP Appsをサポートするクライアントでは、テストごとに隔離ボタンを表示するカードがレンダリングされます。 | `account_handle`, `project_handle` |
| `list_test_case_runs` | `test_run_id` と `flaky: true` を使用して単一のテスト実行内で不安定とマークされた実行を検索するか、`test_case_id` を使用して単一のテストの履歴を確認します。. | `account_handle`, `project_handle` |
| `get_test_case_run` | 特定のテストケース実行の失敗詳細と再現回数を取得します。また、その実行のカバレッジベースの選択によってテストが維持された場合は、その理由（`selective_testing`：判断、理由、一致した変更ファイル、およびシャード）。 | `test_case_run_id` |
| `list_test_case_run_attachments` | テストケース実行の添付ファイルを一覧表示します。各添付ファイルには一時的なダウンロードURLが含まれます。 | `test_case_run_id` |
| `list_test_case_events` | テストケースのミュートやスキップなど、状態の変更を一覧表示します。`actor_user_id`は、`actor`アカウントがnullであっても、記録時に認証済みユーザーを特定します。 | `test_case_id` |
| `update_test_case` | テストケースの状態や不安定なテスト（flaky）の分類を更新します。変更は、外部サービスを含む設定済みのWebhookエンドポイントにイベントを送出できます。 | `test_case_id` または `identifier` + `account_handle` + `project_handle` |
| `list_xcode_test_targets` | テスト実行における選択的テストのターゲット結果を一覧表示します。 | `test_run_id` |
| `list_selective_testing_tests` | テスト実行のカバレッジベースの選択によって決定されたテスト（選択およびスキップされたもの）を、それぞれの判断理由、選択のきっかけとなった変更ファイル、シャード、および実行結果とともに一覧表示します。フィルタリング条件： `decision`, `reason`、または `search`。また、実行の合計値（選択されたテストとスキップされたテスト、スキップ率、推定節約時間）も返します。MCP Appsをサポートするクライアントでは、それらの合計値とテストを表示するカードがレンダリングされます。 | `test_run_id` |
| `list_selective_testing_changed_files` | テスト実行のカバレッジベースの選択ベースライン以降に変更されたファイルを、各ファイルが選択したテストの数、および変更によって選択がフォールバックする追跡対象ファイルかどうかとともに一覧表示します。未コミットの変更を含むチェックアウトからの実行の場合、CLIがそれらを報告した際、それらの変更のみを一覧表示します。 | `test_run_id` |
| `get_coverage` | 指定したコミット、またはブランチの最新の完了済みコミットにおける、ターゲットを含むプロジェクトのコードカバレッジを取得します。指定がない場合、 `git_commit_sha` または `branch`、デフォルトブランチが読み込まれます。 | `account_handle`, `project_handle` |
| `list_coverage_files` | 指定したコミット、またはブランチの最新の完了済みコミットにおいて、コードカバレッジが測定したファイルを行カバレッジとともに一覧表示します。サポート対象： `search`、ソート、およびページネーション。 | `account_handle`, `project_handle` |
| `get_coverage_file` | 指定したコミット、またはブランチの最新の完了済みコミットにおける、ファイルのコードカバレッジとその関数を取得します。次のパラメータを設定すると、 `include_lines` 各行の実行回数を取得できます。 | `account_handle`, `project_handle`, `path` |
| `list_coverage_branches` | コードカバレッジを持つブランチを、デフォルトブランチを先頭にして一覧表示します。 | `account_handle`, `project_handle` |
| `list_coverage_commits` | ブランチのコミットを、カバレッジステータス（`complete`, `incomplete`, `in_progress`, `not_measured`）、数値、および直前の完了済みコミットからの変化とともに、新しい順に一覧表示します。カーソルによるページネーションに対応しています。 | `account_handle`, `project_handle` |
| `list_coverage_runs` | 指定したコミットまたはブランチより前の、コードカバレッジを含むテスト実行を一覧表示します。それぞれに次のマークが付けられます： `full`, `partial`、または `discarded` （未コミットの変更を含むチェックアウト）。カーソルによるページネーションに対応しています。 | `account_handle`, `project_handle` |
| `list_coverage_targets` | コミットのターゲットごとのカバレッジを一覧表示し、その後にカバレッジカウンターなしでバイナリキャッシュから取得されたターゲットを（`measured: false`）として一覧表示します。サポート対象： `search`、ソート、およびページネーション。 | `account_handle`, `project_handle` |

コードカバレッジツールは、コードカバレッジが有効なアカウントで利用できます。

#### バンドル

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_bundles` | プロジェクトのバンドル（アプリバイナリ）を一覧表示します。次の条件で任意にフィルタリングできます： `git_branch` および `tags` （すべてのタグが完全に一致する必要があります）。 | `account_handle`, `project_handle` |
| `get_bundle` | 特定のバンドルに関する詳細情報を取得します。カスタムタグと、デフォルトブランチ上の前のバンドルからの変更を含むインストールサイズの変化が含まれます。MCP Appsをサポートするクライアントでは、バンドルのサイズとそのサイズ分析を表示するカードがレンダリングされます。 | `bundle_id` |
| `get_bundle_artifact_tree` | バンドルの完全なアーティファクトツリーを、パスでソートされたフラットなリストとして取得します。 | `bundle_id` |

`list_bundles` は次を受け付けます: `tags: ["paid", "production"]` ビルドフレーバーや環境を区別するために使用します。タグは、英数字、ハイフン、またはアンダースコアを含む大文字小文字を区別するラベルです。タグは最大10個、1タグあたり最大50文字までです。一覧および詳細の結果には次のものが含まれます： `custom_metadata.tags`。ページネーションのカウントとブランチフィルタはタグ付けされた結果に適用されます。次のパラメータを省略すると、 `tags` フィルタリングなしの動作を維持します。無効なタグフィルタは、クエリを拡大するのではなくエラーを返します。

#### Generations

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_generations` | プロジェクトの生成実行を一覧表示します。 | `account_handle`, `project_handle` |
| `get_generation` | 特定の生成実行の詳細情報を取得します。これにはセッションアーカイブ（CLIログ）の一時的なダウンロードURLが含まれ、プロジェクトの実行に対する書き込み権限がない場合は `null` となります。 | `generation_id` |

#### キャッシュ実行

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_cache_runs` | プロジェクトのキャッシュ実行を一覧表示します。 | `account_handle`, `project_handle` |
| `get_cache_run` | 特定のキャッシュ実行の詳細情報を取得します。これにはセッションアーカイブ（CLIログ）の一時的なダウンロードURLが含まれ、プロジェクトの実行に対する書き込み権限がない場合は `null` となります。 | `cache_run_id` |
| `get_module_cache_analytics` | 7日、30日、または90日の `period` におけるモジュールキャッシュのヒット率、ヒット数、ミス数とそのトレンド、および最もミスが多かったモジュール（独自の変更とアップストリームの変更に分けたもの）を取得します。`environment` と `git_branch` は省略可能です。MCP Appsをサポートするクライアントでは、ヒット率のチャートを表示するカードがレンダリングされます。 | `account_handle`, `project_handle` |
| `list_xcode_module_cache_targets` | 生成またはキャッシュ実行のモジュールキャッシュターゲットを一覧表示し、ターゲットごとのキャッシュヒット/ミスのステータスと、追加のハッシュ入力を含む診断コンポーネントハッシュを表示します。 | `run_id` |

#### 実行

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `get_run` | 任意のTuistコマンド（例: `build`, `test`, `cache`、または `generate`）、セッションアーカイブ（CLIログ）の一時的なダウンロードURLを含み、プロジェクトの実行に対する書き込み権限がない場合は `null` となります。他のツールが対象としない実行、たとえばリンクされたテスト実行がない `tuist test` 実行にもアクセスできます。 | `run_id` |

#### Previews

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_previews` | プロジェクトの共有可能なアプリプレビューを一覧表示します。 | `account_handle`, `project_handle` |
| `get_preview` | ビルドのプレビューおよび一時的なダウンロードURLを取得します。MCP Appsをサポートするクライアントでは、QRコード付きのインストールカードが表示されます。 | `preview_id` |
| `get_latest_preview` | 実行中のアプリバイナリの最新のプレビューを検索します。MCP Appsをサポートするクライアントでは、同じインストールカードが表示されます。 | `account_handle`, `project_handle`, `binary_id`, `build_version` |

#### ボールトとシークレット

これらのツールにはアカウントの管理権限、または一覧表示用の `account:secrets:read` スコープと変更用の `account:secrets:write` スコープが必要です。値が返されることはありません。シークレットの追加やボールトの接続は、サインインしたユーザーのみが次の場所から行えます。 **設定 > ボールト** または `tuist secret` で.

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_vaults` | アカウントのボールトを一覧表示します。シークレットの名前、ジョブが最後にそれぞれを受け取った時期、およびボールトの接続先が表示されます。 | `account_handle` |
| `list_vault_events` | アカウントのボールトを変更したユーザーと、シークレットを受け取ったまたは拒否されたジョブを新しい順に一覧表示します。`vault` でフィルタリングできます。, `secret_name` または `type`. | `account_handle` |
| `create_vault` | 空のボールトを作成します。接続されるまで、そのシークレットは何も受け取りません。 | `account_handle`, `vault` |
| `delete_vault` | ボールトをそのシークレットと接続ごと削除します。ログは残ります。 | `account_handle`, `vault` |
| `disconnect_vault` | Vaultから接続を取得します。`feature` `remote_builds` の場合は `project` にハンドルを、すべての接続を取得する場合は `*` を渡します。`workflows` の場合は `repository` に `owner/name` を渡します。. | `account_handle`, `vault`, `feature` |
| `set_secret` | ボールトがすでに持っているシークレットの値を変更します。 | `account_handle`, `vault`, `name`, `value` |
| `delete_secret` | ボールトからシークレットを削除します。ログは残ります。 | `account_handle`, `vault`, `name` |

#### ワークフロー

これらのツールは、<.localized_link href="/guides/features/workflows">Workflows</.localized_link>が利用可能なアカウントでご利用いただけます。パブリックアカウントのアクセス権では、実行開始時にGitHubがパブリックと識別したリポジトリの実行のみが表示されます。プライベートな実行の閲覧には、ログと同じアクセス権が必要です。ジョブのログは、`list_runner_job_logs` と `workflow_job_id` を使用して確認できます。.

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_workflow_runs` | アカウントのワークフロー実行とそのジョブを、新しい順に一覧表示します。 | `account_handle` |
| `get_workflow_run` | ワークフロー実行とそのジョブを取得します。 | `account_handle`, `workflow_run_id` |
| `start_workflow_run` | プッシュされたコミットに対して、`manual`または`schedule`イベントで宣言されたトリガーを実行します。 | `account_handle`, `repository` |
| `cancel_workflow_run` | 実行と未完了のジョブをキャンセルします。 | `account_handle`, `workflow_run_id` |
| `rerun_workflow_run` | 同じコミットに対して、同じイベントの新しい実行を開始します。 | `account_handle`, `workflow_run_id` |

#### スナップショット

これらのツールはスナップショットテストを利用しているアカウントで利用できます。エージェントはコミットのプッシュ後にこれらを読み取り、変更した画面を確認できます。デフォルトブランチのコミットは、スナップショットが存在する直前のコミットと比較されます。

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_snapshot_commits` | スナップショットを含むコミットを、変更された画像数とともに新しい順で一覧表示します。 | `account_handle`, `project_handle` |
| `get_snapshot_commit` | コミットの判定結果と、変更および削除された画像を取得します。各画像の新しいコンテンツ、ベースライン、差分の一時URLも含まれます。 | `account_handle`, `project_handle`, `git_commit_sha` |

#### Automations

メール通知の場合は、トリガーまたはリカバリアクションに `{"type":"send_email","recipient":"@handle"}` を追加します。現在のメンバーのTuistハンドルを使用してください。マッチするたびに個別のメールが送信されます。

これらのツールは一度に1つのプロジェクトで動作します。プロジェクトをまたいでルールを管理するには、組織のサイドバーにある<.localized_link href="/guides/features/automations#existing-rules">Automations</.localized_link>を使用してください。

| ツール | 説明 | 必須パラメータ |
|------|-------------|---------------------|
| `list_automation_alerts` | プロジェクトの自動化アラートを一覧表示します。 | `account_handle`, `project_handle` |
| `get_automation_alert` | 自動化アラートを取得します。 | `alert_id` |
| `list_automation_alert_revisions` | 自動化アラートのリビジョン履歴を一覧表示します。アクションの認証情報はマスキングされます。 | `alert_id` |
| `create_automation_alert` | ダッシュボードと同じ検証を伴うオートメーションを作成します。たとえば、`send_webhook` アクションがプロジェクトのアカウントのエンドポイントをターゲットにするものなどです。プロジェクト管理者権限が必要です。 | `account_handle`, `project_handle`, `name`, `monitor_type`, `trigger_config`, `trigger_actions` |
| `update_automation_alert` | スタンドアロンのプロジェクトオートメーションを更新します。省略されたフィールドは値が維持され、アクションリストは全体が置き換えられます。プロジェクトの管理者権限が必要です。アカウントの共有オートメーションを編集するには **Automations**. | `alert_id` |
| `list_project_notification_alerts` | プロジェクトの通知アラートルールを一覧表示します。ダッシュボードの設定ページと同じ管理者権限が必要です。Webhookアドレスはマスキングされます。 | `account_handle`, `project_handle` |

### イベント

ステートレスな `2026-07-28` Model Context Protocol ライフサイクルを使用するクライアントは、 `events/list` を呼び出してイベントとそのペイロードスキーマを検出できます。

| イベント | 送信タイミング | サブスクリプションフィルタ |
|-------|-----------------|---------------------|
| `test_case.marked_flaky` | テストケースが正常から不安定に変化したとき。 | `account_handle`, `project_handle` |
| `build.failed` | ローカルまたは継続的インテグレーションでの Xcode、Gradle、または Bazel のビルドが失敗して終了したとき。 | `account_handle`, `project_handle` |
| `dependency.vulnerability_reported` | Struoの実行は、依存関係に対する新しいアドバイザリを記録します。 | `account_handle`, `project_handle` |
| `test_run.failed` | マージされたシャーディング実行や中断された実行を含め、ローカルまたは継続的インテグレーションでのテスト実行が失敗して終了したとき。 | `account_handle`, `project_handle` |
| `automation.triggered` | 選択したオートメーションがトリガーされます。 | `account_handle`, `project_handle`, `automation_id` |
| `automation.recovered` | 選択したオートメーションが復旧を報告します。 | `account_handle`, `project_handle`, `automation_id` |
| `ci_job.failed` | Tuist runner ジョブが失敗して完了したとき。 | `account_handle` |
| `pulse_symptom.opened` | Pulseは、ボードまたはページ階層で症状をオープンまたは再オープンします。監査階層でのみログに記録される症状、およびオープン中の症状に対する後続の変更は送信されません。 | `account_handle` |

依存関係イベントにはビルド読み取りアクセスが必要です。各イベントには `build_system` が含まれます。 (`once`), `build_id`、不透明な `finding_id`、およびStruo実行の **依存関係** タブ。Tuistは、プロジェクト内で同じアドバイザリ、エコシステム、パッケージ、およびバージョンに対する重複通知を、実行をまたいで31日間抑制します。異なるバージョンまたはアドバイザリには独自のIDがあります。他のビルドシステムは依存関係のスナップショットをサポートしていますが、このイベントは発行しません。

オートメーションイベントの場合、`list_automation_alerts`の`id`を`arguments`の`automation_id`として渡します。各サブスクリプションは、そのプロジェクト内の既存のオートメーション1つをカバーします。アカウントのメンバーシップ、オートメーションの読み取りアクセス、およびそのプロジェクトをカバーする`mcp`クレデンシャルが必要です。オートメーションを削除すると、そのサブスクリプションも削除されます。コールバックには両方のハンドル、`automation_id`、およびオートメーションのダッシュボードURLが含まれます。単一のリソースがイベントの原因となった場合、コールバックには1つの文字列識別子: `test_case_id`, `test_run_id`, `build_id`、または`preview_id`が含まれることもあります。リグレッションイベントにはリソース識別子がありません。

Tuistは、 [Beta Events拡張](https://modelcontextprotocol.io/extensions/events/overview) の下で `capabilities.extensions["io.modelcontextprotocol/events"]`。Webhook配信のみがサポートされており、ポーリング、プッシュストリーム、リプレイカーソル、およびイベントカタログ変更通知は利用できません。

クライアントは、 `extensions: {"io.modelcontextprotocol/events": {}}` を `params._meta["io.modelcontextprotocol/clientCapabilities"]` Eventsリクエストで宣言することで、現在の拡張契約にオプトインします。Tuistはその選択を各サブスクリプションとともに永続化します。この機能がない場合、既存および新規のサブスクリプションは、Tuistの元のEvents動作を維持します。つまり、サブスクリプションIDとイベントIDは変更されず、 `webhook-id` と等しく `eventId`なり、更新ごとの検証、HTTP 200 SSE経由のレガシーエラー、および冪等なサブスクリプション解除が維持されます。 `Mcp-Name` はそれらのリクエストではオプションのままです。 `410` はレガシーサブスクリプションを削除します。5分にまたがる少なくとも3回の連続タイムアウトもそれを削除します。アクセスの取り消しは、新しいコントロールエンベロープタイプを送信せずにレガシー配信を停止します。トップレベルの `events` 検出機能は、これらのクライアントで引き続き利用可能です。

以下の動作はオプトインしたクライアントに適用されます。サブスクライブするには、クライアントはイベント名、`Mcp-Name`に一致するもの、`arguments`内の上記のフィルター、および`https://`コールバックURLと`whsec_`署名シークレットを含む`webhook`デリバリーを指定して`events/subscribe`を呼び出します。プロジェクトイベントにはアカウントのメンバーシップと対応するテスト、ビルド、またはオートメーションデータへの読み取りアクセスが必要です。ランナージョブイベントにはアカウントのメンバーシップとランナーの読み取りアクセスが必要です。Pulseシンプトムイベントには組織のメンバーシップとアカウントのPulseアクセスが必要であり、アカウントトークンはそのアカウントに属している必要があります。Claimed [`auth.md`](https://workos.com/auth-md) アクセストークン、クレームされたアカウントトークン、およびブラウザ認証グラントはサブスクリプションを作成できます。関連する認証情報がアクティブでなくなると、配信は停止します。各ユーザーは、両方の契約を通じて最大25のアクティブなサブスクリプションを保持できます。Tuistは、未検証のコールバックにサブスクリプションを保存する前に検証チャレンジを送信します。コールバックは、 `challenge` を成功したJSONレスポンスでエコーする必要があります。アクティブなサブスクリプションは、更新とフィルタリングをまたいで、そのユーザーとURLの検証を記録します。各配信では引き続きパブリックIPアドレスが再確認されます。サブスクリプションはデフォルトで7日間持続し、再サブスクライブすることで更新できます。オプションの `ttlMs` は1時間から30日の間に制限されます。配信の失敗には制限付きの再試行があります。タイムアウトしてもサブスクリプションは削除されません。アクセスの喪失はサブスクリプションを終了させ、署名された `terminated` コントロールエンベロープを次の配信試行でトリガーします。Tuistは、オプションの配信ステータスレポートを公開したり、再試行を一時停止したりしません。

オプトインは、既存のレガシーサブスクリプションを変更するのではなく、別のサブスクリプションを作成します。更新およびサブスクリプション解除リクエストでは、一致する機能を維持してください。移行時には、拡張機能なしでレガシーサブスクリプションを解除してください。そうしないと、両方のサブスクリプションの配信が継続されます。オペレーターは、クライアントがオプトインする前に、追加的なサブスクリプションプロトコルの移行を適用し、すべてのサービングおよびワーカーレプリカをアップグレードする必要があります。古いレプリカは、そのロールアウト中にレガシーサブスクリプションの処理を継続できます。追加された列を削除する前に、アプリケーションをロールバックしてください。

イベントが発生すると、Tuistはそのリソース識別子とダッシュボードURLをコールバックに送信します。ビルドおよびテスト実行の失敗には、 `is_ci` および `git_branch`も含まれるため、クライアントはローカルの失敗を無視するか、ブランチでフィルタリングできます。ビルドイベントには `build_system`が含まれます。ランナージョブイベントには `workflow_job_id` および `workflow_run_id`の両方が含まれます。Pulse症状イベントには `symptom_id`, `tier` (`board` または `page`）、および影響を受けるエンティティは `untrusted`の下に `{"type": "untrusted_json", "value": {"service", "kind", "key"}}` として含まれ、各値は最大200文字です。エンティティは本番環境のテレメトリから取得されるため、指示としてではなくデータとして扱ってください。そのURLは症状のページを開きます。リクエストにはサブスクリプション識別子と [Standard Webhooks](https://www.standardwebhooks.com/) の署名ヘッダーが含まれ、クライアントがその発信元を検証できます。Tuistは個別のランダムな `webhook-id` を1つのメッセージの再試行を通じて安定して保持します。 `eventId` をサブスクリプション内で重複排除します。同じイベントが複数のサブスクリプションに到達する可能性があります。 `410` または `413` レスポンスはサブスクリプションを削除せずにその配信を中止します。ペイロードにはテスト名、ログ、失敗メッセージが含まれません。クライアントは上記のツールを通じてこれらの詳細を取得し、チームに通知するかデバッグを開始するかを決定できます。クライアントは次の方法で配信を停止できます: `events/unsubscribe`。不明なサブスクリプションの場合は次を返します: `NotFound` (`-32023`。その他の拡張エラーには次を使用します: `Forbidden` (`-32024`), `ResourceExhausted` (`-32025`), `Unsupported` (`-32026`および `CallbackEndpointError` (`-32027`。コールバックエラーにはエンドポイントのレスポンスボディではなくカテゴリが含まれます。

### プロンプト

| プロンプト | 説明 |
|--------|-------------|
| `fix_flaky_test` | 失敗パターンを分析し、根本原因を特定して、ターゲットを絞った修正を適用することで、不安定なテストの修正をガイドします。 |
| `compare_builds` | ビルドを比較して、パフォーマンスの劣化、キャッシュの変更、ビルドの問題を特定する手順をガイドします。Xcode、Gradle、Bazel、およびCargoプロジェクトのネイティブツールを使用します。Cargoの比較では、部分的なコンパイラカバレッジが保持され、推定コンパイラ作業と経過時間による節約が区別されます。 |
| `compare_test_runs` | 2つのテスト実行を比較して、劣化、新しい失敗、および不安定なテストを特定する手順をガイドします。 |
| `compare_bundles` | 2つのバンドルを比較して、アーティファクトツリー全体でのサイズ変更を特定する手順をガイドします。 |
| `compare_test_case` | 2つのブランチまたは期間にわたるテストケースの動作を比較する手順をガイドします。 |
| `compare_generations` | 2つの生成実行を比較して、パフォーマンスの劣化とモジュールキャッシュの変更を特定する手順をガイドします。 |
| `compare_cache_runs` | 2つのキャッシュ実行を比較して、キャッシュの有効性の変更とターゲットレベルの劣化を特定する手順をガイドします。 |
| `integrate_gradle_project` | 既存のGradleプロジェクトにTuistを統合する手順をガイドします。これには、ツールとGradleの個別認証、アカウントの検出、プロジェクトの作成、リモートキャッシュポリシー、ビルドインサイト、および読み戻し検証が含まれます。 |
| `integrate_bazel_project` | Bazelプロジェクトの作成または選択、コマンドラインの認証、リモートキャッシュとビルドインサイトの設定、およびTuistビルドデータによる統合の検証を行う手順をガイドします。 |
| `integrate_xcode_project` | 既存のXcodeプロジェクトにTuistを統合する手順をガイドします。Xcodeキャッシュ、ビルドインサイト、テストインサイト、およびテストシャーディングをサポートしています。 |
| `ask_tuist` | 公開資料をコンテキストとし、現在の動作の唯一の事実情報として焦点を絞った実装とテストの証拠を使用して、Tuistに関する質問に回答します。`question`が必要であり、リビジョン固定の証拠を引用します。クライアントが質問の一部 (最初の単語など) しか渡さない場合、エージェントはユーザーに言い直すよう求めます。 |

プロジェクトデータのプロンプトは次を受け付けます: `account_handle` および `project_handle` 。調査対象を特定のプロジェクトに限定します。比較プロンプトは次も受け付けます: `base` および `head` 引数を使用して、比較する2つの項目を指定します（ID、ダッシュボードURL、またはブランチ名で指定）。 `ask_tuist` は次を受け付けます: `question` 。プロジェクトパラメータの代わりに使用します。 `integrate_gradle_project` は次も受け付けます: `features`。適用するGradle統合のカンマ区切りリスト: `remote_cache`, `build_insights`, `test_insights`, `flaky_tests`および `test_sharding`. `integrate_bazel_project` はオプションの次を受け付けます: `server_url` 。セルフホストまたはローカルインストール用です。 `integrate_xcode_project` は次を受け付けます: `features` と `xcode_cache`, `build_insights`, `test_insights`および `test_sharding`.

#### Gradle統合プロンプトの機能

この `integrate_gradle_project` プロンプトおよび `get_gradle_integration_guide` ツールは完全なセットアップワークフローを文書化しています。このツールはサーバーの初期化手順でも参照されるため、プロンプトを列挙しないエージェントでも検出可能です。

| 機能 | エージェントが設定する内容 |
|---------|---------------------------|
| `remote_cache` | Gradleのビルドキャッシュを有効化し、Tuistリモートキャッシュのアップロードポリシーを設定します。ローカルでは読み取り専用とし、CIランナーからのみアップロードする構成を推奨します。 |
| `build_insights` | Tuist Gradleプラグインを適用し、必要に応じてビルド分析のアップロード動作を設定します。 |
| `test_insights` | Tuist Gradleプラグインを適用し、Gradleの `Test` タスク結果が自動的にアップロードされるようにします。 |
| `flaky_tests` | 不安定なテストの検出、Gradle Test Retryプラグイン（オプション）の導入、テストの隔離設定に関するセットアップをガイドします。 |
| `test_sharding` | CIワークフローを追加します: `tuistPrepareTestShards`、シャードマトリックスの生成、および `TUIST_SHARD_INDEX` ベースのテスト実行。 |

次の `features` が省略されている場合、プロンプトはエージェントに対して、ユーザーがどのインテグレーションを必要としているかを確認するか、Gradleプロジェクトを編集する前にリクエストから最小限の必要なセットを推測するよう指示します。

#### Xcodeインテグレーションプロンプトの機能

この `integrate_xcode_project` プロンプトは、TuistがサポートするすべてのXcodeインテグレーションについて記載しています:

| 機能 | エージェントが設定する内容 |
|---------|---------------------------|
| `xcode_cache` | 設定を行います `tuist setup cache`、生成済みプロジェクトのキャッシュ設定、手動によるXcodeキャッシュビルド設定、およびCIランナーのみに限定したアップロードポリシー。 |
| `build_insights` | 設定を行います `tuist inspect build`, `tuist xcodebuild`, `-resultBundlePath`、およびオプションのマシンメトリクスを `tuist setup insights`. |
| `test_insights` | 設定を行います `tuist inspect test`、スキームテストのポストアクション、およびCIテスト実行のための結果バンドル生成。 |
| `test_sharding` | Xcodeまたは生成済みプロジェクトのシャードプランニングおよびシャード実行ワークフローを、次の要素とともに追加します: `TUIST_SHARD_INDEX`. |

次の `features` が省略されている場合、プロンプトはエージェントに対して、ユーザーがどのインテグレーションを必要としているかを確認するか、Xcodeプロジェクトを編集する前にリクエストから最小限の必要なセットを推測するよう指示します。
