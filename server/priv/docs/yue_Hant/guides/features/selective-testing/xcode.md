---
{
  "title": "Xcode",
  "titleTemplate": ":title · 選擇性測試 · 功能 · 指南 · Tuist",
  "description": "略過 Tuist 冇生成嘅 Xcode 專案中，變更無法影響嘅測試，並利用 tuist xcodebuild test 記錄每個測試嘅覆蓋率。"
}
---
# Xcode 的選擇性測試 {#selective-testing-for-xcode}

在 Tuist 未有生成的 Xcode 專案中，`tuist xcodebuild test` 會記錄每個測試在先前執行時所執行的檔案，並在後續執行時，跳過你的改動未有觸及程式碼的測試。它支援 XCTest 和 XCUITest 測試。

> [!TIP]
> 如果你使用 Tuist 生成專案，請改為參閱<.localized_link href="/guides/features/selective-testing/generated-xcode-project">生成專案指南</.localized_link>：它亦會在構建任何內容之前，跳過整個雜湊值已通過的測試目標。

## 要求 {#requirements}

- <.localized_link href="/guides/features/test-code-coverage/xcode">程式碼覆蓋率</.localized_link> 會喺你嘅 CI 執行中上傳。執行所有測試嘅執行會記錄每個測試執行咗邊啲檔案。
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 或之後版本** 由你的測試目標連結。在 Xcode 中，新增套件並將 `TestCoverageAttribution` 新增至每個測試目標的 *Link Binary With Libraries* 階段。切勿將其連結至應用程式目標。沒有它的目標永遠會執行。
- **macOS 或模擬器** Tuist 會記錄每個測試喺 macOS 以及 iOS、tvOS、watchOS 同 visionOS 模擬器上嘅執行情況，而唔係喺實體裝置上。tvOS、watchOS 同 visionOS 模擬器需要 Tuist CLI 4.221.0-rc.4 或更新版本。
- **足夠頻密的完整測試執行。** 執行所有測試會成為基準，而選擇性執行會比較同一 scheme 同 platform 下，該 commit 歷史中最近嘅一次執行。使用 Tuist CLI 4.221.0-rc.1 或之後版本，你專案嘅 <.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link> 會決定邊啲 CI 執行係基準：預設情況下，係你預設分支上嘅每次執行。如果使用較舊版本，請自行使用 `--no-selective-testing` 執行，如下所示。

## 設定 {#setup}

在 `Tuist.swift` 中設定覆蓋率策略，位於覆蓋率上傳旁邊：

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

然後透過 `tuist xcodebuild` 配合 scheme 執行你嘅測試，每個分支都使用相同嘅指令：

```sh
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

本機執行會執行所有測試，除非你傳入 `.coverage(local: true)` 或者設定 `TUIST_TEST_SELECTIVE_TESTING_LOCAL=1`.

Tuist 會在 scheme 測試計劃（`-testPlan`，否則為預設計劃）的測試目標中進行選擇，或在沒有測試計劃時在其測試動作中進行選擇，並由你的 `-only-testing` 和 `-skip-testing` 縮小範圍。沒有選中測試的測試目標會使用 `-skip-testing` 跳過，因此 xcodebuild 仍會構建它們；單一測試會在測試程序中由 TestCoverageAttribution 跳過。輸出會說明選中了多少個測試，或為何執行所有測試。當所有測試都被跳過時，xcodebuild 不會執行，而 Tuist 會報告一個空的、已通過的執行。

### CI 上嘅分支規則 {#branch-rules-on-ci}

喺 CI 上，你專案嘅 <.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link> 會決定每次執行係選擇性執行定係執行所有測試，以及會唔會記錄每個測試執行咗啲咩，因此同一個 `tuist xcodebuild test` 指令可以喺每個分支運作。預設情況下，預設分支上嘅執行會執行所有測試，並喺需要更新證據時記錄每個測試嘅執行情況，而其他所有分支則進行選擇性執行。你可以喺以下位置更改規則： **專案設定 → 測試選擇** 嘅儀表板。<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link> 提供咗直接推送到預設分支嘅團隊、發布分支同合併佇列嘅範例。

呢啲規則需要 Tuist CLI 4.221.0-rc.1 或之後版本。如果使用較舊版本，CI 上嘅每次執行都會進行選擇，因此請自行執行所有測試，如 [自行執行所有測試](#running-every-test-yourself) 所描述。

### 追蹤檔案 {#tracked-files}

如果更改咗嘅檔案唔包含喺任何測試嘅覆蓋率中（例如 README），就唔會選擇任何測試。有啲檔案即使唔會出現喺覆蓋率中，仍然會影響測試：例如測試讀取嘅 fixture、執行時載入嘅資源，或者生成嘅檔案。請將佢哋列為追蹤檔案，使用相對於 `Tuist.swift` 目錄嘅 glob 模式，任何更改都會觸發執行所有測試：

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
]))
```

