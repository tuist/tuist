---
{"title": "生成的 Xcode 專案", "titleTemplate": ":title · 程式碼覆蓋率 · 功能 · 指南 · Tuist", "description": "按檔案同 commit 量度 Tuist 生成嘅 Xcode 專案嘅程式碼覆蓋率，包括 binary cache 同選擇性測試跳過嘅程式碼。"}
---
# 生成的 Xcode 專案 {#generated-xcode-project-code-coverage}

程式碼覆蓋率會顯示你嘅測試執行咗邊啲程式碼行。Tuist 會上傳每次 `tuist test` 執行嘅行覆蓋率，並將同一個 commit 嘅執行結果合併為一個數值，涵蓋整個專案、每個 target 同每個檔案。Dashboard 嘅 **程式碼覆蓋率** 頁面會顯示每個 commit 嘅覆蓋率，以及每個 branch 嘅趨勢。

<!-- @snippet: ./_xcode-requirements -->

即使 Tuist 跳過部分工作，數值依然準確。你從 <.localized_link href="/guides/features/cache/module-cache">binary cache</.localized_link> 取得嘅 target 會連同覆蓋率計數器一齊構建，因此佢哋嘅程式碼會同從原始碼構建嘅程式碼一樣被量度。而當 <.localized_link href="/guides/features/selective-testing/generated-xcode-project">選擇性測試</.localized_link> 跳過某個 test target 時，該 target 會透過 [目標層級覆蓋率](#target-level-coverage) ，保留先前執行時嘅覆蓋率，因為 Tuist 會記錄每次執行嘅

## 設定 {#setup}

### 開啟覆蓋率 {#turn-coverage-on}

喺你嘅 `Tuist.swift` 生成選項中開啟覆蓋率，並開啟預設關閉嘅覆蓋率上傳功能：

```swift
import ProjectDescription

let tuist = Tuist(
    testInsights: .testInsights(coverage: .coverage(upload: true)),
    project: .tuist(
        generationOptions: .options(
            coverage: .coverage(enabled: true)
        )
    )
)
```

開啟生成選項後：

- Tuist 生成嘅每個 scheme 嘅 test action 都會收集覆蓋率，你定義嘅 scheme 如果未設定 `coverage`，其 test action 亦會收集。設有 `.options(coverage: false)` 或 `.options(coverage: true)` 嘅 scheme 會保持其設定值。Test plan 會自行決定覆蓋率：對於 Tuist 生成嘅 test plan，請將 `coverage: true` 傳入 `.testPlans(_:coverage:)`.
- 你專案本身嘅 target 會喺 Debug 設定下連同覆蓋率計數器一齊讀取並寫入 binary cache。請參閱 [運作原理](#instrumented-binaries).

`TUIST_COVERAGE_ENABLED` 同 `TUIST_COVERAGE_UPLOAD` 環境變數（`1` 或 `0`）會優先於 `enabled` 同 `upload`。請為整個環境（例如 CI workflow）設定呢啲變數，而唔係單一指令，以確保寫入 cache 同讀取 cache 嘅指令保持一致。

> [!IMPORTANT] 確保所有地方嘅數值一致
> 生成選項會改變你專案 target 嘅 cache key 同 test target 嘅選擇性測試 hash。請喺所有共用 cache 嘅機器上使用相同嘅數值，並唔好從環境（例如 `Environment.isCI`）衍生。關閉覆蓋率嘅執行唔會重用開啟覆蓋率嘅執行所產生嘅 binary 或選擇性測試結果。

### 排除特定 scheme {#leave-schemes-out}

有啲 test suite 唔應該計入覆蓋率。例如，從另一個程序驅動你嘅 app 或 CLI 嘅驗收測試或 end-to-end 測試，會執行覆蓋率工具睇唔到嘅程式碼，收集覆蓋率只會拖慢佢哋。請喺佢哋嘅 scheme 嘅 test action 中關閉覆蓋率：

```swift
.scheme(
    name: "AcceptanceTests",
    testAction: .targets(
        ["AcceptanceTests"],
        options: .options(coverage: false)
    )
)
```

無論 `Tuist.swift` 選項或 `TUIST_COVERAGE_ENABLED` 點設定，該 scheme 都會保持關閉覆蓋率，其執行結果亦唔會計入 commit 嘅覆蓋率。覆蓋率係按 scheme 收集嘅，因此要排除某個 test target，請將佢移至獨立嘅 scheme。

### 執行測試 {#run-your-tests}

如常使用 `tuist test` 執行測試：

```sh
tuist test
```

Tuist 會上傳執行收集到嘅覆蓋率同測試結果。這包括 <.localized_link href="/guides/features/test-sharding/generated-xcode-project">分片執行</.localized_link> 以及使用 `--without-building` 測試喺另一個 job 構建嘅產品嘅執行。如果要阻止 Tuist 上傳某次執行嘅覆蓋率，例如喺執行來自 fork 嘅 pull request 嘅 job 中，請設定 `TUIST_COVERAGE_UPLOAD=0`.

### 喺 CI 完成每個 commit {#complete-each-commit}

一個 commit 嘅覆蓋率通常來自多個 job：每個 scheme、分片或平台各一個。Tuist 無法自動判斷最後一個 job 何時匯報，所以你需要通知佢。當某個 commit 嘅所有 test job 完成後，請喺依賴所有呢啲 job 嘅 job 中執行以下指令：

```sh
tuist coverage complete
```

以 GitHub Actions 為例：

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: macos-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: tuist coverage complete
```

預設情況下，若依賴嘅任務失敗或被跳過，該任務亦會被跳過。`!cancelled()` 會照樣執行：失敗嘅測試仍會匯報覆蓋率。建議優先使用此選項而唔係 `always()`，因為後者會喺所有測試執行完畢前，就完成已取消工作流嘅提交。喺其他 CI 平台，請設定任務無論測試任務嘅結果如何都繼續執行。

該指令會從 checkout 嘅 `HEAD`（即你執行測試嘅 commit）讀取 commit；你可以傳入 `--commit <sha>` 來指定另一個。喺 commit 完成之前，其覆蓋率會顯示為 **進行中** 並唔會計入該 branch 嘅趨勢。

完成測試所執行嘅 commit。喺 GitHub 嘅 `pull_request` 事件中，呢個係 `actions/checkout` checkout 出嚟嘅 merge commit，而唔係 pull request 嘅 head，所以除非你嘅測試 job 都有 checkout 佢，否則唔好將 `github.event.pull_request.head.sha` 傳俾 `--commit`。

如果冇任何程序完成 commit，Tuist 會喺最後一次上傳兩小時後自動完成。遲到嘅覆蓋率數據依然計算在內。如果到時你最近 commit 都有嘅 scheme 缺失，該 commit 就會 **不完整**.

### 覆蓋率路徑 {#coverage-paths}

喺包含其他專案嘅 repository 中，請使用 `.coverage(upload: true, paths: ["**", "../Shared/**"])`（相對於你嘅 `Tuist.swift` 目錄嘅 glob），將覆蓋率同基於覆蓋率嘅測試選擇限制喺屬於你專案嘅檔案。當至少有一個 pattern 唔係排除項時，你專案喺 repository 內部構建嘅本地 Swift packages 會自動加入。<.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">Xcode 指南</.localized_link>有詳細說明呢啲 pattern。

### 喺預設 branch 執行整個 test suite {#full-runs}

> [!IMPORTANT] 設定完整執行
> 選擇性測試只有在存在先前執行嚟承接被跳過 target 嘅情況下，先至可以保持 commit 嘅覆蓋率完整。請喺預設 branch 上排程執行所有測試（唔使用選擇性測試）：
>
> ```sh
> tuist test --no-selective-testing
> ```
>
> 理想情況下每次 merge 都執行一次。對於改動較少嘅 repository，每日或每週執行一次可能就足夠。記錄嘅覆蓋率會喺 31 天後過期，因此執行頻率要高於此。

承接嘅覆蓋率依賴完整執行。佢哋會喺過期前刷新每個 target 嘅記錄覆蓋率，並為 Tuist 提供選擇性執行冇構建嘅檔案嘅最新狀態。repository 喺兩次完整執行之間嘅改動越多，選擇性執行就越容易發現自上次以嚟發生變更嘅檔案，導致其 commit 嘅覆蓋率變為 **不完整**.

## Target 層級覆蓋率 {#target-level-coverage}

測試執行嘅覆蓋率反映成個執行過程跑咗啲咩，而唔係每個測試目標跑咗啲咩。當選擇性測試跳過某個目標時，Tuist 需要知道該目標喺之前嘅執行中跑咗啲咩，以便將其覆蓋率延續落去。

所以每次執行時，Tuist 都會記錄每個 test target 執行咗邊啲檔案同代碼行。佢會讀取 Xcode 為每個測試進程寫入嘅覆蓋率數據，所以唔使額外連結或設定。呢個記錄適用於 macOS 同模擬器，而唔係實體裝置。tvOS、watchOS 同 visionOS 模擬器需要 Tuist 4.221.0-rc.4 或更新版本。UI 測試唔會記錄佢哋驅動嘅 app 嘅任何資料，因為 app 嘅程式碼係喺獨立嘅進程中運行。

## 運作原理 {#how-it-works}

### 插樁二進制檔案 {#instrumented-binaries}

來自二進制快取嘅目標係預先編譯好嘅二進制檔案，測試執行只有喺該二進制檔案編譯時包含覆蓋率計數器嘅情況下，先能量度其程式碼。開啟覆蓋率後，二進制快取會保留你專案自身目標嘅插樁變體，每個指令都會讀取並預熱呢個變體：

- **Debug 設定** 使用插樁變體：`tuist cache` 會預熱佢，而 `tuist generate` 同 `tuist test` 會讀取佢。
- **Release 設定** 永遠使用普通變體，所以你發佈嘅產品永遠唔會帶有覆蓋率計數器。
- **外部套件** 永遠使用普通變體。Tuist 只量度你 repository 嘅程式碼。

喺同測試工作相同嘅環境中開啟覆蓋率嚟預熱快取，等 `tuist test` 搵到插樁二進制檔案。當執行收集覆蓋率但從快取中取得普通二進制檔案作為目標時，Tuist 會發出警告，並且唔會量度佢哋嘅程式碼。<.localized_link href="/guides/features/cache/module-cache#code-coverage">模組快取</.localized_link>文件詳細記錄咗呢啲變體。

### 跨機器路徑 {#paths-across-machines}

插樁二進制檔案會記錄相對於佢哋編譯時所在 checkout 嘅原始碼路徑，因此喺 CI 上預熱嘅二進制檔案可以喺任何開發者嘅機器上量度正確嘅檔案。

<.localized_link href="/guides/features/cache/xcode-cache">Xcode 快取</.localized_link>透過前綴映射以相同方式運作，Tuist 預設會喺收集覆蓋率嘅編譯中關閉此功能，因為 Xcode 自身嘅覆蓋率報告無法解析映射路徑。喺 Xcode 27 及更新版本中，開啟 `enableCaching` 後，`prefixMapping: true` 會保持開啟，等覆蓋率編譯都可以跨 checkout 共享編譯結果：

```swift
.options(coverage: .coverage(enabled: true, prefixMapping: true))
```

Tuist 嘅上傳會解析映射路徑，但 Xcode 嘅覆蓋率報告同 `xccov` 可能會漏掉呢啲檔案。請參閱<.localized_link href="/guides/features/cache/xcode-cache#coverage-with-prefix-mapping">使用前綴映射嘅覆蓋率</.localized_link>.

### 跳過嘅測試 {#skipped-tests}

當之前嘅成功執行已經用相同嘅 hash 測試過某個測試目標時，選擇性測試會跳過該目標。Hash 涵蓋目標嘅原始碼、測試同所有依賴項，因此相同嘅 hash 代表對相同程式碼進行相同嘅測試。Tuist 會重用 [目標層級覆蓋率](#target-level-coverage) 之前執行為該目標記錄嘅資料。如果佢冇記錄任何資料，例如因為當時關閉咗覆蓋率或者該執行已超過 31 日，就冇資料可以延續，而該 commit 就會被標記為 **不完整**.

選擇性執行亦唔會編譯每個檔案。對於佢冇編譯嘅檔案，只要呢啲檔案之後冇改動，Tuist 就會從最近一次完整執行中取得對應嘅程式碼行。呢個就係點解 [完整執行](#full-runs) 喺你預設分支上如此重要。

你自己用 `--skip-test-targets` 或 `-skip-testing` 跳過嘅測試唔會被延續：如果某個 commit 嘅執行漏咗佢哋，該 commit 就會 **不完整**, 除非該 commit 有另一個執行跑咗佢哋。被隔離跳過嘅測試完全唔屬於覆蓋率嘅一部分：Tuist 既唔會延續佢哋，亦唔會因為佢哋而將 commit 標記為 **不完整** 。

### 完整同不完整嘅 commit {#commit-status}

儀表板上的每個 commit 都有一個狀態：

| 狀態 | 意義 |
| --- | --- |
| 進行中 | 測試執行已經匯報咗覆蓋率，但 `tuist coverage complete` 仲未喺該 commit 執行，而且最後一次上傳喺兩小時內。 |
| 完整 | 該 commit scheme 嘅每個測試都已執行或被延續。 |
| 不完整 | 部分覆蓋率無法確定，因此該數值只係下限。 |
| 未量度 | 冇任何執行回報咗該 commit 嘅覆蓋率。 |

分支嘅趨勢只包括完整嘅 commit。例如喺以下情況，commit 會被視為不完整：

- 選擇性測試跳過咗無法延續嘅 target：之前嘅執行冇記錄到佢嘅覆蓋率、選擇性執行冇編譯嘅某個檔案自上次完整執行後有改動，或者該 commit 改動咗影響所有 target 嘅檔案，例如 `Package.resolved`, `Project.swift` 或 `.xcconfig`.
- 執行使用 `--skip-test-targets` 或 `-skip-testing` 跳過咗測試，而且喺該 commit 冇其他執行運行過佢哋。
- 執行將你嘅 target 作為純 binary 從 binary cache 中提取。
- scheme 嘅每次執行都用 `-only-testing` 縮窄咗範圍.
- scheme 嘅覆蓋率只來自包含未提交改動嘅 checkout 上嘅 CI 執行。

## 效能影響 {#performance-impact}

收集覆蓋率會增加開銷，主要係喺測試完成後，Xcode 寫入覆蓋率報告同 Tuist 導出覆蓋率嘅時候。構建同運行測試所需嘅時間同冇覆蓋率時差唔多。Instrumented 構建亦會佔用更多磁碟空間，包括 DerivedData 同 Debug binary cache。Release 構建同 archive 唔受影響。

## 限制 {#limitations}

### 收集覆蓋率嘅 scheme 嘅 Release 構建 {#release-builds}

當 scheme 嘅 test action 收集覆蓋率時，Xcode 亦會對 `xcodebuild build` 為該 scheme 從源碼編譯嘅 target 進行 instrument，適用於任何配置，包括 Release。`xcodebuild archive` 會忽略該設定，所以 archive 永遠唔會被 instrument。請分發 archive，或者從帶有 `.options(coverage: false)` 嘅 scheme 構建 Release 產品.

### 其他覆蓋率工具 {#other-coverage-tools}

`-enableCodeCoverage YES` 只係決定執行是否收集覆蓋率，同 Xcode 一樣。佢唔會令 Tuist 從 cache 讀取 instrumented binary，所以請改用 `Tuist.swift` 選項或 `TUIST_COVERAGE_ENABLED`。

要提供畀其他覆蓋率工具，可以令 `tuist test` 將每次執行嘅覆蓋率寫入為 LCOV。呢個同 Tuist 上傳嘅覆蓋率一樣，包含相對於 repo 嘅路徑同來自 binary cache 嘅程式碼：

```sh
tuist test --coverage-output-path coverage
```

每次執行都會寫入 `coverage/<result bundle name>.lcov`。使用 `lcov -a` 合併 sharded 執行嘅檔案。該選項需要開啟覆蓋率上傳。

Xcode 自身嘅覆蓋率報告同讀取佢嘅工具，只包含 Xcode 喺該次執行中構建嘅 target，永遠唔會包含來自 binary cache 嘅程式碼。Tuist 嘅上傳會測量兩者。如果你想要喺 Xcode 嘅報告中看到某個 target 嘅覆蓋率，請生成該 target 從源碼構建嘅項目：`tuist generate MyTarget` 會保留 `MyTarget` 為源碼，其餘從 cache 獲取。

## 查詢覆蓋率 {#querying}

`tuist coverage` 命令會讀取 dashboard 顯示嘅內容。如果冇 `--commit`，佢哋會讀取 `--branch` 或你預設分支嘅最新完整 commit：

```sh
tuist coverage show                          # the project's coverage and its targets
tuist coverage files --commit <sha>          # files, least covered first
tuist coverage file Sources/Cart.swift --lines  # a file's functions, with per-line counts
tuist coverage targets                       # targets, least covered first, then those taken from the binary cache without coverage
tuist coverage commits --branch main         # a branch's commits with their status and change, newest first
tuist coverage runs --commit <sha>           # the test runs behind a commit, marked full, partial or discarded
tuist coverage branches                      # the branches with coverage
```

測試執行自身嘅覆蓋率會顯示喺 `tuist test show <test-run-id>`.

佢哋全部接受 `--json` 用於腳本。相同嘅數據亦可透過 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol server</.localized_link> 提供畀 agents.
