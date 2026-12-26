---
{
  "title": "Xcode 測試分片",
  "titleTemplate": ":title · 測試分片 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 測試分片將 Xcode 測試分發至多個 CI runner。"
}
---
# Xcode 測試分片 {#xcode-test-sharding}

> [!IMPORTANT]
> **先決條件**
>
> - 已設定 <.localized_link href="/guides/features/test-insights/xcode">Xcode 測試洞察</.localized_link>。分片會使用過去 30 日的測試洞察執行時間來平衡各分片；若無洞察數據，每個分片都會如同測試套件未知般執行。

Xcode 專案的測試分片使用 `tuist xcodebuild build-for-testing` 來建立分片計劃，並使用 `tuist xcodebuild test` 來執行每個分片。

## 運作方式 {#how-it-works}

測試分片遵循兩階段工作流程：

1. **建置階段：** Tuist 會從建置完成的 `.xctestrun` 檔案讀取測試模組，並建立 **分片計劃** 。伺服器會使用過去 30 日的歷史測試時間數據，將測試分發到各個分片，使每個分片花費的時間大致相同。建置階段會輸出一個 **分片矩陣** ，你的 CI 系統會使用它來產生並行的 runner。
2. **測試階段：** 每個持續整合 runner 會收到一個 **分片索引** 以及確切的 **分片計劃識別碼**, ，然後執行該計劃的測試選擇。

採用套件層級時，伺服器會根據你分支上近期 CI 執行所報告嘅套件，來處理目前 `.xctestrun` 中嘅每個模組；若模組缺乏分支歷史記錄，則會回退至專案嘅預設分支。合併多次執行嘅結果，可以保留因分片或選擇性測試而喺最新報告中被排除嘅套件。伺服器會優先根據你分支上過去 30 日嘅 CI 執行來估算每個套件嘅所需時間，其次係預設分支，若兩者皆無記錄則參考所有分支嘅執行數據；因此，若分支拆分或加快咗某個套件，首次執行後便會根據其專屬時間進行規劃。

使用 `--shard-granularity suite` 時，Tuist 會將已知套件平均分配到要求的分片數量中，並將最後一個分片作為兜底分片。例如，`--shard-total 5` 會產生 `0` 至 `4` 的分片索引，其中分片索引 `4` 為兜底分片。常規分片會使用 `-only-testing` 執行其分配的套件。最後一個分片則不使用 `-only-testing`，並對所有分配給前面分片的套件使用 `-skip-testing`，因此它會執行其計劃的套件，加上新增的套件或歷史記錄中遺漏的套件。以模組為細粒度時不需要兜底分片，因為 `.xctestrun` 檔案已提供模組清單。

## 建置階段 {#build-phase}

建置你的測試並建立分片計劃：

```sh
tuist xcodebuild build-for-testing \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-total 5
```

此指令會：
1. 使用 `xcodebuild build-for-testing` 建置你的測試
2. 使用歷史時間數據在 Tuist 伺服器上建立分片計劃
3. 上傳 `.xctestproducts` 套件或寫入分片封存檔，供分片 runner 使用
4. 為你的 CI 系統輸出分片矩陣

<!-- @snippet: ./_xcode-build-options -->

## 測試階段 {#test-phase}

每個分片 runner 會執行其分配的測試：

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

<!-- @snippet: ./_xcode-test-options -->

## 持續整合 {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

### GitHub Actions {#github-actions}

使用矩陣策略並行執行分片：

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
        run: |
          tuist xcodebuild build-for-testing \
            -scheme MyScheme \
            -destination 'platform=iOS Simulator,name=iPhone 16' \
            --shard-total 5

  test:
    name: "Shard #${{ matrix.shard }}"
    needs: build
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
      - run: |
          tuist xcodebuild test \
            -scheme MyScheme \
            -destination 'platform=iOS Simulator,name=iPhone 16'
```

### GitLab CI {#gitlab-ci}

Tuist 會產生一個 `.tuist-shard-child-pipeline.yml`，你可以將其作為 [子管線](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines)。定義一個 `.tuist-shard` 範本作業，供產生的分片作業擴充：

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
    - |
      tuist xcodebuild build-for-testing \
        -scheme MyScheme \
        -destination 'platform=iOS Simulator,name=iPhone 16' \
        --shard-total 5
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
    - |
      tuist xcodebuild test \
        -scheme MyScheme \
        -destination 'platform=iOS Simulator,name=iPhone 16'
```

### CircleCI {#circleci}

