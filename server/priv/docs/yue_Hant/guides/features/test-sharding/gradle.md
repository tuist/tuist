---
{
  "title": "Gradle 測試分片",
  "titleTemplate": ":title · 測試分片 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 測試分片功能，將 Gradle 測試分發至多個 CI runner。"
}
---
# Gradle 測試分片 {#gradle-test-sharding}

Tuist Gradle 插件內建支援測試分片功能。佢會規劃 Tuist 喺你專案測試任務過往 CI 執行中記錄嘅測試套件，並使用 Tuist 伺服器根據歷史執行時間數據建立平衡嘅分片計劃。

> [!IMPORTANT]
> **先決條件**
>
> - 必須設定 <.localized_link href="/guides/features/test-insights/gradle">測試洞察</.localized_link>

## 運作原理 {#how-it-works}

測試分片遵循兩階段工作流程：

1. **建置階段：** Tuist 會建立 **分片計劃** ，根據為你專案記錄嘅測試套件喺伺服器上建立。伺服器會使用過去 30 日嘅歷史測試時間數據，將測試分發到各個分片，令每個分片所需嘅時間大致相同。建置階段會輸出 **分片矩陣** ，你嘅 CI 系統會用佢嚟啟動平行 runner。
2. **測試階段：** 每個 CI runner 會收到 **分片索引** ，並只執行分配給該分片嘅測試。最後一個分片亦會執行所有未分配給其他分片嘅測試套件。

## 建置階段 {#build-phase}

使用 `tuistPrepareTestShards` 任務準備測試分片：

```sh
./gradlew tuistPrepareTestShards \
  -PtuistShardMax=5
```

此任務會：
1. 搵出包含需分片測試任務嘅專案，期間唔會進行編譯
2. 根據過去 30 日為該等專案記錄嘅測試套件同時間數據，喺 Tuist 伺服器上建立分片計劃
3. 為你嘅 CI 系統輸出分片矩陣

如果仲未記錄任何測試套件（例如首次執行），計劃會包含單一分片，執行所有測試。

### 建置選項 {#build-options}

透過 Gradle 專案屬性設定分片：

| 屬性 | 描述 |
|----------|-------------|
| `-PtuistShardMax=<N>` | 分片最大數量（預設：2） |
| `-PtuistShardMin=<N>` | 分片最小數量 |
| `-PtuistShardMaxDuration=<MS>` | 每個分片嘅目標最大耗時（毫秒） |
| `-PtuistShardTestTask=<NAME>` | 進行測試分片嘅測試任務，例如 `testDebugUnitTest`。預設為建置中嘅所有測試任務 |

有多個建置變體嘅 Android 專案，每個變體都有一個單元測試任務。將 `-PtuistShardTestTask` 設定為你分片執行嘅變體，咁就只會規劃包含該變體嘅專案：

```sh
./gradlew tuistPrepareTestShards \
  -PtuistShardMax=5 \
  -PtuistShardTestTask=testDebugUnitTest
```

分片參考會自動從 CI 環境變數（`GITHUB_RUN_ID`, `CI_PIPELINE_ID` 等）衍生，或者可以透過 `TUIST_SHARD_REFERENCE` 環境變數明確設定。

## 測試階段 {#test-phase}

每個分片 runner 會使用標準 `test` 任務執行分配畀佢嘅測試。當設定 `TUIST_SHARD_INDEX` 時，插件會自動從伺服器獲取分片分配，並過濾測試執行，只包含分配嘅測試套件。專案中未分配畀該分片嘅測試任務會被跳過。

最後一個分片會執行每個測試任務，並排除分配畀其他分片嘅套件，因此仲未有任何執行記錄嘅套件（例如新加入嘅套件）仍會執行。

```sh
TUIST_SHARD_INDEX=0 ./gradlew test
```

如果你喺建置階段設定咗 `-PtuistShardTestTask`，請喺每個分片中執行相同嘅任務，例如 `./gradlew testDebugUnitTest`.

## 持續整合 {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

每個 build 同 shard job 都需要進行身份驗證。喺 GitHub Actions 同 CircleCI，以及設有<.localized_link href="/guides/server/authentication#bitrise">信任政策</.localized_link>嘅 Bitrise 上，一旦啟用，外掛程式會使用 job 嘅 OIDC 身份登入，例如喺 GitHub Actions 使用 `permissions: id-token: write`。否則，請將帳戶 token 設為 `TUIST_TOKEN`。請參閱<.localized_link href="/guides/server/authentication#gradle-plugin-authentication">Gradle 外掛程式身份驗證</.localized_link>。以下範例省略咗該步驟。

### GitHub Actions {#github-actions}

使用 matrix strategy 並行執行 shards：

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

Tuist 會產生 `.tuist-shard-child-pipeline.yml`，你可以將佢作為 [child pipeline](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines)。定義一個 `.tuist-shard` template job，等產生嘅 shard jobs 繼承佢：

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

child pipeline 需要一個 `.tuist-shard` job template：

```yaml
# .gitlab/shard-template.yml
.tuist-shard:
  script:
    - ./gradlew test
```

### CircleCI {#circleci}

Tuist 會產生帶有參數嘅 `.tuist-shard-continuation.json`，供 [continuation orb](https://circleci.com/developer/orbs/orb/circleci/continuation):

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

Tuist 會產生 `.tuist-shard-pipeline.yml`，每個 shard 對應一個 step。使用 `buildkite-agent pipeline upload` 上傳佢:

```yaml
# pipeline.yml
steps:
  - label: "Build test shards"
    command: |
      ./gradlew tuistPrepareTestShards -PtuistShardMax=5
      buildkite-agent pipeline upload .tuist-shard-pipeline.yml
```

每個產生嘅 step 都會喺環境變數中設定 `TUIST_SHARD_INDEX`。使用共用 script 將 test command 加入每個 shard step：

```bash
# .buildkite/shard-step.sh
#!/bin/bash
./gradlew test
```

### Codemagic {#codemagic}

Codemagic 唔支援動態 matrix jobs，所以每個 shard 要定義獨立嘅 workflow。Tuist 會將 `TUIST_SHARD_MATRIX` 同 `TUIST_SHARD_COUNT` 寫入 `CM_ENV` 檔案，供每個 workflow 使用：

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

喺 Bitrise 上，Tuist 會將 `.tuist-shard-matrix.json` 寫入 `BITRISE_DEPLOY_DIR`，令佢可以作為 build artifact 供下游 pipeline stages 使用。使用 Bitrise Pipelines 同預先定義嘅並行 workflows：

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
> Bitrise 唔支援喺執行時動態建立並行 job。請喺 pipeline stages 入面定義固定數量嘅 shard workflows。同一個 stage 內嘅 workflows 會自動並行執行。

