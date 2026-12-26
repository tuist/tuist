---
{
  "title": "Elixir",
  "titleTemplate": ":title · 選擇性測試 · 功能 · 指南 · Tuist",
  "description": "在 Elixir 專案中，利用先前 mix test --cover 執行期間每個測試所執行的程式碼，略過您的變更無法影響的測試。"
}
---
# Elixir 的選擇性測試 {#selective-testing-for-elixir}

Hex 套件可以略過您的變更無法影響的測試。在 `mix test` 執行前，它會根據先前執行期間每個測試所執行的程式碼，向 Tuist 查詢自最近一次完整執行以來的變更可以影響哪些測試，並僅執行這些測試。

## 需求 {#requirements}

- <.localized_link href="/guides/get-started/elixir-project">共用的 Elixir 設定</.localized_link>，該設定會透過套件路由 `mix test`
- <.localized_link href="/guides/features/test-code-coverage/elixir">程式碼覆蓋率</.localized_link>在你的 CI 執行中，搭配 `--cover` 或 `coverage: [enabled: true]` 使用：執行所有測試的作業也會記錄每個測試執行了哪些程式碼，這正是每次執行進行選擇的依據
- 您的專案位於 Git 儲存庫中
- **足夠頻繁的完整測試執行。** 執行所有測試的作業會成為基準，而選擇性執行會與其 commit 歷史中最近的一次進行比較。使用 Hex 套件 1.8.0 或更新版本時，你專案的<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>會決定哪些 CI 執行屬於此類：預設情況下，為預設分支上的每次執行。若使用較早版本，請自行設定，如同 [自行執行所有測試](#running-every-test-yourself) 所述。

## 設定 {#setup}

在 `mix.exs` 的 `tuist` 選項中設定覆蓋率策略並啟用覆蓋率:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true]
    ]
  ]
end
```

然後執行測試：

```sh
mix test
```

本機的 `mix test` 會執行所有測試，如同未使用 Tuist 時一般。若要在本機也進行選擇，請設定 `local: true`:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage, local: true],
      coverage: [enabled: true]
    ]
  ]
end
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL=1` 會為單次執行開啟本機選擇，而 `TUIST_TEST_SELECTIVE_TESTING_LOCAL=0` 則會將其關閉，無論專案設定為何。跳過測試的執行會在其輸出中顯示跳過的數量。

### CI 上的分支規則 {#branch-rules-on-ci}

在 CI 上，你專案的<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>會決定每次執行是進行選擇還是執行所有測試，以及是否記錄每個測試的執行情況，因此相同的 `mix test` 可在每個分支上運作。預設情況下，預設分支上的執行會執行所有測試，並在需要更新證據時記錄每個測試的執行情況，而其他所有分支則進行選擇。請在以下位置變更規則： **專案設定 → 測試選擇** 儀表板上的。<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>提供直接推送至預設分支的團隊、發布分支與合併佇列的範例。

這些規則需要 Hex 套件 1.8.0 或更新版本。若使用較早版本，CI 上的每次執行都會進行選擇，因此請自行執行所有測試，如同 [自行執行所有測試](#running-every-test-yourself) 所述。

### 追蹤的檔案 {#tracked-files}

有些檔案會影響測試但不會顯示在覆蓋率中，例如測試所讀取的測試資料。追蹤檔案的變更會觸發所有測試執行。Tuist 預設會在儲存庫的任何深度追蹤這些檔案：

- `mix.exs` 和 `mix.lock`
- `config/**` 和 `test_helper.exs`
- `priv/repo/migrations/**`，因為遷移會變更每個資料庫測試所針對的結構描述
- `.tool-versions`, `mise.toml` 和 `.mise.toml`

在 `tracked_files` 中新增您自己的設定，作為相對於 `mix.exs` 的 glob。以 `!` 開頭的模式會排除檔案，包括 Tuist 預設追蹤的檔案：

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage, tracked_files: ["test/fixtures/**", "!config/dev.exs"]],
      coverage: [enabled: true]
    ]
  ]
end
```

> [!NOTE]
> **預設值在任何位置都比對，您的模式在您的專案中比對**
>
> - **Tuist 的預設值** 在儲存庫的任何深度進行匹配：`**/mix.lock` 會匹配你專案、任何上層目錄，以及儲存庫中所有其他專案的 `mix.lock`。
> - **您的模式**, （包含排除項）相對於您 `mix.exs` 所在的目錄。在位於 `server/` 的專案中, `test/fixtures/**` 會追蹤 `server/test/fixtures/**`，而 `!**/mise.toml` 僅會停止追蹤 `server/` 下的 `mise.toml` 檔案。
>
> 因此，排除項無法阻止其他專案的檔案比對到預設值。請使用 [覆蓋率路徑](#monorepos) 來處理。

### Monorepo {#monorepos}

預設追蹤的檔案會在任何深度進行比對，因此在包含其他專案的儲存庫中，變更其他專案的 `mix.lock` 或 `mise.toml` 會執行您的所有測試。請使用<.localized_link href="/guides/features/test-code-coverage/elixir#coverage-paths">覆蓋率路徑</.localized_link>指定屬於您專案的檔案:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true, paths: ["**", "../shared/**"]]
    ]
  ]
end
```

Tuist 會透過兩個步驟套用它們：

1. **首先處理路徑。** 捨棄路徑外變更的檔案：它們不會選擇任何測試，也永遠不會執行所有測試。
2. **接著處理剩餘內容的追蹤檔案。** 追蹤檔案模式（包含 Tuist 的預設值）會與剩餘的變更檔案進行比對。

