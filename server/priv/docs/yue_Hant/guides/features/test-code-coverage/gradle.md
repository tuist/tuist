---
{
  "title": "Gradle 程式碼覆蓋率",
  "titleTemplate": ":title · 程式碼覆蓋率 · 功能 · 指南 · Tuist",
  "description": "上傳你 Gradle 專案測試的程式碼覆蓋率（由 JaCoCo 量度），並按檔案、專案及提交追蹤。"
}
---
# Gradle 程式碼覆蓋率 {#gradle-code-coverage}

程式碼覆蓋率會顯示你嘅測試執行咗邊幾行程式碼。Tuist Gradle 外掛程式會用 JaCoCo 量度測試任務嘅覆蓋率，並喺每次測試執行時上傳，而 Tuist 會將同一提交嘅所有執行結果合併成一個數值，包括整個專案、每個 Gradle 專案以及每個檔案。Dashboard 嘅 **程式碼覆蓋率** 頁面會顯示每次提交嘅覆蓋率，以及每個分支嘅趨勢。

> [!IMPORTANT]
> **要求**
>
> - 已套用 `dev.tuist` Gradle 插件 0.33.0 或更新版本，如<.localized_link href="/guides/get-started/gradle-project">開始使用 Gradle 專案</.localized_link>所述
> - 你嘅專案必須位於 Git 儲存庫中：喺儲存庫外執行只會上傳測試結果，而唔會上傳覆蓋率

## 設定 {#setup}

### 開啟覆蓋率 {#turn-coverage-on}

喺你 `settings.gradle.kts` 嘅 `tuist` 區塊中開啟覆蓋率:

```kotlin
tuist {
    coverage {
        enabled = true
    }
}
```

或者透過環境變數為單次執行（例如 CI 作業）開啟，環境變數會優先於任何設定：

```sh
TUIST_TEST_COVERAGE=1 ./gradlew test
```

