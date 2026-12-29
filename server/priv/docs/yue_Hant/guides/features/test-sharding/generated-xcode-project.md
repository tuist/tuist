---
{
  "title": "生成的 Xcode 專案",
  "titleTemplate": ":title · 測試分片 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist Test Sharding 將 Tuist 生成的 Xcode 專案入面嘅測試分配畀多個 CI runner。"
}
---
# 生成的 Xcode 專案 {#generated-xcode-project-test-sharding}

生成專案嘅測試分片喺 build 同 test 階段都會使用 `tuist test`。

## 運作原理 {#how-it-works}

測試分片採用兩階段工作流程：

1. **Build 階段：** Tuist 會從已 build 嘅 `.xctestrun` 檔案讀取測試模組，並建立一個 **分片計劃** 喺 server 上。Server 會使用過去 30 日嘅歷史測試時間數據，將測試分配畀各個 shard，令每個 shard 嘅執行時間大致相同。Build 階段會輸出一個 **分片矩陣** 畀你嘅 CI 系統用嚟啟動平行 runner。
2. **Test 階段：** 每個 CI runner 會收到一個 **分片索引** 同埋準確嘅 **分片計劃識別碼**, 然後執行該計劃嘅測試選擇。

使用 `--shard-granularity suite` 時，伺服器會採用你嘅分支近期 CI 執行所回報嘅測試套件，對應目前 `.xctestrun` 中嘅每個模組；若模組欠缺分支歷史記錄，則會回退至專案嘅預設分支。合併多次執行可保留分片或選擇性執行喺最新報告中未有包含嘅測試套件。伺服器會根據你嘅分支過去 30 日嘅 CI 執行記錄估算每個套件嘅執行時間，其次參考預設分支嘅記錄；若兩者皆無記錄，則參考所有分支嘅執行記錄。因此，若某分支拆分或加快咗某個套件，喺首次執行後就會根據該分支自身嘅時間進行規劃。

Tuist 會將呢啲已知嘅 suite 平衡分配至請求嘅 shard 數量，並將最後一個 shard 用作 catch-all。例如，`--shard-total 5` 會產生 `0` 至 `4` 嘅 shard index，其中 shard index `4` 作為 catch-all。一般 shard 會使用 `-only-testing` 執行分配畀佢哋嘅 suite。最後一個 shard 會喺冇 `-only-testing` 嘅情況下執行，並為分配畀早期 shard 嘅每個 suite 傳遞 `-skip-testing`，因此佢亦會執行新加入嘅 suite、重新命名嘅 suite，或者歷史庫存中缺失嘅 suite。Module granularity 唔需要 catch-all，因為 `.xctestrun` 檔案已經提供咗模組清單。

## Build 階段 {#build-phase}

生成你嘅專案、build 你嘅測試，並建立分片計劃：

```sh
tuist test --build-only --shard-total 5
```

`--build-only` flag 指示 Tuist build 測試而唔好執行佢哋。如果你傳遞 shard planning flags (`--shard-min`/`--shard-max`/`--shard-total`) 而冇 `--build-only`.

呢個指令會：
1. 從你嘅 manifest 生成 Xcode 專案
2. Build 你嘅測試
3. 使用歷史時間數據喺 Tuist server 上建立分片計劃
4. 上傳 `.xctestproducts` bundle 或寫入 shard archive 供 shard runner 使用
5. 為你嘅 CI 系統輸出分片矩陣
6. 保留<.localized_link href="/guides/features/selective-testing">選擇性測試</.localized_link>圖（如適用），令 shard runner 唔使重新生成專案

<!-- @snippet: ./_xcode-build-options -->

## Test 階段 {#test-phase}

每個 shard runner 執行分配畀佢嘅測試：

```sh
tuist test --without-building
```

`--without-building` flag 指示 Tuist 使用之前 build 好嘅產品嚟執行測試，而唔係重新 build。如果 `TUIST_SHARD_INDEX` / `--shard-index` 被設定而冇 `--without-building`.

<!-- @snippet: ./_xcode-test-options -->

> [!TIP]
> **選擇性測試**
>
> 測試分片可以同<.localized_link href="/guides/features/selective-testing">選擇性測試</.localized_link>無縫配合。選擇性測試圖會喺 build 階段被保留，並為每個 shard 還原，令 runner 唔使重新生成專案。

