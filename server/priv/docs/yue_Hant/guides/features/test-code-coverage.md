---
{
  "title": "程式碼覆蓋率",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "追蹤每次測試執行中每個檔案和提交嘅行覆蓋率。"
}
---
# 程式碼覆蓋率 {#code-coverage}

程式碼覆蓋率會顯示你嘅測試執行咗邊啲程式碼行。Tuist 會上傳每次測試執行嘅覆蓋率，並將同一提交嘅執行結果按檔案同整個專案彙總成一個數值，等你可以喺儀表板度逐次提交追蹤覆蓋率。

<.home_cards>
  <.home_card
    title="Xcode"
    details="Upload the code coverage of Xcode projects tested with tuist xcodebuild test."
    link="/guides/features/test-code-coverage/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Measure code coverage in Tuist generated projects with tuist test, the binary cache, and selective testing."
    link="/guides/features/test-code-coverage/generated-xcode-project"
/>
  <.home_card
    title="Elixir"
    details="Upload the line coverage of Elixir projects tested with mix test --cover."
    link="/guides/features/test-code-coverage/elixir"
/>
  <.home_card
    title="Rust"
    details="Upload the line coverage of Rust projects tested with cargo test."
    link="/guides/features/test-code-coverage/rust"
/>
  <.home_card
    title="Gradle"
    details="Upload the code coverage of Gradle projects, with which files each test executed."
    link="/guides/features/test-code-coverage/gradle"
/>
  <.home_card
    title="Struo"
    details="Upload the per-test line coverage of Struo test targets with struo test --coverage-report."
    link="/guides/features/test-code-coverage/struo"
/>
</.home_cards>

## 分支 {#branches}

此 **程式碼覆蓋率** 頁面會喺你嘅預設分支開啟。分支下拉選單亦會列出有覆蓋率但從未開過 Pull Request 嘅分支，以及專案嘅長期分支，無論有冇 Pull Request 都會顯示。

要將分支保留喺列表中，例如你用來開 Pull Request 嘅 release 分支，請喺 **專案設定 → 測試選擇 → 長期分支**, 以名稱 (`develop`) 或模式 (`release/**`) 新增。模式匹配分支嘅方式與<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>相同：`*` 同 `?` 只限喺斜槳之間，而 `**` 則可跨過斜槳。

下拉選單最多列出 100 個分支：預設分支、長期分支，然後係其他分支，每組按最近測量嘅時間由新到舊排列。其他所有分支嘅覆蓋率依然會被收集，並顯示喺對應嘅 commit 同 Pull Request 上。

## 拉取請求留言 {#pull-request-comments}

當專案連接到 <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link> 時，Tuist 喺拉取請求嘅執行報告留言會包含一個「覆蓋率」章節。當拉取請求最新提交嘅所有測試執行都已完成回報，而且你嘅 pipeline 發出完成訊號（例如使用 `tuist coverage complete` 或 `mix tuist.coverage.complete`，正如各建置系統指南所述）後，該章節就會顯示。在此之前，章節會顯示覆蓋率仲收集緊。

![拉取請求留言嘅「覆蓋率」章節，顯示總覆蓋率同修補覆蓋率，以及冇任何測試覆蓋嘅變更程式碼行](/images/guides/features/test-code-coverage/pull-request-patch-coverage.png)

該章節會顯示：

- **總計**: 專案喺該提交嘅覆蓋率，以及同拉取請求基準提交相比嘅變化。如果基準提交冇完整嘅覆蓋率，Tuist 會同基準分支上之前最近一個有完整覆蓋率嘅提交作比較，並會指明係邊個提交。
- **修補**: 拉取請求新增或修改嘅程式碼行覆蓋率。只有可執行程式碼先會計入：註解、空白行同已刪除嘅行都會排除。如果冇任何變更嘅行係可執行嘅，該列會如此說明。
- **模組**: 每個模組嘅覆蓋率、其變化，以及佢喺變更程式碼行中所佔嘅比例（適用於有多過一個模組嘅專案）。編譯成多個模組嘅檔案會計入每個模組。
- **冇測試覆蓋嘅變更行**: 每個包含未覆蓋變更行嘅已變更檔案，以及需要查看嘅行號。
- **覆蓋率變化最大嘅檔案**: 覆蓋率有變動嘅檔案，包括拉取請求冇修改過嘅檔案。

