---
{
  "title": "Struo",
  "titleTemplate": ":title · 選擇性測試 · 功能 · 指南 · Tuist",
  "description": "利用先前執行的每個測試程式碼覆蓋率，跳過你的變更無法影響的 Struo 測試。"
}
---
# Struo 的選擇性測試 {#selective-testing-for-struo}

Struo 已經會從其建置圖中選擇測試：變更會執行依賴於它的測試目標。搭配 Tuist，`struo test --coverage-selection` 能進一步縮小範圍。它會根據每個測試記錄的程式碼覆蓋率，詢問 Tuist 自最近一次完整執行以來的變更能影響到每個所選目標的哪些測試，並僅執行這些測試。

## 需求 {#requirements}

- Struo 4.4.0 或更高版本
- 為要縮小範圍的測試目標開啟<.localized_link href="/guides/features/test-code-coverage/struo">程式碼覆蓋率</.localized_link> (`coverage_per_test = True`)
- 執行器每次僅接受一個精確測試的測試目標，所有支援每個測試覆蓋率的目標類型皆具備此功能
- 您的工作區位於包含 `origin` 遠端的 Git 儲存庫中，且 Struo 在乾淨檢出的工作區根目錄執行。工作區可以是儲存庫的子目錄，例如 monorepo 中的單一產品。
- **足夠頻繁的完整測試執行。** 完整執行所有測試會建立基準，選擇性測試則會與該提交歷史中最接近的基準進行比較，並執行所有在圖形中選取但缺少基準的測試。專案的 <.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link> 會決定哪些 CI 執行作為基準：預設情況下，預設分支上的每次執行皆為基準。

## 設定 {#setup}

在每個分支上執行相同的指令：

```sh
struo test --all --coverage-selection
```

專案的<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>會決定每次執行是縮減其目標還是完整執行每個目標，以及是否記錄每個測試的執行情況，進而使該次執行成為基準。

> [!WARNING]
> **`--coverage-report` 會覆蓋分支規則**
>
> `--coverage-report` 執行會強制執行所有測試並記錄基準，不受專案分支規則限制。你可以使用此參數來刻意讓特定作業採取不同的行為。

使用 `--all` 時，變更是指自基準以來的所有內容：Struo 從其圖形中選擇目標，然後詢問 Tuist 關於每個目標的測試。使用 `--changed-path` 時，你傳遞的路徑必須是整個變更，因為 Struo 會根據其自身的 diff 進行檢查：

```sh
struo test --changed-path crates/core/src/palette.rs --coverage-selection
```

沒有 `coverage_per_test` 的目標不會被縮小範圍：當圖形選擇它時，它會完整執行，一如往常。

### 可攜式計畫 {#portable-plans}

若要在某台機器上決定並在另一台機器上執行，請改為匯出計畫。可攜式計畫僅會移除整個目標，因為其範圍必須涵蓋每個目標的完整探索：

```sh
struo query test-plan --changed-path lib/source.go --coverage-selection --format json > plan.json
struo test --plan plan.json
```

將計畫檔案保留在追蹤的輸入之外或 gitignore 的目錄中。新增 `--shards <count>` 以規劃僅針對有剩餘內容需要執行的目標進行<.localized_link href="/guides/features/test-sharding/struo">託管分片執行</.localized_link>。

## 運作方式 {#how-it-works}

在做出決定之前，Struo 會上傳 Tuist 尚未擁有的提交、檢出分支的標頭以及提交的檔案，作為 Tuist 已知提交的 Git 原始 diff。接著，Tuist 會在提交的歷史中找到最接近的基準，自行對兩個提交進行 diff 並決定每個目標。因為 diff 發生在 Tuist 上，只要 Tuist 看過該歷史，淺層複製就能運作。Struo 會將其決定列印至標準錯誤：

```text
Struo: coverage-based test selection: 5 of 231 tests selected, 226 skipped
```

- **精確批次。** Struo 每次批次執行目標剩餘測試中的一個精確測試，並捨棄所有測試都被跳過的目標。其圖形選擇仍會決定哪些目標是候選目標。
- **一律執行的內容。** 新測試、上次失敗的測試，以及未記錄覆蓋率的測試（例如啟動 Struo 無法追蹤之處理程序的測試）一律會執行。變更的測試檔案只會執行曾執行過它的測試套件，而非整個目標。Rust 測試的套件即為其模組路徑，如 `tuist cargo test`: `theme::tests::palette` 是套件 `theme::tests` 中的測試 `palette`.
- **範圍。** 每個目標都是根據相同範圍的執行來決定的：其收集器、工具鏈和測試設定。對其中任何一項的變更都會從頭開始，但編輯原始碼或新增測試則不會。
- **報告。** 每個決定的目標都會被報告為其自身的測試執行，並連結至其決定，因此執行的 **選擇性測試** 分頁會顯示每個測試的決定及原因，而專案的 **測試選擇** 頁面會顯示隨時間變化的跳過率。整個被跳過的目標會被報告為沒有測試的執行。

