---
{
  "title": "選擇性測試",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 選擇性測試，只執行受最新改動影響嘅測試，等持續整合可以幾秒內提供反饋。"
}
---
# 選擇性測試 {#selective-testing}

隨住項目增長，每次 push 都執行所有測試會越嚟越唔切實際。Tuist 選擇性測試只會執行受你改動影響嘅測試，等持續整合可以幾秒內提供反饋。如果想用其他方法縮短測試時間，例如分片同修復慢測試，可以參考 [慢測試](https://tuist.dev/solutions/slow-tests).

Tuist 會透過以下兩種方式之一，判斷改動會影響啲咩：

- **透過雜湊** 喺生成嘅 Xcode 項目入面，Tuist 會使用我哋嘅 <.localized_link href="/guides/features/projects/hashing">雜湊演算法</.localized_link> 計算每個測試 target 及其依賴項嘅雜湊值，並跳過雜湊值已通過嘅 target。
- **透過覆蓋率** Tuist 會記錄每個測試喺之前執行時覆蓋咗邊啲檔案，然後只執行自最近一次完整執行以來，改動觸及咗其程式碼嘅測試。如果改動嘅檔案冇任何測試執行過，例如 README，就唔會選擇任何測試。

<.home_cards>
  <.home_card
    title="Xcode projects"
    details="Select tests by coverage in Xcode projects Tuist doesn't generate, with tuist xcodebuild test."
    link="/guides/features/selective-testing/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Skip test targets whose hash already passed, or select tests by coverage, in Tuist generated projects with tuist test."
    link="/guides/features/selective-testing/generated-xcode-project"
/>
  <.home_card
    title="Elixir"
    details="Run only the tests a change can affect in Elixir projects tested with mix test --cover."
    link="/guides/features/selective-testing/elixir"
/>
  <.home_card
    title="Gradle"
    details="Skip the tests a change can't affect in Gradle projects, with the coverage each test recorded."
    link="/guides/features/selective-testing/gradle"
/>
  <.home_card
    title="Rust"
    details="Skip the Cargo tests a change can't affect, with the coverage each test recorded under tuist cargo test."
    link="/guides/features/selective-testing/rust"
/>
  <.home_card
    title="Struo"
    details="Narrow Struo's graph-selected tests to the ones a change can affect, with struo test --coverage-selection."
    link="/guides/features/selective-testing/struo"
/>
</.home_cards>

## 分支規則 {#branch-rules}

基於覆蓋率嘅選擇需要完整執行：執行所有測試會成為後續執行嘅比較基準，並記錄每個測試嘅執行情況。分支規則讓 Tuist 喺每次 CI 執行時決定，係選擇性執行測試定係執行所有測試並記錄呢啲證據。你只需喺每個專案設定一次，位置喺 **專案設定 → 測試選擇** Dashboard 上面，而你嘅 CI 會喺每個分支執行相同嘅指令。

> [!IMPORTANT]
> **分支規則需要較新版本嘅用戶端**
>
> 從以下版本開始，執行會遵循專案嘅分支規則：
>
> | 用戶端 | 版本 |
> | --- | --- |
> | Tuist CLI (`tuist test`, `tuist xcodebuild test`, `tuist cargo test`) | 4.221.0-rc.1 或之後版本 |
> | Hex package (`tuist_ex`) | 1.8.0 或之後版本 |
> | Gradle plugin | 0.33.0 或之後版本 |
> | Struo | 4.1.0 或之後版本 |
>
> 喺 Xcode 專案中，Swift Testing 測試套件會透過 TestCoverageAttribution 0.6.0 或以上版本嘅 `.coverageAttribution` 特性，記錄每個測試嘅執行情況。舊版 client 唔會完全跟足規則：佢會忽略所選嘅覆蓋率級別，而且喺生成嘅 Xcode 專案入面，即使規則要求完整執行，佢都會繼續跳過 hash 已經通過嘅 target。呢次執行嘅 **選擇性測試** 分頁會顯示「設定為執行每個測試，但跳過未變更嘅模組」。請更新 client，或按照各專案類型指南嘅手動設定部分說明，自行設定完整執行。

### 規則如何決定 {#how-rules-decide}

每條規則會根據模式配對分支並選擇一種模式。第一條配對到執行分支嘅規則會生效。最後一條規則， **所有其他分支**, 會配對所有分支，永遠保持喺最後且無法刪除。

| 模式 | 執行嘅動作 |
| --- | --- |
| **執行所有測試** | 執行所有測試，每個原始檔會有基本覆蓋率。唔會記錄每個測試嘅執行情況。 |
| **執行所有測試，需要時記錄證據** | 執行所有測試。當證據選擇需要更新時，執行亦會記錄每個測試嘅執行情況。 |
| **選擇測試** | 只執行受變更影響嘅測試，每個原始檔會有基本覆蓋率。 |
| **讓 Tuist 決定** | 當需要更新證據時，會執行所有測試並記錄佢哋嘅執行情況。否則只執行受影響嘅測試。 |

當執行涵蓋嘅測試符合以下任何條件時，Tuist 會更新證據，例如單一平台上嘅 Xcode scheme：

- 仲未有基準。
- 自基準以嚟有被追蹤嘅檔案發生變更。
- 基準測量嘅檔案中，有超過 10% 嘅檔案自基準以嚟發生變更。呢啲檔案之外嘅檔案，例如 monorepo 中另一個專案嘅檔案，唔計算喺內。
- 過去 24 小時內冇執行記錄每個測試嘅執行情況。
- 有一個變更嘅檔案被基準中超過 25% 嘅測試執行過，因此每次選擇性執行都會再次執行呢啲測試。

呢啲閾值係 Tuist 設定嘅。佢哋唔可設定且可能會變更。覆蓋率本身遵循你專案嘅設定：規則只決定開啟覆蓋率嘅執行係記錄每個測試定係每個原始檔，而關閉覆蓋率嘅執行則唔記錄任何內容。

模式係 globs：`**` 會跨過斜線，而 `*` 同 `?` 只限於分支名稱嘅一個區段。有兩個 token 代表 Tuist 識別嘅分支：

- `{default_branch}` 係專案嘅預設分支。
- `{long_lived_branches}` 係專案入面任何一個長期分支。

**長期分支** 喺 Git 歷史、程式碼覆蓋率同選擇性測試方面，佢哋嘅表現同預設分支一樣：佢哋嘅執行會成為基準，其他分支可以根據佢哋進行選擇。預設分支永遠都係其中一個。

輸入分支名稱 **檢查分支** 睇下邊個規則決定佢嘅執行同埋執行內容。

### 預設設定 {#default-setup}

喺冇任何改動嘅情況下，預設分支會執行所有測試並喺需要時記錄證據，而其他所有分支都會進行選擇。呢個設定適合將 pull request 合併到單一預設分支嘅團隊。

![分支規則設定為預設分支執行所有測試並喺需要時記錄證據，其他所有分支則進行測試選擇](/images/guides/features/selective-testing/branch-rules-default.png)

### 直接 push 到預設分支嘅團隊 {#push-to-default-branch-setup}

直接將 commit push 到預設分支而唔經 pull request 嘅團隊，都可以透過以下方式獲得快速反饋： **讓 Tuist 決定**. 大部分 push 都會進行選擇，而 Tuist 會執行所有測試並記錄何時需要更新證據。喺 monorepo 入面，對儲存庫其他專案嘅 commit 唔會計入 10% 嘅門檻，所以唔會觸發完整執行。

![分支規則設定為預設分支由 Tuist 決定，其他所有分支則進行測試選擇](/images/guides/features/selective-testing/branch-rules-push-to-default.png)

### Release 分支 {#release-branches-setup}

將 `release/**` 加入做長期分支，等 release 分支可以保留自己嘅基準，然後將規則指向 `{long_lived_branches}`。一條規則就可以涵蓋預設分支同所有 release 分支。

![分支規則設定 release/** 做長期分支，一條規則喺每個長期分支上執行所有測試並記錄證據，而「檢查分支」顯示 release/6.2 符合該規則](/images/guides/features/selective-testing/branch-rules-release-branches.png)

### Merge queue {#merge-queue-setup}

Merge queue 會喺每個變更合併前進行測試，所以佢嘅執行應該跑所有測試。佢嘅分支係短期嘅，所以唔需要記錄證據或者成為長期分支。對於 GitHub 嘅 merge queue，請加入一條 `gh-readonly-queue/**` 嘅規則並設定為 **執行所有測試**:

![分支規則設定 gh-readonly-queue/** 規則設定為執行所有測試，而「檢查分支」顯示 merge queue 分支符合該規則](/images/guides/features/selective-testing/branch-rules-merge-queue.png)

### 執行嘅決定 {#what-a-run-decided}

執行會喺輸出中說明規則係幾時決定嘅，例如「所有測試都會執行，因為專案嘅分支規則對呢個分支係咁決定。」喺 dashboard 入面，測試執行嘅 **選擇性測試** 分頁會說明規則決定咗啲咩同埋點解，位置喺執行嘅選擇數據下方：

![測試執行嘅「選擇性測試」分頁顯示該執行跑咗所有測試並記錄咗每個測試嘅執行內容，因為自基準以嚟有被追蹤嘅檔案發生咗變更，並附帶「檢視分支規則」按鈕](/images/guides/features/selective-testing/run-decision.png)

**檢視分支規則** 會開啟分頁嘅 **設定** 部分，入面會列出執行查詢時嘅規則，並標記符合該分支嘅規則：

![測試執行「選擇性測試」分頁嘅「設定」部分，列出分支規則並將預設分支規則標記為已符合](/images/guides/features/selective-testing/run-config.png)

### 覆寫規則 {#overriding-the-rules}

> [!WARNING]
> **明確設定會優先於分支規則**
>
> 關閉執行嘅選擇功能（使用 `--no-selective-testing` 或 `TUIST_TEST_SELECTIVE_TESTING=0`）會執行所有測試，無論規則點講。自己透過 `TUIST_TEST_COVERAGE_SCOPE` 或專案設定入面嘅 `scope` 設定覆蓋範圍，就會保留該範圍。兩者都唔設定就等規則決定。

每種專案類型嘅指南都有描述呢啲設定，呢啲設定亦都係你喺使用舊過上述版本嘅 client 時設定完整執行嘅方法。
