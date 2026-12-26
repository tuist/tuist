---
{
  "title": "Gradle",
  "titleTemplate": ":title · 選擇性測試 · 功能 · 指南 · Tuist",
  "description": "在 Gradle 專案中，利用先前執行所記錄的各測試程式碼覆蓋率，跳過你的變更無法影響的測試。"
}
---
# Gradle 的選擇性測試 {#selective-testing-for-gradle}

Tuist Gradle 外掛程式可以跳過你的變更無法影響的測試。它會根據每個測試在先前執行中記錄的程式碼覆蓋率，向 Tuist 查詢自最近一次完整執行以來你的變更能影響哪些測試，並僅執行這些測試。

## 需求 {#requirements}

- 已套用 `dev.tuist` Gradle 外掛程式，如<.localized_link href="/guides/get-started/gradle-project">Gradle 專案入門</.localized_link>中所述
- 為你的 CI 建置開啟<.localized_link href="/guides/features/test-code-coverage/gradle">程式碼覆蓋率</.localized_link>：執行所有測試的建置也會記錄每個測試的覆蓋率，這就是所有建置進行選擇的依據
- 在 JUnit Platform 上執行的測試（JUnit 5，或透過 Vintage 執行的 JUnit 4），會記錄每個測試執行了哪些檔案
- 你的專案位於 Git 儲存庫中
- **足夠頻繁的完整測試執行。** 執行所有測試的建置會成為基準，而選擇性建置會與其提交歷史中最近的基準進行比較。使用 Gradle 外掛程式 0.33.0 或更新版本時，專案的<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>會決定哪些 CI 建置屬於此類：預設情況下，預設分支上的每個建置都會如此。若使用較舊版本，請按照以下方式自行設定： [自行執行所有測試](#running-every-test-yourself) 說明。

## 設定 {#setup}

在 `settings.gradle.kts` 的 `tuist` 區塊中，緊鄰 coverage 設定覆蓋率策略：

```kotlin
tuist {
    coverage {
        enabled = true
    }
    selectiveTesting {
        strategy = "coverage"
    }
}
```

從命令列或 IDE 執行的本機建置會執行所有測試，就像沒有 Tuist 時一樣。若要在本機也進行選擇，請設定 `local = true`:

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        local = true
    }
}
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL=1` 會為單次建置開啟本機選擇功能，而 `TUIST_TEST_SELECTIVE_TESTING_LOCAL=0` 則會將其關閉，不受設定影響。跳過測試的建置會在其輸出中顯示跳過的數量。

### CI 上的分支規則 {#branch-rules-on-ci}

在 CI 上，專案的<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>會決定每個建置是進行選擇還是執行所有測試，以及是否記錄每個測試的執行內容，因此相同的 `./gradlew test` 可在每個分支上運作。預設情況下，預設分支上的建置會執行所有測試，並在需要更新證據時記錄每個測試的執行內容，而其他所有分支則進行選擇。請在以下位置變更規則： **專案設定 → 測試選擇** 儀表板上的設定。<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>提供了直接推送至預設分支的團隊、發布分支和合併佇列的範例。

這些規則需要 Gradle 外掛程式 0.33.0 或更新版本。若使用較舊版本，CI 上的每個建置都會進行選擇，因此請按照以下方式自行執行所有測試： [自行執行所有測試](#running-every-test-yourself) 說明。

### 追蹤的檔案 {#tracked-files}

有些檔案會影響測試但不會顯示在覆蓋率中，例如測試讀取的 fixture 和資源。請將它們列在 `trackedFiles` 中，作為相對於根專案的 glob：其中任何一個檔案的變更都會執行所有測試。以 `!` 開頭的模式會排除檔案，包括 Tuist 預設追蹤的檔案。

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        trackedFiles.addAll(listOf("app/src/test/resources/**", "!**/*.md"))
    }
}
```