開啟同關閉覆蓋率嘅測試任務會有獨立嘅建置快取項目（請參閱 [效能影響](#performance-impact)），因此當你嘅 CI 同本機建置共用建置快取時，建議使用設定：僅喺 CI 中開啟覆蓋率可防止佢哋互相重用測試結果。

開啟覆蓋率後，外掛程式會將 Gradle 嘅 `jacoco` 外掛程式套用到每個 JVM 專案。JaCoCo 嘅 agent 會嚟自你專案嘅儲存庫，就好似你自己套用該外掛程式一樣。已經設定咗 JaCoCo 嘅專案會保留其設定，並且佢自己嘅報告亦會繼續正常運作。

外掛程式只會報告你儲存庫程式碼嘅覆蓋率，因此會將 JaCoCo 限制喺此範圍內：除非測試任務自行設定 JaCoCo 嘅 `includes`，否則 agent 只會對你儲存庫編譯嘅類別套件進行插樁。如果某個套件包含依賴項嘅類別（例如 `android.util.Log` 嘅測試替身），佢只會對該套件中屬於你儲存庫嘅類別進行插樁。依賴項、Android 框架同你嘅測試框架會喺未插樁嘅情況下執行，咁樣可以保持 JaCoCo 嘅數據以及測試任務嘅建置快取項目細小。

當某次執行嘅覆蓋率不完整時，外掛程式會記錄警告並說明原因，例如建置未執行測試嘅專案。冇單元測試嘅專案（例如 `test` 任務冇測試原始碼嘅 JVM 程式庫，或只有插樁測試嘅 Android 程式庫）永遠唔會被計入遺漏。

### Android 專案 {#android-projects}

外掛程式會量度 Android 專案嘅本機單元測試，例如 `testDebugUnitTest`。喺裝置或模擬器上執行嘅插樁測試唔會被量度。

如果你嘅單元測試使用 Robolectric，請告訴 JaCoCo 包含 Robolectric 載入嘅類別。Robolectric 會喺自己嘅類別載入器中定義你應用程式嘅類別，而 JaCoCo 預設會跳過呢類類別，因此呢啲測試執行嘅程式碼會顯示為未覆蓋。喺 Android 專案嘅 `build.gradle.kts` 中:

```kotlin
pluginManager.withPlugin("jacoco") {
    tasks.withType<Test>().configureEach {
        extensions.configure<JacocoTaskExtension> {
            isIncludeNoLocationClasses = true
            excludes = listOf("jdk.internal.*")
        }
    }
}
```

呢個區塊僅喺開啟覆蓋率時套用，因為只有喺嗰個時候外掛程式先會套用 `jacoco`.

Android 單元測試預設喺 JUnit 4 上執行，佢會記錄覆蓋率，但唔會記錄 [每個測試執行咗邊段程式碼](#per-test-evidence)。要記錄呢個資訊，請透過 JUnit Vintage 喺 JUnit Platform 上執行佢哋。

### 覆蓋率路徑 {#coverage-paths}

預設情況下，Tuist 會量度你儲存庫中測試所執行嘅每個檔案。當儲存庫同時包含其他專案（例如 monorepo）時，請使用 `paths` 將覆蓋率同<.localized_link href="/guides/features/selective-testing/gradle#monorepos">基於覆蓋率嘅測試選擇</.localized_link>限制喺屬於你建置嘅檔案:

```kotlin
tuist {
    coverage {
        enabled = true
        paths.addAll(listOf("**", "../shared/**", "!app/src/main/java/com/example/generated/**"))
    }
}
```

- **模式。** 相對於你 `settings.gradle.kts`（即根專案）所在目錄嘅 Glob，因此 `**` 代表整個建置，而 `../shared/**` 可到達同級目錄。`*` 同 `?` 限制喺單一目錄內，而 `**` 可匹配任意數量嘅目錄。呢啲規則同選擇性測試嘅 `trackedFiles` 相同，且相對於同一目錄.
- **排除項。** 以 `!` 開頭嘅模式會排除其匹配嘅檔案，並且優先於其他模式。只包含排除項嘅清單會保留所有其他內容。
- **包含嘅建置同外部專案。** 當 `paths` 包含至少一個非排除模式時，如果你包含嘅建置（`includeBuild`）同目錄位於根專案之外嘅專案（`project(":shared").projectDir = file("../shared")`）位於儲存庫內，系統會自動為你加入佢哋嘅目錄。你嘅測試會執行佢哋嘅程式碼，而 `**` 無法到達佢哋。

喺 `paths` 之外嘅檔案永遠唔會被儲存，因此佢哋唔會出現在任何數值、檔案清單或選擇功能讀取嘅每個測試記錄中。選擇功能喺檢查追蹤檔案之前，會先丟棄 `paths` 之外嘅變更檔案，因此 Tuist 預設嘅追蹤檔案只會喺你嘅路徑內匹配（請參閱 <.localized_link href="/guides/features/selective-testing/gradle#monorepos">Monorepos</.localized_link>）。如果你省略 `paths`，則唔會過濾任何內容。

更改 `paths` 唔會令提交變得不完整或強制完整執行。你加入嘅檔案會從下一次量度佢哋嘅執行開始計算。

### 分片執行 {#sharded-runs}

當你<.localized_link href="/guides/features/test-sharding/gradle">將測試分片</.localized_link>時，每個開啟覆蓋率執行嘅分片都會報告其執行測試嘅覆蓋率，而 Tuist 會將一次執行嘅所有分片合併成一個數值。分片係特意執行套件嘅一部分，因此唔會令提交嘅覆蓋率變得不完整。

### 喺 CI 上完成每次提交 {#complete-each-commit}

提交嘅覆蓋率通常來自多個作業，例如每個分片一個作業。Tuist 無法判斷最後一個作業何時完成報告，因此需要你告訴佢。當提交嘅所有測試作業完成後，喺依賴所有佢哋嘅作業中執行以下命令：

```sh
./gradlew tuistCoverageComplete
```

以 GitHub Actions 為例：

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: ubuntu-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: ./gradlew tuistCoverageComplete
```

預設情況下，如果依賴嘅作業失敗或被跳過，該作業都會被跳過。`!cancelled()` 會照樣執行：失敗嘅測試仍然會回報其覆蓋率。建議優先使用呢個選項而唔係 `always()`，因為後者會喺所有測試完成前，就完成已取消工作流嘅 commit。喺其他 CI 平台，請設定該作業無論測試作業結果如何都要執行。

當單一 job 執行某個 commit 嘅所有測試時，改為將 task 作為測試後嘅步驟執行，即使測試失敗都要咁做：包含失敗測試嘅執行依然會回報其覆蓋率。

Task 會從 checkout 嘅 `HEAD` 讀取 commit，即你執行測試嘅 commit；傳入 `-Ptuist.coverage.commit=<sha>` 可以指定另一個。佢會印出 dashboard 顯示嘅該 commit 覆蓋率，並標示該數字是否為部分數據，因此實際覆蓋率可能會更高。喺 commit 完成之前，其覆蓋率會顯示為 **進行中** ，並唔會計入其所屬 branch 嘅趨勢。

完成你測試所執行嘅 commit。喺 GitHub 嘅 `pull_request` 事件中，呢個係 `actions/checkout` checkout 嘅 merge commit，而唔係 pull request 嘅 head，所以除非你嘅測試 job 都有 checkout 佢，否則唔好將 `github.event.pull_request.head.sha` 傳俾 `-Ptuist.coverage.commit`。

如果冇任何程序完成 commit，Tuist 會喺最後一次上傳後兩小時自動完成佢。之後傳到嘅覆蓋率仍然會計數。如果到時你近期所有 commit 都有嘅 scheme 缺失咗，個 commit 就會 **唔完整**.

## 運作原理 {#how-it-works}

### Tuist 量度嘅內容 {#what-tuist-measures}

- **專案** 每個 Gradle project 喺 dashboard 上都係一個 module，並有自己嘅覆蓋率。
- **僅限產品程式碼** 從 test source sets 編譯嘅 classes 屬於測試程式碼。Tuist 會儲存佢哋，但會將佢哋排除喺所有數據之外。
- **你 repository 嘅檔案** Class 會歸入其編譯來源嘅 source file，並使用佢喺你 repository 中嘅路徑。生成嘅 sources 同被 Git 忽略嘅檔案唔會被回報。
- **每行是否被執行** JaCoCo 記錄嘅係程式碼有冇被執行，而唔係執行咗幾多次，所以 dashboard 嘅執行次數只係 0 或 1。

### 每個測試執行咗邊啲程式碼 {#per-test-evidence}

對於喺 JUnit Platform 上執行嘅測試（JUnit 5，或者透過 JUnit Vintage 執行嘅 JUnit 4），將覆蓋範圍限定喺測試嘅建置（`coverage { scope = "test" }` 或 `TUIST_TEST_COVERAGE_SCOPE=test`）亦會記錄每個測試執行咗邊啲程式碼，以及每個測試類別喺測試以外執行咗啲乜嘢，例如 `@BeforeAll` 入面嘅內容。正因如此，Tuist 可以將執行時略過嘅測試覆蓋率延續落去（請參閱 [已略過測試](#skipped-tests)）。你嘅測試唔需要加入任何設定。

呢個機制喺每個 test JVM 一次只執行一個測試時有效，呢個亦係 Gradle 執行測試嘅預設方式，除非你開啟 JUnit 嘅平行執行。使用 `maxParallelForks` 喺多個 JVM 中執行 test classes 係冇問題嘅。喺同一個 JVM 同時執行嘅測試依然會計入覆蓋率，但就唔會逐一記錄。

### 執行 Gradle builds 嘅測試 {#testkit}

使用 Gradle TestKit 嘅 `GradleRunner` 執行 builds 嘅測試（例如 Gradle plugins 測試自身），會喺獨立嘅 Gradle daemon 中執行被測程式碼。喺 Gradle 9.7 或之後版本，plugin 亦會為呢啲 daemons 提供 JaCoCo agent，因此測試嘅 builds 所執行嘅程式碼，包括透過 `withPluginClasspath()` 載入嘅你嘅 plugin classes，都會計入該測試嘅覆蓋率。你嘅測試唔需要加入任何設定。

- **Gradle 版本** TestKit builds 會執行你測試所用嘅 Gradle，除非測試透過 `withGradleVersion` 選擇另一個版本。喺 9.7 之前，如果 TestKit build 包含 Java agent 並使用 configuration cache，Gradle 會令其失敗，因此當執行你測試嘅 build 使用較舊嘅 Gradle 時，plugin 會略過 TestKit builds。如果測試選擇咗 9.7 之前嘅版本並傳入 `--configuration-cache`，佢會連同 agent 一齊失敗，所以請將佢嘅 test task 排除（見下文）。
- **Daemon JVM 參數** Plugin 會透過 test JVM 嘅 `org.gradle.jvmargs` 傳遞 agent，Gradle 會讀取呢個設定，而唔係 TestKit build 自身 `gradle.properties` 設定嘅參數。因此，當你嘅測試為佢哋嘅 builds 設定 `org.gradle.jvmargs` 時，plugin 會令呢啲 builds 冇 agent，並記錄佢搵到嘅參數作為警告。要記錄佢哋，請改為喺 test task 上設定呢啲參數，agent 就會加入其中：

  ```kotlin
  tasks.withType<Test>().configureEach {
      systemProperty("org.gradle.jvmargs", "-Xmx1g")
  }
  ```

- **記憶體** Gradle 通常會喺 test JVM 之間重用 TestKit daemons。加入 agent 後，每個 test JVM 都會啟動自己嘅 daemons，因此 `maxParallelForks` 會將你測試保持執行嘅 daemons 數量倍增。
- **略過 TestKit builds** 喺 `settings.gradle.kts` 中使用 `coverage { testKit = false }` 可以為所有 test task 關閉呢個功能，或者使用 `systemProperty("tuist.coverage.testkit", "false")` 為單一 test task 關閉。測試自身嘅程式碼依然會計入，但佢哋嘅 builds 所執行嘅就唔會。使用<.localized_link href="/guides/features/selective-testing/gradle">基於覆蓋率嘅測試選擇</.localized_link>時，請將你 plugin 嘅 sources 列入 `trackedFiles`，咁樣對佢哋嘅改動就會執行所有測試。

### 建置快取 {#build-cache}

如果 test task 係 Gradle 從 build cache 還原嘅，或者已經係最新狀態，就唔會執行任何測試，因此佢嘅測試會好似你用 `-x` 排除咗該 task 咁被略過，而該執行嘅覆蓋率就係部分數據。隨 task 還原嘅 JaCoCo 數據唔會被量度。相反，只要佢嘅測試所執行嘅程式碼冇變，project 嘅覆蓋率就會從之前嘅執行中填補（請參閱 [已略過測試](#skipped-tests)）。如果一個 build 嘅所有 test tasks 都係還原返嚟嘅，佢依然會向 Tuist 回報，作為一個冇量度到任何嘢嘅部分執行。

### 已略過測試 {#skipped-tests}

當執行略過咗測試時，只要佢哋執行嘅程式碼冇變，Tuist 就會從之前嘅執行中填補佢哋覆蓋嘅內容。如果做唔到，該 commit 嘅覆蓋率就會顯示為 **唔完整**. 執行所略過嘅內容：

- **被排除嘅 project test task** ，例如使用 `-x :app:test`。佢嘅測試會從上次執行且程式碼冇變嘅結果中延續。
- **從 build cache 還原或已係最新狀態嘅 test task** (見 [建置快取](#build-cache))。佢嘅測試會同被排除嘅測試任務一樣被延續。
- **被<.localized_link href="/guides/features/selective-testing/gradle">基於覆蓋率嘅測試選擇</.localized_link>跳過嘅測試**, 無論係整個專案嘅測試任務定係單一測試。佢哋都會以同樣方式延續。
- **某啲專案嘅測試** 用 `./gradlew :core:test`，或者 **某啲測試** 用 `--tests`。執行只會涵蓋你指定嘅部分，因此除非同一個 commit 有另一次執行跑晒所有測試，否則呢個 commit 就係唔完整。
- **喺第一次失敗就停止嘅測試任務** (`failFast`).

有啲測試係特意被排除，唔會令 commit 變成唔完整：

- **你建置腳本中嘅過濾器**, 例如 `filter { excludeTestsMatching(...) }`，用嚟定義你個測試套件會執行邊啲測試。
- **你建置腳本關閉嘅測試任務**, 用 `enabled = false` 或者會跳過佢哋嘅 `onlyIf`。
- **被<.localized_link href="/guides/features/test-insights/flaky-tests/gradle">隔離</.localized_link>跳過嘅測試。** 佢哋會被排除，就好似被移除咗咁，所以佢哋獨有涵蓋嘅程式碼行數會算作未涵蓋。
- **其他分片嘅測試**, 當你 [分片執行你嘅測試](#sharded-runs).

### 完整同唔完整嘅 commit {#commit-status}

| 狀態 | 意義 |
| --- | --- |
| 進行中 | 測試執行已經匯報咗覆蓋率，但 `tuistCoverageComplete` 仲未為該 commit 執行，而且最後一次上傳係兩小時內。 |
| 完整 | 該 commit 執行嘅每個測試都已執行、被延續，或者係特意被排除。 |
| 唔完整 | 有啲覆蓋率無法確定，所以呢個數值只係下限。 |
| 未量度 | 冇任何執行回報該 commit 嘅覆蓋率。 |

分支嘅趨勢只包括完整嘅 commit。

## 效能影響 {#performance-impact}

JaCoCo 會喺測試 JVM 載入類別時對佢哋進行插樁，所以無論開唔開覆蓋率，你編譯好嘅類別同建置任務嘅快取條目都保持不變。讀取所有依賴設定嘅任務（例如 SBOM 產生器）都會見到 JaCoCo 嘅 agent，所以當你開啟覆蓋率時，佢哋嘅輸出會改變。測試執行會慢少少，而且插件會喺測試任務完成後讀取 JaCoCo 嘅數據。開啟同關閉覆蓋率嘅測試任務有獨立嘅建置快取條目，所以即使冇覆蓋率嘅結果已經被快取，第一次開啟覆蓋率嘅執行都會重新執行測試。

## 限制 {#limitations}

- **Isolated Projects 同按需設定。** 呢啲建置唔會設定每個專案，所以插件無法判斷某次執行排除咗邊啲專案嘅測試，而且執行某啲專案嘅測試會被視為完整。
- **來自 fork 嘅 pull request 冇覆蓋率數據。** 覆蓋率只會上傳俾透過 Tuist 驗證嘅執行，而 CI 通常唔會將 secret 同 identity token 提供俾來自 fork 嘅 pull request。

## 查詢覆蓋率 {#querying}

儀表板嘅 **程式碼覆蓋率** 頁面會顯示每次提交嘅數據、所屬模組同檔案，以及每次執行所覆蓋嘅程式碼行數。AI 代理亦可透過<.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 伺服器</.localized_link>獲取相同數據。.
