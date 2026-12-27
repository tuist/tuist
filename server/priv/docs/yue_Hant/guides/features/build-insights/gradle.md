---
{
  "title": "Gradle 建置洞察",
  "titleTemplate": ":title · 建置洞察 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist 儀表板追蹤 Gradle 工作時間同快取行為。"
}
---
# Gradle 建置洞察 {#gradle-build-insights}

Tuist 嘅 Gradle 插件可以將建置分析數據傳送到 Tuist，等你了解工作執行情況同建置效能。

## 設定上傳行為 {#configure-upload-behavior}

預設情況下：
- 本機建置嘅建置分析數據會喺背景上傳。
- CI 執行嘅建置分析數據會喺前景上傳，以免短暫存在嘅代理流失遙測數據。

你可以使用 `uploadInBackground` 喺 `tuist` 擴充功能：

```kotlin
tuist {
    uploadInBackground = false // always upload in the foreground
}
```

## 設定參考 {#configuration-reference}

此 `uploadInBackground` 選項可用於 `tuist` 擴充功能區塊中， `settings.gradle.kts`:

| 選項 | 類型 | 預設值 | 說明 |
| --- | --- | --- | --- |
| `uploadInBackground` | `Boolean?` | `null` （本機背景，CI 前景） | 決定本機建置是否喺背景上傳建置洞察。建置會以 `--no-daemon` 永遠喺前景上傳，因為 Gradle 一完成就會結束。 |

此設定唔會影響 `buildCache` 區塊入面嘅遠端快取設定。

## 報告參與者聲明 {#report-actor-claim}

建置同測試報告請求包含選用嘅 `x-tuist-actor-id` 標頭，僅當你明確設定 `TUIST_ACTOR_ID` 為組織範圍嘅標籤，或設定 `buildInsights.actorId` 喺你嘅設定中。預設唔會傳送任何標籤，插件亦唔會偵測作業系統使用者名稱。環境覆寫具有優先權。將任一覆寫設定為空字串以省略報告嘅識別碼；這唔會移除由個別憑證建立嘅身份。無效嘅覆寫會省略聲明而唔會回退。如果自訂代理伺服器拒絕唔熟悉嘅標頭，請使用以下方式退出 `TUIST_ACTOR_ID=""`.

```kotlin
tuist {
    buildInsights {
        actorId = providers.environmentVariable("CORPORATE_ACTOR_ID").getOrElse("")
    }
}
```

參與者識別碼為 1–128 位元組嘅非空格可列印 ASCII。任何可以檢視專案報告嘅人都睇得到，包括專案公開時嘅公開檢視者，並且會同報告一齊匯出。唔好包含你唔想公開嘅機密或個人資訊。喺儀表板中，已驗證嘅個人憑證具有優先權；客戶端傳送嘅識別碼否則會明確標示為 **未驗證**. 佢哋永遠唔會授予權限或自動連結到 Tuist 使用者。舊版伺服器會忽略歸因標頭，而新版伺服器會繼續接受冇標頭嘅舊版客戶端。冇識別碼嘅新共享權杖報告會顯示 **未知**, 而唔係發佈組織；歷史報告保留其先前嘅歸因。建置同測試清單會將已驗證使用者篩選器同未驗證報告識別碼篩選器分開。

## 網路信任發佈 {#network-trusted-publishing}

自託管部署可以明確允許來自其信任網路嘅 Gradle 建置同測試報告，而無需開發者憑證。營運人員必須設定 `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` 喺實例上並先重新啟動。這適用於每個受支援嘅專案；儀表板冇此設定。請參閱 <.localized_link href="/guides/server/self-host/server#network-trusted-access">自託管指南</.localized_link>.

喺儲存庫中設定一次目的地：

```kotlin
tuist {
    project = "organization/project"
    url = "https://tuist.internal.example"
    buildCache { enabled = false }
}
```

