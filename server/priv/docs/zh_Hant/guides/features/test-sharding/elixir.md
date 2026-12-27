---
{
  "title": "Elixir 測試分片",
  "titleTemplate": ":title · 測試分片 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 測試分片將 Elixir 專案的測試分散至多個 CI 執行器。"
}
---
# Elixir 測試分片 {#elixir-test-sharding}

Tuist Hex 套件內建支援 Elixir 專案的測試分片功能。它使用 Tuist 伺服器根據歷史執行時間資料建立平衡的分片計畫，並只編譯一次專案，讓每個執行器都能直接執行測試。

> [!IMPORTANT]
> **前置需求**
>
> - 在設定 CI 分片作業前，請完成<.localized_link href="/guides/get-started/elixir-project">共用 Elixir 設定</.localized_link>。

## 運作方式 {#how-it-works}

測試分片遵循兩階段工作流程：

1. **建置階段：** Tuist 會為測試編譯專案、列舉測試檔案，並建立 **分片計畫** 於伺服器上。伺服器會使用過去 30 天的歷史測試時間資料，將測試分散至各分片，使每個分片花費的時間大致相同。建置階段會上傳建置產物並輸出 **分片矩陣** 供 CI 系統用來產生平行執行器。
2. **測試階段：** 每個 CI 執行器會接收 **分片索引**, ，下載建置產物，並僅執行指派給該分片的測試。

> [!NOTE]
> 在已註冊的 Tuist Linux 執行器上，分片建置可以使用本機產物儲存空間。所有消耗此建置的分片必須在同一站點的已註冊執行器上執行；將工作流程移至其他執行器時，請停用本機儲存空間並重新執行建置。

測試會以檔案為單位進行分散：同一檔案中的所有測試都會在同一分片上執行。Tuist 尚未見過的測試會獲得預估值，因此專案初期的計畫平衡度會低於後期。

## 建置階段 {#build-phase}

使用 `tuist.test.build` 工作準備測試分片：

```sh
MIX_ENV=test mix compile --warnings-as-errors
MIX_ENV=test mix tuist.test.build --shard-max 5
```

在叫用
分片工作前，透過共用設定安裝的別名進行編譯。在冷卻簽出時，Mix 會在探索
`tuist.test.build` 時編譯相依性，此時 Tuist 的相依性快取尚未有機會還原它們。
明確的編譯會與分片工作在相同的測試環境中執行。

此工作會：
1. 在測試環境中編譯專案
2. 使用歷史時間資料在 Tuist 伺服器上建立分片計畫
3. 上傳建置產物，使分片無需再次編譯
4. 為 CI 系統輸出分片矩陣

### 建置選項 {#build-options}

| 選項 | 說明 |
|--------|-------------|
| `--shard-max <N>` | 最大分片數（預設：2） |
| `--shard-min <N>` | 最小分片數 |
| `--shard-total <N>` | 確切分片數，而非範圍 |
| `--shard-max-duration <MS>` | 每個分片的目標最大執行時間（毫秒） |
| `--shard-reference <REF>` | 分片用來尋找計畫的名稱 |
| `--no-upload` | 規劃分片而不上傳建置產物；每個分片隨後會自行編譯 |

所有其他引數都會轉發至 `mix compile`.

分片參考會自動從 CI 環境變數 (`GITHUB_RUN_ID`, `CI_PIPELINE_ID`, `CIRCLE_WORKFLOW_ID`, `BUILDKITE_BUILD_ID`) 衍生，或可透過 `TUIST_SHARD_REFERENCE` 環境變數明確設定。在這些提供者之外，你必須將其設定為建置階段與同一次管線執行中所有分片共用的值。在 GitHub Actions 上，參考也包含執行嘗試次數：當僅重新執行失敗的作業時，請傳遞原始建置作業的參考，而不是在分片作業中衍生新的參考。

## 測試階段 {#test-phase}

當設定 `TUIST_SHARD_INDEX` 時，套件會從伺服器擷取分片指派、下載建置產物，並僅執行指派的測試檔案而不進行編譯。在冷啟動的執行器上，請在叫用工作前啟動 SDK 並載入其路徑：

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix do deps.compile tuist_ex --include-children + deps.loadpaths --no-compile --no-deps-check + tuist.test
```

在 Mix 的工作處理程序中編譯 SDK 並不會將其載入父處理程序。明確的 `deps.loadpaths` 步驟可防止工作探索在下載建置產物前編譯剩餘的相依性。這種單一指令形式可保留專案的測試準備別名。如果其設定指令會觸發編譯，請使用下方的獨立設定序列。

你傳入的任何測試檔案或目錄都會進一步縮小分片範圍：僅有同時存在於分片和你選擇範圍內的檔案才會執行。如果分片最終沒有測試，則會成功結束。

所有分片的結果會以單一測試執行的形式顯示在儀表板上，且其 **分片** 區段會顯示每個分片所花費的時間。

如果設定必須在測試前執行，請先下載建置產物而不啟動應用程式：

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix do deps.compile tuist_ex --include-children + deps.loadpaths --no-compile --no-deps-check + tuist.test --prepare-only
```

