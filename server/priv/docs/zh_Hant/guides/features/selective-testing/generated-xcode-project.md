---
{
  "title": "產生的 Xcode 專案",
  "titleTemplate": ":title · 選擇性測試 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 選擇性測試，僅執行受最新變更影響的 Xcode 和產生專案的測試，讓持續整合在數秒內提供回饋。"
}
---
# 產生的 Xcode 專案 {#generated-xcode-project}

隨著專案規模增長，每次推送都執行所有測試的做法將無法負荷。Tuist 的選擇性測試僅執行自上次成功測試執行以來，其目標發生變更的測試，這基於 Tuist 的<.localized_link href="/guides/features/projects/hashing">雜湊演算法</.localized_link>.

要使用你的<.localized_link href="/guides/features/projects">生成的專案</.localized_link>來執行選擇性測試，請使用 `tuist test` 指令。該指令會以與<.localized_link href="/guides/features/cache/module-cache">模組快取</.localized_link>相同的方式對你的專案進行<.localized_link href="/guides/features/projects/hashing">雜湊計算</.localized_link>，並在成功後保留這些雜湊值，以判斷後續執行中有哪些內容發生了變更。在後續的執行中，`tuist test` 會透明地使用這些雜湊值來篩選測試，並僅執行自上次成功測試執行以來發生變更的測試。

`tuist test` 直接與<.localized_link href="/guides/features/cache/module-cache">模組快取</.localized_link>整合，以盡可能使用本機或遠端儲存空間中的二進位檔，從而改善執行測試套件時的建置時間。將選擇性測試與模組快取結合，可以大幅減少在 CI 上執行測試所需的時間。

如果你的測試執行僅針對模擬器，請傳遞 `--destination simulator`，讓 `tuist test` 僅使用並下載快取二進位檔的模擬器切片。請參閱<.localized_link href="/guides/features/cache/module-cache#destination-selection">目的地選擇</.localized_link>。選擇性測試的雜湊值對於每個 `--destination` 值都是相同的。

## 分隔建置與測試作業 {#separate-build-and-test-jobs}

選擇性測試支援分隔的建置與測試作業。在建置作業中執行 `tuist test --build-only`，讓 Tuist 在建置產生的產品旁保留 `selective-testing-graph.json` 檔案。該圖表包含選擇性測試所需的雜湊值，因此測試作業無需重新產生專案或解析 Swift Package 相依性即可找出要執行的目標。

Tuist 在 `--build-only` 期間會將圖表寫入兩個位置:

- 當你傳遞 `-testProductsPath` 時，在 `.xctestproducts` 套件內.
- 在衍生資料的 `Build/Products/` 目錄下的每個 `.xctestrun` 檔案旁。

將任一輸出與建置產品一起快取，並在測試作業中將相同路徑傳遞給 `--without-building`。兩種形式皆可運作：

```sh
# Build job — writes an .xctestproducts bundle with the graph inside it.
tuist test MyScheme \
  --build-only \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'

# Test job — restores the same bundle.
tuist test MyScheme \
  --without-building \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'
```

```sh
# Build job — writes the graph as a sibling of each xctestrun in derived data.
tuist test MyScheme \
  --build-only \
  -- \
  -derivedDataPath artifacts/derived-data

# Test job — points --without-building at any of those xctestrun files.
tuist test MyScheme \
  --without-building \
  -- \
  -derivedDataPath artifacts/derived-data \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER' \
  -xctestrun artifacts/derived-data/Build/Products/MyScheme_iphonesimulator.xctestrun
```

當 Tuist 在輸入旁找不到該圖表時（例如，當建置作業使用單純的 `xcodebuild build-for-testing` 而非 `tuist test --build-only`），它會退回至重新產生專案，以便仍能計算受影響的目標。該退回機制需要在測試作業上解析 Swift Package 相依性，因此請先執行 `tuist install` 或在作業之間快取 `Tuist/.build`。

該圖表反映建置時的原始碼樹狀結構。請針對與建置作業相同的提交執行測試作業 - 如果兩者之間的原始碼發生偏移，雜湊值將不再與原始碼相符，選擇性測試可能會跳過實際上會在新原始碼上失敗的測試。

### 我應該使用哪個旗標？ {#which-flag-should-i-use}

`.xctestrun` 和 `.xctestproducts` 是兩種不同的 Xcode 輸出格式，它們在可移植性與管線便利性之間取捨：

