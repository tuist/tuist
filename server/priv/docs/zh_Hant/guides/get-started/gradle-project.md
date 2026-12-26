---
{
  "title": "Gradle 專案",
  "titleTemplate": ":title · 快速入門 · 指南 · Tuist",
  "description": "將 Gradle 專案連線至 Tuist，以獲得共享遠端建置快取、跨 CI 的建置與測試洞察、套件大小追蹤以及預覽連結。"
}
---
# Gradle 專案 {#gradle-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/gradle-project
```

:::

依照此步驟將現有的 Gradle 專案指向 Tuist。`dev.tuist` Gradle 外掛程式會將 Gradle 的本機建置快取連線至 Tuist 的遠端快取，並將建置與測試資料上傳至儀表板，且無需變更任何 `./gradlew` 指令。

以下各節將先說明目前欠缺的功能，接著帶您了解填補該空缺的功能。

## 先決條件

- 包含 `settings.gradle.kts` (或 `settings.gradle` 的 Gradle 專案).
- Gradle 8.12.1 或更新版本。當外掛程式獲授權的 `TUIST_TOKEN` 時，Tuist CLI 為選用。

## 連線專案

若採用代理程式驅動的設定，請遵循 <.localized_link href="/guides/get-started#account-and-project">MCP 帳號與專案建立</.localized_link> 並使用 `build_system: "gradle"`，然後呼叫 `get_gradle_integration_guide`。此流程涵蓋儲存庫設定、獨立的建置憑證以及 MCP 報告驗證。使用範圍限定的 `TUIST_TOKEN` 時，此路徑無需瀏覽器登入或 Tuist CLI。

等效的手動設定是在根目錄的 `tuist.toml` 中使用傳回的控點寫入 `project = "account/project"`，然後套用下方的設定外掛程式。使用不同的 Tuist 伺服器時，請在該檔案中設定 `url`。請勿將憑證寫入該檔案。

若要改用 <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link> 進行互動式設定：

從 Gradle 專案的根目錄執行 `tuist init`。選擇 **整合 Gradle 專案**, 然後在瀏覽器中進行驗證，並選擇應擁有該專案的帳號。

```bash
tuist init
```

若選擇 CLI 設定而非 MCP，請先驗證 CLI，然後使用非互動式形式：

```bash
tuist init --build-system gradle --name <project-handle> --account <account>
```

Tuist 會在儲存庫根目錄寫入包含專案控點的 `tuist.toml`，並印出 `plugins { ... }` 區塊。請將其貼到 `settings.gradle.kts` 的頂端:

<!-- @snippet: ../_gradle-plugin-block -->

使用 `./gradlew help` 進行基本檢查。Gradle 應該能無錯誤載入。如果找不到外掛程式，請確保該區塊位於 `settings.gradle.kts` 中，而非 `build.gradle.kts`.

以下所有內容皆為選用且各自獨立。

## 遠端建置快取

Gradle 的本機建置快取會將工作輸出儲存在產生它們的機器上。同一分支上的兩位開發人員只會命中各自 `~/.gradle` 中的快取，而不會命中彼此的快取，且 CI 每次作業都會命中全新且空的快取。

Tuist 遠端快取擴充了 Gradle 已在跨機器使用的相同鍵值通訊協定。工作的輸出會在首次執行它的機器上傳，並由遇到相同輸入的其他任何人下載。請在 `gradle.properties` 中啟用它:

```properties
org.gradle.caching=true
```

然後在兩個環境中建置：

```bash
./gradlew clean build --build-cache --info
```

可快取的工作會在第二次執行時回報 `FROM-CACHE`。開啟 **快取** 儀表板上的頁面，以查看隨時間變化的命中率。

## 建置洞察

Gradle 會在建置結束時發出工作計時，並在加上 `--profile` 時寫入每次建置的 HTML 報告。兩者都不會跨執行進行彙總。隨著一系列提交而變慢的工作，在任何單次建置的報告中看起來都與以往一樣。

一旦套用 `dev.tuist` 外掛程式，它就會自動將每次建置的工作計時上傳至儀表板。無需額外設定。開啟 **建置** 儀表板上的頁面，以在下次執行 `./gradlew build` 後查看趨勢。

## 測試洞察

Gradle 的測試報告存在於每次建置的 `build/reports/tests/` 目錄下。在十次 CI 執行中間歇性失敗的測試，在任何特定報告中，看起來都像是偶然失敗一次的穩定測試。

測試洞察會記錄每次 `./gradlew test` 執行中每個工作的結果與持續時間，並跨執行關聯結果。不穩定測試、緩慢測試和失敗會顯示在儀表板的 **測試** 分頁。當不穩定測試累積時，請從儀表板將其隔離，以免它們阻擋合併。

此外掛程式也支援 **壓力測試模式** ，此模式會重新執行建置引入的測試案例，並在它們合併前標記任何證明為不穩定的案例。請將其新增至 `settings.gradle.kts` 中的 `tuist` 擴充功能:

```kotlin
tuist {
    stressNewTests {
        mode = "report" // or "enforce"
    }
}
```

## 程式碼覆蓋率

JaCoCo 會針對每個測試任務與每台機器產生涵蓋率報告。沒有任何工具能彙整同一個 commit 的 CI 任務報告，也無法顯示分支的涵蓋率是上升或下降。

此外掛程式可透過 JaCoCo 測量 JVM 與 Android 單元測試，並在每次測試執行時上傳涵蓋率。Tuist 會將同一個 commit 的所有執行（包含分片）彙整為單一數值。請在 `settings.gradle.kts` 的 `tuist` 擴充功能中啟用它:

```kotlin
tuist {
    coverage {
        enabled = true
    }
}
```

開啟 **程式碼涵蓋率** 儀表板，即可查看每個 commit 與每個檔案的涵蓋率。請參閱<.localized_link href="/guides/features/test-code-coverage/gradle">Gradle 程式碼涵蓋率</.localized_link>，了解如何在 CI 完成 commit 及 Robolectric 設定。

## 套件洞察

Android Gradle 外掛程式會在建置輸出中顯示所產生 `.aab` 的大小。該數值會隨分支刪除而消失，跨版本比較大小更是繁瑣的手動計算工作。Play Console 也會顯示相同數值，但必須等到產物上傳後才能看到。

套件洞察會記錄每個 `.aab`（建議使用）或 `.apk` 的安裝與下載大小，並在超過分支閾值時使 PR 檢查失敗。請在建置步驟後立即將其新增至 CI：

```bash
tuist inspect bundle App.aab
```

開啟 **套件洞察 → Android** 儀表板，即可查看趨勢並設定閾值。

## 預覽

Play Console 的內部測試軌道會在每次分享時產生審查與傳播延遲。透過 Slack 或電子郵件直接傳送原始 `.apk` 速度較快，但會難以追蹤特定訊息對應的建置版本。

此外掛程式可以直接建置並發布應用程式變體，無需使用獨立的 CLI 上傳：

```bash
./gradlew :app:tuistShareDebug --track nightly
```

執行 `tuistShare<Variant>` 任務會將該次調用納入發布流程；一般建置絕不會上傳預覽。請參閱<.localized_link href="/guides/features/previews/gradle">Gradle 預覽</.localized_link>，了解支援的 APK、簽章與安裝方式。

## 邀請團隊加入

快取命中、洞察分析與壓力測試的效益會隨著專案參與人數增加而加乘放大。請從儀表板的帳戶設定邀請團隊成員加入組織，並設定<.localized_link href="/guides/integrations/authentication/sso">單一簽入</.localized_link>（Google、Okta、Microsoft），讓新成員入職只需點擊一下，無需每人逐一執行 `tuist auth login`.

對於 CI，請勿使用個人登入。請使用 CI 提供者的 OIDC 身分進行驗證，或 **CI** 預設值於儀表板中建立帳戶權杖，並將其設定為 `TUIST_TOKEN`。請參閱<.localized_link href="/guides/server/authentication#gradle-plugin-authentication">Gradle 外掛程式驗證</.localized_link>.

## 完整外掛程式參考

本文介紹的內容是在 Gradle 專案中發揮 Tuist 價值的最低要求。`tuist` 擴充功能區塊、`stressNewTests` 模式與 CI 驗證的設定選項請參閱 [安裝 Gradle 外掛程式](https://tuist.dev/en/docs/guides/install-gradle-plugin) 參考文件。
