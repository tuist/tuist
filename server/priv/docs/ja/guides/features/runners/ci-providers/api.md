---
{
  "title": "API",
  "titleTemplate": ":title · CIプロバイダー · Runners · 機能 · ガイド · Tuist",
  "description": "独自のGitフォージまたはオーケストレーターからTuist Runnersでジョブを実行します。1回のAPIリクエストでジョブを作成し、Webhookで追跡できます。"
}
---
# API {#api}

独自のrunnerプロトコルを持たないGitフォージ、マージキュー、およびエージェントオーケストレーターは、Tuist Runnersで直接ジョブを実行できます。1回のリクエストでジョブを作成すると、選択した<.localized_link href="/guides/features/runners/profiles">プロファイル</.localized_link>のTuistマシンがコミットをチェックアウトしてスクリプトを実行し、Tuistが結果をWebhookエンドポイントに報告します。

## ジョブの実行 {#run-a-job}

1. **アカウントトークンの作成** `account:runners:write` スコープで作成します。

   ```bash
   tuist account tokens create my-org --scopes account:runners:write --name forge
   ```

2. **ジョブを作成します。** 一般的な呼び出し元は、pushフックからこれを実行し、マシンがリポジトリをクローンできるように短命なトークンを使用します。

   ```bash
   curl -X POST https://tuist.dev/api/accounts/my-org/runners/jobs \
     -H "Authorization: Bearer $TUIST_TOKEN" \
     -H "Content-Type: application/json" \
     -d '{
       "profile": "tuist-macos",
       "repository_url": "https://git.example.com/acme/app.git",
       "clone_token": "<short-lived token>",
       "commit_sha": "4f1c2d0e9b8a7c6d5e4f3a2b1c0d9e8f7a6b5c4d",
       "ref": "refs/heads/main",
       "default_branch": "main",
       "name": "test",
       "script": "mise install\nmise run test",
       "secrets": { "SIGNING_KEY": "..." },
       "timeout_minutes": 30,
       "idempotency_key": "acme/app:4f1c2d0e:test"
     }'
   ```

   レスポンスはジョブとその `workflow_job_id` です。これは **Runners** セクションにすぐに表示され、プロファイルのマシンが空き次第すぐに開始されます。ウォームマシンは通常、数秒以内に開始します。

3. **ジョブの追跡** `runner_job.started` と `runner_job.completed` に<.localized_link href="/guides/integrations/webhooks">Webhookエンドポイント</.localized_link>をサブスクライブします。完了イベントにはジョブの `conclusion` が含まれます。: `success`, `failure`、または `cancelled` です。`GET /api/accounts/my-org/runners/jobs/{workflow_job_id}` をポーリングしたり、`GET /api/accounts/my-org/runners/jobs/{workflow_job_id}/logs` からログを読み取ったりすることもできます。.

## Gitフォージの統合 {#integrate-a-git-forge}

runnerプロトコルを持たないフォージは、小さなブリッジを介して接続します。これはフォージ自体のサービスでも、フックから呼び出す関数でも構いません。

1. **Push時**, フォージのpushフックがブリッジに到達します。ブリッジはフックを検証し、コミットに必要なチェックを決定し、ジョブのタイムアウト後に失効するリポジトリの読み取り専用クローントークンを発行します。
2. **各チェックに対して**, ブリッジは `idempotency_key` を `<repository>:<commit>:<check>` に設定してジョブを作成するため、再配信されたフックでも新しいものは作成されません。返された `workflow_job_id` を保存し、フォージでチェックを保留中としてマークできます。
3. **`runner_job.started` と `runner_job.completed` 時**, ブリッジはエンドポイントのシークレットで `Tuist-Signature` ヘッダーを検証し、`workflow_job_id` または `idempotency_key` でチェックを見つけ、`conclusion` でフォージのコミットステータスを更新します。ステータスをTuistダッシュボードのジョブページにリンクすることもできます。
4. **Pushがコミットを置き換えた場合**, ブリッジは古いコミット用に作成したジョブをキャンセルします。

## ジョブの実行方法 {#how-the-job-runs}

