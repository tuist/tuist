---
{
  "title": "Xcode",
  "titleTemplate": ":title · 選擇性測試 · 功能 · 指南 · Tuist",
  "description": "略過 Tuist 未產生之 Xcode 專案中變更無法影響的測試，並使用 tuist xcodebuild test 所記錄的各項測試涵蓋率。"
}
---
# Xcode 選擇性測試 {#selective-testing-for-xcode}

在 Tuist 未生成的 Xcode 專案中，`tuist xcodebuild test` 會記錄每個測試在先前執行時所執行的檔案，並在後續執行時，跳過你的變更未觸及程式碼的測試。它適用於 XCTest 和 XCUITest 測試。

> [!TIP]
> 如果你使用 Tuist 生成專案，請改為遵循<.localized_link href="/guides/features/selective-testing/generated-xcode-project">生成的專案指南</.localized_link>：它還會在建置任何內容之前，跳過雜湊值已通過的整個測試目標。

## 需求 {#requirements}

- <.localized_link href="/guides/features/test-code-coverage/xcode">程式碼覆蓋率</.localized_link>會上傳至你的 CI 執行中。執行所有測試的作業會記錄每個測試執行了哪些檔案。
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 或更新版本** 由你的測試目標連結。在 Xcode 中，新增套件並將 `TestCoverageAttribution` 新增至每個測試目標的 *Link Binary With Libraries* 階段。切勿將其連結至 App 目標。沒有它的目標會一律執行。
- **macOS 或模擬器** Tuist 會記錄每個測試在 macOS 以及 iOS、tvOS、watchOS 與 visionOS 模擬器上的執行情況，但不包含實體裝置。tvOS、watchOS 與 visionOS 模擬器需要 Tuist CLI 4.221.0-rc.4 或更新版本。
- **定期執行完整測試。** 每次執行所有測試都會成為基準，而選擇性執行會與同一 scheme 和平台之 commit 歷史記錄中最近的基準進行比較。使用 Tuist CLI 4.221.0-rc.1 或更新版本時，你專案的<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>會決定這些 CI 執行是哪些：預設情況下，為預設分支上的每次執行。若使用較舊版本，請如下所示使用 `--no-selective-testing` 自行執行它們。

## 設定 {#setup}

在 `Tuist.swift` 中設定涵蓋範圍策略，位於涵蓋範圍上傳旁：

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

然後透過 `tuist xcodebuild` 搭配 scheme 執行測試，在每個分支上使用相同的指令：

```sh
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

本機執行會執行所有測試，除非你傳入 `.coverage(local: true)` 或設定 `TUIST_TEST_SELECTIVE_TESTING_LOCAL=1`.

Tuist 會從 scheme 測試計畫的測試目標中進行選擇（使用 `-testPlan`，否則使用預設計畫），或在沒有測試計畫的情況下從其測試動作中選擇，並透過你的 `-only-testing` 和 `-skip-testing` 縮小範圍。沒有選中測試的測試目標會透過 `-skip-testing` 跳過，因此 xcodebuild 仍會建置它們；單一測試則由測試程序中的 TestCoverageAttribution 跳過。輸出會說明選中了多少測試，或為何執行所有測試。當所有測試都被跳過時，xcodebuild 不會執行，Tuist 會回報一個空白且通過的執行。

### CI 上的分支規則 {#branch-rules-on-ci}

在 CI 上，你專案的<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>會決定每次執行是選擇測試還是執行所有測試，以及是否記錄每個測試執行了哪些內容，因此相同的 `tuist xcodebuild test` 可在每個分支上運作。預設情況下，預設分支上的執行會執行所有測試，並在需要更新證據時記錄每個測試的執行情況，而其他所有分支則進行選擇。變更以下位置的規則： **專案設定 → 測試選擇** 於儀表板上。<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>提供直接推送至預設分支的團隊、發布分支和合併佇列的範例。

這些規則需要 Tuist CLI 4.221.0-rc.1 或更新版本。若使用較舊版本，CI 上的每次執行都會進行選擇，因此請自行執行所有測試，如 [自行執行所有測試](#running-every-test-yourself) 中所述。

### 追蹤檔案 {#tracked-files}

若變更的檔案未被任何測試的覆蓋率包含，例如 README，則不會選擇任何測試。有些檔案仍可能影響測試而不會顯示在其覆蓋率中：測試讀取的 fixture、執行階段載入的資源或產生的檔案。將它們列為追蹤檔案，即相對於 `Tuist.swift` 目錄的 glob 模式，任何一項變更都會執行所有測試：

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
]))
```

