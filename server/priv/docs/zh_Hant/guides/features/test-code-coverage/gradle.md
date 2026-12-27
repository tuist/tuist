---
{
  "title": "Gradle 程式碼涵蓋率",
  "titleTemplate": ":title · 程式碼涵蓋率 · 功能 · 指南 · Tuist",
  "description": "上傳使用 JaCoCo 測量的 Gradle 專案測試程式碼涵蓋率，並按檔案、專案和提交追蹤其變化。"
}
---
# Gradle 程式碼涵蓋率 {#gradle-code-coverage}

程式碼涵蓋率會顯示測試執行了哪些程式碼行。Tuist Gradle 外掛程式使用 JaCoCo 測量測試任務的涵蓋率，並在每次測試執行時上傳，Tuist 會將同一提交的執行結果合併為一個數值，分別針對整個專案、每個 Gradle 專案以及每個檔案。儀表板的 **程式碼涵蓋率** 頁面會顯示每次提交的涵蓋率，以及每個分支的趨勢。

> [!IMPORTANT]
> **必要條件**
>
> - 已套用 0.33.0 或更新版本的 `dev.tuist` Gradle 外掛程式，如 <.localized_link href="/guides/get-started/gradle-project">Gradle 專案入門</.localized_link> 中所述。
> - 專案需位於 Git 儲存庫中：在儲存庫外執行的任務會上傳測試結果，但不包含涵蓋率

## 設定 {#setup}

### 啟用涵蓋率 {#turn-coverage-on}

在 `settings.gradle.kts` 的 `tuist` 區塊中啟用涵蓋率:

```kotlin
tuist {
    coverage {
        enabled = true
    }
}
```

或者透過環境變數為單次呼叫（例如 CI 作業）啟用涵蓋率，該變數的優先級高於任何設定：

```sh
TUIST_TEST_COVERAGE=1 ./gradlew test
```