> [!NOTE]
> **預設值在任何位置都會比對，你的模式在你的建置中比對**
>
> - **Tuist 的預設值** 在儲存庫的任何深度都會比對：建置腳本（`*.gradle`, `*.gradle.kts`), `gradle.properties`、版本目錄、`gradle.lockfile`、Gradle wrapper 的屬性、`buildSrc/**`, `build-logic/**` 和工具鏈鎖定（`.java-version`, `.sdkmanrc`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/gradle.properties` 會比對你的建置中的檔案、其上方的任何目錄以及儲存庫中所有其他專案中的檔案。
> - **你的模式**, 包含排除項，都是相對於你的根專案目錄。當根專案位於 `android/` 時, `app/src/test/resources/**` 會追蹤 `android/app/src/test/resources/**`，而 `!**/*.md` 僅會停止追蹤 `android/` 下的 Markdown 檔案。
>
> 因此，排除項無法阻止其他專案的檔案比對預設值。請使用 [覆蓋率路徑](#monorepos) 來處理。

### 單一儲存庫 {#monorepos}

預設追蹤的檔案在任何深度都會比對，因此在包含其他專案的儲存庫中，另一個專案的 `gradle.properties` 或 `mise.toml` 變更會執行你的所有測試。請使用<.localized_link href="/guides/features/test-code-coverage/gradle#coverage-paths">覆蓋率路徑</.localized_link>指定屬於你的建置的檔案:

```kotlin
tuist {
    coverage {
        enabled = true
        paths.addAll(listOf("**", "../shared/**"))
    }
    selectiveTesting {
        strategy = "coverage"
    }
}
```

Tuist 會透過兩個步驟套用它們：

1. **首先是路徑。** 路徑外變更的檔案會被捨棄：它們不會選擇任何測試，也永遠不會執行所有測試。
2. **剩餘檔案的追蹤檔案。** 追蹤檔案模式（包含 Tuist 的預設值）會與剩餘的變更檔案進行比對。

`paths` 不會關閉任何預設值；它決定預設值能看到哪些檔案。對於位於 `android/` 且 `paths` 設為 `**` 的根專案，對 `server/mise.toml` 的變更會在第一步被捨棄，而對 `android/gradle.properties` 的變更仍會比對預設的 `**/gradle.properties` 並執行所有測試。若要停止追蹤你自己的檔案之一，請將 `!` 模式新增至 [`trackedFiles`](#tracked-files).

你的 included builds 目錄和根專案目錄外的專案目錄（當它們在儲存庫內時）會自動新增到你的路徑中。當路徑外的程式碼變更時，執行該程式碼的測試不會被選擇，因此請列出你的測試所執行的共用程式碼。如果沒有 `paths`，整個儲存庫都會被計算在內。

### 自行執行所有測試 {#running-every-test-yourself}

> [!WARNING]
> **這些設定會覆寫分支規則**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` 和 `coverage` 中的 `scope` 會優先於專案分支規則的決定。請在 Gradle 外掛程式早於 0.33.0 (會忽略這些規則) 時使用它們，或是刻意讓某個作業表現不同時使用。

對於應執行所有測試的建置，例如預設分支的 CI 任務，請使用 `TUIST_TEST_SELECTIVE_TESTING=0` 關閉選擇功能.

#### 記錄每個測試的執行內容 {#recording-what-each-test-executed}

Tuist 會根據每個測試執行了哪些程式碼來進行選擇，這只有將覆蓋率範圍限定為測試的建置才會記錄。若沒有自訂範圍，分支規則會進行選擇。若使用較舊的外掛程式，當設定覆蓋率策略時，預設會將覆蓋率範圍限定為測試，即使在關閉選擇的建置上也是如此。若要僅報告建置的覆蓋率，請將範圍限定為建置：

```kotlin
tuist {
    coverage {
        enabled = true
        scope = "run"
    }
}
```