在停用編譯的獨立處理程序中執行設定。例如，Ecto 專案可以使用以下方式建立並遷移其資料庫：

```sh
MIX_ENV=test mix run --no-start --no-compile --no-deps-check -e 'Mix.Tasks.Ecto.Create.run([]); Mix.Tasks.Ecto.Migrate.run([])'
```

將任何其他專案特定的準備工作保留在此階段。你的編譯別名在執行啟動工作前也必須遵守 `--no-compile`：Mix 只會將旗標轉發至清單別名的最後一個工作，因此較早的無條件 `deps.compile` 仍會執行。請參閱 <.localized_link href="/guides/features/cache/elixir-advanced#manual-compile-integration">手動編譯整合</.localized_link> 中的受保護別名。.

然後在執行分片前，無需編譯即可載入還原的 SDK。這也能防止工作探索在路徑相依性的原始碼比下載的建置產物新時對其進行編譯：

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix do deps.loadpaths --no-compile --no-deps-check + tuist.test --no-download
```

這兩個指令需要相同的分片參考。`--prepare-only` 需要已上傳的建置產物，如果準備好的應用程式產物遺失，`--no-download` 將會失敗。`--no-download` 會明確跳過專案的測試準備別名（包括重試時），並在跳過設定步驟時列印通知。一般執行會保留其別名，即使你轉發 `--no-compile --no-deps-check` 也是如此。將資料庫遷移保留在獨立的處理程序中，也能避免遷移迴歸測試自行載入這些模組時出現模組重新定義警告。

測試不同環境時，請傳遞穩定的 `--scheme` 標籤，例如 `--scheme clickhouse-current` 或 `--scheme clickhouse-floor`。具有不同標籤的結果不會被視為相同設定的不穩定測試重新執行。

### 分片所需項目 {#what-the-shards-need}

上傳的建置產物為 `_build/test` 目錄。每個分片執行器仍需要：
- 與建置階段相同的程式碼簽出
- 相同的 Elixir 和 Erlang/OTP 版本
- 來自 `mix deps.get` 的相依性來源

目前不支援從 umbrella 專案的根目錄進行分片。請在其中一個應用程式內執行這兩個階段。

## 持續整合 {#continuous-integration}

### GitHub Actions {#github-actions}

在 GitHub Actions 上，建置階段會將分片索引寫入其步驟的 `matrix` 輸出。使用矩陣策略平行執行分片：

```yaml
name: Tests
on: [pull_request]

env:
  MIX_ENV: test
  TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}

jobs:
  build:
    name: Build test shards
    runs-on: ubuntu-latest
    outputs:
      matrix: ${{ steps.build.outputs.matrix }}
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          elixir-version: '1.18'
          otp-version: '27'
      - run: mix deps.get
      - run: mix compile --warnings-as-errors
      - id: build
        run: mix tuist.test.build --shard-max 5

  test:
    name: "Shard #${{ matrix.shard }}"
    needs: build
    runs-on: ubuntu-latest
    strategy:
      fail-fast: false
      matrix:
        shard: ${{ fromJson(needs.build.outputs.matrix).shard }}
    env:
      TUIST_SHARD_INDEX: ${{ matrix.shard }}
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          elixir-version: '1.18'
          otp-version: '27'
      - run: mix deps.get
      - run: mix do deps.compile tuist_ex --include-children + deps.loadpaths --no-compile --no-deps-check + tuist.test --prepare-only
      # Ecto example: keep all project-specific test preparation here.
      # The project's compile alias must honor --no-compile (see above).
      - run: mix run --no-start --no-compile --no-deps-check -e 'Mix.Tasks.Ecto.Create.run([]); Mix.Tasks.Ecto.Migrate.run([])'
      - run: mix do deps.loadpaths --no-compile --no-deps-check + tuist.test --no-download
```

### 其他提供者 {#other-providers}

在 GitHub Actions 之外，建置階段會將計畫寫入 `.tuist-shard-matrix.json`:

```json
{
  "reference": "gitlab-1234",
  "shard_count": 2,
  "shards": [
    {
      "index": 0,
      "test_targets": ["MyApp.AccountsTest", "MyApp.CheckoutTest"],
      "estimated_duration_ms": 41000
    },
    {
      "index": 1,
      "test_targets": ["MyAppWeb.PageControllerTest"],
      "estimated_duration_ms": 39500
    }
  ]
}
```

使用 `shard_count` 設定平行作業，並為每個作業指派 `TUIST_SHARD_INDEX`，範圍從 `0` 到 `shard_count - 1`。在 Tuist 無法自動衍生參考的提供者上，也請為每個作業指定相同的 `TUIST_SHARD_REFERENCE`.