- **`-testProductsPath` (`.xctestproducts`) - 建議用於新管線。** 它是一個自包含的目錄：建置的 `.xctest` 二進位檔及其 `.xctestrun` 檔案位於其中，路徑相對於套件根目錄，因此無論其最終位於何處都保持有效。
- **`-xctestrun` (原始 `.xctestrun`) - 如果你已經有圍繞衍生資料建置的管線，請使用它。** `xcodebuild build-for-testing` 預設會在 `<derivedData>/Build/Products/` 頂端寫入 `.xctestrun`，並將其指向位於該樹狀結構其他位置的測試套件。在另一個作業中重複使用它，意味著必須保持 `Build/Products/` 中的路徑完整無缺。

如果你是從頭開始，建議使用 `-testProductsPath`。如果你要將 Tuist 整合到已經快取衍生資料的現有管線中，只要建置作業透過 `tuist test --build-only` 執行，`-xctestrun` 就能獲得相同的快速路徑.

任一輸入模式都與 `-workspace` 互斥/`-project`/`-scheme`，因此當透傳引數包含 `-xctestrun` 或 `-testProductsPath` 時，Tuist 會跳過這些旗標，並透過 `-only-testing` 轉發選取的目標.

> [警告]
> **模組與檔案層級細粒度**
>
> 由於無法偵測測試與原始碼之間的程式碼內相依性，預設選擇性測試的最大細粒度僅限於目標層級。 [覆蓋率策略](#coverage-based-test-selection) 將其縮小至單一測試。因此，我們建議保持目標小而專注，以最大化選擇性測試的效益。


## 基於覆蓋率的測試選取 {#coverage-based-test-selection}

預設情況下，選擇性測試會跳過雜湊值已通過的整個測試目標。`.coverage()` 策略更進一步：在剩餘的測試目標中，它還會跳過在先前執行中，其程式碼覆蓋率未包含你所變更任何檔案的測試。它適用於 XCTest 和 XCUITest 測試，以及 [Swift Testing](#swift-testing) 已為其設定的套件中的測試。在 `Tuist.swift` 中啟用它:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

本機的 `tuist test` 會執行範圍內的每個測試，與預設策略相同。若要在本機也進行選擇，請傳入 `local: true`:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(local: true))
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) 無論資訊清單如何設定，皆可為單次執行啟用或停用本機選擇。

該策略需要：

