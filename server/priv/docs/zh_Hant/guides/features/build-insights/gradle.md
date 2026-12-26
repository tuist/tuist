---
{
  "title": "Gradle 建置洞察",
  "titleTemplate": ":title · 建置洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 儀表板中追蹤 Gradle 工作耗時與快取行為。"
}
---
# Gradle 建置洞察 {#gradle-build-insights}

Tuist 的 Gradle 外掛程式可以將建置分析資料傳送至 Tuist，讓你深入瞭解工作執行與建置效能。

## 設定上傳行為 {#configure-upload-behavior}

預設情況下：
- 本機建置的建置分析資料會在背景上傳。
- CI 執行的建置分析資料會在前台上傳，以避免在短暫存活的代理程式上遺失遙測資料。

你可以使用 `uploadInBackground` 在 `tuist` 擴充功能中：

```kotlin
tuist {
    uploadInBackground = false // always upload in the foreground
}
```

## 設定參考 {#configuration-reference}

此 `uploadInBackground` 選項可用於 `tuist` extension 區塊中，位於 `settings.gradle.kts`:

| 選項 | 類型 | 預設值 | 說明 |
| --- | --- | --- | --- |
| `uploadInBackground` | `Boolean?` | `null` (本機為背景，CI 為前景) | 是否在本機建置時於背景上傳建置洞察。使用 `--no-daemon` 執行的建置會一律在前台上傳，因為 Gradle 會在完成後立即結束。 |

此設定不會影響 `buildCache` 區塊中的遠端快取設定。

## 回報行為者宣告 {#report-actor-claim}

建置與測試報告請求包含選用性的 `x-tuist-actor-id` 標頭，僅當你明確設定 `TUIST_ACTOR_ID` 為組織範圍的標籤，或設定 `buildInsights.actorId` 在你的設定中。預設不會傳送任何標籤，且外掛程式不會偵測作業系統使用者名稱。環境覆寫具有優先權。將任一覆寫設定為空字串以省略回報的識別碼；這不會移除由個別憑證建立的身分。無效的覆寫會省略宣告而不是回退。如果自訂 Proxy 拒絕不熟悉的標頭，請使用以下方式退出： `TUIST_ACTOR_ID=""`.

```kotlin
tuist {
    buildInsights {
        actorId = providers.environmentVariable("CORPORATE_ACTOR_ID").getOrElse("")
    }
}
```

行為者識別碼為 1 到 128 位元組的非空格可列印 ASCII。任何可以檢視專案報告的人都可以看到這些識別碼，包括專案為公開時的公開檢視者，並且會與報告一起匯出。請勿包含你不想發佈的機密或個人資訊。在儀表板中，經過驗證的個人憑證具有優先權；否則，用戶端傳送的識別碼會明確標示為 **未驗證**. 它們絕不會授予權限或自動連結到 Tuist 使用者。舊版伺服器會忽略歸因標頭，而新版伺服器會繼續接受沒有該標頭的舊版用戶端。沒有識別碼的新共用權杖報告會顯示 **未知**, 而不是發佈組織；歷史報告會保留其先前的歸因。建置與測試清單會將已驗證使用者篩選器與未驗證回報識別碼篩選器分開。

## 網路信任發佈 {#network-trusted-publishing}

自行託管的部署可以明確允許來自其信任網路的 Gradle 建置與測試報告，而無需開發者憑證。營運人員必須設定 `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` 在執行個體上並重新啟動。這適用於每個受支援的專案；沒有儀表板設定。請參閱 <.localized_link href="/guides/server/self-host/server#network-trusted-access">自行託管指南</.localized_link>.

在儲存庫中設定一次目的地：

```kotlin
tuist {
    project = "organization/project"
    url = "https://tuist.internal.example"
    buildCache { enabled = false }
}
```

