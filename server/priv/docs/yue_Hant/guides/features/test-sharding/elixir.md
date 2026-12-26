---
{
  "title": "Elixir 測試分片",
  "titleTemplate": ":title · 測試分片 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 測試分片功能，將你 Elixir 專案嘅測試分佈到多個 CI runner 上執行。"
}
---
# Elixir 測試分片 {#elixir-test-sharding}

Tuist Hex 套件內建咗對 Elixir 專案測試分片嘅支援。佢會利用 Tuist 伺服器，根據歷史執行時間數據建立平衡嘅分片計劃，並且只編譯你嘅專案一次，等每個 runner 都可以直接開始執行測試。

> [!IMPORTANT]
> **先決條件**
>
> - 喺設定 CI 分片工作之前，請先完成<.localized_link href="/guides/get-started/elixir-project">共用 Elixir 設定</.localized_link>

## 運作原理 {#how-it-works}

測試分片採用兩階段工作流程：

1. **建構階段：** Tuist 會為測試編譯你嘅專案、列舉測試檔案，並建立 **分片計劃** 到伺服器。伺服器會使用過去 30 日嘅歷史測試時間數據，將測試分佈到各個分片，令每個分片嘅執行時間大致相同。建構階段會上傳建構結果並輸出 **分片矩陣** ，你嘅 CI 系統會用佢嚟啟動平行 runner。
2. **測試階段：** 每個 CI runner 會收到一個 **分片索引**, 、下載建構結果，並只執行分配給該分片嘅測試。

> [!NOTE]
> 喺已註冊嘅 Tuist Linux runner 上，分片建構可以使用本機產物儲存。所有使用此建構嘅分片必須喺同一站點嘅已註冊 runner 上執行；將工作流程移至其他 runner 時，請停用本機儲存並重新執行建構。

測試會按檔案分佈：同一檔案內嘅所有測試都會喺同一個分片上執行。Tuist 未曾見過嘅測試會獲得估算值，因此專案最初嘅計劃會比後期嘅計劃較不平衡。

## 建構階段 {#build-phase}

使用 `tuist.test.build` 工作準備測試分片：

```sh
MIX_ENV=test mix compile --warnings-as-errors
MIX_ENV=test mix tuist.test.build --shard-max 5
```

喺呼叫
分片工作之前，請透過共用設定安裝嘅別名進行編譯。喺全新 checkout 時，Mix 可能會喺探索
`tuist.test.build` 時編譯依賴項，而 Tuist 嘅依賴快取仲未來得及還原佢哋。
明確嘅編譯會喺同分片工作相同嘅測試環境中執行。

此工作會：
1. 喺測試環境中編譯專案
2. 使用歷史時間數據喺 Tuist 伺服器上建立分片計劃
3. 上傳建構結果，令分片唔使再次編譯
4. 為你嘅 CI 系統輸出分片矩陣

### 建構選項 {#build-options}

| 選項 | 描述 |
|--------|-------------|
| `--shard-max <N>` | 分片最大數量（預設：2） |
| `--shard-min <N>` | 分片最小數量 |
| `--shard-total <N>` | 分片確實數量，而非範圍 |
| `--shard-max-duration <MS>` | 每個分片嘅目標最大執行時間（毫秒） |
| `--shard-reference <REF>` | 分片用嚟搵計劃嘅名稱 |
| `--no-upload` | 無需上傳 build 即可規劃 shards；每個 shard 其後會自行編譯 |

所有其他參數都會轉發至 `mix compile`.

shard 參考會自動從 CI 環境變數 (`GITHUB_RUN_ID`, `CI_PIPELINE_ID`, `CIRCLE_WORKFLOW_ID`, `BUILDKITE_BUILD_ID`) 衍生，或者可以透過 `TUIST_SHARD_REFERENCE` 環境變數明確設定。喺呢啲供應商之外，你必須自行設定，確保 build 階段同一次 pipeline 執行嘅所有 shards 共用同一個值。喺 GitHub Actions 上，參考亦包括執行嘗試次數：當只係重跑失敗嘅 jobs 時，請傳遞原本 build job 嘅參考，而唔係喺 shard jobs 入面衍生新嘅參考。

## 測試階段 {#test-phase}