- **在 CI 執行時上傳覆蓋率。** Tuist 會根據每個測試執行的上傳覆蓋率來選擇測試。每次執行都會進行選擇，包括未上傳覆蓋率的執行：請參閱 [記錄每個測試的執行情況](#recording-what-each-test-executed).
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 或更新版本** [由你的測試目標所連結](#linking-testcoverageattribution)。它會記錄每個測試執行了哪些檔案，並跳過 Tuist 未選擇的測試。若目標沒有此功能，則只能整體跳過，與預設行為相同。
- **macOS 或模擬器** Tuist 會記錄各測試在 macOS 與 iOS、tvOS、watchOS 及 visionOS 模擬器上的執行情況，而非實體裝置。tvOS、watchOS 和 visionOS 模擬器需要 Tuist CLI 4.221.0-rc.4 或更新版本。
- **經常執行完整測試。** 執行所有測試會成為基準並記錄每個測試的執行情況。選擇性執行會與同一平台提交歷史中最近的執行進行比較，若無則不套用覆蓋率。使用 Tuist CLI 4.221.0-rc.1 或更新版本時，專案的 <.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link> 會決定哪些 CI 執行屬於此類：預設情況下，為預設分支上的每次執行。規則決定的完整執行也會執行雜湊值已通過的目標，如同 `--no-selective-testing` 的作用。若使用較舊版本，請自行執行，如 [記錄每個測試的執行情況](#recording-what-each-test-executed) 所述。

啟用此策略後，`tuist test` 會跳過雜湊值已通過的目標，然後詢問 Tuist 你的變更可能影響剩餘目標中的哪些測試。沒有受影響測試的目標不會被建置。新測試、上次失敗的測試、變更測試檔案中的測試，以及沒有記錄覆蓋範圍的測試則一律執行。

有時不會套用覆蓋範圍，輸出會說明原因：雜湊值未通過的目標的所有測試都會執行，與預設選擇性測試相同。這發生在同一平台上沒有最近基準的情況下、當變更涉及超過 5,000 個檔案時，或當可能影響任何測試的檔案發生變更時，例如 `Package.resolved`, `Project.swift` 或 `.xcconfig`。若要執行所有測試，請傳入 `--no-selective-testing`.

### CI 上的分支規則 {#branch-rules-on-ci}

在 CI 上，專案的 <.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link> 會決定每次執行是選擇測試還是執行所有測試，以及是否記錄每個測試的執行情況，確保相同的 `tuist test` 可在每個分支上運作。預設情況下，預設分支上的執行會執行所有測試，並在需要重新整理證據時記錄每個測試的執行情況，而其他所有分支則進行選擇。請在以下位置變更規則： **專案設定 → 測試選擇** 儀表板上的設定。<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link> 提供了直接推送至預設分支的團隊、發布分支與合併佇列的範例。

這些規則需要 Tuist CLI 4.221.0-rc.1 或更新版本。若使用較舊版本，CI 上的每次執行都會進行選擇，因此請自行執行所有測試，如 [自行執行所有測試](#recording-what-each-test-executed) 所述。

### 追蹤的檔案 {#tracked-files}

若變更的檔案未被任何測試的覆蓋範圍包含，例如 README，則不會選擇任何測試。有些檔案仍可能影響測試，但不會顯示在覆蓋範圍中：測試讀取的 fixture、執行階段載入的資源，或生成的檔案。將它們列為追蹤的檔案，即相對於 `Tuist.swift` 目錄的 glob 模式，其中任何檔案的變更都會執行雜湊值未通過之目標的所有測試：

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
    "!**/project.pbxproj",
]))
```

你的模式會加入 Tuist 的預設值：`Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved` 和 `.xcode-version`。以 `!` 開頭的模式會排除其所符合的檔案，包含 Tuist 的預設值。

> [!NOTE]
> **預設值在任何位置都相符，你的模式則在你的專案中相符**
>
> - **Tuist 的預設值** 在儲存庫的任何深度都相符，因此 `Package.resolved` 會在你的專案、其上方的任何目錄以及儲存庫中的每個其他專案中被追蹤。例外情況是 `.xcode-version`，它僅在儲存庫的根目錄被追蹤。
> - **你的模式**, 包含排除項，皆相對於 `Tuist.swift` 的目錄。若 `Tuist.swift` 位於 `ios/`, `Tests/Fixtures/**` 會追蹤 `ios/Tests/Fixtures/**`，而 `!**/project.pbxproj` 則僅停止追蹤 `ios/` 下的 `project.pbxproj` 檔案。

執行的選擇性測試分頁中的設定分頁會列出該執行使用的所有模式（包含 Tuist 的預設值），並標記變更檔案所符合的模式。

> [!NOTE]
> **測試覆蓋範圍**
>
> 讀取單一執行報告的覆蓋範圍工具（包含 Xcode 內建的）會假設整個測試套件已執行，因此選擇性執行的報告會遺漏其跳過的測試。Tuist 的<.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">程式碼覆蓋範圍</.localized_link>改為從先前的執行延續跳過之測試目標的覆蓋範圍，利用其在每次執行時記錄的<.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#target-level-coverage">目標層級覆蓋範圍</.localized_link>。

### 單體式儲存庫 {#monorepos}

預設追蹤的檔案在任何深度都相符，因此在包含其他專案的儲存庫中，變更另一個專案的 `Package.resolved` 或 `.xcconfig` 會執行你的所有測試。請使用<.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">覆蓋範圍路徑</.localized_link>指定屬於你專案的檔案:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

Tuist 會透過兩個步驟套用它們：

1. **先處理路徑。** 路徑外的變更檔案會被捨棄：它們不會選擇任何測試，也永遠不會執行所有測試。
2. **剩餘檔案的追蹤。** 追蹤檔案的模式（包含 Tuist 的預設值）會與剩餘的變更檔案進行比對。

`paths` 不會關閉任何預設值；它決定預設值能看到哪些檔案。對於位於 `ios/` 且 `paths: ["**"]` 的專案，變更 `backend/Package.resolved` 會在第一步被捨棄，而變更 `ios/Package.resolved` 仍會符合預設值並執行所有測試。若要停止追蹤你自己的檔案，請將 `!` 模式加入 [`trackedFiles`](#tracked-files).

你的專案從儲存庫內部建置的本機 Swift 套件會自動加入你的路徑中。若測試執行的程式碼位於你的路徑之外，當該程式碼變更時不會被選擇，因此請列出你的測試所執行的共用程式碼。若沒有 `paths`，則整個儲存庫都會被計算在內。

### 連結 TestCoverageAttribution {#linking-testcoverageattribution}

將套件加入 `Tuist/Package.swift`，並固定至其 minor 版本，因為 0.x 的 minor 發行版可能會變更其記錄的內容：

```swift
import PackageDescription

let package = Package(
    name: "MyApp",
    dependencies: [
        .package(
            url: "https://github.com/tuist/TestCoverageAttribution",
            .upToNextMinor(from: "0.6.0")
        ),
    ]
)
```

然後將其加入你的測試目標，切勿加入應用程式目標：

```swift
.target(
    name: "CheckoutTests",
    destinations: .iOS,
    product: .unitTests,
    bundleId: "dev.tuist.CheckoutTests",
    sources: ["CheckoutTests/**"],
    dependencies: [
        .target(name: "Checkout"),
        .external(name: "TestCoverageAttribution"),
    ]
)
```

Tuist 預設將套件連結為靜態框架。僅包含 XCTest 的目標不會參考套件中的任何內容，因此連結器會將其捨棄，連帶捨棄記錄與跳過功能。請將 `-ObjC` 加入測試目標的 `OTHER_LDFLAGS`，或在 `Tuist/Package.swift` 中動態連結套件:

```swift
#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        productTypes: ["TestCoverageAttribution": .framework]
    )