マシンはHTTPS経由で `repository_url` から `commit_sha` を取得します。サーバーがSHAでコミットを提供しない場合は、代わりにコミットを含む `ref` を取得します。`clone_token` を指定した場合、それは `Authorization: Bearer <token>` としてリポジトリのホストにのみ送信されます。スクリプトやジョブログに到達することはありません。

スクリプトは、チェックアウトのルートから、ログインシェル内のBashで `set -eo pipefail` を使用して実行されます。スクリプトがゼロ以外のステータスで終了するか、`timeout_minutes`（デフォルトは60で、最大360まで設定可能）を超過して実行されるとジョブは失敗します。`env` と `secrets` の他に、スクリプトには `CI=true` が渡されます。, `TUIST_JOB_ID`, `TUIST_JOB_NAME`, `TUIST_JOB_REPOSITORY_URL`, `TUIST_JOB_REF`, `TUIST_JOB_COMMIT_SHA`、およびチェックアウトパスを示す `TUIST_JOB_CHECKOUT`。`secrets` の値はジョブログ内でマスクされます。

スクリプト自体がリポジトリをチェックアウトする場合、例えば `actions/checkout` を実行するフォージランナーでは、`checkout` を `false` に設定してください。マシンは git を一切実行せず、スクリプトは空の `TUIST_JOB_CHECKOUT` ディレクトリで開始され、ジョブは [キャッシュされたチェックアウトを](#trust)`cached_checkout` の設定に関係なく使用しません。`repository_url` と `commit_sha` は引き続き必須であり、スクリプトからも参照可能です。

## リトライと冪等性 {#idempotency}

各ジョブに、その用途を示す `idempotency_key`（例: `<repository>:<commit>:<check>`）を指定します。アカウントで既に使用されているキーを持つリクエストは、既存のジョブをステータス201ではなく200で返し、何も作成しません。これにより、pushフックは重複ジョブのリスクなしにリクエストをリトライキューに渡すことができます。

Webhookの配信は、エンドポイントが2xxステータスを返すまでリトライされるため、イベントが複数回届く可能性があります。エンベロープの `id`、またはイベントタイプとジョブの `workflow_job_id` を使用して重複を排除してください。

## ジョブのキャンセル {#cancel-a-job}

```bash
curl -X POST https://tuist.dev/api/accounts/my-org/runners/jobs/{workflow_job_id}/cancel \
  -H "Authorization: Bearer $TUIST_TOKEN"
```

どのマシンも開始していないジョブは即座にキャンセルされます。実行中のジョブは数秒以内に停止し、その完了イベントは `cancelled` を報告します。24時間以内にどのマシンも開始しなかったジョブは自動的にキャンセルされます。

## キャッシュと信頼 {#trust}

リポジトリにプッシュできるユーザーは誰でもジョブの実行内容を変更できるため、APIジョブは信頼されないものとして扱われます。その結果、アカウントで共有されている<.localized_link href="/guides/features/runners/cache-volumes">キャッシュボリューム</.localized_link>やキャッシュ署名の許可は利用できません。

Linuxランナーでは、ジョブはランナーマシンが保持している `repository_url` のコピーからチェックアウトを行うため、コミット全体ではなく、そのコピー以降に変更された部分のみをフェッチします。1つのリポジトリのジョブはこのコピーを共有し、`ref` が `refs/heads/<default_branch>` であるジョブのみがそれを更新するため、各ジョブでリポジトリの `default_branch` を渡してください。`default_branch` がないジョブでも既存のコピーからチェックアウトしますが、コピーの作成や更新は行いません。マシンは常に `commit_sha` 自体をフェッチしてチェックアウトするため、ジョブが要求していないコードが実行されることはありません。最初からクローンするには、`cached_checkout` を `false` に設定します。スクリプトがリポジトリを別々にチェックアウトする場合、例えば `git clone --reference "$TUIST_JOB_CHECKOUT"` を使用することで、このコピーからオブジェクトを借用できます。これはマシンがチェックアウトを行う場合にのみ機能します。`checkout` が `false` に設定されていると、ディレクトリは空になり、ジョブはキャッシュされたチェックアウトなしで実行されます。ジョブのシークレット、スクリプト、およびクローン用トークンは暗号化して保存され、ジョブの完了後に削除されます。
