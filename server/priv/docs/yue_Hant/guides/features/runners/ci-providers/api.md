---
{
  "title": "API",
  "titleTemplate": ":title · CI 供應商 · Runners · 功能 · 指南 · Tuist",
  "description": "喺你自己嘅 git forge 或 orchestrator 度，用 Tuist Runners 執行 jobs：用一個 API request 建立 job，然後用 webhooks 追蹤佢。"
}
---
# API {#api}

冇自己 runner protocol 嘅 Git forges、merge queues 同 agent orchestrators 可以直接喺 Tuist Runners 度執行 jobs。你用一個 request 建立 job，你揀嘅 <.localized_link href="/guides/features/runners/profiles">profile</.localized_link> 對應嘅 Tuist 機器會 checkout 個 commit 同執行你嘅 script，然後 Tuist 會將結果報告畀你嘅 webhook endpoint。

## 執行 job {#run-a-job}

1. **建立 account token** 使用 `account:runners:write` scope：

   ```bash
   tuist account tokens create my-org --scopes account:runners:write --name forge
   ```

2. **建立 job。** 典型嘅 caller 會喺佢嘅 push hook 度做呢步，用一個短期 token 等機器 clone 個 repository：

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

   回應就係個 job，帶有佢嘅 `workflow_job_id`。佢會即刻出現喺 **Runners** Tuist dashboard 嘅部分，並且一有該 profile 嘅機器空閒就會即刻開始。Warm machines 通常幾秒內就會啟動佢。

3. **追蹤 job。** 訂閱 <.localized_link href="/guides/integrations/webhooks">webhook endpoint</.localized_link> 到 `runner_job.started` 同 `runner_job.completed`。completed event 會帶有 job 嘅 `conclusion`: `success`, `failure` 或 `cancelled`。你亦可以 poll `GET /api/accounts/my-org/runners/jobs/{workflow_job_id}` 同埋從 `GET /api/accounts/my-org/runners/jobs/{workflow_job_id}/logs` 讀取 log.

## 整合 git forge {#integrate-a-git-forge}

冇 runner protocol 嘅 forge 會透過一個小 bridge 連接，佢可以係 forge 本身嘅一個 service，或者係佢從 hooks 呼叫嘅一個 function：

1. **Push 時**, forge 嘅 push hook 會到達 bridge。Bridge 會驗證 hook，決定個 commit 需要邊啲 checks，並為 repository 鑄造一個唯讀 clone token，該 token 會喺 job timeout 後過期。
2. **每個 check**, bridge 會建立一個 job，將 `idempotency_key` 設為 `<repository>:<commit>:<check>`，所以重新送達嘅 hook 唔會建立新嘢。佢會儲存返回嘅 `workflow_job_id`，並可以喺 forge 度將 check 標記為 pending。
3. **當 `runner_job.started` 同 `runner_job.completed` 時**, bridge 會用 endpoint 嘅 secret 驗證 `Tuist-Signature` header，通過 `workflow_job_id` 或 `idempotency_key` 搵到 check，並用 `conclusion` 更新 forge 嘅 commit status。佢可以將 status 連結到 Tuist dashboard 入面嘅 job 頁面。
4. **當 push 取代咗一個 commit 時**, bridge 會取消佢為舊 commit 建立嘅 jobs。

## Job 點樣執行 {#how-the-job-runs}

機器通過 HTTPS 從 `repository_url` 獲取 `commit_sha`。當伺服器唔會按 SHA 提供 commit 時，佢會改為獲取 `ref`，入面必須包含該 commit。如果你提供咗 `clone_token`，佢只會以 `Authorization: Bearer <token>` 形式發送畀 repository 嘅 host。佢永遠唔會到達你嘅 script 或 job log。

你嘅 script 會喺 checkout 嘅根目錄，用 Bash 喺 login shell 度運行，並帶有 `set -eo pipefail`。當 script 以非零 status 退出，或者運行超過 `timeout_minutes`（預設為 60，最多可達 360）時，job 就會失敗。除咗你嘅 `env` 同 `secrets`，script 仲會見到 `CI=true`, `TUIST_JOB_ID`, `TUIST_JOB_NAME`, `TUIST_JOB_REPOSITORY_URL`, `TUIST_JOB_REF`, `TUIST_JOB_COMMIT_SHA` 同 `TUIST_JOB_CHECKOUT`（即 checkout 嘅路徑）。`secrets` 嘅值會喺 job log 入面被遮蔽。

如果你嘅腳本自行 checkout 儲存庫，例如運行 `actions/checkout` 嘅 forge runner，請將 `checkout` 設為 `false`。機器隨後將完全唔會執行任何 git 指令：你嘅腳本會喺空白嘅 `TUIST_JOB_CHECKOUT` 目錄中啟動，而且個 job 唔會使用 [快取 checkout](#trust)，無論 `cached_checkout` 嘅設定如何。`repository_url` 同 `commit_sha` 仍然係必填項，而你嘅腳本依然會睇到佢哋。

## 重試同冪等性 {#idempotency}

為每個 job 俾一個 `idempotency_key`，命名佢嘅用途，例如 `<repository>:<commit>:<check>`。帶有已經喺你 account 用過嘅 key 嘅 request 會返回現有嘅 job，status 為 200 而唔係 201，並且唔會建立新嘢。呢個令你嘅 push hook 可以將 request 交畀 retry queue，而唔會有重複 jobs 嘅風險。

Webhook deliveries 會重試，直到你嘅 endpoint 以 2xx status 回應，所以一個 event 可能會到達多過一次。使用 envelope 嘅 `id`，或者 job 嘅 `workflow_job_id` 連同 event type 嚟去重。

## 取消 job {#cancel-a-job}

```bash
curl -X POST https://tuist.dev/api/accounts/my-org/runners/jobs/{workflow_job_id}/cancel \
  -H "Authorization: Bearer $TUIST_TOKEN"
```

冇機器啟動過嘅 job 會即刻被取消。運行中嘅 job 會喺幾秒內停止，佢嘅 completed event 會報告 `cancelled`。24 小時內都冇機器啟動嘅 job 會自動取消。

## 快取同信任 {#trust}

任何可以 push 到 repository 嘅人都可以更改 job 嘅執行內容，因此 API jobs 會被視為不受信任：佢哋無法使用你帳戶共享嘅 <.localized_link href="/guides/features/runners/cache-volumes">cache volumes</.localized_link> 或 cache signing grant。

喺 Linux runners 上，job 會從 runner 機器保留嘅 `repository_url` 副本中 checkout，因此佢只會 fetch 自該副本之後嘅變更，而唔係整個 commit。同一個儲存庫嘅 job 會共用呢個副本，而且只有 `ref` 為 `refs/heads/<default_branch>` 嘅 job 先會更新佢，所以請喺每個 job 都傳入儲存庫嘅 `default_branch`。冇提供 `default_branch` 嘅 job 仍然會從現有副本 checkout，但絕唔會建立或更新副本。機器永遠會自行 fetch 同 checkout `commit_sha`，因此 job 絕唔會執行佢冇要求嘅程式碼。將 `cached_checkout` 設為 `false` 即可從頭 clone。如果你嘅腳本對儲存庫進行另一次 checkout，佢可以從呢個副本借用物件，例如使用 `git clone --reference "$TUIST_JOB_CHECKOUT"`。呢個方法只喺機器執行 checkout 時有效：若將 `checkout` 設為 `false`，目錄就會係空白，job 會喺冇快取 checkout 嘅情況下運行。job 嘅 secrets、腳本同 clone token 會加密儲存，並喺 job 完成後刪除。