## 持續整合 {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

### GitHub Actions {#github-actions}

使用 matrix strategy 平行執行 shard：

```yaml
name: Tests
on: [pull_request]

jobs:
  build:
    name: Build test shards
    runs-on: macos-latest
    outputs:
      matrix: ${{ steps.build.outputs.matrix }}
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist auth login
      - id: build
        run: tuist test --build-only --shard-total 5

  test:
    name: "Shard #${{ matrix.shard }}"
    needs: build
    if: toJSON(fromJSON(needs.build.outputs.matrix).shard) != '[]'
    runs-on: macos-latest
    strategy:
      fail-fast: false
      matrix: ${{ fromJson(needs.build.outputs.matrix) }}
    env:
      TUIST_SHARD_INDEX: ${{ matrix.shard }}
      TUIST_SHARD_PLAN_ID: ${{ matrix.shard_plan_id }}
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist auth login
      - run: tuist test --without-building
```

### GitLab CI {#gitlab-ci}

Tuist 會產生一個 `.tuist-shard-child-pipeline.yml`，你可以將佢觸發為一個 [子流水線](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines)。定義一個 `.tuist-shard` 範本 job，等產生嘅 shard job 繼承：

```yaml
# .gitlab-ci.yml
stages:
  - build
  - test

build-shards:
  stage: build
  tags: [macos]
  script:
    - tuist auth login
    - tuist test --build-only --shard-total 5
  artifacts:
    paths:
      - .tuist-shard-child-pipeline.yml

test-shards:
  stage: test
  needs: [build-shards]
  trigger:
    include:
      - artifact: .tuist-shard-child-pipeline.yml
        job: build-shards
    strategy: depend
```

```yaml
# .gitlab/shard-template.yml
.tuist-shard:
  tags: [macos]
  script:
    - tuist auth login
    - tuist test --without-building
```

### CircleCI {#circleci}

