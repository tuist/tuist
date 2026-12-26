---
{
  "title": "Gradle",
  "titleTemplate": ":title · 選擇性測試 · 功能 · 指南 · Tuist",
  "description": "利用之前執行嘅每個測試程式碼覆蓋率，喺 Gradle 專案中略過你嘅改動影響唔到嘅測試。"
}
---
# Gradle 嘅選擇性測試 {#selective-testing-for-gradle}

Tuist Gradle 插件可以略過你嘅改動影響唔到嘅測試。佢會根據之前每次執行記錄嘅程式碼覆蓋率，向 Tuist 查詢自最近一次完整執行以嚟，你嘅改動可以影響到邊啲測試，然後只係執行嗰啲測試。

## 要求 {#requirements}

- 套用 `dev.tuist` Gradle 插件，如 <.localized_link href="/guides/get-started/gradle-project">Gradle 專案入門</.localized_link> 所述
- <.localized_link href="/guides/features/test-code-coverage/gradle">程式碼覆蓋率</.localized_link> 為你的 CI 構建開啟：執行所有測試的構建亦會記錄每個測試的覆蓋率，而每個構建就係根據呢個嚟揀選
- 喺 JUnit Platform 上執行嘅測試（JUnit 5，或透過 Vintage 執行嘅 JUnit 4），會記錄每個測試執行咗邊啲檔案
- 你嘅專案位於 Git 儲存庫中
- **足夠頻繁嘅完整測試執行** 執行所有測試嘅構建會成為基準，而選擇性構建則會同其 commit 歷史中最近嘅一個進行比較。使用 Gradle 插件 0.33.0 或更新版本時，你項目嘅<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>會決定邊啲係呢啲 CI 構建：預設情況下，係你預設分支上嘅每個構建。如果使用較舊版本，請自行設定，例如 [自行執行所有測試](#running-every-test-yourself) 描述。

## 設定 {#setup}

喺 `settings.gradle.kts` 嘅 `tuist` 區塊中設定覆蓋率策略，放喺 coverage 旁邊：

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

從命令列或 IDE 進行嘅本機構建，會執行所有測試，同無使用 Tuist 時一樣。如果要在本機都進行選擇，請設定 `local = true`:

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        local = true
    }
}
```

設定 `TUIST_TEST_SELECTIVE_TESTING_LOCAL=1` 可為單次 build 啟用本地選擇性測試，而 `TUIST_TEST_SELECTIVE_TESTING_LOCAL=0` 則會停用，無論設定檔如何規定。如果有 build 跳過咗測試，輸出結果會顯示跳過咗幾多個。

### CI 上嘅分支規則 {#branch-rules-on-ci}

喺 CI 上，你項目嘅<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>會決定每個構建係選擇定係執行所有測試，以及會否記錄每個測試執行咗啲咩，因此同一個 `./gradlew test` 喺每個分支都適用。預設情況下，你預設分支上嘅構建會執行所有測試，並喺需要更新證據時記錄每個測試嘅執行情況，而其他所有分支則進行選擇。請喺以下位置更改規則： **項目設定 → 測試選擇** 儀表板度。<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>提供咗直接推送到預設分支嘅團隊、發布分支同合併佇列嘅範例。

呢啲規則需要 Gradle 插件 0.33.0 或更新版本。如果使用較舊版本，CI 上嘅每個構建都會進行選擇，因此請自行執行所有測試，例如 [自行執行所有測試](#running-every-test-yourself) 描述。

### 追蹤檔案 {#tracked-files}

有啲檔案會影響測試但唔會顯示喺覆蓋率中，例如測試讀取嘅 fixture 同資源。將佢哋列喺 `trackedFiles` 中，作為相對於根專案嘅 glob：改動其中一個就會執行所有測試。以 `!` 開頭嘅模式會排除檔案，包括 Tuist 預設追蹤嘅檔案。

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        trackedFiles.addAll(listOf("app/src/test/resources/**", "!**/*.md"))
    }
}
```