啟用和停用涵蓋率的測試任務具有獨立的建置快取項目（請參閱 [效能影響](#performance-impact)），因此當 CI 和本機建置共用建置快取時，建議使用設定：僅在 CI 中啟用涵蓋率可避免它們重複使用彼此的測試結果。

啟用涵蓋率後，外掛程式會將 Gradle 的 `jacoco` 外掛程式套用到每個 JVM 專案。JaCoCo 的代理程式來自專案的儲存庫，就像你自己套用該外掛程式一樣。已設定 JaCoCo 的專案會保留其設定，且其自身的報告會繼續正常運作。

此外掛程式僅報告儲存庫程式碼的涵蓋率，因此會將 JaCoCo 限制在此範圍內：除非測試任務自行設定 JaCoCo 的 `includes`，否則代理程式僅會對儲存庫編譯的類別套件進行插樁。如果相依性在相同套件中也有類別（例如 `android.util.Log` 的測試替代品），它只會對該套件中儲存庫的類別進行插樁。相依性、Android 架構和測試架構會在未插樁的情況下執行，這能讓 JaCoCo 的資料以及測試任務的建置快取項目保持精簡。

當執行的涵蓋率不完整時，外掛程式會記錄警告並說明原因，例如建置未執行測試的專案。沒有單元測試的專案（例如 `test` 任務沒有測試來源的 JVM 程式庫，或僅有插樁測試的 Android 程式庫）永遠不會被計入遺漏。

### Android 專案 {#android-projects}

此外掛程式會測量 Android 專案的本機單元測試，例如 `testDebugUnitTest`。在裝置或模擬器上執行的插樁測試不會被測量。

如果你的單元測試使用 Robolectric，請告訴 JaCoCo 包含 Robolectric 載入的類別。Robolectric 在其自身的類別載入器中定義應用程式的類別，而 JaCoCo 預設會跳過這類類別，因此這些測試執行的程式碼會顯示為未涵蓋。在 Android 專案的 `build.gradle.kts` 中:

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

此區塊僅在啟用涵蓋率時套用，因為此時外掛程式才會套用 `jacoco`.

Android 單元測試預設在 JUnit 4 上執行，這會記錄涵蓋率，但不會記錄 [每個測試執行了哪些程式碼](#per-test-evidence)。若要記錄這些資訊，請透過 JUnit Vintage 在 JUnit Platform 上執行它們。

### 涵蓋率路徑 {#coverage-paths}

預設情況下，Tuist 會測量儲存庫中測試執行的每個檔案。當儲存庫也包含其他專案（如 monorepo）時，請使用 `paths` 將涵蓋率和 <.localized_link href="/guides/features/selective-testing/gradle#monorepos">基於涵蓋率的測試選擇</.localized_link> 限制為屬於建置的檔案:

```kotlin
tuist {
    coverage {
        enabled = true
        paths.addAll(listOf("**", "../shared/**", "!app/src/main/java/com/example/generated/**"))
    }
}
```

- **模式。** 相對於 `settings.gradle.kts` 目錄（即根專案目錄）的萬用字元，因此 `**` 代表整個建置，而 `../shared/**` 可到達同層目錄。`*` 和 `?` 限制在單一目錄內，而 `**` 可匹配任意數量的目錄。這些規則與相對於相同目錄的選擇性測試 `trackedFiles` 規則相同.
- **排除項目。** 以 `!` 開頭的模式會排除其匹配的檔案，且優先於其他模式。僅包含排除項目的清單會保留所有其他內容。
- **包含的建置和外部專案。** 當 `paths` 至少包含一個非排除模式時，如果你的包含建置 (`includeBuild`) 和目錄位於根專案外部的專案 (`project(":shared").projectDir = file("../shared")`) 位於儲存庫內，系統會自動新增其目錄。你的測試會執行其程式碼，而 `**` 無法涵蓋它們。

`paths` 之外的檔案永遠不會被儲存，因此不會出現在任何統計數據、檔案清單或選擇性測試所讀取的個別測試記錄中。選擇性測試在檢查追蹤檔案之前，會先排除 `paths` 之外的變更檔案，因此 Tuist 的預設追蹤檔案只會比對你路徑內的內容 (請參閱 <.localized_link href="/guides/features/selective-testing/gradle#monorepos">Monorepos</.localized_link>)。若省略 `paths`，則不會過濾任何內容。

變更 `paths` 不會使提交變得不完整，也不會強制執行完整執行。你新增的檔案會從下一次測量它們的執行開始計算。

### 分片執行 {#sharded-runs}

當你 <.localized_link href="/guides/features/test-sharding/gradle">將測試分片</.localized_link> 時，每個啟用涵蓋率執行的分片都會報告其執行的測試涵蓋率，Tuist 會將執行的分片合併為一個數值。分片會刻意執行套件的一部分，因此不會使提交的涵蓋率變得不完整。

### 在 CI 上完成每次提交 {#complete-each-commit}

提交的涵蓋率通常來自多個作業，例如每個分片一個作業。Tuist 無法判斷最後一個作業何時報告，因此需要你告知它。一旦提交的所有測試作業完成後，在依賴所有這些作業的作業中執行此命令：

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

預設情況下，若相依的作業失敗或被略過，該作業也會被略過。使用 `!cancelled()` 則無論如何都會執行：即使測試失敗，仍會回報其覆蓋率。建議優先使用它而非 `always()`，因為後者會在工作流程被取消且所有測試執行完畢前，就完成該提交的處理。若使用其他 CI 服務，請將此作業設定為無論測試作業結果為何皆執行。

當單一作業執行某次提交的所有測試時，請改為將任務作為測試後的步驟執行，即使測試失敗也需如此：包含失敗測試的執行仍會回報其覆蓋率。

任務會從 checkout 的 `HEAD` 讀取提交，也就是你的測試所執行的提交；傳入 `-Ptuist.coverage.commit=<sha>` 可指定其他提交。它會以儀表板顯示的方式印出該提交的覆蓋率，並在該數值為部分覆蓋時進行提示，因此實際覆蓋率可能會更高。在提交完成之前，其覆蓋率會顯示為 **進行中** 且不計入其所屬分支的趨勢中。

完成測試所執行的提交。在 GitHub 的 `pull_request` 事件中，這指的是 `actions/checkout` 檢出的合併提交，而非拉取請求的 head，因此除非你的測試作業也檢出該提交，否則請勿將 `github.event.pull_request.head.sha` 傳遞給 `-Ptuist.coverage.commit`。

如果沒有任何操作完成提交，Tuist 會在最後一次上傳兩小時後自動完成。稍後送達的覆蓋率資料仍會被計入。如果到時候缺少了你近期提交都包含的 scheme，該提交將 **不完整**.

## 運作方式 {#how-it-works}

### Tuist 衡量的項目 {#what-tuist-measures}

- **專案。** 每個 Gradle 專案在儀表板上都是一個模組，並擁有各自的覆蓋率。
- **僅限產品程式碼。** 從測試原始碼集編譯而來的類別屬於測試程式碼。Tuist 會儲存它們，但不會將其計入任何數值中。
- **你儲存庫中的檔案。** 類別會歸入其編譯來源的原始檔，並位於儲存庫中的對應路徑下。生成的原始碼和 Git 忽略的檔案不會被回報。
- **每一行是否被執行。** JaCoCo 記錄的是程式碼是否被執行，而非執行次數，因此儀表板上的執行次數僅為 0 或 1。

### 每個測試執行了哪些程式碼 {#per-test-evidence}

對於在 JUnit Platform 上執行的測試（JUnit 5，或透過 JUnit Vintage 執行的 JUnit 4），將覆蓋範圍限定為測試的建置（`coverage { scope = "test" }` 或 `TUIST_TEST_COVERAGE_SCOPE=test`）還會記錄每個測試執行了哪些程式碼，以及每個測試類別在測試之外執行了哪些內容，例如在 `@BeforeAll` 中。這使得 Tuist 能夠延續執行中未包含之測試的覆蓋率（請參閱 [略過的測試](#skipped-tests)）。你的測試無需新增任何內容。

這在每個測試 JVM 一次執行一個測試時有效，這也是 Gradle 執行測試的預設方式，除非你啟用了 JUnit 的平行執行。使用 `maxParallelForks` 在多個 JVM 中執行測試類別是可以的。在同一個 JVM 中同時執行的測試仍會計入覆蓋率，但不會逐一記錄。

### 執行 Gradle 建置的測試 {#testkit}

使用 Gradle TestKit 的 `GradleRunner` 執行建置的測試（例如 Gradle 外掛程式測試自身時），會在獨立的 Gradle daemon 中執行受測程式碼。在 Gradle 9.7 或更新版本中，外掛程式也會將 JaCoCo agent 提供給這些 daemon，因此測試建置所執行的程式碼（包括透過 `withPluginClasspath()` 載入的外掛程式類別）都會計入該測試的覆蓋率。你的測試無需新增任何內容。

- **Gradle 版本。** TestKit 建置會執行用來執行你測試的 Gradle，除非測試透過 `withGradleVersion` 選擇其他版本。在 9.7 之前，如果 TestKit 建置包含 Java agent 並使用設定快取，Gradle 會使其失敗，因此當執行測試的建置使用較舊的 Gradle 時，外掛程式會略過 TestKit 建置。如果測試選擇了 9.7 之前的版本並傳入 `--configuration-cache`，在使用 agent 時會失敗，因此請將其測試任務排除（請參閱下文）。
- **Daemon JVM 引數。** 外掛程式透過測試 JVM 的 `org.gradle.jvmargs` 傳遞 agent，Gradle 會讀取此設定，而非 TestKit 建置自身 `gradle.properties` 中的設定。因此，當你的測試為其建置設定 `org.gradle.jvmargs` 時，外掛程式會使這些建置不包含 agent，並記錄包含所找到引數的警告。若要記錄它們，請改為在測試任務上設定這些引數，agent 就會被加入其中：

  ```kotlin
  tasks.withType<Test>().configureEach {
      systemProperty("org.gradle.jvmargs", "-Xmx1g")
  }
  ```

- **記憶體。** Gradle 通常會在測試 JVM 之間重複使用其 TestKit daemon。使用 agent 時，每個測試 JVM 都會啟動自己的 daemon，因此 `maxParallelForks` 會使你的測試持續執行的 daemon 數量倍增。
- **略過 TestKit 建置。** 在 `settings.gradle.kts` 中使用 `coverage { testKit = false }` 可為所有測試任務關閉此功能，或使用 `systemProperty("tuist.coverage.testkit", "false")` 為單一測試任務關閉。測試自身的程式碼仍會計入，但其建置執行的內容不會。若使用<.localized_link href="/guides/features/selective-testing/gradle">基於覆蓋率的測試選擇</.localized_link>，請將外掛程式的原始碼列在 `trackedFiles` 中，這樣對它們的變更就會執行所有測試。

### 建置快取 {#build-cache}

從建置快取還原或已是最新狀態的測試任務不會執行任何測試，因此其測試會被排除在執行之外，就像你使用 `-x` 排除了該任務一樣，且該執行的覆蓋率是部分的。隨任務還原的 JaCoCo 資料不會被測量。相反地，只要其測試執行的程式碼未變更，專案的覆蓋率就會從先前的執行中填補（請參閱 [略過的測試](#skipped-tests)）。所有測試任務都被還原的建置仍會向 Tuist 回報，視為未測量任何內容的部分執行。

### 略過的測試 {#skipped-tests}

當執行略過某些測試時，只要這些測試執行的程式碼未變更，Tuist 就會從先前的執行中填補其覆蓋範圍。若無法填補，該提交的覆蓋率即為 **不完整**. 執行所略過的事項：

- **專案的測試任務被排除** 使用 `-x :app:test`。其測試會從上次程式碼未變更的執行中延續。
- **從建置快取還原或已是最新狀態的測試任務** (請參閱 [建置快取](#build-cache))。其測試會如同被排除的測試工作般被延續。
- **被<.localized_link href="/guides/features/selective-testing/gradle">基於涵蓋率的測試選擇</.localized_link>跳過的測試**, 無論是整個專案的測試工作還是單一測試。它們都會以相同的方式被延續。
- **某些專案的測試** 使用 `./gradlew :core:test`，或 **部分測試** 使用 `--tests`。該次執行僅涵蓋你要求的部分，因此除非該提交的另一次執行涵蓋了所有內容，否則此提交將被視為不完整。
- **在首次失敗時停止的測試工作** (`failFast`).

某些測試會被刻意排除，且不會導致提交變得不完整：

- **建置指令碼中的篩選器**, 例如 `filter { excludeTestsMatching(...) }`，用於定義測試套件執行哪些測試。
- **建置指令碼中停用的測試工作**, 透過 `enabled = false` 或跳過它們的 `onlyIf` 條件。
- **被<.localized_link href="/guides/features/test-insights/flaky-tests/gradle">隔離</.localized_link>跳過的測試。** 它們會被排除，如同被移除一般，因此僅由它們涵蓋的程式碼行會被計為未涵蓋。
- **其他分片的測試**, 當你 [對測試進行分片](#sharded-runs).

### 完整與不完整的提交 {#commit-status}

| 狀態 | 說明 |
| --- | --- |
| 進行中 | 執行已回報覆蓋率，但 `tuistCoverageComplete` 尚未針對該提交執行，且距離最後一次上傳還不到兩小時。 |
| 完整 | 該提交執行中的所有測試皆已執行、被延續，或被刻意排除。 |
| 不完整 | 部分涵蓋率無法確定，因此該數值為下限。 |
| 未量測 | 沒有執行回報該提交的涵蓋率。 |

分支的趨勢僅包含完整的提交。

## 效能影響 {#performance-impact}

JaCoCo 會在測試 JVM 載入類別時對其進行插樁，因此無論是否開啟涵蓋率，你的編譯類別與編譯工作的建置快取項目都會保持不變。讀取所有相依性設定的工作（例如 SBOM 產生器）也會看到 JaCoCo 的代理程式，因此開啟涵蓋率時其輸出會改變。測試執行速度會稍微變慢，且外掛程式會在測試工作完成後讀取 JaCoCo 的資料。開啟與關閉涵蓋率的測試工作具有獨立的建置快取項目，因此首次開啟涵蓋率執行時會執行測試，即使在未開啟涵蓋率的情況下其結果已被快取。

## 限制 {#limitations}

- **隔離專案與按需設定。** 這些建置不會設定所有專案，因此外掛程式無法得知執行排除了哪些專案的測試，且執行部分專案的測試會被計為完整。
- **來自分叉的 Pull Request 不會產生涵蓋率。** 涵蓋率僅由透過 Tuist 驗證的執行上傳，且 CI 通常不會將秘密與身分權杖傳遞給來自分叉的 Pull Request。

## 查詢涵蓋率 {#querying}

儀表板的 **程式碼涵蓋率** 頁面顯示每次提交的數值、其模組與檔案，以及每次執行所涵蓋的程式碼行數。相同的資料也可透過 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 伺服器</.localized_link> 提供給代理程式使用。.