補丁覆蓋率無需額外設定：Tuist 會根據已知嘅提交記錄，同埋 GitHub 對兩個提交嘅比較，搵出變更嘅代碼行。計算基準係 Pull Request 分支嘅來源提交，所以之後合併到基底分支嘅提交唔會計入變更。當選擇性測試跳過 Pull Request 較早推送時執行過嘅測試，呢啲測試所覆蓋嘅變更行依然會計為已覆蓋。

## 覆蓋率門檻規則 {#coverage-gate-rules}

覆蓋率門檻規則會將呢啲數據轉化為每個 PR 嘅 `tuist/coverage` 檢查，你可以將佢設定為 [必要狀態檢查](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches#require-status-checks-before-merging) 。喺 GitHub 啟用 **代碼覆蓋率門檻** ，路徑為 **項目設定 → 代碼覆蓋率**, 然後設定規則。關閉此功能或沒有規則的專案不會進行檢查。此檢查僅適用於 GitHub 上的儲存庫。

每條規則適用於 **項目** 或者 **單一模組**, ，名稱以「代碼覆蓋率」中顯示嘅為準，唔分大小寫。Xcode 模組名稱連副檔名或者唔連副檔名都得，所以針對 `Core` 嘅規則會涵蓋 `Core.framework`。項目同每個模組都可以有一條規則。規則會檢查以下任何一項：

| 檢查項目 | 比較內容 |
| --- | --- |
| **最低覆蓋率** | 項目或模組嘅覆蓋率 |
| **覆蓋率跌幅** | 項目或模組相較基準提交流失嘅百分比點數 |
| **最低變更覆蓋率** | PR 喺該處變更嘅程式碼行覆蓋率 |

如果 PR 喺該處變更嘅可執行程式碼行數少於你設定嘅最小規模，就會跳過變更覆蓋率檢查，咁細微變更中有一行未覆蓋都唔會導致失敗。

每個檢查項目都有一個導致 PR 失敗嘅數值同一個僅作警告嘅數值，你可以留空其中一個。警告唔會阻擋合併。例如，項目規則設定最低覆蓋率低於 75% 會失敗、低於 90% 會警告，並且跌幅超過 0 個百分點會警告，咁就只會阻擋令項目覆蓋率低於 75% 嘅 PR。

模組規則喺 PR 觸及該模組時生效，即係話佢變更咗模組嘅其中一個檔案。當 PR 變更測試時，覆蓋率有變動嘅模組都會被視為觸及，所以刪除測試都會被檢查。冇設定規則嘅模組永遠唔會單獨被檢查。如果檢查結果顯示該提交冇某個模組嘅覆蓋率，請比較規則中嘅名稱同「代碼覆蓋率」中嘅名稱。

關閉 **代碼覆蓋率門檻** 會保留你嘅規則以便日後使用。如果該檢查喺 GitHub 中係必要嘅，請先移除該要求：永遠唔會報告嘅必要檢查會阻擋合併。

檢查會喺你嘅 pipeline 發出完成信號時報告，就好似評論咁，或者如果永遠冇完成信號，就喺兩小時冇新報告後報告。當規則無法判定時，例如因為提交嘅覆蓋率唔完整或者冇基準提交具有完整覆蓋率，檢查會如是顯示並且唔會阻擋合併。當 pipeline 發出完成信號但冇測試執行報告覆蓋率時，都會出現同樣情況。

如果規則失敗但仍要合併，請喺 GitHub 嘅檢查上撳 **接受** 。任何對儲存庫有寫入權限嘅人都可以咁做，或者只限你喺設定中揀選嘅 GitHub 用戶。呢個操作只適用於該提交：下次 push 會再次被檢查。

當多個 Tuist 項目連接至同一個儲存庫時，第一個設定門檻嘅項目會以 `tuist/coverage` 報告，其他項目則以 `tuist/coverage (project)` 報告。設定頁面會顯示需要設定為必要嘅名稱。

在私人儲存庫中，檢查與修補覆蓋率需要 Tuist GitHub App 具備唯讀權限以存取 **目錄**. 如果在要求該權限前已安裝此 App，GitHub 組織的擁有者必須在 App 的安裝設定中接受。啟用此檢查門檻時，若缺少權限，設定頁面會發出警告。一旦接受，下一個 commit 便會收到檢查結果。
