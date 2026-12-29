---
{
  "title": "Gradle 測試分片",
  "titleTemplate": ":title · 測試分片 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 測試分片將 Gradle 測試分散至多個 CI runner。"
}
---
# Gradle 測試分片 {#gradle-test-sharding}

Tuist Gradle 外掛程式內建支援測試分片功能。它會規劃 Tuist 在專案測試任務的先前的 CI 執行中所記錄的測試套件，並使用 Tuist 伺服器根據歷史執行時間資料建立平衡的分片計畫。

> [!IMPORTANT]
> **需求**
>
> - <.localized_link href="/guides/features/test-insights/gradle">測試洞察</.localized_link>必須完成設定

## 運作方式 {#how-it-works}

測試分片採用兩階段工作流程：

1. **建置階段：** Tuist 會建立 **分片計畫** ，根據為專案記錄的測試套件在伺服器上進行規劃。伺服器會使用過去 30 天的歷史測試執行時間資料，將測試分散至各個分片，使每個分片耗費的時間大致相同。建置階段會輸出 **分片矩陣** ，供 CI 系統用來產生平行執行的 runner。
2. **測試階段：** 每個 CI runner 會接收 **分片索引** ，並僅執行指派給該分片的測試。最後一個分片還會執行所有未指派給其他分片的測試套件。

## 建置階段 {#build-phase}

使用 `tuistPrepareTestShards` 任務準備測試分片：

```sh
./gradlew tuistPrepareTestShards \
  -PtuistShardMax=5
```

此任務會：
1. 找出包含待分片測試任務的專案，且不會編譯它們
2. 根據過去 30 天為這些專案記錄的測試套件與執行時間，在 Tuist 伺服器上建立分片計畫
3. 為 CI 系統輸出分片矩陣

若尚未記錄任何測試套件（例如首次執行），該計畫將包含單一的分片，負責執行所有測試。

### 建置選項 {#build-options}

透過 Gradle 專案屬性設定分片：

| 屬性 | 說明 |
|----------|-------------|
| `-PtuistShardMax=<N>` | 最大分片數量（預設：2） |
| `-PtuistShardMin=<N>` | 最小分片數量 |
| `-PtuistShardMaxDuration=<MS>` | 每個分片的目標最大耗時（毫秒） |
| `-PtuistShardTestTask=<NAME>` | 要進行分片的測試任務，例如 `testDebugUnitTest`。預設為建置中的所有測試任務 |

具有多個建置變體的 Android 專案，每個變體都有一個單元測試任務。請將 `-PtuistShardTestTask` 設定為分片執行的變體，如此只會規劃包含該變體的專案：

```sh
./gradlew tuistPrepareTestShards \
  -PtuistShardMax=5 \
  -PtuistShardTestTask=testDebugUnitTest
```

分片參考會自動從 CI 環境變數（`GITHUB_RUN_ID`, 、`CI_PIPELINE_ID` 等）衍生，或可透過 `TUIST_SHARD_REFERENCE` 環境變數明確設定。

## 測試階段 {#test-phase}

每個分片 runner 會使用標準的 `test` 任務執行其指派的測試。當設定 `TUIST_SHARD_INDEX` 時，外掛程式會自動從伺服器擷取分片指派，並篩選測試執行以僅包含指派的測試套件。專案中未指派給該分片的測試任務將被略過。

最後一個分片會執行所有測試任務，並排除指派給其他分片的套件，因此尚未有執行記錄的套件（例如新增的套件）仍會被執行。

```sh
TUIST_SHARD_INDEX=0 ./gradlew test
```

若在建置階段設定 `-PtuistShardTestTask`，請在每個分片中執行相同的任務，例如 `./gradlew testDebugUnitTest`.

## 持續整合 {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

每個建置與分片作業皆須進行驗證。在 GitHub Actions 和 CircleCI 上，以及在配置了<.localized_link href="/guides/server/authentication#bitrise">信任政策</.localized_link>的 Bitrise 上，啟用後外掛程式會使用作業的 OIDC 身分進行登入，例如在 GitHub Actions 上設定 `permissions: id-token: write`。否則，請將帳戶權杖設為 `TUIST_TOKEN`。請參閱<.localized_link href="/guides/server/authentication#gradle-plugin-authentication">Gradle 外掛程式驗證</.localized_link>。以下範例省略了此步驟。

### GitHub Actions {#github-actions}

使用矩陣策略平行執行分片：

```yaml
name: Tests
on: [pull_request]

jobs:
  build:
    name: Build test shards
    runs-on: ubuntu-latest
    outputs:
      matrix: ${{ steps.build.outputs.matrix }}
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v4
        with:
          distribution: 'temurin'
          java-version: '17'
      - uses: gradle/actions/setup-gradle@v4
      - id: build
        run: ./gradlew tuistPrepareTestShards -PtuistShardMax=5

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
      - uses: actions/setup-java@v4
        with:
          distribution: 'temurin'
          java-version: '17'
      - uses: gradle/actions/setup-gradle@v4
      - run: ./gradlew test
```

