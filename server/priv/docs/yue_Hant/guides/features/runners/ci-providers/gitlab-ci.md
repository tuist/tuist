---
{
  "title": "GitLab CI",
  "titleTemplate": ":title · CI 供應商 · Runners · 功能 · 指南 · Tuist",
  "description": "透過 pipeline tags 選擇機器，喺 Tuist Runners 上運行 GitLab CI jobs。"
}
---
# GitLab CI {#gitlab-ci}

你嘅 pipelines 繼續留喺 GitLab。Tuist 會為每個 job 提供獨立嘅 Linux 或 macOS 機器，並將日誌同結果報告返去 GitLab 同 Tuist dashboard。需要 GitLab 19.3 或更新版本。支援 GitLab.com 同可以透過公開 HTTPS 存取嘅 self-managed instances。

1. **建立 GitLab runner** 喺你 project 嘅 **Settings → CI/CD → Runners**, 建立 project runner。你亦可以使用 group runner。將你想用嘅所有 Tuist profile labels 加做 runner tags，例如 `tuist-linux` 同 `tuist-macos`，然後停用 **Run untagged jobs**. 保留 GitLab 顯示嘅 authentication token，開頭係 `glrt-`。你唔需要喺自己部機安裝 runner。
2. **喺 Tuist 連接一次** 喺 **設定 → 整合**, 選擇 **Connect** GitLab CI 卡片上。輸入你嘅 GitLab URL 同 runner authentication token。呢個連接可以處理使用唔同 profiles 嘅 jobs。Tokens 會加密儲存，之後唔會再顯示。可選擇加入 API access token，令 merge request pipelines 可以儲存 cache volumes；請參閱 [Merge request pipelines](#merge-request-pipelines).
3. **喺每個 job 中選擇機器** 喺 job 嘅 `tags` 入面設定準確一個 <.localized_link href="/guides/features/runners/profiles">Tuist profile label</.localized_link>。允許使用其他 tags，前提係已註冊嘅 GitLab runner 都有呢啲 tags：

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

4. **Push 同觀察** Tuist 會喺一分鐘內開始 polling。Jobs 會顯示喺 **Runners**, ，並有返回 GitLab job 嘅連結、日誌同機器指標。GitLab 會喺 job 運行時接收日誌；Tuist 會喺完成時接收 masked log。

Tuist 會從每個 assignment 讀取 `CI_JOB_TAGS`，並喺已連接嘅 Tuist 帳戶中解析 profile。佢唔會從 `CI_RUNNER_TAGS` 推斷機器或使用預設 profile。如果缺少、未知或有多個 Tuist profile tags，會令已獲取嘅 job 失敗，並喺 GitLab 日誌中顯示解釋。唔好喺你嘅 pipeline variables 中覆蓋 `CI_JOB_TAGS`。

## 執行環境 {#execution-environment}

Jobs 使用 GitLab 嘅 **shell executor** 喺獨立機器入面。Checkout、CI variables、`before_script`, `script`, `after_script`、artifacts 同 cancellation 由 GitLab Runner 處理。Pipeline 嘅 `image:` 同 `services:` 設定唔會設定呢個 shell 環境；請使用 <.localized_link href="/guides/features/runners/profiles">runner image</.localized_link> 上已安裝嘅工具，或喺你嘅 script 中安裝佢哋。

可重用嘅 runner authentication token 會保留喺 Tuist server。機器只會接收分配畀佢哋嘅 job 嘅憑證。Cache-signing grants 目前唔會畀 GitLab jobs。自訂 Linux cache volumes 會透過 GitLab API 驗證 job 身份同儲存權限；可覆蓋嘅 CI variables 唔會建立信任。

GitLab 會喺 Tuist 獲取 job 嘅一刻，將佢標記為運行中並開始計時。當 Tuist 已經獲取嘅 jobs 用完你帳戶嘅並發限制時，後續嘅 jobs 會喺 GitLab 保持 pending。已獲取嘅 job 會等待機器，最長至 job timeout，最多 12 小時。如果到時仲未有機器可用，Tuist 會以 `runner_system_failure` 令 assignment 失敗，而上面嘅 retry policy 會令 GitLab 重試。同樣嘅 policy 亦涵蓋 lost runner machine。

## 輪換 tokens 同中斷連接 {#rotating-tokens-and-disconnecting}

更新連接嘅 tokens 並選擇 **儲存變更** 嚟輪換佢哋。留空 token 會保留現有憑證。

**Disconnect** 會停止獲取並令等待中嘅 assignments 失敗。運行中嘅 jobs 會繼續使用佢哋自己嘅憑證。如果無法連接 GitLab，Tuist 會保留已停用嘅連接，同時重試取消等待中嘅 assignments。一旦呢啲 assignments 處理完畢，連接就會被移除。

## Cache volumes {#cache-volumes}

使用<.localized_link href="/guides/features/runners/cache-volumes">快取磁碟區</.localized_link>喺各項工作之間保留 Xcode、模組同 Gradle 快取及其他目錄。請喺 checkout 之後，以及執行相關指令之前加入。Xcode 快取磁碟區會將編譯產出保留喺 runner 上；若要喺各個 runner 之間同開發者機器共享，請同時<.localized_link href="/guides/features/runners/cache-volumes#xcode-remote-cache">開啟遠端 Xcode 快取</.localized_link>。.

### Merge request pipelines {#merge-request-pipelines}

Project 嘅 Push、schedule 同 web pipelines 會將佢哋嘅更改儲存到 cache volumes。Merge request pipelines 會使用 cache，並且只有喺連接有 API access token 時先會儲存佢哋嘅更改：

1. 喺 GitLab 中，建立一個具有 **Reporter** 角色同 `read_api` 權限嘅項目或群組存取權杖。群組權杖會涵蓋群組內所有喺 Tuist runner 上運行嘅項目。
2. 喺 **設定 → 整合**, 將佢貼到 **API 存取權杖** 並喺 GitLab CI 卡片上選擇 **儲存變更**.

Tuist 隨後會讀取每個合併請求管線的合併請求。從專案本身分支開啟的合併請求管線，會將其變更儲存至合併請求的來源分支下，因此執行器設定檔的<.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">分支設定</.localized_link>會套用至該分支。來自 fork 的合併請求永遠不會儲存。

合併列車管線亦會建構排在它前面的合併請求，因此只有當所有請求都來自專案時才會儲存。如果建構超過 10 個合併請求，或者在快進列車中，排在它前面或它自己的合併請求新增了多個 commit 而沒有 squash，它就不會儲存任何內容。

如果 Tuist 無法讀取合併請求，作業仍會執行並使用快取，但其變更會被捨棄。

## Sandbox 預先建置 {#sandbox-prebuilds}

同一個 API 存取權杖可讓 Tuist 為你嘅 GitLab 專案配置<.localized_link href="/guides/features/sandboxes#ready-macs">準備妥當嘅 Mac</.localized_link>：佢會讀取專案預設分支嘅 `tuist.toml`，並將其複製到執行預先建置嘅 Mac 上。為此，請喺權杖加入 `read_repository` 權限範圍。請參閱<.localized_link href="/guides/features/sandboxes#gitlab-repositories">GitLab 儲存庫</.localized_link>.