這兩種範圍設定都會報告相同的涵蓋率數據。`TUIST_TEST_COVERAGE` (`1`/`0`) 用於開啟或關閉涵蓋率，而 `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) 用於為單次建置設定範圍，無論組態設定為何，讓你的 CI 僅在預設分支上進行記錄：

| 建置執行動作 | 指令 |
| --- | --- |
| 執行所有測試並記錄各測試的執行內容（預設分支） | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| 執行所有測試並報告涵蓋率 | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| 選擇測試、報告涵蓋率並記錄各測試的執行內容 | `TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| 選擇測試並報告涵蓋率 | `TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| 選擇測試，不計算涵蓋率 | `TUIST_TEST_COVERAGE=0 ./gradlew test` |

這些指令假設你的組態中已開啟涵蓋率（`coverage { enabled = true }`); 若未開啟，`TUIST_TEST_COVERAGE=1` 會為該次建置開啟涵蓋率。

僅進行選擇而不記錄的建置會在輸出中顯示此狀態。它不會更新 Tuist 的選擇依據：其通過的測試在下次仍會根據相同的記錄來決定，而自上次記錄建置以來新增的測試則一定會執行。未計算涵蓋率的建置在測試失敗時，也不會為後續的選擇留下任何痕跡。請在預設分支上保留記錄建置：它們能更新記錄並捕捉選擇性測試所遺漏的項目。

## 運作方式 {#how-it-works}

每個執行測試任務的建置，例如 `./gradlew test`, `check` 或 `build`，都會在執行前詢問 Tuist 你的變更會影響哪些測試，並印出它的決定：

```text
Tuist: Coverage-based test selection: 12 of 340 tests selected, 328 skipped.
Tuist: No test selected in :feature:settings, so their test tasks are skipped.
```

- 沒有選中任何測試的專案會跳過其測試任務。在其他專案中，Tuist 未選中的測試會透過測試過濾器排除。
- 新測試、上次失敗的測試、變更測試檔案中的測試，以及沒有記錄覆蓋率的測試永遠會執行。參數化測試只要其方法執行就會完整執行。
- 過濾器是每個測試任務建置快取金鑰的一部分，因此選擇性執行永遠不會重複使用選中其他測試的執行結果。未變更的選擇會保留設定快取。
- 搭配<.localized_link href="/guides/features/test-sharding/gradle">測試分片</.localized_link>, `tuistPrepareTestShards` 只選擇一次並僅規劃選中的測試，每個分片都會跳過其餘測試。
- 隔離的測試會像之前一樣繼續被跳過。

有時不會套用覆蓋率，輸出結果會說明原因：所有測試都會執行。這發生在缺乏近期基準，或是當可能影響任何測試的檔案發生變更時，例如建置腳本、版本目錄、`gradle.properties`、Gradle wrapper 或你的其中一個 [受追蹤的檔案](#tracked-files)，或是當 Tuist 缺少檢出提交的檔案或用於比較的基準時 (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: Coverage-based test selection not applied: tracked_file_changed (gradle/libs.versions.toml); every test runs.
```

針對 Git 追蹤檔案的未提交變更也視為變更，當這些變更導致所有測試皆執行時，警告訊息最多會列出其中五個。未追蹤的檔案（例如 CI 作業所寫入的檔案）則不計入。若變更的檔案未被任何測試的覆蓋率涵蓋，且沒有任何模式進行追蹤，則不會選取任何測試。選取作業永遠不會導致建置失敗：若無法連線至 Tuist，則會執行所有測試。

> [!NOTE]
> **限制**
>
> 選擇會讀取每個專案的設定，因此在啟用 Isolated Projects 或 configuration on demand 的建置中會關閉。使用 TestKit 執行 Gradle 建置的測試（如 Gradle 外掛程式的測試），只有在 Gradle 9.7 或更新版本中，才會根據其建置執行的程式碼進行選擇（請參閱<.localized_link href="/guides/features/test-code-coverage/gradle#testkit">執行 Gradle 建置的測試</.localized_link>）；在較舊的 Gradle 版本中，請將外掛程式的來源列在 `trackedFiles` 中。覆蓋率只能看到測試執行的程式碼：如果測試的實際輸入是 fixtures、資源、網路或環境，即使沒有任何被覆蓋的程式碼變更，測試也可能失敗，這就是為什麼在預設分支上進行完整執行很重要。

> [!TIP]
> **測試覆蓋率**
>
> 選擇性執行的覆蓋率報告會省略它跳過的測試。Tuist 的<.localized_link href="/guides/features/test-code-coverage/gradle">程式碼覆蓋率</.localized_link>會改為從先前的執行延續它們的覆蓋率，因此該提交的數值會保持完整。