#endif
```

### Swift Testing {#swift-testing}

Swift Testing 沒有函式庫可以加入的觀察 API，因此其測試需要在套件上使用 TestCoverageAttribution 的 `.coverageAttribution` 特性。此特性會套用於巢狀於其中的套件。沒有此特性的套件中的測試不會記錄每個測試的覆蓋範圍，因此只要其目標執行，它們就會執行。

```swift
import TestCoverageAttribution
import Testing

@Suite(.coverageAttribution)
struct DiscountTests {
    @Test func appliesDiscount() { … }
}
```

- **測試不得重疊。** Swift Testing 預設會平行執行處理程序中的測試，而覆蓋率計數器無法區分同時執行的測試，因此這些測試不會記錄自身的覆蓋率，且總是會執行。`.serialized` 僅會排序套件自身的測試，因此只有在目標僅包含單一套件時才足夠。XCTest 不需要任何額外設定：平行測試會在各自的處理程序中執行每個測試複製。
- **針對每個測試目標關閉平行化。** Xcode 會將此設定套用至每個測試目標，因此你可以僅針對需要選擇性測試的目標將其關閉，而配置中的其他目標會繼續平行執行。不需要獨立的配置。在可測試目標上設定它：`.testableTarget(target: "CheckoutTests", parallelization: .disabled)`，這也會在沒有複製的情況下執行該目標的 XCTest 測試。Tuist 生成的配置會從專案的 `testingOptions` 取得此設定，除非包含 `.parallelizable` 或 `.swiftTestingOnlyParallelizable`，否則預設為關閉。將 `-parallel-testing-enabled YES` 或 `NO` 傳遞給 `tuist test` 會覆寫該次執行中每個目標的設定。
- **跳過功能需要 Swift 6.3 (Xcode 26.4) 或更新版本。** 此特性會取消 Tuist 未選取的測試，並將它們回報為已跳過。在較早的版本中，測試仍會記錄覆蓋率，但 Tuist 未選取的測試無論如何都會執行。

### 一律執行的測試 {#tests-that-always-run}

覆蓋率僅能看到測試所執行的程式碼。如果測試的實際輸入是固定資料、資源、網路或環境，即使沒有任何被覆蓋的程式碼發生變更，它也可能失敗。將其標記為不可跳過，這樣即使 Tuist 未選取它，它也會執行：

```swift
// Swift Testing: on a test or a suite.
// `.skippable` opts a nested test or suite back in.
@Suite(.coverageAttribution, .unskippable)
struct FixtureTests {
    @Test func parsesTheFixtures() { … }
}

// XCTest: list the class's tests, or set `isUnskippable` for all of them.
final class NetworkTests: XCTestCase {
    @objc static let unskippableTests = ["testParsesTheFixtures"]
}
```

它僅適用於會執行的測試目標。如果目標的雜湊值已通過，或者 Tuist 未選取其任何測試，則該目標會整體被跳過且永遠不會啟動，因此其不可跳過的測試也不會執行。

請參閱 [TestCoverageAttribution README](https://github.com/tuist/TestCoverageAttribution#unskippable-tests) 以了解所有選項。

### 檢查選取項目 {#inspecting-a-selection}

測試執行的「選擇性測試」分頁會顯示覆蓋率選取了什麼以及原因。相同的資料可從 CLI 取得，使用 `--json` 進行腳本編寫，並透過<.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 伺服器</.localized_link>提供給代理程式。:

```sh
tuist test list --selective-testing coverage           # the runs coverage-based selection decided
tuist test show <test-run-id>                          # a run's strategy, baseline and test counts
tuist test selective-testing list <test-run-id>        # each test selected or skipped, with its reason and the file that matched
tuist test selective-testing changed-files <test-run-id>  # the files that changed since the baseline
tuist test case run show <test-case-run-id>            # why a test ran
```

當未套用覆蓋率時，測試仍會被視為基於覆蓋率的選取：其理由會說明覆蓋率無法決定的原因，例如 `tracked_file_changed`.

### 記錄每個測試的執行情況 {#recording-what-each-test-executed}

> [警告]
> **這些設定會覆寫分支規則**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` 和 `Tuist.swift` 中的 `scope` 會優先於專案分支規則的決定。若使用忽略這些規則的 4.221.0-rc.1 之前版本的 Tuist CLI，或刻意讓某個作業表現不同時，請使用它們。