`paths` 不會停用任何預設值；它決定預設值能看見哪些檔案。對於位於 `server/` 且設定為 `paths: ["**"]` 的專案，對 `atlas/mise.toml` 的變更會在第一步被排除，而對 `server/mise.toml` 的變更仍會符合預設的 `**/mise.toml` 並執行所有測試。若要停止追蹤你自己的某個檔案，請新增 `!` 模式至 [`tracked_files`](#tracked-files).

系統會自動將儲存庫內路徑相依性的 `lib` 和 `priv` 目錄加入你的 paths 中。若測試執行的程式碼位於你的 paths 之外，當該程式碼變更時就不會被選中，因此請列出測試所執行的共用程式碼。若未設定 `paths`，則會將整個儲存庫納入計算。

### 自行執行所有測試 {#running-every-test-yourself}

> [!WARNING]
> **這些設定會覆寫分支規則**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE` 與 `coverage` 中的 `scope` 會優先於專案分支規則的決定。請在 Hex 套件早於 1.8.0 (會忽略規則) 時使用它們，或刻意讓某個作業表現不同。

使用 `TUIST_TEST_SELECTIVE_TESTING=0` 可為應執行所有測試的執行關閉選擇，例如預設分支的 CI 作業.

#### 記錄每個測試的執行情況 {#recording-what-each-test-executed}

Tuist 根據每個測試執行了哪些程式碼來進行選擇，這只有將覆蓋率範圍限定為測試的執行才會記錄。若沒有自訂範圍，分支規則會進行選擇。若使用較早的 Hex 套件，在設定覆蓋率策略時，預設會將覆蓋率範圍限定為測試，即使在關閉選擇的執行中也是如此。將其範圍限定為執行，以僅報告該執行的覆蓋率：

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true, scope: :run]
    ]
  ]
end
```

記錄時會一次執行一個測試模組，因此除非進行分片，否則進行記錄的執行會耗時更長；將範圍限定為執行的作業則能保留測試套件的並行性。`TUIST_TEST_COVERAGE` (`1`/`0`）可開啟或關閉覆蓋率，而 `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`）可為單次執行設定範圍，不受組態設定影響，讓你的 CI 僅在預設分支上進行記錄：

| 執行動作 | 指令 |
| --- | --- |
| 執行所有測試並記錄每個測試的執行情況（預設分支） | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| 執行所有測試並報告覆蓋率 | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| 進行選擇、報告覆蓋率並記錄每個測試的執行情況 | `TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| 進行選擇並報告覆蓋率 | `TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| 進行選擇，不啟用覆蓋率 | `TUIST_TEST_COVERAGE=0 mix test` |

這些指令假設你的組態中已開啟覆蓋率（`coverage: [enabled: true]`，或傳遞 `--cover`）；明確傳遞 `--cover` 永遠會收集覆蓋率。

僅進行選擇而不記錄的執行會在其輸出中說明。它不會重新整理 Tuist 的選擇依據：其通過的測試在下次會根據相同的記錄再次決定，而自上次記錄執行以來新增的測試則一定會執行。沒有覆蓋率的執行在測試失敗時也不會為後續選擇留下任何痕跡。請在預設分支上保留記錄執行：它們會重新整理記錄並捕捉選擇所遺漏的內容。

## 運作原理 {#how-it-works}

每次 `mix test` 執行前，都會向 Tuist 詢問你的變更可能影響哪些測試，並列印其決定結果：

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 modules: MyApp.BillingTest, MyApp.MailerTest
```

- 沒有選中任何測試的測試模組會被排除在執行之外。在其他模組中，Tuist 未選中的測試會透過篩選器排除。
- 新測試、上次失敗的測試、變更測試檔案中的測試，以及沒有記錄覆蓋率的測試，一律都會執行。
- 搭配<.localized_link href="/guides/features/test-sharding/elixir">測試分片</.localized_link>, `mix tuist.test.build` 只會選取一次並僅規劃選中的測試，且每個分片只會執行這些測試。
- 受隔離的測試會繼續如往常般被跳過。
- Umbrella 根節點不會被選取：請在每個應用程式內部執行選取。

有時不會套用覆蓋率，輸出會說明原因：所有測試都會執行。這發生在沒有近期基準線時，或是當你的其中一個 [已追蹤檔案](#tracked-files) 變更，或是當 Tuist 沒有檢出提交的檔案或用來比較的基準線時（`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: coverage-based test selection not applied: tracked_file_changed (mix.lock), so every test runs.
```

如果變更的檔案沒有任何測試的覆蓋率包含，也沒有任何模式追蹤，則不會選取任何測試。選取作業永遠不會導致執行失敗：如果無法連線到 Tuist，所有測試都會執行，並附上警告。

測試執行的 **選擇性測試** 分頁會顯示每個測試的決定與原因、變更的檔案，以及在其 **設定** 分頁中顯示該執行所使用的每個已追蹤檔案模式。

> [!NOTE]
> **限制**
>
> 覆蓋率只能看見測試執行的程式碼：若測試的實際輸入是 fixtures、資料庫、網路或環境，即使沒有任何被覆蓋的程式碼變更，測試也可能失敗，這就是為什麼在預設分支上執行完整測試非常重要。

> [!TIP]
> **測試覆蓋率**
>
> 選擇性執行會排除其跳過的測試。Tuist 的<.localized_link href="/guides/features/test-code-coverage/elixir">程式碼覆蓋率</.localized_link>會改為從先前的執行繼承這些測試的覆蓋率，因此該提交的覆蓋率數據會保持完整。