Tuist 會產生一個 `.tuist-shard-continuation.json`，其中包含用於 [continuation orb](https://circleci.com/developer/orbs/orb/circleci/continuation). `shard-plan-id` 參數必須喺你嘅接續設定中宣告：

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
            tuist xcodebuild build-for-testing \
              -scheme MyScheme \
              -destination 'platform=iOS Simulator,name=iPhone 16' \
              --shard-total 5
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
            tuist xcodebuild test \
              -scheme MyScheme \
              -destination 'platform=iOS Simulator,name=iPhone 16'

workflows:
  test:
    jobs:
      - test-shard:
          matrix:
            parameters:
              shard-index: [<< pipeline.parameters.shard-indices >>]
```

### Buildkite {#buildkite}

Tuist 會產生一個 `.tuist-shard-pipeline.yml`，每個 shard 對應一個 step。請使用 `buildkite-agent pipeline upload` 上傳:

```yaml
# pipeline.yml
steps:
  - label: "Build test shards"
    command: |
      tuist auth login
      tuist xcodebuild build-for-testing \
        -scheme MyScheme \
        -destination 'platform=iOS Simulator,name=iPhone 16' \
        --shard-total 5
      buildkite-agent pipeline upload .tuist-shard-pipeline.yml
    agents:
      queue: macos
```

每個產生嘅 step 都會喺環境變數中設定 `TUIST_SHARD_INDEX` 同 `TUIST_SHARD_PLAN_ID`。請使用共用 script 將測試指令加入每個 shard step：

```bash
# .buildkite/shard-step.sh
#!/bin/bash
tuist auth login
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

### Codemagic {#codemagic}

Codemagic 唔支援動態 matrix job，所以請為每個 shard 定義獨立嘅 workflow。Tuist 會將 `TUIST_SHARD_MATRIX` 同 `TUIST_SHARD_COUNT` 寫入 `CM_ENV` 檔案，俾 build workflow 使用。Codemagic 嘅 `CM_ENV` 係 workflow 範圍內有效，所以準確嘅 shard plan 識別碼唔會跨 workflow 邊界；測試 workflow 會改用基於參考嘅 shard 查詢：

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
          tuist xcodebuild build-for-testing \
            -scheme MyScheme \
            -destination 'platform=iOS Simulator,name=iPhone 16' \
            --shard-total 5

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
          tuist xcodebuild test \
            -scheme MyScheme \
            -destination 'platform=iOS Simulator,name=iPhone 16'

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

喺 Bitrise 上，Tuist 會將 `.tuist-shard-matrix.json`（包括 `shard_plan_id`）寫入 `BITRISE_DEPLOY_DIR`，令佢可以作為 build artifact 俾下游 pipeline 階段使用。每個測試 workflow 會使用 `envman` 從下載嘅 artifact 提取 plan ID，等佢可以傳入測試指令嘅環境：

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
                tuist xcodebuild build-for-testing \
                  -scheme MyScheme \
                  -destination 'platform=iOS Simulator,name=iPhone 16' \
                  --shard-total 5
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
                tuist xcodebuild test \
                  -scheme MyScheme \
                  -destination 'platform=iOS Simulator,name=iPhone 16'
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
> Bitrise 唔支援喺運行時動態建立平行 job。請喺你嘅 pipeline 階段定義固定數量嘅 shard workflow — 同一階段內嘅 workflow 會自動平行運行。

## 共用磁碟區 {#shared-volumes}

預設情況下，build 階段會將 `.xctestproducts` bundle 上傳到遠端儲存空間，然後每個 shard runner 會下載佢。如果你嘅 CI 供應商支援 **共用磁碟區** （跨 job 掛載嘅持久化儲存空間），你可以完全略過呢個上傳/下載過程，改為透過共用檔案系統傳遞測試產品。

呢個做法可以大幅減少 shard 啟動時間，特別係對於大型測試 bundle。

使用共用磁碟區：

1. 喺 **build 階段**, 傳入指向共用磁碟區嘅 `-testProductsPath`，並加入 `--shard-skip-upload` 以略過遠端上傳：

```sh
tuist xcodebuild build-for-testing \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-total 5 \
  --shard-skip-upload \
  -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

2. 喺 **測試階段**, 傳入相同嘅 `-testProductsPath`，等 Tuist 可以喺本機讀取測試產品而唔係下載佢哋：

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

> [!IMPORTANT]
> 每個 workflow 執行都要使用獨立路徑（例如包含 CI run ID），以避免同時間執行時發生衝突。你亦應該喺分片完成後清理測試產品，避免喺磁碟區累積過時資料。

| 旗標 | 環境變數 | 說明 |
|------|---------------------|-------------|
| `--shard-skip-upload` | `TUIST_TEST_SHARD_SKIP_UPLOAD` | 略過將測試產品 bundle 上傳到遠端儲存空間 |

## 自行管理 artifact {#self-managed-artifacts}

如果你嘅 CI 供應商已經有 artifact 上傳同下載步驟，你可以等 Tuist 處理封存同解壓，而由你嘅 CI 處理傳輸。

1. 喺 **build 階段**, 傳入 `--shard-archive-path`，等 Tuist 將優化後嘅 shard 封存寫入本機，而唔係上傳測試產品：

```sh
tuist xcodebuild build-for-testing \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-total 5 \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

2. 使用你 CI 原生嘅 artifact 步驟上傳該封存。

3. 喺每個 **測試階段** job 中，下載封存並將相同路徑傳返俾 Tuist：

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

當設定 `--shard-archive-path` 時，Tuist 會略過遠端測試產品傳輸，改為使用本機封存。如果你同時傳入 `--shard-skip-upload`，封存路徑會優先處理。

### 命名空間 {#namespace}

[命名空間](https://namespace.so) Runner 同 GitHub Actions artifacts 配合得好。只需設定一次 `TUIST_TEST_SHARD_ARCHIVE_PATH`，等 build job 將 shard archive 寫入本機並上載，然後喺每個 shard job 執行 `tuist xcodebuild test` 之前下載。:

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
        run: |
          tuist xcodebuild build-for-testing \
            -scheme MyScheme \
            -destination 'platform=iOS Simulator,name=iPhone 16' \
            --shard-total 5
      - uses: actions/upload-artifact@v4
        with:
          name: test-shard-archive
          path: ${{ env.TUIST_TEST_SHARD_ARCHIVE_PATH }}
      - if: always()
        run: rm -rf /tmp/shards/${{ github.run_id }}

  test:
    name: "Shard #${{ matrix.shard }}"
    needs: build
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
      - run: |
          tuist xcodebuild test \
            -scheme MyScheme \
            -destination 'platform=iOS Simulator,name=iPhone 16'
      - if: always()
        run: rm -rf /tmp/shards/${{ github.run_id }}
```