建置同測試報告唔需要經過驗證嘅快取端點探索。除非實例另外啟用網路信任快取存取或開發者提供權杖，否則請停用快取。未簽章嘅測試報告會省略分片同現有建置嘅參考，並且唔會驅動隔離或不穩定自動化。當確實冇憑證時，會跳過隔離查詢；使用有效憑證時，會保留現有嘅驗證行為。如果存在憑證，仍然會使用佢哋，並且無效憑證會失敗而唔會回退到無憑證發佈。當冇憑證時，插件會自動探索自託管伺服器是否允許無憑證報告。冇客戶端標誌或 `buildInsights` 設定係必需嘅。喺升級無憑證客戶端之前，請將每個伺服器複本升級為支援探索嘅版本。冇探索功能嘅舊版伺服器、停用嘅實例同探索錯誤仍然需要驗證；驗證發佈仍然相容。明確為空嘅 `TUIST_TOKEN` 預設拒絕而非允許無憑證發佈。對於冇機密嘅 fork 或 Dependabot 作業，請移除該變數，而唔好將其設為空字串。

伺服器會分配無憑證報告 ID。重複提交可能會建立第二份報告；此模式唔保證冪等重試，亦唔會同已驗證嘅測試報告關聯。呢類報告無法觸發 VCS 評論或自動失敗代理事件。網絡存取係發佈嘅信任邊界，並唔係報告者身份嘅證明。

## 自訂元數據 {#custom-metadata}

將標籤同鍵值數據附加到 Gradle 建構，以便比較來自唔同團隊、硬件或工作流程嘅執行。標籤可用作儀表板篩選器，而數值會顯示喺每個建構嘅詳細資訊頁面，以及應用程式介面同 Model Context Protocol 工具中。

使用環境變數設定元數據：

```sh
export TUIST_BUILD_TAGS="nightly,android"
export TUIST_BUILD_VALUE_TICKET="TUIST-123"
export TUIST_BUILD_VALUE_RUNNER="macos-14"
```

你亦可以喺 `settings.gradle.kts`:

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

當兩個地方都設定咗相同嘅值時， `settings.gradle.kts` 中嘅值會優先。

標籤只能包含字母、數字、連字號同下劃線。每個建構最多可以有 50 個標籤，每個標籤最多 50 個字元。每個建構最多可以有 20 個鍵值項目，每個鍵最多 50 個字元，每個值最多 500 個字元。呢啲同 Xcode 建構元數據使用嘅伺服器端限制相同。外掛程式喺發送報告前會跳過無效嘅標籤以及過大或空嘅元數據項目，所以無效嘅設定唔會阻止建構洞察報告嘅其餘部分被儲存。對於唔符合標籤限制嘅值，請使用鍵值元數據。

自訂元數據喺儀表板以及透過應用程式介面同 Model Context Protocol 工具對專案成員可見。唔好將其用於憑證、存取權杖或其他敏感數據。Tuist 會保留 Gradle 建構數據（包括呢個元數據）90 日。請參閱 <.localized_link href="/guides/server/data-retention">數據保留政策</.localized_link> 以了解詳情。

## 失敗詳情 {#failure-details}

當建構失敗時，外掛程式會報告每個失敗嘅任務或設定步驟失敗嘅原因：例外訊息及其原因鏈，如同 Gradle 主控台列印嘅內容，例如失敗嘅 `compileJava` 任務或建構腳本中嘅錯誤。唔會收集堆疊追蹤同任務輸出。外掛程式喺發送報告前會將專案內部嘅路徑設為相對路徑，而 Tuist 會遮蔽佢識別到嘅憑證同其他本機路徑。每則訊息限制為 16 KiB，每個建構最多保留 32 個失敗步驟嘅訊息。

失敗訊息對專案成員可見，可透過應用程式介面、Model Context Protocol 工具（`get_gradle_build`, `list_gradle_build_tasks` 同 `get_gradle_build_step`）同 CLI：

```bash
tuist build gradle failure list <build-id>
```

訊息可能包含原始碼片段同專案詳情。透過 [網絡信任發佈](#network-trusted-publishing) 發佈嘅報告唔會包含呢啲內容。Tuist 會將佢哋同其餘嘅 Gradle 建構數據一齊保留 90 日。
