---
{
  "title": "Gradle 專案",
  "titleTemplate": ":title · 入門指南 · 指南 · Tuist",
  "description": "將 Gradle 專案連接至 Tuist，享有共享遠端建置快取、跨 CI 嘅建置同測試洞察、Bundle 大小追蹤，以及預覽連結。"
}
---
# Gradle 專案 {#gradle-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/gradle-project
```

:::

跟住以下步驟將現有嘅 Gradle 專案指向 Tuist。`dev.tuist` Gradle 插件會將 Gradle 嘅本機建置快取連接至 Tuist 嘅遠端快取，並將建置同測試資料上傳至儀表板，完全唔使改動任何 `./gradlew` 指令。

以下每個章節都會先說明目前欠缺嘅功能，然後逐步介紹填補呢個缺口嘅功能。

## 先決條件

- 附有 `settings.gradle.kts`（或 `settings.gradle`）嘅 Gradle 專案).
- Gradle 8.12.1 或更新版本。當插件獲授權嘅 `TUIST_TOKEN` 時，Tuist CLI 為選用。

## 連接專案

若採用代理驅動嘅設定，請跟住 <.localized_link href="/guides/get-started#account-and-project">MCP 帳戶同專案建立</.localized_link> 並使用 `build_system: "gradle"`，然後呼叫 `get_gradle_integration_guide`。內容涵蓋儲存庫設定、獨立建置憑證以及 MCP 報告驗證。使用具作用域嘅 `TUIST_TOKEN` 時，此路徑無需瀏覽器登入或 Tuist CLI。

對應嘅手動設定係喺根目錄嘅 `tuist.toml` 寫入 `project = "account/project"`（使用返回嘅 handle），然後套用下方嘅 settings 插件。若使用其他 Tuist 伺服器，請喺該檔案設定 `url`。切勿將憑證寫入檔案中。

若改用 <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link> 進行互動式設定：

喺 Gradle 專案根目錄執行 `tuist init`。選擇 **整合 Gradle 專案**, 然後喺瀏覽器進行驗證，並選擇擁有該專案嘅帳戶。

```bash
tuist init
```

若選擇 CLI 設定而非 MCP，請先驗證 CLI，然後使用非互動模式：

```bash
tuist init --build-system gradle --name <project-handle> --account <account>
```

Tuist 會喺儲存庫根目錄寫入帶有專案 handle 嘅 `tuist.toml`，並印出 `plugins { ... }` 區塊。請將佢貼上至 `settings.gradle.kts` 頂部:

<!-- @snippet: ../_gradle-plugin-block -->

使用 `./gradlew help` 進行基本檢查。Gradle 應該可以無錯誤載入。如果搵唔到插件，請確保區塊位於 `settings.gradle.kts` 而非 `build.gradle.kts`.

以下所有內容均為選用且獨立。

## 遠端建置快取

Gradle 嘅本機建置快取會將任務輸出儲存喺產生佢哋嘅機器上。同一分支嘅兩位開發人員會喺各自嘅 `~/.gradle` 命中快取，而唔係對方嘅，CI 每次作業都會命中全新且空白嘅快取。

Tuist 遠端快取擴展咗 Gradle 已經跨機器使用嘅相同鍵值協定。任務嘅輸出會喺首次執行佢嘅機器上上傳，並由任何其他遇到相同輸入嘅人下載。喺 `gradle.properties` 啟用它:

```properties
org.gradle.caching=true
```

然後喺兩個環境中建置：

```bash
./gradlew clean build --build-cache --info
```

可快取嘅任務喺第二次執行時會報告 `FROM-CACHE`。開啟 **快取** 喺儀表板查看隨時間變化嘅命中率。

## 建置洞察

Gradle 會喺建置結束時輸出任務時間，並使用 `--profile` 寫入每次建置嘅 HTML 報告。兩者都唔會跨執行彙總。一個喺一系列提交中變慢嘅任務，喺任何單次建置嘅報告中睇落都同以往一樣。

套用 `dev.tuist` 插件後，佢會自動將每次建置嘅任務時間上傳至儀表板。無需額外設定。開啟 **建置** 喺儀表板，喺下一次 `./gradlew build` 後查看趨勢。

## 測試洞察

Gradle 嘅測試報告存在於每次建置嘅 `build/reports/tests/` 下。一個喺十次 CI 執行中偶發失敗嘅測試，喺任何特定報告中睇落，都好似係一個偶然失敗一次嘅穩定測試。

測試洞察會記錄每次 `./gradlew test` 執行中每個任務嘅結果同持續時間，並跨執行關聯結果。不穩定測試、緩慢測試同失敗會顯示喺儀表板嘅 **測試** 分頁。當不穩定測試累積時，請從儀表板隔離佢哋，以免阻擋合併。

該插件亦支援 **壓力測試模式** ，會重新執行建置引入嘅測試案例，並喺佢哋合併前標記任何證實為不穩定嘅案例。將佢加入至 `settings.gradle.kts` 嘅 `tuist` 擴充功能:

```kotlin
tuist {
    stressNewTests {
        mode = "report" // or "enforce"
    }
}
```

## 程式碼覆蓋率

JaCoCo 會為每個測試任務同每部機器產生覆蓋率報告。冇任何工具可以合併同一個 commit 嘅 CI 工作報告，或者顯示分支嘅覆蓋率係升定跌。

呢個插件可以用 JaCoCo 量度你嘅 JVM 同 Android 單元測試，並喺每次測試執行時上傳覆蓋率。Tuist 會將同一個 commit 嘅所有執行（包括分片）合併成一個數值。喺 `settings.gradle.kts` 嘅 `tuist` 擴展入面啟用它。:

```kotlin
tuist {
    coverage {
        enabled = true
    }
}
```

開啟 **程式碼覆蓋率** 喺儀表板入面，就可以睇到每個 commit 同每個檔案嘅覆蓋率。請參閱 <.localized_link href="/guides/features/test-code-coverage/gradle">Gradle 程式碼覆蓋率</.localized_link>，了解如何喺 CI 完成 commit 以及設定 Robolectric。

## Bundle 洞察

Android Gradle Plugin 會喺建置輸出中報告產生嘅 `.aab` 大小。呢個數值會隨分支消失，而比較唔同版本嘅大小亦係一項手動核算工作。Play Console 會報告相同嘅數值，但只係喺產物上傳之後先至會顯示。

Bundle 洞察會記錄每個 `.aab`（建議）或 `.apk` 嘅安裝同下載大小，並可以喺超過分支閾值時令 PR 檢查失敗。喺你嘅建置步驟之後，將以下內容加入你嘅 CI：

```bash
tuist inspect bundle App.aab
```

開啟 **Bundle 洞察 → Android** 喺儀表板入面查看趨勢並設定閾值。

## Previews

Play Console 嘅內部測試軌道會喺每次分享時增加審查同發佈延遲。透過 Slack 或電郵直接發送 `.apk` 會快啲，但會無法追蹤特定訊息對應嘅係邊個建置。

呢個插件可以直接建置同發佈應用程式變體，無需另外使用 CLI 上傳：

```bash
./gradlew :app:tuistShareDebug --track nightly
```

執行 `tuistShare<Variant>` 任務會將該次調用加入發佈；一般建置永遠唔會上傳 Previews。請參閱 <.localized_link href="/guides/features/previews/gradle">Gradle Previews</.localized_link> 了解支援嘅 APK、簽名同安裝。

## 帶領團隊一同使用

快取命中、洞察同壓力測試嘅效果會隨住連接項目嘅人數增加而倍增。喺儀表板嘅帳戶設定中邀請隊友加入組織，並設定 <.localized_link href="/guides/integrations/authentication/sso">單一登入</.localized_link>（Google、Okta、Microsoft），令新成員入職只需點擊一下，而唔使每個人逐個執行 `tuist auth login`.

對於 CI，唔好使用個人登入。請使用你 CI 供應商嘅 OIDC 身份進行驗證，或者喺儀表板中使用 **CI** 預設建立帳戶權杖，並將其設定為 `TUIST_TOKEN`。請參閱 <.localized_link href="/guides/server/authentication#gradle-plugin-authentication">Gradle 插件驗證</.localized_link>.

## 完整插件參考

呢度涵蓋嘅所有內容都係喺 Gradle 項目中從 Tuist 獲取價值嘅最低要求。`tuist` 擴展區塊、`stressNewTests` 模式同 CI 驗證嘅設定選項位於 [安裝 Gradle 插件](https://tuist.dev/en/docs/guides/install-gradle-plugin) 參考文件