當設定咗 `TUIST_SHARD_INDEX` 時，套件會從伺服器獲取 shard 分配、下載 build，並只係執行分配嘅測試檔案而唔會進行編譯。喺冷啟動 runner 上，請喺調用 task 之前 bootstrap SDK 並載入其路徑：

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix do deps.compile tuist_ex --include-children + deps.loadpaths --no-compile --no-deps-check + tuist.test
```

喺 Mix 嘅 worker processes 入面編譯 SDK 唔會喺 parent process 載入佢。明確嘅 `deps.loadpaths` 步驟可以防止 task 發現喺下載 build 之前編譯剩餘嘅依賴。呢種單一指令形式保留咗你專案嘅測試準備 alias。如果佢嘅 setup 指令觸發咗編譯，請使用下面獨立嘅 setup 序列。

你傳遞嘅任何測試檔案或目錄都會進一步收窄 shard 範圍：只有同時存在於 shard 同你選擇範圍內嘅檔案先會執行。如果 shard 最後冇任何測試，亦會成功結束。

所有 shards 嘅結果會作為單一測試執行顯示喺 dashboard 上，而佢嘅 **Shards** 部分會顯示每個 shard 嘅所需時間。

如果 setup 必須喺測試前執行，請先下載 build 而唔好啟動應用程式：

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix do deps.compile tuist_ex --include-children + deps.loadpaths --no-compile --no-deps-check + tuist.test --prepare-only
```

喺獨立嘅 process 入面執行 setup 並停用編譯。例如，Ecto 專案可以使用以下指令建立同遷移資料庫：

```sh
MIX_ENV=test mix run --no-start --no-compile --no-deps-check -e 'Mix.Tasks.Ecto.Create.run([]); Mix.Tasks.Ecto.Migrate.run([])'
```

將其他專案專屬嘅準備工作保留喺呢個階段。你嘅 compile alias 亦必須喺進行 bootstrap 工作前遵守 `--no-compile`：Mix 只會將 flags 轉發俾 list alias 嘅最後一個 task，所以較早嘅無條件 `deps.compile` 仍然會執行。請參閱 <.localized_link href="/guides/features/cache/elixir-advanced#manual-compile-integration">手動編譯整合</.localized_link> 入面受保護嘅 alias.

然後喺執行 shard 之前，無需編譯即可載入已恢復嘅 SDK。這亦可以防止 task 發現喺 source 新過下載嘅 build 時編譯 path dependency：

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix do deps.loadpaths --no-compile --no-deps-check + tuist.test --no-download
```

兩個指令都需要相同嘅 shard 參考。`--prepare-only` 需要已上傳嘅 build，如果準備好嘅應用程式 artifact 缺失，`--no-download` 就會失敗。`--no-download` 會明確跳過你專案嘅測試準備 alias，包括重試時，並喺跳過 setup 步驟時印出通知。一般執行會保留佢哋嘅 aliases，即使你轉發 `--no-compile --no-deps-check`。將資料庫遷移保留喺獨立嘅 process 亦可以避免當遷移回歸測試自己載入嗰啲 modules 時出現 module 重新定義警告。

測試唔同環境時，請傳遞穩定嘅 `--scheme` 標籤，例如 `--scheme clickhouse-current` 或 `--scheme clickhouse-floor`。帶有唔同標籤嘅結果唔會被視為同一設定嘅不穩定重跑。

### Shards 嘅需求 {#what-the-shards-need}

上傳嘅 build 係 `_build/test` 目錄。每個 shard runner 仍然需要：
- 同 build 階段相同嘅 checkout
- 相同嘅 Elixir 同 Erlang/OTP 版本
- 依賴來源，來自 `mix deps.get`

暫時唔支援從 umbrella 專案嘅 root 進行 sharding。請喺其中一個應用程式入面執行兩個階段。

## 持續整合 {#continuous-integration}

### GitHub Actions {#github-actions}

喺 GitHub Actions 上，build 階段會將 shard indexes 寫入佢 step 嘅 `matrix` 輸出。使用 matrix 策略平行執行 shards：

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

### 其他供應商 {#other-providers}

喺 GitHub Actions 之外，build 階段會將計劃寫入 `.tuist-shard-matrix.json`:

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

使用 `shard_count` 設定你嘅平行 jobs，並為每個 job 分配 `TUIST_SHARD_INDEX`，範圍由 `0` 到 `shard_count - 1`。喺 Tuist 唔會自動衍生參考嘅供應商上，亦要為每個 job 設定相同嘅 `TUIST_SHARD_REFERENCE`.