有時不會套用覆蓋率：目標的圖形選擇測試全部執行，且 Struo 會說明原因。這發生在沒有最近基準、追蹤的檔案變更，或 Tuist 沒有檢出提交的檔案或基準來比較它們時 (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Struo: coverage-based test selection not applied to cargo_core_unit_tests: tracked_file_changed (Cargo.lock)
```

選擇絕不會導致你的執行失敗：如果無法連線到 Tuist 或檢出有未提交的變更，每個透過圖形選擇的測試都會執行，並附上警告。

### 追蹤的檔案 {#tracked-files}

有些檔案會影響測試但不會顯示在覆蓋率中。對其中一個檔案的變更會執行其相關目標的每個測試：

- **工作區層級**: Struo 讀取以載入圖表的檔案，例如 `struo.star`、其載入的 Starlark 檔案以及目標類型讀取的清單 (對於 Cargo 工作區，為 `Cargo.toml` 和 `Cargo.lock`)，還有目標類型宣告的工作區檔案，例如 `rust-toolchain.toml` 和 `.cargo/config.toml`.
- **依目標**: 目標在 `coverage_sources` 之外的輸入，例如資訊清單、資料檔案以及沒有函式的 Rust 檔案，這些檔案的覆蓋率沒有記錄。目標的測試檔案不會被追蹤：每個測試的覆蓋率會列出其執行的測試檔案。

若要避免檔案觸發所有測試執行，請將其移出目標的輸入，或移至其 `coverage_sources`，或者在 `struo.star` 中使用 `test_selection` 將其排除。相同的呼叫也能新增你自己的檔案：

```python
# Changing these runs every test, on top of the files Struo tracks.
# A leading "!" excludes files, Struo's included.
test_selection(tracked_files = ["crates/core/migrations/**", "!docs/**"])
```

模式相對於工作區根目錄，並使用 `*`, `**`, `?` 和 `[...]`。當工作區位於儲存庫根目錄之下時，Struo 會為其加上工作區目錄作為前綴，讓 Tuist 能將它們與儲存庫的路徑進行比對。

### 覆蓋率路徑 {#coverage-paths}

在包含多個產品的儲存庫中，`struo.star` 中的 `coverage(paths = ...)` 會將選擇範圍限制在與此工作區相關的檔案。這些檔案之外的變更檔案不會選擇任何測試，也永遠不會比對追蹤的檔案，因此編輯其他產品的 `mise.toml` 不會觸發你的測試執行：

```python
coverage(paths = ["crates/**", "Cargo.toml", "Cargo.lock", "!crates/*/tests/fixtures/**"])
```

開頭的 `!` 表示排除，且排除規則優先。若未設定 `paths`，儲存庫中的所有檔案都會被納入計算。相同的模式也會限制與你的<.localized_link href="/guides/features/test-code-coverage/struo">程式碼覆蓋率</.localized_link> 一同儲存的檔案.

Tuist 在每次執行中，每個清單最多接受 1,000 個模式。對於已追蹤的檔案，此數量包含 Struo 新增的目標輸入。當清單達到 1,000 個時，Struo 會列印警告，優先保留你設定的模式，並捨棄其餘的；該次執行的 **設定** 分頁會顯示相同的警告。對被捨棄模式所比對的檔案進行變更，將不再觸發所有測試執行。

> [!NOTE]
> **限制**
>
> - 選擇是近似計算。覆蓋率只能看見測試執行的程式碼：如果測試的實際輸入是固定資料、資源、網路或環境，即使沒有任何被覆蓋的程式碼發生變更，測試也可能失敗，這就是為什麼在預設分支上進行完整執行非常重要。
> - Rust 測試檔案只能透過測試執行的程式碼來影響測試的證據。僅包含常數或 `mod` 宣告的測試檔案不會產生任何證據，因此對其進行的變更不會選擇任何內容；如果這很重要，請使用 `test_selection(tracked_files = ...)` 來追蹤它。
> - 每個測試都在自己的處理程序中執行，就像為每個測試使用精確的過濾器一樣。依賴其他測試在其處理程序中留下狀態的測試，其表現會如同單獨執行一般。
> - 選擇性執行永遠不會成為基準，也不會報告自身的覆蓋率。Tuist 的<.localized_link href="/guides/features/test-code-coverage/struo">程式碼覆蓋率</.localized_link> 會從基準繼承被跳過測試的覆蓋率，因此該提交的數據會保持完整。
> - **預估節省時間** 在「測試選擇」頁面上會將跳過的測試時間加總。Rust 測試會回報其時間，除非其目標設定 `report_time = False`；未回報時間的測試不會增加任何時長。
