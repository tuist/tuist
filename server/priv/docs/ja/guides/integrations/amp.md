---
{
  "title": "Amp",
  "titleTemplate": ":title | Integrations | Guides | Tuist",
  "description": "テストが不安定になる場合など、Tuistの自動化イベントを、調査して対応する長時間稼働のAmpスレッドに送信します。"
}
---
# Amp {#amp}

[Amp](https://ampcode.com) スレッドはWebhookを受信できます。Tuistの自動化をスレッドに向けると、自動化が発火するたび（たとえばテストが不安定になったときなど）に長時間稼働するスレッドが起動し、テスト、プロジェクト、およびダッシュボードのリンクを手に取ります。各イベントに対してスレッドで何をするかを指示できます。テストの履歴を調べたり、新しいスレッドで修正を開始したり、チームの [Space](https://ampcode.com/docs/spaces) やSlackに投稿したり、あるいは単に実行リストを保持したりできます。

他のレシーバーと同じ署名付き<.localized_link href="/guides/integrations/webhooks">Webhook</.localized_link>を使用し、さらに署名を検証して各イベントをスレッド内のメッセージに変換する小さなAmpプラグインが追加されます。

## セットアップ {#setup}

Ampワークスペースに [orbs](https://ampcode.com/docs/orbs) およびTuistアカウントでWebhookと<.localized_link href="/guides/features/automations">Automations</.localized_link>を管理する権限。

1. **プラグインをインストールします。** ファイルは1つだけです [`tuist-webhooks.ts`](https://github.com/tuist/tuist/blob/main/.amp/plugins/tuist-webhooks.ts)。スレッドでAmpに次のように依頼します:

   > ワークスペースのプラグインに<https://raw.githubusercontent.com/tuist/tuist/main/.amp/plugins/tuist-webhooks.ts>を追加してください。

   自分専用にインストールするには、代わりに「my personal plugins」と依頼するか、`.amp/plugins/tuist-webhooks.ts`としてリポジトリに保存してそこでだけ使用します。プラグインは、スレッドからリッスンを要求されるまで何も実行しません。

2. **Tuist MCPサーバーをスレッドに接続します。** 次のものを [Tuist MCPサーバー](/guides/features/agentic-coding/mcp) Ampに追加し、Tuistアカウントとプロジェクトの管理者としてサインインします。スレッドはこれを使ってTuistをセットアップし、後で各テストを調査します。

3. **スレッドにリッスンを指示します。** Orbスレッドを開始します（Spaceを使用している場合はそのSpace内で）、監視するアカウントとプロジェクト、および各イベントに対するアクションを指示します。例:

   > acme/appの不安定なテストをリッスンします。不安定になったテストごとに、Tuist MCPサーバーを使って最近の実行を確認し、原因がコード側にある場合は修正用のスレッドを開始します。いずれの場合も、Spaceに1行の要約を投稿してください。

   スレッドはプラグインの`tuist_webhooks_listen`ツールをあなたのアカウントで呼び出します。プラグインはそのスレッド用のWebhook URLを登録し、署名用シークレットを生成し、Tuist MCPサーバーを介してその両方を使用してTuist Webhookエンドポイントを作成し、にサブスクライブします。 **automation.triggered** と **automation.recovered**. URLもシークレットもスレッドには表示されません。次にスレッドは、 **Send webhook** アクションをそのエンドポイント用に作成するか（`create_automation_alert`）、あなたに確認した後、既存のオートメーションにそのアクションを追加します。テストをミュートまたはスキップするアクションを追加する前にも確認を求めます。

代わりにTuistを手動でセットアップするには、アカウントを指定せずにスレッドにリッスンを指示します。 **TuistのWebhook URLをコピー** メッセージボックスの上にボタンが表示されます。URLはパスワードとして扱ってください。アカウントで **Webhooks**, をクリックし、 **エンドポイントを追加**, を貼り付けて、 **automation.triggered** と **automation.recovered**. Tuistが一度だけ表示する署名用シークレットを、プロジェクトまたは個人のAmpシークレットとして`TUIST_WEBHOOK_SECRET`という名前で保存します。スレッドには保存しないでください。次に、プロジェクトで [設定](https://ampcode.com/docs/orbs/handling-secrets)スレッド内では決して行わないでください。次に、Tuistアカウントで **Automations**, 配下のプロジェクトを確認します **場所**, をクリックし、 **アクションを追加 → Webhookを送信** オートメーション上でエンドポイントを選択し、その下に追加します **リカバリ** テストが復旧したことを知るのにも役立ちます。プラグインは、署名が検証できないリクエストをすべて破棄します。

その後、テストの自動化がトリガーまたはリカバリするたびに、スレッドに次のようなメッセージが送信されます:

```text
Tuist automation "Flaky test detection" triggered for AppTests/LoginTests/testRetry in acme/app.
```

その後に、イベントの詳細がJSON形式で続きます。タイプと `id`、自動化、テストケースID、およびテストケースのダッシュボードの `url` が含まれます。.

代わりに、アカウント内で不安定とマークされたすべてのテストに反応させるには、誰がマークしたかに関わらず、エンドポイントを次のものに購読させます: **test_case.updated**. プラグインは、テストを不安定としてマークする更新のみを転送します。どちらか一方を購読してください。両方を購読すると、Send webhookアクションを持つ自動化によってフラグが立てられたテストが2回届いてしまいます。

## 知っておくと便利な情報 {#good-to-know}

- **スレッドは残しておいてください。** リッスンしているスレッドをアーカイブすると配信が一時停止され、復元するまでそのURLはイベントを受け付けなくなります。スペース内のスレッドはスヌーズできないため、スレッドはそこに表示されたままになります。
- **各スレッドには固有のURLがあります。** 別のスレッドにリッスンを依頼すると、新しいURLが割り当てられます。イベントをそこに移動するには、Tuistのエンドポイントを更新してください。古いスレッドのWebhookは、Ampのトリガー設定から削除します。
- **通信量** AmpのWebhookは、最初に10イベントのバーストを受け付け、その後は1分あたり10イベントを受け付けます。ビジー状態のときは `Retry-After` ヘッダー付きで `429` を返し、Tuistはその時間だけ待機してから再試行します。この際、配信の再試行回数は消費されません。 **既存のマッチに適用** をビジーなプロジェクトで有効にすると、多数のイベントが一度にキューイングされ、数分かけて順次届きます。
- **配信は最低1回行われます。** Tuistは再試行時にイベントの `id` を再利用し、プラグインはすでに処理済みのIDをスキップします。
- **イベントの詳細** スレッドにはテストログではなく、識別子とリンクが渡されます。<.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP server</.localized_link> をスレッドに接続し、実行、失敗、および履歴を読み取れるようにします。