> [!NOTE]
> **預設模式適用於任何位置，你嘅模式適用於你嘅建置**
>
> - **Tuist 嘅預設值** 喺儲存庫嘅任何深度配對：建置腳本（`*.gradle`, `*.gradle.kts`), `gradle.properties`、版本目錄、`gradle.lockfile`、Gradle wrapper 嘅屬性、`buildSrc/**`, `build-logic/**` 同工具鏈固定版本（`.java-version`, `.sdkmanrc`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/gradle.properties` 會配對你建置中嘅檔案、其上任何目錄中嘅檔案，以及儲存庫中每個其他專案嘅檔案。
> - **你嘅模式**, 包括排除項，都相對於你根專案嘅目錄。如果根專案位於 `android/`, `app/src/test/resources/**` 會追蹤 `android/app/src/test/resources/**`，而 `!**/*.md` 只會停止追蹤 `android/` 下嘅 Markdown 檔案。
>
> 因此，排除項無法阻止其他專案嘅檔案配對預設值。請使用 [覆蓋率路徑](#monorepos) 嚟處理。

### Monorepo {#monorepos}

預設追蹤檔案會喺任何深度配對，因此喺包含其他專案嘅儲存庫中，改動其他專案嘅 `gradle.properties` 或 `mise.toml` 就會執行你所有測試。請使用 <.localized_link href="/guides/features/test-code-coverage/gradle#coverage-paths">覆蓋率路徑</.localized_link> 指定屬於你建置嘅檔案:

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

Tuist 會分兩步套用佢哋：

1. **首先處理路徑。** 路徑外嘅已改動檔案會被丟棄：佢哋唔會選擇任何測試，亦都唔會執行所有測試。
2. **對剩餘內容套用追蹤檔案。** 追蹤檔案模式（包括 Tuist 嘅預設值）會同剩餘嘅已改動檔案進行配對。

`paths` 唔會關閉任何預設值；佢決定預設值可以睇到邊啲檔案。對於位於 `android/` 且 `paths` 設為 `**` 嘅根專案，改動 `server/mise.toml` 會喺第一步被丟棄，而改動 `android/gradle.properties` 仍然會配對預設嘅 `**/gradle.properties` 並執行所有測試。要停止追蹤你自己嘅某個檔案，請將 `!` 模式加到 [`trackedFiles`](#tracked-files).

你包含嘅建置目錄同根專案目錄外嘅專案目錄，如果位於儲存庫內，會自動加入到你嘅路徑中。如果測試執行咗路徑外嘅程式碼，當該程式碼改動時，該測試唔會被選擇，因此請列出你測試執行嘅共享程式碼。如果冇 `paths`，整個儲存庫都會計算在內。

### 自行執行所有測試 {#running-every-test-yourself}

> [!WARNING]
> **呢啲設定會覆蓋分支規則**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` 同 `coverage` 入面嘅 `scope` 會優先於專案分支規則嘅決定。配合 0.33.0 之前嘅 Gradle 插件使用（舊版會忽略規則），或者故意令某個 job 表現唔同。

對於需要執行所有測試嘅 build，例如預設分支嘅 CI job，可以透過設定 `TUIST_TEST_SELECTIVE_TESTING=0` 嚟停用選擇性測試。.

#### 記錄每個測試執行咗咩 {#recording-what-each-test-executed}

Tuist 根據每個測試執行咗邊啲程式碼嚟選擇，只有將覆蓋率範圍限定為測試嘅構建先會記錄呢啲。如果你冇自己設定範圍，分支規則會代為選擇。使用較舊嘅插件時，當設定咗覆蓋率策略，覆蓋率預設會限定為測試範圍，即使係關閉選擇嘅構建都係咁。將範圍限定為構建，就只會報告該構建嘅覆蓋率：

```kotlin
tuist {
    coverage {
        enabled = true
        scope = "run"
    }
}
```

