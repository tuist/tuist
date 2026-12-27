---
{
  "title": "Elixir",
  "titleTemplate": ":title · 選擇性測試 · 功能 · 指南 · Tuist",
  "description": "喺 Elixir 專案入面，利用之前 mix test --cover 執行時每個測試跑過嘅程式碼，跳過你嘅改動影響唔到嘅測試。"
}
---
# Elixir 嘅選擇性測試 {#selective-testing-for-elixir}

個 Hex package 可以跳過你嘅改動影響唔到嘅測試。喺 `mix test` 執行之前，佢會根據之前每次執行時每個測試所覆蓋嘅程式碼，向 Tuist 查詢自上次完整執行以嚟，你嘅改動可以影響到邊啲測試，然後只係執行嗰啲測試。

## 要求 {#requirements}

- 將 `mix test` 透過 package 路由嘅<.localized_link href="/guides/get-started/elixir-project">共用 Elixir 設定</.localized_link>
- <.localized_link href="/guides/features/test-code-coverage/elixir">程式碼覆蓋率</.localized_link>喺你嘅 CI run 中，配合 `--cover` 或 `coverage: [enabled: true]` 使用：執行所有測試嘅 run 亦會記錄每個測試執行咗邊啲程式碼，呢個就係每次 run 用作選擇嘅依據
- 你嘅專案放置喺 Git 儲存庫入面
- **足夠頻密嘅完整測試執行。** 執行所有測試嘅 run 會成為基準，而選擇性 run 會同其 commit 歷史中最近嘅一次作比較。使用 Hex package 1.8.0 或之後版本，你專案嘅<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>會決定邊啲 CI run 係基準：預設情況下，係你預設分支上嘅每次 run。如果係較舊版本，就請按照 [自行執行所有測試](#running-every-test-yourself) 所描述嘅去做。

## 設定 {#setup}

喺你 `mix.exs` 嘅 `tuist` 選項中設定覆蓋率策略並開啟覆蓋率:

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

然後執行你嘅測試：

```sh
mix test
```

本機嘅 `mix test` 會執行所有測試，同冇用 Tuist 嘅時候一樣。如果本機都想進行選擇性測試，請設定 `local: true`:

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

`TUIST_TEST_SELECTIVE_TESTING_LOCAL=1` 會為單次執行開啟本機選擇性測試，而 `TUIST_TEST_SELECTIVE_TESTING_LOCAL=0` 會將其關閉，無論專案設定如何。跳過測試嘅執行會喺輸出中顯示跳過咗幾多個測試。

### CI 上嘅分支規則 {#branch-rules-on-ci}

喺 CI 上，你專案嘅<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>會決定每次 run 係選擇性執行定係執行所有測試，以及會否記錄每個測試執行咗啲乜，令同一個 `mix test` 可以喺每個分支運作。預設情況下，預設分支上嘅 run 會執行所有測試，並喺需要更新證據時記錄每個測試嘅執行內容，而其他所有分支則進行選擇。你可以喺 **專案設定 → 測試選擇** 嘅儀表板更改。<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>入面有直接 push 到預設分支嘅團隊、發布分支同 merge queue 嘅例子。

呢啲規則需要 Hex package 1.8.0 或之後版本。如果係較舊版本，CI 上嘅每次 run 都會進行選擇，所以請按照 [自行執行所有測試](#running-every-test-yourself) 所描述嘅去做。

### 追蹤檔案 {#tracked-files}

有啲檔案會影響測試但唔會顯示喺覆蓋率入面，例如測試讀取嘅 fixture。修改追蹤檔案會執行所有測試。Tuist 預設會追蹤呢啲檔案，無論喺儲存庫嘅邊個深度：

- `mix.exs` 同 `mix.lock`
- `config/**` 同 `test_helper.exs`
- `priv/repo/migrations/**`，因為 migration 會更改每個資料庫測試所針對嘅 schema
- `.tool-versions`, `mise.toml` 同 `.mise.toml`

喺 `tracked_files` 入面加入你自己嘅設定，作為相對於你 `mix.exs` 嘅 glob。以 `!` 開頭嘅模式會排除檔案，包括 Tuist 預設追蹤嘅檔案：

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
> **預設設定喺任何位置都匹配，你嘅模式則喺你嘅專案入面匹配**
>
> - **Tuist 嘅預設值** 喺儲存庫任何深度配對：`**/mix.lock` 會配對你專案嘅 `mix.lock`、上面任何目錄嘅，同埋儲存庫入面所有其他專案嘅。
> - **你嘅模式**, 包括排除項，都相對於你 `mix.exs` 所在嘅目錄。喺位於 `server/` 嘅專案入面, `test/fixtures/**` 會追蹤 `server/test/fixtures/**`，而 `!**/mise.toml` 只會停止追蹤 `server/` 下嘅 `mise.toml` 檔案。
>
> 所以排除項無法阻止另一個專案嘅檔案匹配預設值。請使用 [覆蓋率路徑](#monorepos) 嚟處理。

### Monorepos {#monorepos}

預設追蹤檔案會喺任何深度匹配，所以喺儲存咗其他專案嘅儲存庫入面，修改另一個專案嘅 `mix.lock` 或 `mise.toml` 會執行你所有嘅測試。請使用<.localized_link href="/guides/features/test-code-coverage/elixir#coverage-paths">覆蓋率路徑</.localized_link>指定屬於你專案嘅檔案:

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

Tuist 會分兩步套用：

1. **首先處理路徑。** 喺你嘅路徑之外嘅已修改檔案會被忽略：佢哋唔會選擇任何測試，亦都唔會觸發執行所有測試。
2. **然後處理剩餘嘅追蹤檔案。** 追蹤檔案模式（包括 Tuist 嘅預設值）會同剩餘嘅已修改檔案進行匹配。

`paths` 唔會關閉任何預設值；佢決定預設值睇到邊啲檔案。對於 `server/` 入面有 `paths: ["**"]` 嘅專案，改動 `atlas/mise.toml` 會喺第一步被剔除，而改動 `server/mise.toml` 仍然會配對預設嘅 `**/mise.toml` 並執行所有測試。要停止追蹤你自己嘅某個檔案，可以加個 `!` pattern 落 [`tracked_files`](#tracked-files).

repository 入面 path dependencies 嘅 `lib` 同 `priv` 目錄會自動加入你嘅 paths。如果測試執行嘅程式碼喺你嘅 paths 之外，當嗰段程式碼改動時就唔會被選中，所以請列出你啲測試會行嘅共享程式碼。如果冇 `paths`，成個 repository 都會計算喺內。

### 自行執行所有測試 {#running-every-test-yourself}

> [!WARNING]
> **呢啲設定會覆蓋分支規則**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE` 同 `coverage` 入面嘅 `scope` 會優先於你專案嘅分支規則決定。如果你用緊忽略呢啲規則嘅 1.8.0 之前版本嘅 Hex package，或者想刻意令某個 job 有唔同嘅行為，就可以用呢啲設定。

使用 `TUIST_TEST_SELECTIVE_TESTING=0` 可以為需要執行所有測試嘅執行關閉選擇性測試，例如你預設分支嘅 CI 作業.

#### 記錄每個測試執行咗啲咩 {#recording-what-each-test-executed}

Tuist 會根據每個測試執行咗邊啲程式碼來進行選擇，只有覆蓋率範圍限定為測試嘅 run 先會記錄。如果你冇自己設定範圍，分支規則會代為選擇。如果係較舊版本嘅 Hex package，喺設定咗覆蓋率策略時，預設會將覆蓋率範圍限定為測試，即使係關閉選擇嘅 run 都係咁。將範圍限定為 run 就可以只報告該 run 嘅覆蓋率：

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

記錄會逐個執行你嘅測試模組，所以除非你將佢分片，否則進行記錄嘅 run 會需時較長；而將範圍限定為 run 嘅設定就可以保持你測試套件嘅並發性。`TUIST_TEST_COVERAGE` (`1`/`0`）會開啟或關閉覆蓋率，而 `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`）會為單次執行設定範圍，無論設定點講，所以你嘅 CI 可以只喺預設分支進行記錄：

| 執行做啲咩 | 指令 |
| --- | --- |
| 執行每個測試並記錄每個測試執行咗啲咩（預設分支） | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| 執行每個測試並報告覆蓋率 | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| 進行選擇、報告覆蓋率並記錄每個測試執行咗啲咩 | `TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| 進行選擇並報告覆蓋率 | `TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| 進行選擇，唔包含覆蓋率 | `TUIST_TEST_COVERAGE=0 mix test` |

呢啲指令假設你嘅設定已開啟覆蓋率（`coverage: [enabled: true]`，或者傳遞 `--cover`）；明確傳遞 `--cover` 一定會收集覆蓋率。

進行選擇但唔進行記錄嘅執行會喺輸出中說明。佢唔會更新 Tuist 用嚟選擇嘅依據：佢通過嘅測試下次會根據相同嘅記錄再次決定，而自上次記錄執行以來新增嘅測試則一定會執行。冇覆蓋率嘅執行喺測試失敗時亦唔會為之後嘅選擇留下任何痕跡。請喺預設分支保留記錄執行：佢哋會更新記錄並捕捉選擇時遺漏嘅內容。

## 運作原理 {#how-it-works}

每次 `mix test` 執行都會喺執行測試前詢問 Tuist 你嘅改動會影響邊啲測試，並印出佢嘅決定：

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 modules: MyApp.BillingTest, MyApp.MailerTest
```

- 冇選中任何測試嘅測試模組會喺執行時被排除。喺其他模組入面，Tuist 冇選中嘅測試會透過 filters 排除。
- 新測試、上次失敗嘅測試、改動咗嘅測試檔案入面嘅測試，同埋冇記錄覆蓋率嘅測試，都會永遠執行。
- 配合<.localized_link href="/guides/features/test-sharding/elixir">測試分片</.localized_link>, `mix tuist.test.build` 只會選擇一次並只計劃選中嘅測試，每個 shard 都只會執行嗰啲測試。
- 被隔離嘅測試會好似之前咁繼續被跳過。
- Umbrella roots 唔會被選中：請喺每個 application 入面執行選擇。

有時覆蓋率唔會被套用，輸出會說明原因：所有測試都會執行。呢種情況發生喺冇最近嘅 baseline 時，或者當你其中一個 [被追蹤嘅檔案](#tracked-files) 改動咗，或者當 Tuist 冇 checkout 咗嘅 commit 嘅檔案或者 baseline 嚟比較佢哋（`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: coverage-based test selection not applied: tracked_file_changed (mix.lock), so every test runs.
```

如果改動咗嘅檔案冇被任何測試嘅覆蓋率包含，亦冇 pattern 追蹤佢，就唔會選擇任何測試。選擇過程永遠唔會導致你嘅執行失敗：如果聯絡唔到 Tuist，所有測試都會執行，並附帶警告。

測試執行嘅 **選擇性測試** 分頁喺 dashboard 顯示每個測試嘅決定同原因、改動咗嘅檔案，同埋喺佢嘅 **設定** 分頁入面顯示該次執行用過嘅所有被追蹤檔案 pattern。

> [!NOTE]
> **限制**
>
> 覆蓋率只睇到測試執行嘅程式碼：如果測試嘅真實輸入係 fixtures、資料庫、網絡或環境，即使冇任何被覆蓋嘅程式碼改動，測試都可能失敗，呢個就係點解喺 default branch 進行完整執行咁重要。

> [!TIP]
> **測試覆蓋率**
>
> 選擇性執行會排除佢跳過嘅測試。Tuist 嘅<.localized_link href="/guides/features/test-code-coverage/elixir">程式碼覆蓋率</.localized_link>會改為從之前嘅執行繼承佢哋嘅覆蓋率，令該 commit 嘅數值保持完整。