你嘅模式會加到 Tuist 嘅預設值：`Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved` 同 `.xcode-version`。以 `!` 開頭嘅模式會排除佢匹配嘅檔案，包括 Tuist 嘅預設值。

> [!NOTE]
> **`project.pbxproj` 是追蹤的檔案**
>
> 對它的改動會執行所有測試，因為構建設定存在其中。在具有檔案參考的專案中，每當新增、移除或重新命名檔案時，它都會變更。具有同步資料夾的專案（Xcode 16 及更高版本建立的版面配置）較少變更它。

> [!NOTE]
> **預設值喺任何地方匹配，你嘅模式喺你嘅專案中匹配**
>
> - **Tuist 嘅預設值** 會喺儲存庫嘅任何深度匹配，因此 `Package.resolved` 會喺你嘅專案、上面嘅任何目錄以及儲存庫中嘅其他所有專案中被追蹤。例外情況係 `.xcode-version`，佢只會喺儲存庫嘅根目錄被追蹤。
> - **你嘅模式**, （包括排除項）相對於 `Tuist.swift` 嘅目錄。如果 `Tuist.swift` 喺 `ios/` 中，, `Tests/Fixtures/**` 會追蹤 `ios/Tests/Fixtures/**`，而 `!**/project.pbxproj` 只會停止追蹤 `ios/` 下嘅 `project.pbxproj` 檔案。

執行嘅「選擇性測試」分頁中嘅「設定」分頁會列出該執行使用嘅所有模式（包括 Tuist 嘅預設值），並標記更改咗嘅檔案所匹配嘅模式。

### Monorepos {#monorepos}

預設追蹤檔案會喺任何深度匹配，因此喺包含其他專案嘅儲存庫中，更改另一個專案嘅 `Package.resolved` 或 `.xcconfig` 會執行你嘅所有測試。請使用 <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">覆蓋率路徑</.localized_link> 指定屬於你專案嘅檔案:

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

Tuist 會分兩步套用佢哋：

1. **首先套用路徑。** 路徑外嘅更改檔案會被丟棄：佢哋唔會選擇任何測試，亦都唔會執行所有測試。
2. **然後對剩餘嘅檔案套用追蹤檔案。** 追蹤檔案模式（包括 Tuist 嘅預設值）會同剩餘嘅更改檔案進行匹配。

`paths` 唔會關閉任何預設值；佢決定預設值會睇到邊啲檔案。對於 `ios/` 中 `paths: ["**"]` 嘅專案，更改 `backend/Package.resolved` 會喺第一步被丟棄，而更改 `ios/Package.resolved` 仍然會匹配預設值並執行所有測試。要停止追蹤你自己嘅檔案，請將 `!` 模式加到 [`trackedFiles`](#tracked-files).

你專案喺儲存庫內部參考嘅本機 Swift 套件會自動加入到你嘅路徑中。如果測試執行咗路徑外嘅程式碼，當該程式碼更改時就唔會被選擇，因此請列出你測試執行嘅共用程式碼。如果冇 `paths`，整個儲存庫都會被計算在內。

### 自行執行所有測試 {#running-every-test-yourself}

如果使用早於 4.221.0-rc.1 嘅 Tuist CLI，CI 上嘅每次執行都會進行選擇，因此請喺應該產生基準嘅地方（例如你嘅預設分支）自行執行所有測試：

```sh
# Default branch: runs every test and records what each executed
tuist xcodebuild test --no-selective-testing -scheme MyScheme -enableCodeCoverage YES

# Pull requests: runs only the tests the change can affect
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

> [!WARNING]
> **呢啲設定會覆蓋分支規則**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` 同 `Tuist.swift` 中嘅 `scope` 會覆蓋你專案分支規則嘅決定。請喺使用早於 4.221.0-rc.1 嘅 Tuist CLI（佢會忽略規則）時使用佢哋，或者用嚟刻意令某個 job 表現唔同。

`TUIST_TEST_COVERAGE` 同 `TUIST_TEST_COVERAGE_SCOPE` 嘅運作方式同 <.localized_link href="/guides/features/selective-testing/generated-xcode-project#recording-what-each-test-executed">生成專案指南</.localized_link> 中一樣.

## 分開構建和測試作業 {#separate-build-and-test-jobs}

`tuist xcodebuild build-for-testing` 會在構建前作出決定，並將選擇與測試產品一起儲存，因此在相同產品上執行 `tuist xcodebuild test-without-building` 會套用該選擇：

```sh
tuist xcodebuild build-for-testing -scheme MyScheme -enableCodeCoverage YES -testProductsPath MyScheme.xctestproducts
tuist xcodebuild test-without-building -testProductsPath MyScheme.xctestproducts
```

使用<.localized_link href="/guides/features/test-sharding">測試分片</.localized_link>時，每個分片會跳過其自己的選擇份額。
