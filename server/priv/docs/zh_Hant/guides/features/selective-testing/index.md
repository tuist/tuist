---
{
  "title": "選擇性測試",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 選擇性測試僅執行受最新變更影響的測試，讓持續整合在數秒內提供回饋。"
}
---
# 選擇性測試 {#selective-testing}

隨著專案規模擴大，每次推送都執行所有測試將變得不可行。Tuist 選擇性測試僅執行受你的變更影響的測試，讓持續整合在數秒內提供回饋。如需其他縮短測試時間的方法，例如測試分片與修正執行緩慢的測試，請參閱 [緩慢測試](https://tuist.dev/solutions/slow-tests).

Tuist 透過以下兩種方式之一來決定變更可能影響的範圍：

- **透過雜湊** 在生成的 Xcode 專案中，Tuist 會使用我們的<.localized_link href="/guides/features/projects/hashing">雜湊演算法</.localized_link>對每個測試目標及其相依性進行雜湊計算，並跳過雜湊值已通過的目標。
- **透過覆蓋率** Tuist 會記錄每個測試在先前執行時所涵蓋的檔案，並僅執行自最近一次完整執行以來，其程式碼受變更影響的測試。若變更的檔案沒有被任何測試涵蓋，例如 README，則不會選擇任何測試。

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

基於覆蓋率的選擇需要完整執行：每次執行所有測試會成為後續執行比較的基準，並記錄每個測試的執行情況。分支規則讓 Tuist 在每次 CI 執行時決定，該執行是選擇性執行測試還是執行所有測試並記錄這些證據。你只需在每個專案中設定一次，位置在 **專案設定 → 測試選擇** 儀表板中，且你的 CI 會在每個分支上執行相同的指令。

> [!IMPORTANT]
> **分支規則需要較新版本的用戶端**
>
> 從以下版本開始，執行會遵循專案的分支規則：
>
> | 用戶端 | 版本 |
> | --- | --- |
> | Tuist CLI (`tuist test`, `tuist xcodebuild test`, `tuist cargo test`) | 4.221.0-rc.1 或更新版本 |
> | Hex 套件 (`tuist_ex`) | 1.8.0 或更新版本 |
> | Gradle 外掛程式 | 0.33.0 或更新版本 |
> | Struo | 4.1.0 或更新版本 |
>
> 在 Xcode 專案中，Swift Testing 套件會透過 TestCoverageAttribution 0.6.0 或更新版本的 `.coverageAttribution` 特性，記錄每個測試的執行情況。較舊的用戶端無法完全遵循規則：它會忽略所選擇的覆蓋率層級，而且在生成的 Xcode 專案中，即使規則要求完整執行，仍會繼續跳過雜湊值已通過的 target。這類執行的 **選擇性測試** 分頁顯示「設定為執行所有測試，但跳過未變更的模組」。請更新用戶端，或依照各專案類型指南中手動設定章節的說明，自行設定完整執行。

### 規則如何決策 {#how-rules-decide}

每項規則會透過模式比對分支並選擇一種模式。第一個比對到執行分支的規則會生效。最後一項規則， **所有其他分支**, 會比對所有分支，永遠保持在最後且無法刪除。

| 模式 | 執行動作 |
| --- | --- |
| **執行所有測試** | 執行所有測試，並計算每個原始檔的基本覆蓋率。不會記錄每個測試的執行情況。 |
| **執行所有測試，並在需要時記錄證據** | 執行所有測試。當證據選擇需要重新整理時，該執行也會記錄每個測試的執行情況。 |
| **選擇測試** | 僅執行變更可能影響的測試，並計算每個原始檔的基本覆蓋率。 |
| **讓 Tuist 決定** | 當需要重新整理證據時，會執行所有測試並記錄其執行情況。否則僅執行受影響的測試。 |

當該執行涵蓋的測試符合以下任何一種情況時，Tuist 會重新整理證據，例如單一平台上的 Xcode scheme：

- 尚無基準。
- 自基準以來，已追蹤的檔案發生了變更。
- 自基準以來，基準所測量的檔案中有超過 10% 發生變更。不在其中的檔案（例如 monorepo 中其他專案的檔案）不計算在內。
- 過去 24 小時內沒有任何執行記錄每個測試的執行情況。
- 某個變更的檔案被基準中超過 25% 的測試執行過，因此每次選擇性執行都會再次執行這些測試。

這些門檻值由 Tuist 決定。它們無法設定且可能會變更。覆蓋率本身遵循你的專案設定：規則僅決定開啟覆蓋率的執行是記錄每個測試還是每個原始檔，而關閉覆蓋率的執行則不記錄任何內容。

模式為萬用字元：`**` 可跨越斜線，而 `*` 和 `?` 僅限於分支名稱的單一區段內。有兩個權杖代表 Tuist 已知的分支：

- `{default_branch}` 是專案的預設分支。
- `{long_lived_branches}` 是專案的任一長期分支。

**長期分支** 在 Git 歷史、程式碼覆蓋率和測試選擇方面的行為與預設分支相同：它們的執行會成為基準，其他分支可以針對它們進行選擇。預設分支始終是其中之一。

輸入分支名稱至 **檢查分支** 以查看哪項規則決定其執行及其行為。

### 預設設定 {#default-setup}

在不做任何更改的情況下，預設分支會執行所有測試並在需要時記錄證據，而其他所有分支則進行選擇。這適合將拉取請求合併到單一預設分支的團隊。

![分支規則設定為預設分支執行所有測試並在需要時記錄證據，其他所有分支選擇測試](/images/guides/features/selective-testing/branch-rules-default.png)

### 直接推送至預設分支的團隊 {#push-to-default-branch-setup}

直接將提交推送至預設分支而不使用拉取請求的團隊，也能透過以下方式獲得快速回饋 **讓 Tuist 決定**. 大多數推送會進行選擇，Tuist 會執行所有測試並在需要更新證據時進行記錄。在單體式儲存庫中，對儲存庫中其他專案的提交不計入 10% 的門檻，因此不會觸發完整執行。

![分支規則設定為預設分支讓 Tuist 決定，其他所有分支選擇測試](/images/guides/features/selective-testing/branch-rules-push-to-default.png)

### 發布分支 {#release-branches-setup}

將 `release/**` 新增為長期分支，讓發布分支保留自己的基準，然後將規則指向 `{long_lived_branches}`。一項規則即可涵蓋預設分支和所有發布分支。

![分支規則將 release/** 作為長期分支，一項規則在所有長期分支上執行所有測試並記錄證據，且「檢查分支」顯示 release/6.2 符合該規則](/images/guides/features/selective-testing/branch-rules-release-branches.png)

### 合併佇列 {#merge-queue-setup}

合併佇列會在變更落地前測試每一項變更，因此其執行應執行所有測試。其分支是短期的，因此不需要記錄證據或成為長期分支。對於 GitHub 的合併佇列，新增一個 `gh-readonly-queue/**` 的規則並設定為 **執行所有測試**:

![分支規則將 gh-readonly-queue/** 規則設定為執行所有測試，且「檢查分支」顯示合併佇列分支符合該規則](/images/guides/features/selective-testing/branch-rules-merge-queue.png)

### 執行的決策內容 {#what-a-run-decided}

執行會在輸出中說明規則何時決定，例如「執行所有測試，因為專案的分支規則為此分支做出此決定。」在儀表板上，測試執行的 **選擇性測試** 分頁會說明規則決定了什麼以及原因，位於執行的選擇數據下方：

![測試執行的「選擇性測試」分頁顯示該執行執行了所有測試並記錄了每個測試的執行內容，因為自基準以來追蹤的檔案已變更，並附帶「查看分支規則」按鈕](/images/guides/features/selective-testing/run-decision.png)

**查看分支規則** 會開啟分頁的 **設定** 區段，其中列出執行查詢時的規則，並標記符合其分支的規則：

![測試執行「選擇性測試」分頁的「設定」區段，列出分支規則並將預設分支規則標記為已符合](/images/guides/features/selective-testing/run-config.png)

### 覆寫規則 {#overriding-the-rules}

> [!WARNING]
> **明確設定優先於分支規則**
>
> 關閉執行的選擇功能（`--no-selective-testing` 或 `TUIST_TEST_SELECTIVE_TESTING=0`）會執行所有測試，無論規則如何規定。使用 `TUIST_TEST_COVERAGE_SCOPE` 或專案設定中的 `scope` 自行設定覆蓋率範圍，將保留該範圍。將兩者都保留為未設定，讓規則來決定。

每種專案類型的指南都描述了這些設定，這也是你使用低於上述版本的客戶端設定完整執行的方式。
