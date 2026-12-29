---
{
  "title": "生成的 Xcode 專案",
  "titleTemplate": ":title · 選擇性測試 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 選擇性測試，只執行受你最新變更影響的 Xcode 及生成專案測試，讓持續整合能在數秒內提供回饋。"
}
---
# 生成的 Xcode 專案 {#generated-xcode-project}

隨着專案規模擴大，每次推送都執行所有測試會變得難以擴展。Tuist 的選擇性測試只會執行自上次成功測試執行以來目標有變更的測試，這建基於 Tuist 的 <.localized_link href="/guides/features/projects/hashing">雜湊演算法</.localized_link>.

要使用你<.localized_link href="/guides/features/projects">生成嘅項目</.localized_link>進行選擇性測試，請使用 `tuist test` 指令。呢個指令會以<.localized_link href="/guides/features/projects/hashing">計算雜湊值</.localized_link>嘅方式處理你嘅項目，同<.localized_link href="/guides/features/cache/module-cache">模組快取</.localized_link>嘅做法一樣，成功後會儲存呢啲雜湊值，以便喺日後嘅執行中判斷有咩變更。喺日後嘅執行中，`tuist test` 會透明地運用呢啲雜湊值嚟篩選測試，並只執行自上次成功測試執行以嚟有變更嘅部分。

`tuist test` 直接與<.localized_link href="/guides/features/cache/module-cache">模組快取</.localized_link>整合，盡量使用本地或遠端儲存中的二進制檔案，以改善執行測試套件時的建置時間。選擇性測試與模組快取的結合，能大幅縮短在 CI 上執行測試所需的時間。

如果你的測試執行只針對模擬器，請傳入 `--destination simulator`，讓 `tuist test` 僅使用及下載快取二進制檔案的模擬器切片。請參閱<.localized_link href="/guides/features/cache/module-cache#destination-selection">目的地選擇</.localized_link>。選擇性測試的雜湊值對於每個 `--destination` 值都是相同的。

## 分離建置與測試作業 {#separate-build-and-test-jobs}

選擇性測試支援分離的建置與測試作業。在建置作業中執行 `tuist test --build-only`，讓 Tuist 在建置輸出的產品旁儲存 `selective-testing-graph.json` 檔案。該圖表攜帶了選擇性測試所需的雜湊值，因此測試作業無需重新生成專案或解析 Swift Package 依賴關係，即可找出需要執行的目標。

Tuist 在 `--build-only` 期間會將圖表寫入兩個位置:

- 當你傳入 `-testProductsPath` 時，在 `.xctestproducts` 套件內部.
- 在衍生資料的 `Build/Products/` 目錄下，每個 `.xctestrun` 檔案旁邊。

將任一輸出與建置產品一起快取，並在測試作業中將相同路徑傳給 `--without-building`。兩種形式皆可運作：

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

當 Tuist 在輸入旁找不到該圖表時（例如，建置作業使用了單純的 `xcodebuild build-for-testing` 而非 `tuist test --build-only`），它會退回到重新生成專案，以便仍能計算受影響的目標。該退回機制需要在測試作業中解析 Swift Package 依賴關係，因此請先執行 `tuist install`，或在作業之間快取 `Tuist/.build`。

圖表反映的是建置時的原始碼樹狀結構。請針對與建置作業相同的 commit 執行測試作業 — 如果兩者之間的原始碼有變動，雜湊值將不再與原始碼相符，選擇性測試可能會跳過實際上會在較新原始碼中失敗的測試。

### 我應該使用哪個旗標？ {#which-flag-should-i-use}

`.xctestrun` 和 `.xctestproducts` 是兩種不同的 Xcode 輸出格式，它們在可移植性與流程便利性之間取得平衡：