### GitLab CI {#gitlab-ci}

Tuist 會產生一個 `.tuist-shard-child-pipeline.yml`，你可以將其作為 [子流水線](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines)。定義一個 `.tuist-shard` 範本作業，讓產生的分片作業擴充它：

```yaml
# .gitlab-ci.yml
stages:
  - build
  - test

build-shards:
  stage: build
  script:
    - ./gradlew tuistPrepareTestShards -PtuistShardMax=5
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

子流水線需要一個 `.tuist-shard` 作業範本：

```yaml
# .gitlab/shard-template.yml
.tuist-shard:
  script:
    - ./gradlew test
```

### CircleCI {#circleci}

Tuist 會產生一個 `.tuist-shard-continuation.json`，其中包含 [continuation orb](https://circleci.com/developer/orbs/orb/circleci/continuation):

```yaml
# .circleci/config.yml
version: 2.1
setup: true

orbs:
  continuation: circleci/continuation@1

jobs:
  build-shards:
    docker:
      - image: cimg/openjdk:17.0
    steps:
      - checkout
      - run:
          name: Build and plan shards
          command: |
            ./gradlew tuistPrepareTestShards -PtuistShardMax=5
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

jobs:
  test-shard:
    docker:
      - image: cimg/openjdk:17.0
    parameters:
      shard-index:
        type: integer
    steps:
      - checkout
      - run:
          name: Run shard
          command: |
            export TUIST_SHARD_INDEX=<< parameters.shard-index >>
            ./gradlew test

workflows:
  test:
    jobs:
      - test-shard:
          matrix:
            parameters:
              shard-index: [<< pipeline.parameters.shard-indices >>]
```

### Buildkite {#buildkite}

Tuist 會產生一個 `.tuist-shard-pipeline.yml`，每個分片包含一個步驟。使用 `buildkite-agent pipeline upload` 上傳它:

```yaml
# pipeline.yml
steps:
  - label: "Build test shards"
    command: |
      ./gradlew tuistPrepareTestShards -PtuistShardMax=5
      buildkite-agent pipeline upload .tuist-shard-pipeline.yml
```

每個產生的步驟都在其環境中設定了 `TUIST_SHARD_INDEX`。使用共用指令碼將測試指令新增至每個分片步驟：

```bash
# .buildkite/shard-step.sh
#!/bin/bash
./gradlew test
```

### Codemagic {#codemagic}

Codemagic 不支援動態矩陣作業，因此請為每個分片定義單獨的工作流程。Tuist 會將 `TUIST_SHARD_MATRIX` 和 `TUIST_SHARD_COUNT` 寫入 `CM_ENV` 檔案，以便在每個工作流程中使用：

```yaml
# codemagic.yaml
workflows:
  build-shards:
    name: Build test shards
    instance_type: linux_x2
    environment:
      java: 17
    scripts:
      - name: Build and plan shards
        script: |
          ./gradlew tuistPrepareTestShards -PtuistShardMax=5

  test-shard-0: &shard-workflow
    name: "Shard #0"
    instance_type: linux_x2
    environment:
      java: 17
      vars:
        TUIST_SHARD_INDEX: 0
    scripts:
      - name: Run shard
        script: |
          ./gradlew test

  test-shard-1:
    <<: *shard-workflow
    name: "Shard #1"
    environment:
      java: 17
      vars:
        TUIST_SHARD_INDEX: 1

  test-shard-2:
    <<: *shard-workflow
    name: "Shard #2"
    environment:
      java: 17
      vars:
        TUIST_SHARD_INDEX: 2

  test-shard-3:
    <<: *shard-workflow
    name: "Shard #3"
    environment:
      java: 17
      vars:
        TUIST_SHARD_INDEX: 3

  test-shard-4:
    <<: *shard-workflow
    name: "Shard #4"
    environment:
      java: 17
      vars:
        TUIST_SHARD_INDEX: 4
```

### Bitrise {#bitrise}

在 Bitrise 上，Tuist 會將 `.tuist-shard-matrix.json` 寫入 `BITRISE_DEPLOY_DIR`，使其可作為下游流水線階段的建置產物。使用具備預先定義之平行工作流程的 Bitrise Pipelines：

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
                ./gradlew tuistPrepareTestShards -PtuistShardMax=5

  test-shard-0: &shard-workflow
    envs:
      - TUIST_SHARD_INDEX: 0
    steps:
      - script:
          title: Run shard
          inputs:
            - content: |
                ./gradlew test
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
> Bitrise 不支援在執行時期動態建立平行作業。請在流水線階段中定義固定數量的分片工作流程 - 同一階段內的工作流程會自動平行執行。