Tuist 會根據每個測試執行了哪些檔案來進行選擇，這僅會執行那些上傳範圍限定為測試的覆蓋率記錄。若無自訂範圍，分支規則會進行選擇。若使用較舊的 CLI，設定覆蓋率策略時，覆蓋率預設會限定在測試範圍內，即使在關閉選擇的執行中也是如此。將其範圍限定為執行，以僅上傳該執行的覆蓋率：

```swift
coverage: .coverage(upload: true, scope: .run)
```

記錄需要在測試程序中啟用 TestCoverageAttribution，且對於 Swift Testing，測試必須 [不重疊](#swift-testing)。範圍限定為執行的執行兩者皆不需要，因此你可以保留 Swift Testing 的並行處理。`TUIST_TEST_COVERAGE` (`1`/`0`) 用來切換覆蓋率上傳的開關，而 `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) 設定單次執行的範圍，無論 `Tuist.swift` 的設定為何，讓你的 CI 僅在預設分支上記錄：

| 執行動作 | 指令 |
| --- | --- |
| 執行每個測試並記錄其執行情況（預設分支） | `TUIST_TEST_COVERAGE_SCOPE=test tuist test --no-selective-testing` |
| 執行每個測試並上傳覆蓋率 | `TUIST_TEST_COVERAGE_SCOPE=run tuist test --no-selective-testing` |
| 選擇、上傳覆蓋率並記錄每個測試的執行情況 | `TUIST_TEST_COVERAGE_SCOPE=test tuist test` |
| 選擇並上傳覆蓋率 | `TUIST_TEST_COVERAGE_SCOPE=run tuist test` |
| 選擇，不附帶覆蓋率 | `TUIST_TEST_COVERAGE=0 tuist test` |

這些指令假設 `Tuist.swift` 中設定了 `upload: true`. `TUIST_COVERAGE_UPLOAD` 仍然有效且優先於 `TUIST_TEST_COVERAGE`，而 `TUIST_TEST_SELECTIVE_TESTING=0` 會像 `--no-selective-testing` 一樣關閉選擇.

選擇但不記錄的執行會在其輸出中說明這一點。它不會更新 Tuist 的選擇依據：其通過的測試在下次會根據相同的記錄再次決定，而自上次記錄執行以來新增的測試則一律會執行。沒有覆蓋率的執行在測試失敗時也不會為後續選擇留下任何痕跡。請在預設分支上保留記錄執行：它們會更新記錄並捕捉選擇所遺漏的內容。

## Pull/Merge Request 留言 {#pullmerge-request-comments}

> [警告]
> **需要 Git 代管平台整合**
>
> 若要取得自動的 Pull/Merge Request 留言，請將你的<.localized_link href="/guides/server/accounts-and-projects">Tuist 專案</.localized_link>與 Git 代管平台整合：<.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>或<.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.


一旦你的 Tuist 專案連線至你的 Git 平台，例如 [GitHub](https://github.com)，且你開始將 `tuist test` 作為 CI 工作流程的一部分使用時，Tuist 會直接在你的 Pull/Merge Request 中發佈留言，包含哪些測試已執行以及哪些已跳過：
![包含 Tuist Preview 連結的 GitHub App 留言](/images/guides/features/selective-testing/github-app-comment.png)


## 在儀表板上調查未命中項目 {#investigating-misses-on-the-dashboard}

當先前已快取的測試目標顯示為未命中時， **選擇性測試** 測試執行頁面上的分頁可讓你深入查看產生該雜湊值的輸入。展開資料列會顯示每個元件的子雜湊值 - 來源、相依性、環境變數、專案與目標設定、Info.plist、權限、標頭檔等 - 讓你能夠準確找出兩次執行之間發生漂移的輸入。

使用 **複製為 JSON** 「選擇性測試」卡片頂端的按鈕，以匯出每個選擇性測試目標及其雜湊值與子雜湊值。比較兩次執行之間的 JSON 是確認測試目標雜湊值漂移時哪個輸入發生變更的最快方法。
