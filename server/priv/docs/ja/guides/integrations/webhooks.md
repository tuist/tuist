---
{
  "title": "Webhooks",
  "titleTemplate": ":title | インテグレーション | ガイド | Tuist",
  "description": "HTTPSエンドポイントをTuistのイベントにサブスクライブし、署名付きペイロードで配信を検証し、ダッシュボードからすべての試行を確認できます。"
}
---
# Webhook {#webhooks}

Webhooksを使用すると、Tuist内で変更が発生した瞬間にシステムを反応させることができます。関連するイベント（新しいテストケースの検出、プレビューのアップロード完了、不安定なテストの修復など）が発生すると、TuistはそのイベントタイプにサブスクライブしているすべてのエンドポイントにHTTP POSTを送信します。リクエストボディはJSONエンベロープであり、各配信にはエンドポイントの署名シークレットで検証できる署名ヘッダーが含まれています。

宛先URLを登録し、必要なイベントを選択するだけで、Tuistが署名、リトライ、配信の監査ログを処理します。

## Webhooksの受信手順 {#steps}

以下の手順で、アプリでイベント通知の受信を開始できます。

1. [受信したいイベントを特定する](#event-types) アプリケーションで受信したいイベントを特定します。
2. [Webhookエンドポイントを作成する](#create-an-endpoint) ローカルサーバー上のHTTPエンドポイント（URL）として作成します。
3. Tuistからのリクエストを処理する [ペイロードを解析し、](#payload) を返します [2xxステータス](#responding) Tuistが配信を成功としてマークするようにします。
4. [署名の検証](#verify-signature) すべてのリクエストで、それがTuistから来たものであることを証明します。
5. を使用する [イベントログ](#inspect-deliveries) をTuistダッシュボードで利用し、ビルド中にデバッグします。

## イベントタイプ {#event-types}

Tuistはイベントを、それらが記述するリソースごとにグループ化します。エンベロープ内の`type`フィールドはドット区切りの表記（`{resource}.{action}`）を使用します。これは、ダッシュボードでサブスクライブする値と同じです。

{{webhook_events_table}}

今後、さらに多くのイベントタイプが追加される予定です。まだ提供されていないイベントタイプが必要な場合は、お知らせいただければカタログに追加します。

## エンドポイントの作成 {#create-an-endpoint}

エンドポイントはアカウントごとに設定されます。 **Webhook** をアカウント設定から開き、 **「エンドポイントを追加」**, をクリックして、以下を指定します。

- **名前** — リストでのエンドポイントの表示名。
- **エンドポイントURL** — `https://` を使用する必要があります。.
- **リッスンするイベント** — 特定のイベントを選択するか、 **「すべて選択」** をグループレベルで使用します。Tuistは、サブスクライブされたイベントのいずれかが発生したときにのみ、エンドポイントにPOSTを送信します。

![2つのイベントにサブスクライブされた2つのWebhookエンドポイントが表示されるエンドポイントリスト](/images/guides/integrations/webhooks/endpoints.png)

保存すると、Tuistは新しい署名シークレットを生成して一度だけ表示します。すぐにアプリケーションの設定にコピーしてください。ダッシュボードから再度取得することはできません。紛失した場合は、 **シークレットのローテーション** エンドポイントのアクションメニューから新しいものを発行します。

<img src="/images/guides/integrations/webhooks/create-endpoint.png" alt="The Webhook endpoint creation modal with name, URL, and grouped event-type checkboxes" style="max-width: 500px;" />

## ペイロード {#payload}

各配信は単一のJSONオブジェクトです。エンベロープは、配信の重複排除、ルーティング、監査に使用できるメタデータで、イベント固有のリソーススナップショットをラップします。

| フィールド     | 説明                                                              |
| --------- | ------------------------------------------------------------------------ |
| `id`      | この配信に固有のUUID。リトライ時に重複排除するために使用します。 |
| `type`    | ドット区切りのイベントタイプ。例: `test_case.updated`.                         |
| `created` | Tuistが配信をキューに追加したUnixタイムスタンプ（秒）。           |
| `object`  | リソーススナップショット。形状はイベントタイプによって異なります。              |

各イベントタイプの正確なペイロードスキーマは、 [Tuist APIリファレンス](https://tuist.dev/api/docs#section/Webhook-events) の **Webhookイベント** — 各イベントには、コードジェネレーターから `$ref` できる `components.schemas` 配下に一致する `WebhookXxxEvent` スキーマがあります。

`test_case.updated`ペイロードには、書き込みの原因となった遷移をリスト化した`events`配列（`marked_flaky`, `muted`, `unskipped`, …). `actor_user_id`は、レガシーアカウントID（`actor_id`）がnullの場合でも、手動で編集を行ったユーザーを識別します。古いサーバーでは`actor_user_id`が省略される場合があります。. `alert_id`は、変更をトリガーした自動化アラートを識別します。

テストケースのスナップショットには、`account_handle`、, `project_handle`、およびダッシュボード内のテストケースへの `url` が含まれます。

### プロジェクトイベント {#project-events}

自動化を作成せずにアカウント内の全プロジェクトの通知を受け取るには、これらのイベントを直接サブスクライブします。各`object`には`project_id`が含まれます。.

- `build.failed`には`build_system`が含まれます, `build_id`（Bazelの呼び出しID）、`is_ci`、および`git_branch`.
- `test_run.failed`には`test_run_id`が含まれます, `is_ci`、および`git_branch`.
- `preview.published`には`preview_id`が含まれます。Tuistがプレビューレコードを作成したときに発生する`preview.created`とは異なり、このイベントはアップロードが完了するまで待機します。リモートビルドからのプライベートアップロードでは送信されません。

ネットワーク信頼経由で認証情報なしに報告されたビルドおよびテストの失敗では、Webhookは送信されません。不明なブランチは空の文字列になります。

### 自動化イベント {#automation-events}

特定のルールからのイベントを受け取るには、`automation.triggered`または`automation.recovered`をサブスクライブします。<.localized_link href="/guides/features/automations">オートメーション</.localized_link>で、配下のプロジェクトを確認し **対象** および追加 **Webhookを送信** の **アクション** または **リカバリー**, をそれぞれ設定します。一致するイベントをサブスクライブしているアカウント内のエンドポイントのみが表示されます。以下のようなワンタイムイベントには **プレビュー公開** にはリカバリーアクションがありません。

`automation`フィールドには、オートメーションの`id`, `name`、および`monitor_type`が含まれます。`object`には、テストケースのスナップショット、上記のプロジェクトイベントフィールド、または監視対象メトリクスの`project_id`, `category`, `current`, `previous`, `deviation`、および条件設定が含まれます。<.localized_link href="/guides/integrations/amp">Amp</.localized_link>は、テストが不安定になったときにスレッドを起動するためにこれらのイベントを使用します。

対象 **支出**, `automation.triggered` を選択します。このルールは組織全体に適用され、プロジェクトや回復アクションは設定されていません。`object` には `account_name` が含まれます。, `product`, `measure` (`actual` または `projected`), `amount_cents`, `threshold_cents`, `currency` (USD)、`period_start`、`period_end`.

### スナップショットイベント {#snapshot-events}

`snapshot.changed` は、プロジェクトのデフォルトブランチへのコミットで、スナップショットを含む以前のデフォルトブランチのコミットと比較して<.localized_link href="/guides/features/snapshots">スナップショット</.localized_link>が変更または削除された場合、プルリクエストでのレビュー有無にかかわらず送信されます。新しいスナップショットの追加だけでは送信されず、CI を失敗させることもありません。1つのイベントで、そのコミットのすべてのセット、シャード、再実行をカバーします。Tuist は CI で `tuist coverage complete` が実行された時点で、または実行されない場合は最後の結果から5分後にこれを1回送信します。数時間後に CI を再実行すると再度送信される可能性があるため、すでに処理済みのコミットを識別するには `git_commit_sha` を使用してください。

`object` には `account_handle` と `project_handle`、比較対象となった `git_commit_sha` と `previous_commit_sha`、ダッシュボード上のコミットへの `url`、および変更された最初の100件の `images` が含まれます。コミットメッセージに `Amp-Thread-ID` トレーラーが含まれ、プロジェクトが GitHub リポジトリに接続されている場合、`amp_thread_id` と `amp_thread_url` には変更を行った Amp スレッドが指定されるため、受信側でイベントをそのスレッドに転送できます。

### リクエストヘッダー {#request-headers}

各リクエストには、次のHTTPヘッダーも含まれます。

| ヘッダー              | 説明                                                                                   |
| ------------------- | --------------------------------------------------------------------------------------------- |
| `Content-Type`      | 常に `application/json`.                                                                    |
| `User-Agent`        | `Tuist-Webhooks/1.0`.                                                                         |
| `Tuist-Event-Id`    | ボディの `id` と同じUUID。ペイロードを解析する前にヘッダーをログに記録する場合に便利です。     |
| `Tuist-Event-Type`  | ボディの `type` と同じ文字列。                                                            |
| `Tuist-Signature`   | HMAC-SHA256署名。`t={timestamp},v1={hex_digest}` 形式で記述されます。詳細は以下を参照してください。          |
| `Idempotency-Key`   | `id` と同じUUID。リクエストをキューイングする受信側は、これを使用してリトライを認識できます。             |

## Webhookへの応答 {#responding}

配信を確認するには、エンドポイントで任意の `2xx` ステータスコードを返す必要があります。`2xx` 範囲外の応答、および接続失敗やタイムアウトは、配信失敗として扱われ、リトライされます。Tuistは `3xx` 応答にリダイレクトしないため、リダイレクトせずに正規のURLで直接応答してください。

ハンドラーは **高速に**: Tuistは最大 **10秒** レスポンスのためです。重い処理（別のAPIの呼び出し、データベースの更新、通知の送信など）を行う場合は、リクエストを受け付けて非同期で処理してください。早期にレスポンスを返すことで、ダウンストリームサービスの一時的な遅延に対する耐性も高まります。

## 署名の検証 {#verify-signature}

エンドポイントのURLを知っている人なら誰でもPOSTリクエストを送信できます。署名用シークレットを使用すると、Tuist以外からのリクエストをサーバー側で拒否できます。

Tuistは、すべてのリクエストに対して以下を計算します。

```
signed_payload = "{timestamp}.{raw_request_body}"
signature      = HMAC-SHA256(signing_secret, signed_payload)
header         = "t={timestamp},v1={hex(signature)}"
```

自サーバー側で検証するには:

1. `Tuist-Signature`ヘッダーを読み取り、`t=`（タイムスタンプ）と`v1=`（16進ダイジェスト）の部分に分割します。
2. タイムスタンプがサーバーの現在時刻から **5分** 以上経過している場合、リクエストを拒否します。これにより *リプレイウィンドウを* 制限できますが、完全に閉じることはできません。以下の冪等性と組み合わせて使用してください。
3. `HMAC-SHA256(signing_secret, "{timestamp}.{raw_body}")`を再計算し、その結果をダイジェストと **一定時間で比較します。**.
4. ペイロードの`id`（`Tuist-Event-Id`ヘッダーとしても公開されます）に基づいて配信の重複を排除します。これはリトライ間で安定しているため、処理済みのIDを永続化することで、キャプチャされたリクエストが許容ウィンドウ内でリプレイされるのを防ぎ、リトライ時の二重処理からも保護されます。

> [!IMPORTANT] 生のボディを使用する
> 署名はTuistが送信したバイト列に対して計算されます。検証前にWebフレームワークがJSONを再解析および再シリアル化すると、ダイジェストが一致しなくなります。生のボディ（Rackの`request.body.read`やExpressの生の`Buffer`など）をキャプチャし、それを検証関数に渡してください。

Node.jsでの参考となる検証実装です。受信側が記述されている言語に応じて、同じ4つのステップ（ヘッダーの解析、タイムスタンプのずれの確認、HMACの再計算、一定時間での比較）に翻訳してください。

```javascript
import crypto from "node:crypto";

function verifyTuistSignature(rawBody, header, secret, toleranceSeconds = 300) {
  const parts = Object.fromEntries(
    header.split(",").map((kv) => kv.split("=", 2))
  );
  const timestamp = Number(parts.t);
  const signature = parts.v1;
  if (!timestamp || !signature) return false;

  const drift = Math.abs(Math.floor(Date.now() / 1000) - timestamp);
  if (drift > toleranceSeconds) return false;

  const expected = crypto
    .createHmac("sha256", secret)
    .update(`${timestamp}.${rawBody}`)
    .digest("hex");

  const a = Buffer.from(expected, "hex");
  const b = Buffer.from(signature, "hex");
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}
```

## リトライ {#retries}

Tuistは、`2xx`以外のステータスを返す、タイムアウトする、または接続に失敗した配信をリトライします。スケジュールは固定されています。

| 試行回数 | 送信前の待機時間 |
| ------- | ------------------- |
| 1       | （即時）         |
| 2       | 1分            |
| 3       | 5分           |
| 4       | 30分          |
| 5       | 2時間             |
| 6       | 8時間             |
| 7       | 24時間            |

エンドポイントが`Retry-After`ヘッダー（秒単位）を含む`429 Too Many Requests`を返すと、Tuistはその時間（最大10分、ヘッダーがない場合は1分）待機してから再試行します。この待機時間は7回の試行にはカウントされません。このような待機が30回続いた後、`429`レスポンスは上記のスケジュールに従います。

7回目の試行が失敗すると、配信は永続的に失敗としてマークされます。各試行は送信時のタイムスタンプで署名されるため、リプレイ保護ウィンドウはリトライ時にも引き続き適用されます。ウィンドウを拡大する必要はありません。

## 配信の検査 {#inspect-deliveries}

エンドポイントを開く **Webhook** ページで配信履歴を確認できます。詳細ページには以下の情報が表示されます。

- 1つの **サマリーカード** 配信先URL、マスクされた署名シークレット、登録済みイベント、作成日時が表示されます。
- 1つの **配信チャート** 選択した期間内の累計と失敗回数が表示されます。
- 1つの **イベントテーブル** ステータス、イベントタイプ、またはイベントIDでフィルタリングできます。

![サマリーカードとイベント配信チャートを表示するWebhookエンドポイント詳細ページ](/images/guides/integrations/webhooks/endpoint-detail.png)

イベントをクリックすると、その試行における完全なリクエストとレスポンス（Tuistが送信した正確なペイロード、ヘッダー、アップストリームのステータスコード、レスポンスボディ）を確認できます。これはサーバーが受信したデータと同一であるため、署名検証の不一致やアップストリームの5xxエラーをデバッグする最も迅速な方法です。

![サマリー、リクエストヘッダーとボディ、およびアップストリームのレスポンスを表示するWebhookイベント詳細ページ](/images/guides/integrations/webhooks/event-detail.png)

配信記録は無期限に保持されるため、統合のデバッグ時に過去にさかのぼって確認できます。ダウンストリームシステムで永続的なコピーが必要な場合（コンプライアンスなど）、配信受信時に独自のインフラストラクチャでキャプチャしてください。

## エンドポイントのローテーションまたは削除 {#rotate-or-delete}

どちらの操作も、エンドポイント行のケバブメニューとエンドポイントの詳細ページにあります。

- **シークレットのローテーション** - 新しい署名シークレットを生成し、1度だけ表示します。既存のコンシューマーは更新するまで検証に失敗するため、デプロイと同時にローテーションを計画してください。
- **エンドポイントの削除** - エンドポイントを削除し、配信を停止します。すでに記録された配信試行は、標準の保持期間が切れるまで保持されます。

## セキュリティに関する注意事項 {#security}

- エンドポイントURLはHTTPSである必要があります。Tuistは平文の宛先への配信を拒否します。
- Tuistは各配信前に宛先ホスト名を解決し、ループバック、RFC1918、リンクローカル、ULA、およびクラウドメタデータアドレス（`169.254.169.254`, `fd00::/8`、…）を拒否します。これにより、設定ミスのあるWebhookがTuistサーバーを実行しているホストのスキャンや攻撃に悪用されるのを防ぎます。
- エンドポイントURLと署名シークレットは保存時に暗号化されます。これらはBearerクレデンシャルとしてGDPR/CCPAのデータエクスポートから除外されます。
- 署名シークレットは1度だけ表示されます。パスワードと同様に扱い、リポジトリではなくシークレットマネージャーに保存してください。
