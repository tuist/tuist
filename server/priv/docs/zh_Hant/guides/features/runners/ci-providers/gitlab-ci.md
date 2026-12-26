---
{
  "title": "GitLab CI",
  "titleTemplate": ":title · CI 供應商 · 執行器 · 功能 · 指南 · Tuist",
  "description": "透過 pipeline tags 選擇機器，在 Tuist 執行器上執行 GitLab CI 作業。"
}
---
# GitLab CI {#gitlab-ci}

你的管線保留在 GitLab 中。Tuist 為每個作業提供隔離的 Linux 或 macOS 機器，並將日誌和結果回報給 GitLab 和 Tuist 儀表板。需要 GitLab 19.3 或更新版本。支援 GitLab.com 以及可透過公開 HTTPS 存取的自管執行個體。

1. **建立 GitLab runner。** 在你專案的 **設定 → CI/CD → Runners**, 建立專案 runner。你也可以使用群組 runner。將你想使用的所有 Tuist profile 標籤新增為 runner tags，例如 `tuist-linux` 和 `tuist-macos`，並停用 **執行未標記的作業**. 保留 GitLab 顯示的驗證權杖，它以 `glrt-` 開頭。你不需要在自己的機器上安裝 runner。
2. **在 Tuist 中連線一次。** 在 **設定 → 整合**, 選擇 **連線** GitLab CI 卡片上的按鈕。輸入你的 GitLab URL 和 runner 驗證權杖。此連線可以為使用不同 profile 的作業提供服務。權杖會加密儲存，且不會再次顯示。選擇性地新增 API 存取權杖，以便合併請求管線可以儲存快取磁碟區；請參閱 [合併請求管線](#merge-request-pipelines).
3. **在每個作業中選擇機器。** 在作業的 `tags` 中設定恰好一個 <.localized_link href="/guides/features/runners/profiles">Tuist profile 標籤</.localized_link>。允許其他標籤，前提是已註冊的 GitLab runner 也擁有這些標籤：

   ```yaml
   # .gitlab-ci.yml
   linux-check:
     tags: [tuist-linux]
     script:
       - uname -a

   test:
     tags: [tuist-macos]
     script:
       - tuist test
     retry:
       max: 2
       when: runner_system_failure
   ```

4. **推送並觀察。** Tuist 會在一分鐘內開始輪詢。作業會顯示在 **執行器**, 中，並附有返回 GitLab 作業、日誌和機器指標的連結。GitLab 在作業執行時接收日誌；Tuist 在作業完成時接收遮罩後的日誌。

Tuist 從每個指派中讀取 `CI_JOB_TAGS`，並在連線的 Tuist 帳戶中解析 profile。它不會從 `CI_RUNNER_TAGS` 推斷機器，也不會使用預設 profile。遺漏、未知或多個 Tuist profile 標籤會導致獲取的作業失敗，並在其 GitLab 日誌中提供說明。請勿在你的管線變數中覆寫 `CI_JOB_TAGS`。

## 執行環境 {#execution-environment}

作業使用 GitLab 的 **shell executor** 在隔離的機器內。Checkout、CI 變數、`before_script`, `script`, `after_script`、artifacts 和取消由 GitLab Runner 處理。管線的 `image:` 和 `services:` 設定不會設定此 shell 環境；請使用安裝在 <.localized_link href="/guides/features/runners/profiles">runner 映像檔</.localized_link> 上的工具，或在你的腳本中安裝它們。

可重複使用的 runner 驗證權杖保留在 Tuist 伺服器上。機器僅接收其指派作業的憑證。快取簽名授權目前對 GitLab 作業保留。自訂 Linux 快取磁碟區透過 GitLab 的 API 驗證作業身分和儲存權限；可覆寫的 CI 變數不會建立信任。

一旦 Tuist 獲取作業，GitLab 就會將其標記為執行中並開始計算逾時。當 Tuist 已獲取的作業用盡你帳戶的並行限制時，後續作業會保留在 GitLab 中等待。獲取的作業最多會等待機器直到其作業逾時，最長 12 小時。如果到時沒有機器可用，Tuist 會以 `runner_system_failure` 使指派失敗，而上述的重試策略可讓 GitLab 重試它。相同的策略也涵蓋遺失的 runner 機器。

## 輪換權杖與中斷連線 {#rotating-tokens-and-disconnecting}

更新連線的權杖並選擇 **儲存變更** 以輪換它們。將權杖留空可保留現有的憑證。

**中斷連線** 會停止獲取並使等待中的指派失敗。執行中的作業會使用自己的憑證繼續執行。如果無法連線到 GitLab，Tuist 會保留停用的連線，同時重試取消等待中的指派。一旦這些指派處理完畢，連線就會被移除。

## 快取磁碟區 {#cache-volumes}

使用<.localized_link href="/guides/features/runners/cache-volumes">快取磁碟區</.localized_link>在作業之間保留 Xcode、模組與 Gradle 快取及其他目錄。請在簽出後、使用這些快取的指令前新增它們。Xcode 快取磁碟區會將編譯產出保留在執行器上；若要在執行器之間及開發人員電腦之間共用，還請<.localized_link href="/guides/features/runners/cache-volumes#xcode-remote-cache">開啟遠端 Xcode 快取</.localized_link>。.

### 合併請求管線 {#merge-request-pipelines}

專案的推送、排程和 Web 管線會將其變更儲存到快取磁碟區。合併請求管線會使用快取，並且只有在連線具有 API 存取權杖時才會儲存其變更：

1. 在 GitLab 中，建立具有 **Reporter**  角色及 `read_api` 範圍的專案或群組存取權杖。群組權杖涵蓋群組中所有在 Tuist runner 上執行的專案。
2. 在 **設定 → 整合**, 中，將其貼到 **API 存取權杖**  的 GitLab CI 卡片中，並選擇 **儲存變更**.

Tuist 接著會讀取每個合併請求管線的合併請求。從專案本身的分支開啟的合併請求管線，會將其變更儲存在合併請求的來源分支下，因此執行器設定檔的<.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">分支設定</.localized_link>會套用於該分支。來自分叉專案的合併請求永遠不會儲存。

合併列車管線也會建置位於其前方的合併請求，因此只有在所有請求都來自同一專案時才會儲存。當它建置超過 10 個合併請求時，或在快轉列車中位於其前方或自身的合併請求新增了多個提交而未將其壓縮時，它將不會儲存任何內容。

如果 Tuist 無法讀取合併請求，該作業仍會執行並使用快取，但其變更將被捨棄。

## 沙盒預建置 {#sandbox-prebuilds}

相同的 API 存取權杖可讓 Tuist 為你的 GitLab 專案準備<.localized_link href="/guides/features/sandboxes#ready-macs">就緒的 Mac</.localized_link>：它會讀取專案預設分支的 `tuist.toml`，並將其複製到執行預建置的 Mac 上。為此，請將 `read_repository` 權限範圍新增至權杖。請參閱<.localized_link href="/guides/features/sandboxes#gitlab-repositories">GitLab 儲存庫</.localized_link>。.
