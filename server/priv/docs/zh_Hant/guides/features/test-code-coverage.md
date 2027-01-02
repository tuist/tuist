---
{
  "title": "程式碼覆蓋率",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "追蹤每次測試執行中每個檔案和提交的程式碼行覆蓋率。"
}
---
# 程式碼覆蓋率 {#code-coverage}

程式碼覆蓋率會顯示你的測試執行了哪些程式碼行。Tuist 會上傳每次測試執行的覆蓋率，並將同一提交的測試執行彙整為單一數值，分別統計每個檔案與整個專案的覆蓋率，讓你可以在儀表板上逐次提交追蹤其變化。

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

此 **程式碼覆蓋率** 頁面會在預設分支上開啟。其分支下拉選單也會列出具有覆蓋率但從未建立過 Pull Request 的分支，以及專案的長期分支，無論它們是否有 Pull Request。

若要將分支保留在清單中，例如用來建立 Pull Request 的發行分支，請在以下位置新增它： **專案設定 → 測試選取 → 長期分支**, 透過名稱 (`develop`) 或模式 (`release/**`)。模式會如同<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>般比對分支：`*` 和 `?` 保留在斜線之間，而 `**` 可跨越斜線。

下拉選單最多列出 100 個分支：首先是預設分支，接著是長期分支，然後是其他分支，每個群組中最近測量的分支排在最前面。其他所有分支的覆蓋率仍會被收集，並顯示在其提交和 Pull Request 中。

## 拉取請求留言 {#pull-request-comments}

當專案連線至 <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link> 時，Tuist 在拉取請求上的執行報告留言會包含一個「覆蓋率」區塊。它會在拉取請求最新提交的所有測試執行皆回報完成，且你的管線發出完成訊號（例如透過 `tuist coverage complete` 或 `mix tuist.coverage.complete`，如各建置系統指南所述）後出現。在此之前，該區塊會顯示仍在收集覆蓋率資料。

![拉取請求留言中的覆蓋率區塊，顯示總體與修補程式覆蓋率，以及沒有任何測試涵蓋的變更行](/images/guides/features/test-code-coverage/pull-request-patch-coverage.png)

該區塊顯示：

- **總體**: 專案在該提交的覆蓋率，以及相對於拉取請求基底提交的變化。如果基底提交沒有完整的覆蓋率，Tuist 會與基底分支上最接近且具備完整覆蓋率的前一個提交進行比較，並說明是哪一個提交。
- **修補程式**: 拉取請求新增或修改的行的覆蓋率。僅計算可執行程式碼：註解、空白行和已刪除的行不予計算。當沒有變更的行是可執行的時，該列會如此說明。
- **模組**: 針對包含多個模組的專案，顯示每個模組的覆蓋率、其變化，以及其在變更行中所佔的比例。編譯為多個模組的檔案會計入每個模組。
- **無測試涵蓋的變更行**: 每個包含未涵蓋變更行的已變更檔案，以及需要查看的行號。
- **覆蓋率變化最大的檔案**: 覆蓋率發生變動的檔案，包括拉取請求未修改的檔案。

補丁覆蓋率無需額外設定：Tuist 會根據已知的提交以及 GitHub 對這兩個提交的比較來計算變更行數。其計算基準為拉取請求的分支來源提交，因此之後合併至基準分支的提交不會計入變更範圍。當選擇性測試跳過拉取請求先前推送所執行的測試時，這些測試所涵蓋的變更行仍會被視為已覆蓋。

## 覆蓋率門檻規則 {#coverage-gate-rules}

覆蓋率門檻規則會將這些數據轉換為每個 PR 的 `tuist/coverage` 檢查，你可以將其設為 [必要狀態檢查](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches#require-status-checks-before-merging)  GitHub。啟用 **程式碼覆蓋率門檻** ，位於 **專案設定 → 程式碼覆蓋率**, 然後設定規則。若關閉此功能或未設定規則，專案將不會進行檢查。此檢查僅適用於 GitHub 上的儲存庫。

每項規則適用於 **專案** 或 **單一模組**, ，名稱以「程式碼覆蓋率」中顯示的大小寫為準。Xcode 模組的名稱無論是否包含副檔名皆可運作，因此針對 `Core` 的規則也會涵蓋 `Core.framework`。專案和每個模組各可設定一項規則。規則會檢查以下任一項目：

| 檢查項目 | 比較內容 |
| --- | --- |
| **最低覆蓋率** | 專案或模組的覆蓋率 |
| **覆蓋率下降** | 專案或模組相對於基準提交流失的百分點 |
| **最低修補程式覆蓋率** | PR 變更程式行的覆蓋率 |

當 PR 變更的可執行程式行少於你設定的最小規模時，會跳過修補程式覆蓋率檢查，因此微小變更中若有一行未覆蓋也不會導致失敗。

每項檢查都有一個會導致 PR 失敗的數值，以及一個僅會發出警告的數值，兩者皆可留空。警告不會阻擋合併。例如，若專案規則的最低覆蓋率在低於 75% 時失敗、低於 90% 時警告，且下降幅度在超過 0 個百分點時警告，則僅會阻擋使專案覆蓋率低於 75% 的 PR。

當 PR 涉及模組時（即變更了模組的某個檔案），該模組的規則就會生效。當 PR 變更測試時，覆蓋率發生變動的模組也會被視為涉及，因此刪除測試也會被檢查。沒有設定規則的模組永遠不會被單獨檢查。如果檢查結果顯示該提交沒有某模組的覆蓋率，請比較規則中的名稱與「程式碼覆蓋率」中的名稱。

關閉 **程式碼覆蓋率門檻** 會保留你的規則以供日後使用。如果該檢查在 GitHub 中為必要項目，請先移除該要求：永遠不會回報的必要檢查會阻擋合併。

當你的管線發出完成訊號時，檢查就會回報（如同留言一樣），或者如果管線從未發出訊號，則在兩小時沒有新回報後進行。當無法判定規則時（例如因為提交的覆蓋率不完整，或沒有基準提交具有完整的覆蓋率），檢查會說明此情況且不會阻擋合併。當管線發出完成訊號但沒有任何測試執行回報覆蓋率時，也會發生相同情況。

若要在規則失敗的情況下強制合併，請按下 **接受**  GitHub 中的檢查。任何具有儲存庫寫入權限的人都可以執行此操作，或者僅限你在設定中選取的 GitHub 使用者。此操作僅適用於該提交：下一次推送會再次接受檢查。

當多個 Tuist 專案連線至同一個儲存庫時，第一個設定門檻的專案會以 `tuist/coverage` 名稱回報，其他專案則以 `tuist/coverage (project)` 名稱回報。設定頁面會顯示需要要求的名稱。

在私有儲存庫中，檢查與修補程式碼覆蓋率需要 Tuist GitHub App 具備唯讀存取權限 **內容**. 如果 App 是在要求該權限之前安裝的，GitHub 組織的擁有者必須在 App 的安裝設定中接受該權限。在檢查機制啟用期間，若缺少此權限，設定頁面會發出警告。一旦接受該權限，下一次提交就會收到檢查結果。
