---
{
  "title": "Gradleのテストシャーディング",
  "titleTemplate": ":title · テストシャーディング · 機能 · ガイド · Tuist",
  "description": "Tuist Test Shardingを使用して、Gradleのテストを複数のCIランナーに分散させます。"
}
---
# Gradleのテストシャーディング {#gradle-test-sharding}

Tuist Gradleプラグインにはテストシャーディングが組み込まれています。プロジェクトのテストタスクにおける過去のCI実行でTuistが記録したテストスイートを計画し、Tuistサーバーを使って過去の計測データに基づいてバランスの取れたシャーディングプランを作成します。

> [!IMPORTANT]
> **前提条件**
>
> - <.localized_link href="/guides/features/test-insights/gradle">テストインサイト</.localized_link>が設定されている必要があります

## 仕組み {#how-it-works}

テストシャーディングは2段階のワークフローに従います。

1. **ビルドフェーズ:** Tuistはサーバー上で **シャーディングプラン** を作成します。サーバーは過去30日間のテスト実行時間データを使用して、各シャーディングの所要時間がほぼ均等になるようにテストを分散させます。ビルドフェーズは、CIシステムが並列ランナーを起動するために使用する **シャーディングマトリクス** を出力します。
2. **テストフェーズ:** 各CIランナーは **シャーディングインデックス** を受け取り、そのシャーディングに割り当てられたテストのみを実行します。最後のシャーディングは、他のシャーディングに割り当てられていないすべてのテストスイートも実行します。

## ビルドフェーズ {#build-phase}

`tuistPrepareTestShards`タスクを使用してテストシャーディングを準備します。

```sh
./gradlew tuistPrepareTestShards \
  -PtuistShardMax=5
```

このタスクは以下の処理を行います。
1. シャーディング対象のテストタスクを持つプロジェクトを、コンパイルせずに検索します
2. 過去30日間にそれらのプロジェクトで記録されたテストスイートと実行時間から、Tuistサーバー上にシャーディングプランを作成します
3. CIシステム用のシャーディングマトリクスを出力します

テストスイートがまだ記録されていない場合（初回実行など）、プランはすべてのテストを実行する単一のシャーディングを持ちます。

### ビルドオプション {#build-options}

Gradleプロジェクトプロパティを通じてシャーディングを設定します。

| プロパティ | 説明 |
|----------|-------------|
| `-PtuistShardMax=<N>` | シャーディングの最大数（デフォルト: 2） |
| `-PtuistShardMin=<N>` | シャーディングの最小数 |
| `-PtuistShardMaxDuration=<MS>` | シャーディングあたりの目標最大時間（ミリ秒） |
| `-PtuistShardTestTask=<NAME>` | テストがシャーディングされるテストタスク（例: `testDebugUnitTest`）。デフォルトではビルド内のすべてのテストタスクが対象となります |

複数のビルドバリアントを持つAndroidプロジェクトには、バリアントごとに1つのユニットテストタスクがあります。シャーディングを実行するバリアントに合わせて`-PtuistShardTestTask`を設定すると、そのタスクを持つプロジェクトのみが計画対象になります。

```sh
./gradlew tuistPrepareTestShards \
  -PtuistShardMax=5 \
  -PtuistShardTestTask=testDebugUnitTest
```

シャーディングリファレンスは、CI環境変数（`GITHUB_RUN_ID`, `CI_PIPELINE_ID`など）から自動的に派生するか、`TUIST_SHARD_REFERENCE`環境変数を使用して明示的に設定できます。

## テストフェーズ {#test-phase}

各シャーディングランナーは、標準の`test`タスクを使用して割り当てられたテストを実行します。`TUIST_SHARD_INDEX`が設定されている場合、プラグインはサーバーからシャーディングの割り当てを自動的に取得し、割り当てられたテストスイートのみを含むようにテスト実行をフィルタリングします。シャーディングに割り当てられたスイートがないプロジェクトのテストタスクはスキップされます。

最後のシャーディングはすべてのテストタスクを実行し、他のシャーディングに割り当てられたスイートを除外するため、新しく追加されたものなど、まだ実行記録がないスイートも実行されます。

```sh
TUIST_SHARD_INDEX=0 ./gradlew test
```

ビルドフェーズで`-PtuistShardTestTask`を設定した場合は、各シャーディングで同じタスク（例: `./gradlew testDebugUnitTest`）を実行します。.

## 継続的インテグレーション {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

各ビルドおよびシャードジョブでは認証が必要です。GitHub Actions、CircleCI、および<.localized_link href="/guides/server/authentication#bitrise">信頼ポリシー</.localized_link>を構成したBitriseでは、プラグインが有効化されると、ジョブのOIDC IDを使ってサインインします。たとえば、GitHub Actionsでは`permissions: id-token: write`を指定します。それ以外の場合は、アカウントトークンを`TUIST_TOKEN`として公開します。<.localized_link href="/guides/server/authentication#gradle-plugin-authentication">Gradleプラグインの認証</.localized_link>を参照してください。以下の例ではこの手順を省略しています。

### GitHub Actions {#github-actions}

マトリクス戦略を使用してシャードを並列実行します。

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

Tuistは `.tuist-shard-child-pipeline.yml` を生成します。これを [子パイプライン](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines)としてトリガーします。生成されたシャードジョブが継承する `.tuist-shard` テンプレートジョブを定義します。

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

子パイプラインには `.tuist-shard` ジョブテンプレートが必要です。

```yaml
# .gitlab/shard-template.yml
.tuist-shard:
  script:
    - ./gradlew test
```

### CircleCI {#circleci}

Tuistはパラメータを含む `.tuist-shard-continuation.json` を生成します。これは [continuation Orb](https://circleci.com/developer/orbs/orb/circleci/continuation):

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

Tuistはシャードごとに1つのステップを含む `.tuist-shard-pipeline.yml` を生成します。`buildkite-agent pipeline upload` でアップロードします。:

```yaml
# pipeline.yml
steps:
  - label: "Build test shards"
    command: |
      ./gradlew tuistPrepareTestShards -PtuistShardMax=5
      buildkite-agent pipeline upload .tuist-shard-pipeline.yml
```

生成された各ステップの環境には `TUIST_SHARD_INDEX` が設定されています。共有スクリプトを使用して、各シャードステップにテストコマンドを追加します。

```bash
# .buildkite/shard-step.sh
#!/bin/bash
./gradlew test
```

### Codemagic {#codemagic}

Codemagicは動的マトリクスジョブをサポートしていないため、シャードごとに個別のワークフローを定義します。Tuistは `TUIST_SHARD_MATRIX` と `TUIST_SHARD_COUNT` を `CM_ENV` ファイルに書き込み、各ワークフロー内で使用できるようにします。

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

Bitriseでは、Tuistが `.tuist-shard-matrix.json` を `BITRISE_DEPLOY_DIR` に書き込み、下流のパイプラインステージでビルドアーティファクトとして利用できるようにします。事前定義された並列ワークフローを使用してBitrise Pipelinesを利用します。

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
> Bitriseは実行時の動的な並列ジョブ作成をサポートしていません。パイプラインステージで固定数のシャードワークフローを定義します。ステージ内のワークフローは自動的に並列実行されます。