你的模式會新增至 Tuist 的預設值：`Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved` 和 `.xcode-version`。以 `!` 開頭的模式會排除其匹配的檔案，包含 Tuist 的預設值。

> [!NOTE]
> **`project.pbxproj` 是追蹤的檔案**
>
> 對它的變更會執行所有測試，因為建置設定存在於其中。在包含檔案參考的專案中，每當新增、移除或重新命名檔案時，它就會變更。使用同步資料夾的專案（Xcode 16 及更新版本建立的版面配置）較少變更它。

> [!NOTE]
> **預設值在任何位置都相符，你的模式則在你的專案中相符**
>
> - **Tuist 的預設值** 會在儲存庫的任何深度進行相符，因此 `Package.resolved` 會在你專案中、其上方的任何目錄以及儲存庫中的每個其他專案中被追蹤。例外情況是 `.xcode-version`，它僅在儲存庫的根目錄被追蹤。
> - **你的模式**, 包含排除項，相對於 `Tuist.swift` 的目錄。若 `Tuist.swift` 位於 `ios/`, `Tests/Fixtures/**` 會追蹤 `ios/Tests/Fixtures/**`，而 `!**/project.pbxproj` 則僅停止追蹤 `ios/` 下的 `project.pbxproj` 檔案。

執行的選擇性測試分頁中的設定分頁會列出該執行使用的所有模式（包含 Tuist 的預設值），並標記變更檔案所相符的模式。

### 單一儲存庫 {#monorepos}

預設追蹤檔案在任何深度都會相符，因此在包含其他專案的儲存庫中，變更其他專案的 `Package.resolved` 或 `.xcconfig` 會執行你的所有測試。使用<.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">覆蓋率路徑</.localized_link>命名屬於你專案的檔案:

```swift
let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

Tuist 會透過兩個步驟套用它們：

1. **首先處理路徑。** 路徑外的變更檔案會被捨棄：它們不會選擇任何測試，也永遠不會執行所有測試。
2. **接著處理剩餘內容的追蹤檔案。** 追蹤檔案模式（包含 Tuist 的預設值）會與剩餘的變更檔案進行相符。

`paths` 不會關閉任何預設值；它決定預設值能看到哪些檔案。對於位於 `ios/` 且 `paths: ["**"]` 的專案，變更 `backend/Package.resolved` 會在第一步被捨棄，而變更 `ios/Package.resolved` 仍會相符預設值並執行所有測試。若要停止追蹤自己的檔案，請將 `!` 模式新增至 [`trackedFiles`](#tracked-files).

你的專案從儲存庫內部參考的本機 Swift 套件會自動新增至你的路徑。當路徑外的程式碼變更時，執行該程式碼的測試不會被選擇，因此請列出你的測試所執行的共用程式碼。若沒有 `paths`，整個儲存庫都會被計算在內。

### 自行執行所有測試 {#running-every-test-yourself}

若使用早於 4.221.0-rc.1 的 Tuist CLI，CI 上的每次執行都會進行選擇，因此請在應產生基準的位置（例如你的預設分支）自行執行所有測試：

```sh
# Default branch: runs every test and records what each executed
tuist xcodebuild test --no-selective-testing -scheme MyScheme -enableCodeCoverage YES

# Pull requests: runs only the tests the change can affect
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

> [!WARNING]
> **這些設定會覆寫分支規則**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` 和 `Tuist.swift` 中的 `scope` 會優先於你專案的分支規則決定。請在早於 4.221.0-rc.1 的 Tuist CLI（會忽略規則）中使用它們，或刻意讓某個作業表現不同。

`TUIST_TEST_COVERAGE` 和 `TUIST_TEST_COVERAGE_SCOPE` 的運作方式與<.localized_link href="/guides/features/selective-testing/generated-xcode-project#recording-what-each-test-executed">產生的專案指南</.localized_link>中相同.

## 分離建置與測試作業 {#separate-build-and-test-jobs}

`tuist xcodebuild build-for-testing` 會在建置前進行決定，並將選擇結果與測試產品一起儲存，因此對相同產品執行 `tuist xcodebuild test-without-building` 會套用該結果：

```sh
tuist xcodebuild build-for-testing -scheme MyScheme -enableCodeCoverage YES -testProductsPath MyScheme.xctestproducts
tuist xcodebuild test-without-building -testProductsPath MyScheme.xctestproducts
```

透過<.localized_link href="/guides/features/test-sharding">測試分片</.localized_link>，每個分片會跳過其負責的選擇部分。