Tuist 會產生一個帶有參數嘅 `.tuist-shard-continuation.json`，用喺 [continuation orb](https://circleci.com/developer/orbs/orb/circleci/continuation)。`shard-plan-id` 參數必須喺你嘅延續設定中宣告：

```yaml
# .circleci/config.yml
version: 2.1
setup: true

orbs:
  continuation: circleci/continuation@1

jobs:
  build-shards:
    macos:
      xcode: "16.0"
    steps:
      - checkout
      - run:
          name: Build and plan shards
          command: |
            tuist auth login
            tuist test --build-only --shard-total 5
      - continuation/continue:
          configuration_path: .circleci/continue-config.yml
          parameters: .tuist-shard-continuation.json

workflows:
  setup:
    jobs:
      - build-shards
```

```yaml
# .circleci/continue-config.yml
version: 2.1

parameters:
  shard-indices:
    type: string
    default: ""
  shard-count:
    type: integer
    default: 0
  shard-plan-id:
    type: string
    default: ""

jobs:
  test-shard:
    macos:
      xcode: "16.0"
    parameters:
      shard-index:
        type: integer
    steps:
      - checkout
      - run:
          name: Run shard
          command: |
            export TUIST_SHARD_INDEX=<< parameters.shard-index >>
            export TUIST_SHARD_PLAN_ID=<< pipeline.parameters.shard-plan-id >>
            tuist auth login
            tuist test --without-building

workflows:
  test:
    jobs:
      - test-shard:
          matrix:
            parameters:
              shard-index: [<< pipeline.parameters.shard-indices >>]
```

### Buildkite {#buildkite}

Tuist 會產生一個 `.tuist-shard-pipeline.yml`，每個 shard 有一個 step。用 `buildkite-agent pipeline upload` 上傳佢:

```yaml
# pipeline.yml
steps:
  - label: "Build test shards"
    command: |
      tuist auth login
      tuist test --build-only --shard-total 5
      buildkite-agent pipeline upload .tuist-shard-pipeline.yml
    agents:
      queue: macos
```

每個產生嘅 step 都會喺環境變數中設定 `TUIST_SHARD_INDEX` 同 `TUIST_SHARD_PLAN_ID`。用共用 script 將測試指令加到每個 shard step：

```bash
# .buildkite/shard-step.sh
#!/bin/bash
tuist auth login
tuist test --without-building
```

### Codemagic {#codemagic}

Codemagic 唔支援動態 matrix job，所以要為每個 shard 定義獨立嘅 workflow。Tuist 會將 `TUIST_SHARD_MATRIX` 同 `TUIST_SHARD_COUNT` 寫入 `CM_ENV` 檔案，供 build workflow 使用。Codemagic 嘅 `CM_ENV` 係 workflow 範圍內有效，所以確實嘅 shard plan 識別碼唔會跨 workflow 邊界；測試 workflow 會改用基於參考嘅 shard 查找：

```yaml
# codemagic.yaml
workflows:
  build-shards:
    name: Build test shards
    instance_type: mac_mini_m2
    environment:
      xcode: latest
    scripts:
      - name: Build and plan shards
        script: |
          tuist auth login
          tuist test --build-only --shard-total 5

  test-shard-0: &shard-workflow
    name: "Shard #0"
    instance_type: mac_mini_m2
    environment:
      xcode: latest
      vars:
        TUIST_SHARD_INDEX: 0
    scripts:
      - name: Run shard
        script: |
          tuist auth login
          tuist test --without-building

  test-shard-1:
    <<: *shard-workflow
    name: "Shard #1"
    environment:
      xcode: latest
      vars:
        TUIST_SHARD_INDEX: 1

  test-shard-2:
    <<: *shard-workflow
    name: "Shard #2"
    environment:
      xcode: latest
      vars:
        TUIST_SHARD_INDEX: 2

  test-shard-3:
    <<: *shard-workflow
    name: "Shard #3"
    environment:
      xcode: latest
      vars:
        TUIST_SHARD_INDEX: 3

  test-shard-4:
    <<: *shard-workflow
    name: "Shard #4"
    environment:
      xcode: latest
      vars:
        TUIST_SHARD_INDEX: 4
```

### Bitrise {#bitrise}

喺 Bitrise 上，Tuist 會將 `.tuist-shard-matrix.json`（包括 `shard_plan_id`）寫入 `BITRISE_DEPLOY_DIR`，令佢可以作為 build artifact 俾下游 pipeline 階段使用。每個測試 workflow 會用 `envman` 從下載嘅 artifact 提取 plan ID，令佢可以傳入測試指令嘅環境：

```yaml
# bitrise.yml
pipelines:
  test-pipeline:
    stages:
      - build-stage: {}
      - test-stage: {}

stages:
  build-stage:
    workflows:
      - build-shards: {}
  test-stage:
    workflows:
      - test-shard-0: {}
      - test-shard-1: {}
      - test-shard-2: {}
      - test-shard-3: {}
      - test-shard-4: {}

workflows:
  build-shards:
    steps:
      - script:
          title: Build and plan shards
          inputs:
            - content: |
                tuist auth login
                tuist test --build-only --shard-total 5
      - deploy-to-bitrise-io: {}

  test-shard-0: &shard-workflow
    envs:
      - TUIST_SHARD_INDEX: 0
    steps:
      - pull-intermediate-files: {}
      - script:
          title: Set shard plan ID from artifact
          inputs:
            - content: |
                PLAN_ID=$(jq -r '.shard_plan_id' "$BITRISE_DEPLOY_DIR/.tuist-shard-matrix.json")
                envman add --key TUIST_SHARD_PLAN_ID --value "$PLAN_ID"
      - script:
          title: Run shard
          inputs:
            - content: |
                tuist auth login
                tuist test --without-building
  test-shard-1:
    <<: *shard-workflow
    envs:
      - TUIST_SHARD_INDEX: 1
  test-shard-2:
    <<: *shard-workflow
    envs:
      - TUIST_SHARD_INDEX: 2
  test-shard-3:
    <<: *shard-workflow
    envs:
      - TUIST_SHARD_INDEX: 3
  test-shard-4:
    <<: *shard-workflow
    envs:
      - TUIST_SHARD_INDEX: 4
```

> [!TIP]
> Bitrise 唔支援喺運行時動態建立平行 job。請喺 pipeline 階段中定義固定數量嘅 shard workflow，同一階段內嘅 workflow 會自動平行運行。

## 共用儲存空間 {#shared-volumes}

預設情況下，build 階段會將 `.xctestproducts` bundle 上傳到遠端儲存空間，每個 shard runner 會下載佢。如果你嘅 CI 供應商支援 **共用儲存空間** （跨 job 掛載嘅持久儲存空間），你可以完全略過呢個上傳/下載步驟，改為透過共用檔案系統傳遞測試產品。

呢個做法可以大幅縮短 shard 啟動時間，特別係對於大型測試 bundle。

使用共用儲存空間嘅方法：

1. 喺 **build 階段**, 傳入指向共用儲存空間嘅 `-testProductsPath`（喺 `--` 之後），並加入 `--shard-skip-upload` 以略過遠端上傳：

```sh
tuist test \
  --build-only \
  --shard-total 5 \
  --shard-skip-upload \
  -- \
  -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

2. 喺 **測試階段**, 傳入同樣嘅 `-testProductsPath`，令 Tuist 從本機讀取測試產品而唔係下載佢哋：

```sh
tuist test --without-building -- -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

| 旗標 | 環境變數 | 說明 |
|------|---------------------|-------------|
| `--shard-skip-upload` | `TUIST_TEST_SHARD_SKIP_UPLOAD` | 略過將測試產品 bundle 上傳到遠端儲存空間 |

## 自行管理嘅 artifact {#self-managed-artifacts}

如果你嘅 CI 供應商已經有 artifact 上傳同下載步驟，你可以讓 Tuist 處理封存同解壓縮，而由你嘅 CI 處理傳輸。

1. 喺 **build 階段**, 傳入 `--shard-archive-path`，令 Tuist 將優化後嘅 shard 封存寫入本機，而唔係上傳測試產品：

```sh
tuist test \
  --build-only \
  --shard-total 5 \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

2. 用你 CI 嘅原生 artifact 步驟上傳該封存。

3. 喺每個 **測試階段** job、下載封存檔並將相同路徑傳回 Tuist：

```sh
tuist test \
  --without-building \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

當設定 `--shard-archive-path` 時，Tuist 會略過遠端測試產品傳輸，改為使用本機封存檔。如果你同時傳遞 `--shard-skip-upload`，封存檔路徑會優先生效。

當沒有測試需要執行時，例如選擇性測試略過了所有測試目標，建置階段會輸出空白的分片矩陣且不會寫入任何封存檔。請僅在矩陣包含分片時才執行上傳步驟。

> [!IMPORTANT]
> 每個工作流程執行請使用獨立路徑（例如包含 CI 執行 ID），以避免並行執行時發生衝突。你亦應該在分片完成後清理分片封存檔，避免在 runner 上累積過時資料。

### 命名空間 {#namespace}

[命名空間](https://namespace.so) runner 與 GitHub Actions artifacts 配合良好。只需設定一次 `TUIST_TEST_SHARD_ARCHIVE_PATH`，讓 build job 將分片封存檔寫入本機，上載後再於每個分片 job 執行 `tuist test` 前下載。:

```yaml
name: Tests
on: [pull_request]

env:
  TUIST_TEST_SHARD_ARCHIVE_PATH: /tmp/shards/${{ github.run_id }}/bundle.aar

jobs:
  build:
    name: Build test shards
    runs-on: namespace-profile-default-macos
    outputs:
      matrix: ${{ steps.build.outputs.matrix }}
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist auth login
      - id: build
        run: tuist test --build-only --shard-total 5
      - if: toJSON(fromJSON(steps.build.outputs.matrix).shard) != '[]'
        uses: actions/upload-artifact@v4
        with:
          name: test-shard-archive
          path: ${{ env.TUIST_TEST_SHARD_ARCHIVE_PATH }}
      - if: always()
        run: rm -rf /tmp/shards/${{ github.run_id }}

  test:
    name: "Shard #${{ matrix.shard }}"
    needs: build
    if: toJSON(fromJSON(needs.build.outputs.matrix).shard) != '[]'
    runs-on: namespace-profile-default-macos
    strategy:
      fail-fast: false
      matrix: ${{ fromJson(needs.build.outputs.matrix) }}
    env:
      TUIST_SHARD_INDEX: ${{ matrix.shard }}
      TUIST_SHARD_PLAN_ID: ${{ matrix.shard_plan_id }}
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist auth login
      - uses: actions/download-artifact@v4
        with:
          name: test-shard-archive
          path: /tmp/shards/${{ github.run_id }}
      - run: tuist test --without-building
      - if: always()
        run: rm -rf /tmp/shards/${{ github.run_id }}
```
