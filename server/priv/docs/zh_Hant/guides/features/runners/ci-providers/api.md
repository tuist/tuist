---
{
  "title": "API",
  "titleTemplate": ":title · CI 提供者 · Runners · 功能 · 指南 · Tuist",
  "description": "透過你自己的 Git 代管平台或編排器在 Tuist Runners 上執行作業：透過一個 API 請求建立作業，並使用 Webhook 追蹤進度。"
}
---
# API {#api}

沒有專屬 Runner 協定的 Git 代管平台、合併佇列和代理程式編排器，可以直接在 Tuist Runners 上執行作業。你只需發送一個請求即可建立作業，你所選擇的 <.localized_link href="/guides/features/runners/profiles">設定檔</.localized_link> 對應的 Tuist 機器會檢出提交並執行你的指令碼，然後 Tuist 會將結果回報給你的 Webhook 端點。

## 執行作業 {#run-a-job}

1. **建立帳戶權杖** 並包含 `account:runners:write` 範圍：

   ```bash
   tuist account tokens create my-org --scopes account:runners:write --name forge
   ```

2. **建立作業。** 典型的呼叫者會在其推送 Hook 中執行此操作，並使用短期權杖讓機器複製儲存庫：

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

   回應即為該作業及其 `workflow_job_id`。它會立即出現在 **Runners** Tuist 儀表板的區段中，並在該設定檔的機器空閒時立即開始執行。預熱的機器通常會在幾秒內啟動。

3. **追蹤作業。** 將 <.localized_link href="/guides/integrations/webhooks">Webhook 端點</.localized_link> 訂閱至 `runner_job.started` 和 `runner_job.completed`。完成事件會帶入作業的 `conclusion`: `success`, `failure` 或 `cancelled`。你也可以輪詢 `GET /api/accounts/my-org/runners/jobs/{workflow_job_id}` 並從 `GET /api/accounts/my-org/runners/jobs/{workflow_job_id}/logs` 讀取日誌.

## 整合 Git 代管平台 {#integrate-a-git-forge}

沒有 Runner 協定的代管平台會透過一個小型橋接器進行連線，該橋接器可以是代管平台本身的服務，或是其從 Hook 呼叫的函式：

1. **推送時**, 代管平台的推送 Hook 會觸發橋接器。橋接器會驗證 Hook、決定該提交需要哪些檢查，並為儲存庫產生一個唯讀的複製權杖，該權杖會在作業逾時後失效。
2. **針對每項檢查**, 橋接器會建立一個作業，並將 `idempotency_key` 設定為 `<repository>:<commit>:<check>`，這樣重新傳送的 Hook 就不會建立任何新內容。它會儲存傳回的 `workflow_job_id`，並可在代管平台中將該檢查標記為待處理。
3. **收到 `runner_job.started` 和 `runner_job.completed` 時**, 橋接器會使用端點的密鑰驗證 `Tuist-Signature` 標頭，透過 `workflow_job_id` 或 `idempotency_key` 找到對應的檢查，並使用 `conclusion` 更新代管平台的提交狀態。它可以將該狀態連結至 Tuist 儀表板中的作業頁面。
4. **當推送取代某個提交時**, 橋接器會取消其為較舊提交所建立的作業。

## 作業執行方式 {#how-the-job-runs}

機器會透過 HTTPS 從 `repository_url` 擷取 `commit_sha`。當伺服器未透過 SHA 提供提交時，它會改為擷取 `ref`，該 ref 必須包含該提交。如果你提供了 `clone_token`，它只會以 `Authorization: Bearer <token>` 的形式傳送至儲存庫的主機。它永遠不會出現在你的指令碼或作業日誌中。

你的指令碼會在登入 Shell 中以 Bash 執行，並啟用 `set -eo pipefail`，從檢出目錄的根目錄開始。當指令碼以非零狀態結束或執行超過 `timeout_minutes` 時，作業就會失敗，該值預設為 60，最高可達 360。除了你的 `env` 和 `secrets` 之外，指令碼還會看到 `CI=true`, `TUIST_JOB_ID`, `TUIST_JOB_NAME`, `TUIST_JOB_REPOSITORY_URL`, `TUIST_JOB_REF`, `TUIST_JOB_COMMIT_SHA` 與 `TUIST_JOB_CHECKOUT`（簽出路徑）。`secrets` 的值會在作業日誌中被遮蔽。

如果你的腳本自行簽出儲存庫，例如執行 `actions/checkout` 的 forge runner，請將 `checkout` 設為 `false`。此時機器完全不會執行 git：你的腳本會在空的 `TUIST_JOB_CHECKOUT` 目錄中啟動，且該作業不會使用 [快取簽出](#trust)，無論 `cached_checkout` 的設定為何。`repository_url` 和 `commit_sha` 仍然是必填項，你的腳本依然能看到它們。

## 重試與冪等性 {#idempotency}

為每個作業指定一個 `idempotency_key` 以說明其用途，例如 `<repository>:<commit>:<check>`。如果請求使用的金鑰在你的帳戶中已被使用過，則會傳回現有的作業，狀態碼為 200 而非 201，且不會建立任何新內容。這讓你的推送 Hook 可以將請求交給重試佇列，而不會產生重複作業的風險。

Webhook 傳遞會重試，直到你的端點回應 2xx 狀態碼為止，因此事件可能會送達多次。請使用信封的 `id`，或結合作業的 `workflow_job_id` 與事件類型來進行去重。

## 取消作業 {#cancel-a-job}

```bash
curl -X POST https://tuist.dev/api/accounts/my-org/runners/jobs/{workflow_job_id}/cancel \
  -H "Authorization: Bearer $TUIST_TOKEN"
```

沒有任何機器啟動的作業會立即取消。正在執行的作業會在幾秒內停止，其完成事件會回報 `cancelled`。如果 24 小時內沒有任何機器啟動作業，該作業會自動取消。

## 快取與信任 {#trust}

任何能推送至儲存庫的人都能變更作業執行的內容，因此 API 作業會被視為不受信任：它們無法使用您帳戶共用的 <.localized_link href="/guides/features/runners/cache-volumes">快取磁碟區</.localized_link> 或其快取簽署授權。

在 Linux runner 上，作業會從 runner 機器保留的 `repository_url` 副本中簽出，因此它只會抓取自該副本以來變更的內容，而不是整個 commit。同一個儲存庫的作業會共用此副本，且只有 `ref` 為 `refs/heads/<default_branch>` 的作業才會更新它，因此請在每個作業中傳入儲存庫的 `default_branch`。沒有 `default_branch` 的作業仍會從現有副本中簽出，但不會建立或更新副本。機器永遠會自行抓取並簽出 `commit_sha`，因此作業絕不會執行它未要求的程式碼。將 `cached_checkout` 設為 `false` 可從頭開始複製。如果你的腳本對儲存庫進行另一次簽出，它可以從這個簽出中借用物件，例如使用 `git clone --reference "$TUIST_JOB_CHECKOUT"`。這只在機器執行簽出時有效：若將 `checkout` 設為 `false`，目錄將為空，且作業會在沒有快取簽出的情況下執行。作業的機密、腳本和複製權杖會以加密方式儲存，並在作業完成後刪除。