兩種範圍都會報告相同嘅覆蓋率數字。`TUIST_TEST_COVERAGE` (`1`/`0`) 控制覆蓋率嘅開關，而 `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) 會為單個 build 設定範圍，無論設定點講，所以你嘅 CI 可以只喺 default branch 記錄：

| Build 嘅動作 | 指令 |
| --- | --- |
| 執行所有測試並記錄每個測試執行咗咩 (default branch) | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| 執行所有測試並報告覆蓋率 | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| 進行選擇、報告覆蓋率並記錄每個測試執行咗咩 | `TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| 進行選擇並報告覆蓋率 | `TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| 進行選擇，不含覆蓋率 | `TUIST_TEST_COVERAGE=0 ./gradlew test` |

呢啲指令假設你嘅設定入面已經開啟咗覆蓋率 (`coverage { enabled = true }`); `TUIST_TEST_COVERAGE=1` 會喺未開啟時為 build 開啟覆蓋率。

進行選擇但唔記錄嘅 build 會喺輸出入面說明。佢唔會更新 Tuist 嘅選擇依據：佢通過嘅測試下次會根據相同記錄重新決定，而上次記錄 build 之後新增嘅測試就一定會執行。冇覆蓋率嘅 build 喺測試失敗時亦都唔會為之後嘅選擇留下痕跡。保持喺 default branch 進行記錄 build：佢哋會更新記錄並捕捉選擇時遺漏嘅內容。

## 運作原理 {#how-it-works}

每個執行測試任務嘅建置，例如 `./gradlew test`, `check` 或 `build`，都會喺執行前詢問 Tuist 你嘅改動會影響邊啲測試，並印出佢嘅決定：

```text
Tuist: Coverage-based test selection: 12 of 340 tests selected, 328 skipped.
Tuist: No test selected in :feature:settings, so their test tasks are skipped.
```

- 如果一個專案冇選中任何測試，佢嘅測試任務就會被跳過。喺其他專案入面，Tuist 冇選中嘅測試會透過測試過濾器排除。
- 新測試、上次失敗嘅測試、改動咗嘅測試檔案入面嘅測試，以及冇記錄覆蓋率嘅測試都會永遠執行。參數化測試只要佢嘅方法被執行，就會完整執行。
- 過濾器係每個測試任務建置快取金鑰嘅一部分，所以選擇性執行永遠唔會重用選中其他測試嘅執行結果。如果選擇冇變，就會保留設定快取。
- 配合<.localized_link href="/guides/features/test-sharding/gradle">測試分片</.localized_link>, `tuistPrepareTestShards` 只會選擇一次並只規劃選中嘅測試，每個分片都會跳過其餘嘅測試。
- 被隔離嘅測試會同之前一樣繼續被跳過。

有時候覆蓋率唔會套用，輸出會解釋原因：所有測試都會執行。呢個情況會喺缺乏最近基準時發生，或者當影響任何測試嘅檔案有變更，例如建置腳本、版本目錄、`gradle.properties`、Gradle wrapper 或者你嘅其中一個 [已追蹤檔案](#tracked-files)，或者當 Tuist 缺少檢出 commit 嘅檔案或用於比較嘅基準 (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: Coverage-based test selection not applied: tracked_file_changed (gradle/libs.versions.toml); every test runs.
```

Git 追蹤嘅檔案若有未提交變更，同樣視為變更；當呢啲變更導致所有測試都要執行時，警告訊息會列出最多五個此類檔案。未追蹤嘅檔案，例如 CI 任務產生嘅檔案，則唔會計入。若某個已變更檔案冇被任何測試嘅覆蓋率涵蓋，亦冇被任何模式追蹤，則唔會選取任何測試。選擇性測試絕唔會導致建置失敗：如果無法連線到 Tuist，所有測試都會執行。

> [!NOTE]
> **限制**
>
> 選擇會讀取每個專案嘅設定，所以喺使用 Isolated Projects 或 configuration on demand 嘅建置中會關閉。使用 TestKit 執行 Gradle 建置嘅測試（例如 Gradle 外掛程式嘅測試），只有喺 Gradle 9.7 或之後版本先會根據佢哋建置執行嘅程式碼進行選擇（請參閱<.localized_link href="/guides/features/test-code-coverage/gradle#testkit">執行 Gradle 建置嘅測試</.localized_link>）；如果使用較舊嘅 Gradle，請將外掛程式嘅原始碼列入 `trackedFiles`。覆蓋率只會睇到測試執行嘅程式碼：如果一個測試嘅實際輸入係 fixtures、資源、網絡或環境，佢可能會喺冇任何被覆蓋程式碼改動嘅情況下失敗，呢個就係點解喺你嘅預設分支上進行完整執行咁重要。

> [!TIP]
> **測試覆蓋率**
>
> 選擇性執行嘅覆蓋率報告會略過佢跳過嘅測試。Tuist 嘅<.localized_link href="/guides/features/test-code-coverage/gradle">程式碼覆蓋率</.localized_link>會改為從較早嘅執行中延續佢哋嘅覆蓋率，令該 commit 嘅數值保持完整。