建置與測試報告不需要經過驗證的快取端點探索。除非執行個體另行啟用網路信任的快取存取或開發者提供權杖，否則請停用快取。未簽章的測試報告會省略分片與現有建置參考，且不會驅動隔離或不穩定測試自動化。當確實沒有憑證時，會跳過隔離查詢；使用有效憑證時，會保留現有的驗證行為。如果存在憑證，仍會使用它們，且無效憑證會失敗而不是回退到免憑證發佈。當沒有憑證時，外掛程式會自動探索自行託管伺服器是否允許免憑證報告。不需要用戶端旗標或 `buildInsights` 設定。在升級免憑證用戶端之前，請將每個伺服器複本升級為支援探索的版本。沒有探索功能的舊版伺服器、停用的執行個體以及探索錯誤仍然需要驗證；驗證發佈仍保持相容。明確為空的 `TUIST_TOKEN` 預設為拒絕存取而非啟用無憑證發布。對於沒有 secrets 的 fork 或 Dependabot 作業，請直接移除該變數，而非將其定義為空字串。

伺服器會指派無憑證的報告 ID。重複提交可能會建立第二份報告；此模式不保證冪等重試，也無法與已驗證的測試報告建立關聯。這類報告無法觸發 VCS 留言或自動失敗代理事件。網路存取是發布的信任邊界，而非報告者身分的證明。

## 自訂中繼資料 {#custom-metadata}

將標籤和鍵值資料附加至 Gradle 建置，以便比較來自不同團隊、硬體或工作流程的執行。標籤可作為儀表板篩選條件，而值會顯示在每個建置的詳細資訊頁面，以及應用程式設計介面和 Model Context Protocol 工具中。

使用環境變數設定中繼資料：

```sh
export TUIST_BUILD_TAGS="nightly,android"
export TUIST_BUILD_VALUE_TICKET="TUIST-123"
export TUIST_BUILD_VALUE_RUNNER="macos-14"
```

你也可以在 `settings.gradle.kts`:

```kotlin
tuist {
    buildInsights {
        tag("nightly")
        tag("android")
        value("ticket", "TUIST-123")
        value("runner", "macos-14")
    }
}
```

當兩個位置都設定了相同的值時， `settings.gradle.kts` 中的值將優先採用。

標籤只能包含英文字母、數字、連字號和底線。每個建置最多可包含 50 個標籤，每個標籤最多可包含 50 個字元。每個建置最多可包含 20 個鍵值項目，每個鍵最多可包含 50 個字元，每個值最多可包含 500 個字元。這些與 Xcode 建置中繼資料所使用的伺服器端限制相同。外掛程式在傳送報告前，會略過無效的標籤以及過大或空的中繼資料項目，因此無效的設定不會阻擋其餘建置洞察報告的儲存。對於不符合標籤限制的値，請使用鍵值中繼資料。

自訂中繼資料可透過儀表板、應用程式設計介面和 Model Context Protocol 工具供專案成員檢視。請勿將其用於憑證、存取權杖或其他敏感性資料。Tuist 會保留 Gradle 建置資料（包含此中繼資料）90 天。請參閱 <.localized_link href="/guides/server/data-retention">資料保留政策</.localized_link> 以了解詳情。

## 失敗詳細資訊 {#failure-details}

當建置失敗時，外掛程式會報告每個失敗的任務或設定步驟失敗的原因：包括 Gradle 主控台列印的例外訊息及其原因鏈，例如失敗的 `compileJava` 任務或建置指令碼中的錯誤。系統不會收集堆疊追蹤和任務輸出。外掛程式在傳送報告前，會將專案內部的路徑轉換為相對路徑，而 Tuist 會隱藏其識別到的憑證和其他本機路徑。每則訊息限制為 16 KiB，且每個建置最多保留 32 個失敗步驟的訊息。

失敗訊息可透過應用程式設計介面、Model Context Protocol 工具（`get_gradle_build`, `list_gradle_build_tasks` 和 `get_gradle_build_step`）以及 CLI 供專案成員檢視：

```bash
tuist build gradle failure list <build-id>
```

訊息可能包含原始碼片段和專案詳細資訊。透過 [網路信任發布](#network-trusted-publishing) 發布的報告不會包含這些內容。Tuist 會將它們與其餘 Gradle 建置資料一併保留 90 天。