- **`-testProductsPath` (`.xctestproducts`）— 建議用於新流程。** 它是一個自包含的目錄：建置的 `.xctest` 二進制檔案及其 `.xctestrun` 檔案都位於其中，路徑相對於套件根目錄，因此無論最終放在哪裡都能保持有效。
- **`-xctestrun`（原始 `.xctestrun`）— 如果你已有圍繞衍生資料建置的流程，請使用此選項。** `xcodebuild build-for-testing` 預設會在 `<derivedData>/Build/Products/` 頂端寫入一個 `.xctestrun`，並將其指向存在於該樹狀結構其他位置的測試套件。在另一個作業中重複使用它，意味著必須保持 `Build/Products/` 中的路徑完整無損。

如果你是從零開始，建議使用 `-testProductsPath`。如果你要將 Tuist 整合到已快取衍生資料的現有流程中，只要建置作業透過 `tuist test --build-only` 執行，`-xctestrun` 就能獲得相同的快速路徑。.

任一輸入模式都與 `-workspace` 互斥/`-project`/`-scheme`，因此當透傳引數包含 `-xctestrun` 或 `-testProductsPath` 時，Tuist 會跳過這些旗標，並透過 `-only-testing` 轉發選取的目標。.

> [!WARNING]
> **模組與檔案層級的細粒度**
>
> 由於無法偵測測試與原始碼之間的程式碼內依賴關係，預設選擇性測試的最大細粒度為目標層級。 [覆蓋率策略](#coverage-based-test-selection) 將其縮小至單一測試。因此，我們建議保持目標小而專注，以最大化選擇性測試的效益。


## 基於覆蓋率的測試選取 {#coverage-based-test-selection}

預設情況下，選擇性測試會跳過雜湊值已通過的整個測試目標。`.coverage()` 策略更進一步：在剩餘的測試目標中，它還會跳過那些在先前執行中程式碼覆蓋率未包含你所變更任何檔案的測試。它適用於 XCTest 和 XCUITest 測試，以及 [Swift Testing](#swift-testing) 中已為其設定的套件測試。在 `Tuist.swift` 中啟用它。:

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

本機執行 `tuist test` 會執行範圍內嘅所有測試，同預設策略一樣。若果想喺本機都進行選擇性測試，請傳入 `local: true`:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(local: true))
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) 會為單次執行開啟或關閉本機選擇功能，無論 manifest 點設定。

此策略需要：

- **覆蓋率會喺你嘅 CI 執行期間上傳。** Tuist 會根據每次測試執行所上傳嘅個別測試覆蓋率嚟選擇測試。每次執行都會進行選擇，包括冇上傳覆蓋率嘅執行：請參閱 [記錄每個測試嘅執行內容](#recording-what-each-test-executed).
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 或之後版本** [由你嘅測試目標連結](#linking-testcoverageattribution)。佢會記錄每個測試執行咗邊啲檔案，並跳過 Tuist 冇揀選嘅測試。如果目標冇呢個功能，就只會成個目標被跳過，同預設行為一樣。
- **macOS 或模擬器** Tuist 會記錄每個測試喺 macOS 以及 iOS、tvOS、watchOS 同 visionOS 模擬器上嘅執行情況，實體裝置除外。使用 tvOS、watchOS 同 visionOS 模擬器需要 Tuist CLI 4.221.0-rc.4 或以上版本。
- **定期進行完整測試執行** 每次執行所有測試都會成為基準，並記錄每個測試嘅執行情況。選擇性執行會比較同一平台上該 commit 歷史中最近嘅一次執行，如果冇基準就唔會套用覆蓋率。使用 Tuist CLI 4.221.0-rc.1 或之後版本，你專案嘅 <.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link> 會決定邊啲 CI 執行屬於此類：預設情況下，係你預設分支上嘅每次執行。規則決定嘅完整執行亦會執行 hash 已經通過嘅 target，同 `--no-selective-testing` 嘅行為一樣。使用較早版本嘅話，請自行執行，如 [記錄每個測試嘅執行內容](#recording-what-each-test-executed) 所描述。

啟用呢個策略後，`tuist test` 會跳過 hash 已經通過嘅目標，然後問 Tuist 你嘅變更會影響剩餘目標嘅邊啲測試。冇受影響測試嘅目標唔會被編譯。新測試、上次失敗嘅測試、變更咗嘅測試檔案中嘅測試，以及冇記錄覆蓋率嘅測試都會永遠執行。

有時覆蓋率唔會被套用，輸出會說明原因：hash 未通過嘅目標嘅每個測試都會執行，同預設選擇性測試一樣。呢種情況發生喺同一平台冇最近基準、變更涉及超過 5,000 個檔案，或者影響任何測試嘅檔案（例如 `Package.resolved`）發生變更時。, 、`Project.swift` 或 `.xcconfig`。要執行每個測試，請傳入 `--no-selective-testing`.

### CI 上嘅分支規則 {#branch-rules-on-ci}

喺 CI 上，你專案嘅 <.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link> 會決定每次執行係選擇測試定係執行所有測試，以及會唔會記錄每個測試嘅執行情況，令同一個 `tuist test` 可以喺每個分支運作。預設情況下，預設分支上嘅執行會執行所有測試，並在需要更新證據時記錄每個測試嘅執行情況，而其他所有分支都會進行選擇。請喺以下位置更改規則： **專案設定 → 測試選擇** 儀表板入面。<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link> 提供咗直接 push 到預設分支嘅團隊、發佈分支同合併佇列嘅範例。

呢啲規則需要 Tuist CLI 4.221.0-rc.1 或之後版本。使用較早版本嘅話，CI 上嘅每次執行都會進行選擇，因此請自行執行所有測試，如 [自行執行所有測試](#recording-what-each-test-executed) 所描述。

### 追蹤檔案 {#tracked-files}

如果變更嘅檔案冇被任何測試嘅覆蓋率包含（例如 README），就唔會揀選任何測試。有啲檔案即使冇出現喺覆蓋率中，仍然會影響測試：例如測試讀取嘅 fixture、執行時載入嘅資源或生成嘅檔案。將佢哋列為追蹤檔案，即相對於 `Tuist.swift` 目錄嘅 glob 模式，任何呢啲檔案嘅變更都會執行 hash 未通過嘅目標嘅每個測試：

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
    "!**/project.pbxproj",
]))
```

你嘅模式會加入 Tuist 嘅預設值：`Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, 、`Cartfile.resolved` 同 `.xcode-version`。以 `!` 開頭嘅模式會排除佢匹配嘅檔案，包括 Tuist 嘅預設值。

> [!NOTE]
> **預設值喺任何地方匹配，你嘅模式喺你嘅專案中匹配**
>
> - **Tuist 嘅預設值** 會喺儲存庫嘅任何深度匹配，所以 `Package.resolved` 會喺你嘅專案、佢上面嘅任何目錄以及儲存庫中嘅每個其他專案被追蹤。例外係 `.xcode-version`，佢只喺儲存庫嘅根目錄被追蹤。
> - **你嘅模式**, （包括排除項）相對於 `Tuist.swift` 嘅目錄。如果 `Tuist.swift` 喺 `ios/` 中, ，`Tests/Fixtures/**` 會追蹤 `ios/Tests/Fixtures/**`，而 `!**/project.pbxproj` 只會停止追蹤 `ios/` 下嘅 `project.pbxproj` 檔案。

執行嘅 Selective Testing 分頁中嘅 Config 分頁會列出執行使用嘅每個模式（包括 Tuist 嘅預設值），並標記變更檔案匹配嘅模式。

> [!NOTE]
> **測試覆蓋率**
>
> 讀取單次執行報告嘅覆蓋率工具（包括 Xcode 嘅工具）會假設成個測試套件都已執行，所以選擇性執行嘅報告會略過佢跳過嘅測試。Tuist 嘅 <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">程式碼覆蓋率</.localized_link> 改為從較早嘅執行延續被跳過測試目標嘅覆蓋率，使用佢每次執行記錄嘅 <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#target-level-coverage">目標層級覆蓋率</.localized_link>。

### Monorepos {#monorepos}

預設追蹤檔案會喺任何深度匹配，所以喺包含其他專案嘅儲存庫中，另一個專案嘅 `Package.resolved` 或 `.xcconfig` 變更會執行你嘅每個測試。使用 <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">覆蓋率路徑</.localized_link> 命名屬於你專案嘅檔案:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

Tuist 會分兩步套用佢哋：

1. **首先處理路徑。** 你嘅路徑之外嘅變更檔案會被丟棄：佢哋唔會揀選任何測試，亦都唔會執行所有測試。
2. **對剩餘內容套用追蹤檔案。** 追蹤檔案模式（包括 Tuist 嘅預設值）會同剩餘嘅變更檔案進行匹配。

`paths` 唔會關閉任何預設值；佢決定預設值睇到邊啲檔案。對於 `ios/` 中 `paths: ["**"]` 嘅專案，`backend/Package.resolved` 嘅變更會喺第一步被丟棄，而 `ios/Package.resolved` 嘅變更仍然會匹配預設值並執行每個測試。要停止追蹤你自己嘅檔案，請將 `!` 模式加入 [`trackedFiles`](#tracked-files).

你專案從儲存庫內部編譯嘅本地 Swift 套件會自動加入你嘅路徑。如果測試執行咗你路徑之外嘅程式碼，當該程式碼變更時就唔會被揀選，所以請列出你測試執行嘅共用程式碼。如果冇 `paths`，成個儲存庫都會被計算在內。

### 連結 TestCoverageAttribution {#linking-testcoverageattribution}

將套件加入 `Tuist/Package.swift`，並固定到其次要版本，因為 0.x 次要版本發布可能會改變佢記錄嘅內容：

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

然後將佢加入你嘅測試目標，永遠唔好加入應用程式目標：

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

Tuist 預設將套件連結為靜態框架。純 XCTest 目標唔會引用套件中嘅任何內容，所以連結器會丟棄佢，連帶丟棄記錄同跳過功能。你可以將 `-ObjC` 加入測試目標嘅 `OTHER_LDFLAGS`，或者喺 `Tuist/Package.swift` 中動態連結套件:

```swift
#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        productTypes: ["TestCoverageAttribution": .framework]
    )
#endif
```

### Swift Testing {#swift-testing}

Swift Testing 冇庫可以加入嘅觀察 API，所以佢嘅測試需要喺測試套件上使用 TestCoverageAttribution 嘅 `.coverageAttribution` 特徵。呢個特徵會套用至嵌套喺具有該特徵嘅套件中嘅套件。冇該特徵嘅套件中嘅測試唔會記錄每個測試嘅覆蓋率，所以佢哋會喺目標執行時永遠執行。

```swift
import TestCoverageAttribution
import Testing

@Suite(.coverageAttribution)
struct DiscountTests {
    @Test func appliesDiscount() { … }
}
```

- **測試唔可以重疊。** Swift Testing 預設平行執行處理程序中嘅測試，而覆蓋率計數器無法區分同時執行嘅測試，所以呢啲測試唔會記錄自己嘅覆蓋率並永遠執行。`.serialized` 只會排序套件自身嘅測試，所以只有喺目標只有一個套件時先至足夠。XCTest 唔需要任何設定：平行測試會喺各自嘅處理程序中執行每個測試複製品。
- **針對每個測試目標關閉平行執行。** Xcode 會將設定套用到每個測試 target，所以你可以逐個關閉唔需要嘅 target，而 scheme 入面其他 target 就會繼續平行執行。唔需要另外設定 scheme。喺 testable target 上設定，即係 `.testableTarget(target: "CheckoutTests", parallelization: .disabled)`，咁樣亦會喺冇 clone 嘅情況下執行該 target 嘅 XCTest 測試。Tuist 產生嘅 scheme 會從 project 嘅 `testingOptions` 讀取設定，除非包含 `.parallelizable` 或 `.swiftTestingOnlyParallelizable`，否則預設關閉。向 `tuist test` 傳遞 `-parallel-testing-enabled YES` 或 `NO` 會覆蓋該次執行中所有 target 嘅設定。
- **跳過功能需要 Swift 6.3 (Xcode 26.4) 或更新版本。** 呢個 trait 會取消 Tuist 冇揀選嘅測試，並將佢哋標記為已跳過。喺較舊版本中，測試仍然會記錄覆蓋率，但 Tuist 冇揀選嘅測試依然會照樣執行。

### 永遠執行嘅測試 {#tests-that-always-run}

覆蓋率只會睇到測試執行嘅程式碼。如果測試嘅實際輸入係 fixtures、resources、網絡或環境，即使冇任何被覆蓋嘅程式碼改變，測試都可能會失敗。將佢標記為不可跳過，咁樣即使 Tuist 冇揀選佢，佢都會執行：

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

呢個設定只適用於會執行嘅測試 target。如果 target 嘅 hash 已經通過，或者 Tuist 完全冇揀選佢入面嘅測試，成個 target 都會被跳過而唔會啟動，所以入面不可跳過嘅測試都唔會執行。

請參閱 [TestCoverageAttribution README](https://github.com/tuist/TestCoverageAttribution#unskippable-tests) 了解所有選項。

### 檢查揀選結果 {#inspecting-a-selection}

測試執行嘅 Selective Testing 分頁會顯示覆蓋率揀選咗咩以及原因。同樣嘅資料可以透過 CLI 取得，使用 `--json` 可以方便腳本處理，並透過 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol server</.localized_link> 提供畀 agents:

```sh
tuist test list --selective-testing coverage           # the runs coverage-based selection decided
tuist test show <test-run-id>                          # a run's strategy, baseline and test counts
tuist test selective-testing list <test-run-id>        # each test selected or skipped, with its reason and the file that matched
tuist test selective-testing changed-files <test-run-id>  # the files that changed since the baseline
tuist test case run show <test-case-run-id>            # why a test ran
```

當冇套用覆蓋率時，測試仍然會被視為基於覆蓋率嘅揀選：佢哋嘅原因會說明覆蓋率無法決定嘅原因，例如 `tracked_file_changed`.

### 記錄每個測試嘅執行內容 {#recording-what-each-test-executed}

> [!WARNING]
> **呢啲設定會覆蓋分支規則**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` 同 `Tuist.swift` 中嘅 `scope` 會優先於你專案分支規則嘅決定。可以喺使用早於 4.221.0-rc.1 嘅 Tuist CLI（佢會忽略規則）時使用，或者刻意令某個 job 有唔同嘅行為。

Tuist 會根據每個測試執行咗邊啲檔案嚟進行選擇，只會執行嗰啲上傳咗限於測試範圍覆蓋率嘅記錄。如果你冇自己設定範圍，分支規則會幫你選擇。使用較早嘅 CLI 時，當設定咗覆蓋率策略，覆蓋率預設會限於測試範圍，即使係關閉選擇嘅執行都係咁。將範圍設為執行，就可以只上傳該次執行嘅覆蓋率：

```swift
coverage: .coverage(upload: true, scope: .run)
```

記錄需要 test processes 包含 TestCoverageAttribution，而對於 Swift Testing，測試需要 [唔重疊](#swift-testing)。scope 為 run 嘅執行兩者都唔需要，所以你可以喺上面保持 Swift Testing 嘅並行處理。`TUIST_TEST_COVERAGE` (`1`/`0`）會開啟或關閉 coverage 上傳，而 `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`）會為單次執行設定 scope，無論 `Tuist.swift` 點設定，你嘅 CI 都可以只喺 default branch 進行記錄：

| 執行動作 | 指令 |
| --- | --- |
| 執行所有測試並記錄每個測試嘅執行內容（default branch） | `TUIST_TEST_COVERAGE_SCOPE=test tuist test --no-selective-testing` |
| 執行所有測試並上傳 coverage | `TUIST_TEST_COVERAGE_SCOPE=run tuist test --no-selective-testing` |
| 揀選、上傳 coverage 並記錄每個測試嘅執行內容 | `TUIST_TEST_COVERAGE_SCOPE=test tuist test` |
| 揀選並上傳 coverage | `TUIST_TEST_COVERAGE_SCOPE=run tuist test` |
| 揀選，不帶 coverage | `TUIST_TEST_COVERAGE=0 tuist test` |

呢啲指令假設 `Tuist.swift` 入面設定咗 `upload: true`. `TUIST_COVERAGE_UPLOAD` 仍然有效並且優先於 `TUIST_TEST_COVERAGE`，而 `TUIST_TEST_SELECTIVE_TESTING=0` 會好似 `--no-selective-testing` 咁關閉揀選.

進行揀選但冇記錄嘅執行會喺輸出中標示。佢唔會更新 Tuist 揀選嘅依據：佢通過嘅測試下次會根據同樣嘅記錄再作決定，而自上次記錄執行以嚟新增嘅測試則必定會執行。冇 coverage 嘅執行喺測試失敗時，亦唔會為之後嘅揀選留低任何痕跡。請保持喺 default branch 進行記錄執行：佢哋可以更新記錄，並搵出揀選時遺漏嘅問題。

## Pull/merge request 留言 {#pullmerge-request-comments}

> [!WARNING]
> **需要整合 Git forge**
>
> 要取得自動 pull/merge request 留言，請將你嘅 <.localized_link href="/guides/server/accounts-and-projects">Tuist project</.localized_link> 同 Git forge 整合：<.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>，或 <.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.


當你嘅 Tuist project 連接咗你嘅 Git 平台，例如 [GitHub](https://github.com)，並開始喺 CI 工作流中使用 `tuist test`，Tuist 就會直接喺你嘅 pull/merge request 入面發佈留言，包括執行咗邊啲測試同跳過咗邊啲測試：
![帶有 Tuist Preview 連結嘅 GitHub app 留言](/images/guides/features/selective-testing/github-app-comment.png)


## 喺 dashboard 調查快取未命中 {#investigating-misses-on-the-dashboard}

當之前已快取嘅測試 target 顯示為快取未命中時， **Selective Testing** 分頁可以讓你深入檢查產生 hash 嘅輸入。展開列會顯示每個元件嘅 subhash，包括 sources、dependencies、環境變數、project 同 target 設定、Info.plist、entitlements、headers 等等，等你可以準確找出兩次執行之間發生變化嘅輸入。

使用 **Copy as JSON** 按鈕喺 Selective Testing 卡片頂部，可以匯出所有選擇性測試 target 及其 hash 同 subhashes。比較兩次執行嘅 JSON 係確認測試 target 嘅 hash 發生變化時邊個輸入改變咗嘅最快方法。
