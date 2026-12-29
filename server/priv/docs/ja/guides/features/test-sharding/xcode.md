---
{
  "title": "Xcodeテストシャーディング",
  "titleTemplate": ":title · テストシャーディング · 機能 · ガイド · Tuist",
  "description": "Tuist Test Shardingを使用して、Xcodeテストを複数のCIランナーに分散します。"
}
---
# Xcodeテストシャーディング {#xcode-test-sharding}

> [!IMPORTANT]
> **前提条件**
>
> - <.localized_link href="/guides/features/test-insights/xcode">Xcodeテストインサイト</.localized_link>が設定されていること。シャーディングは過去30日間のテストインサイトの計測データを使用してシャードを分散します。インサイトがない場合、各シャードはスイートが不明であるかのように実行されます。

Xcodeプロジェクトのテストシャーディングでは、`tuist xcodebuild build-for-testing` を使用してシャードプランを作成し、`tuist xcodebuild test` を使用して各シャードを実行します。

## 仕組み {#how-it-works}

テストシャーディングは2段階のワークフローに従います。

1. **ビルドフェーズ:** Tuistはビルドされた `.xctestrun` ファイルからテストモジュールを読み取り、 **シャードプラン** をサーバー上に作成します。サーバーは過去30日間のテストの計測データを使用して、各シャードの実行時間がほぼ均等になるようにテストをシャードに分散します。ビルドフェーズは、 **シャードマトリクス** を出力し、CIシステムがこれを使用して並列ランナーを起動します。
2. **テストフェーズ:** 各CIランナーは **シャードインデックス** と正確な **シャードプラン識別子**, を受け取り、そのプランのテスト選択を実行します。

スイート粒度の場合、サーバーは現在の `.xctestrun` 内の各モジュールについて、対象ブランチでの直近のCI実行から報告されたスイートを採用します。ブランチの履歴がないモジュールについては、プロジェクトのデフォルトブランチの情報をフォールバックとして使用します。複数の実行結果を組み合わせることで、シャーディングや選択的実行によって最新のレポートから除外されたスイートも維持されます。サーバーは各スイートの所要時間を、対象ブランチでの過去30日間のCI実行、次にデフォルトブランチでの実行、そしてどちらのブランチでも実行されていないスイートについては全ブランチでの実行結果から推定します。これにより、スイートを分割したり高速化したりしたブランチは、初回実行後にはそのブランチ固有の実行時間に基づいて計画が立てられます。

`--shard-granularity suite` を使用すると、Tuistは既知のスイートを要求されたシャード数に分散し、最後のシャードをキャッチオールとして使用します。例えば、`--shard-total 5` はシャードインデックス `0` から `4` を生成し、シャードインデックス `4` がキャッチオールとなります。通常のシャードは、割り当てられたスイートに対して `-only-testing` を使用して実行されます。最後のシャードは `-only-testing` なしで実行され、以前のシャードに割り当てられたすべてのスイートに対して `-skip-testing` を渡します。これにより、計画されたスイートに加えて、新規に追加されたスイートや過去のインベントリから欠落しているスイートを実行します。モジュール粒度では `.xctestrun` ファイルがモジュールリストを提供するため、キャッチオールは不要です。

## ビルドフェーズ {#build-phase}

テストをビルドしてシャードプランを作成します。

```sh
tuist xcodebuild build-for-testing \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-total 5
```

このコマンドは以下の処理を行います。
1. `xcodebuild build-for-testing` を使用してテストをビルドします
2. 過去の計測データを使用してTuistサーバー上にシャードプランを作成します
3. `.xctestproducts` バンドルをアップロードするか、シャードランナーが使用するためのシャードアーカイブを書き込みます
4. CIシステム用のシャードマトリクスを出力します

<!-- @snippet: ./_xcode-build-options -->

## テストフェーズ {#test-phase}

各シャードランナーは割り当てられたテストを実行します。

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

<!-- @snippet: ./_xcode-test-options -->

## 継続的インテグレーション {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

### GitHub Actions {#github-actions}

マトリクス戦略を使用してシャードを並列実行します。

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

Tuistは `.tuist-shard-child-pipeline.yml` を生成します。これは [子パイプライン](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines)としてトリガーします。生成されたシャードジョブが拡張する `.tuist-shard` テンプレートジョブを定義します。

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

Tuistはパラメータを含む `.tuist-shard-continuation.json` を生成します。 [継続orb](https://circleci.com/developer/orbs/orb/circleci/continuation)。`shard-plan-id`パラメータは、継続設定内で宣言する必要があります:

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

Tuistはシャードごとに1つのステップを含む`.tuist-shard-pipeline.yml`を生成します。`buildkite-agent pipeline upload`でアップロードします。:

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

生成された各ステップの環境には`TUIST_SHARD_INDEX`と`TUIST_SHARD_PLAN_ID`が設定されます。共有スクリプトを使用して、各シャードステップにテストコマンドを追加します:

```bash
# .buildkite/shard-step.sh
#!/bin/bash
tuist auth login
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

### Codemagic {#codemagic}

Codemagicは動的マトリクスジョブをサポートしていないため、シャードごとに個別のワークフローを定義します。Tuistはビルドワークフロー内で使用するために`TUIST_SHARD_MATRIX`と`TUIST_SHARD_COUNT`を`CM_ENV`ファイルに書き込みます。Codemagicの`CM_ENV`はワークフロー単位でスコープが限定されるため、正確なシャードプラン識別子はワークフローの境界を越えません。テストワークフローは参照ベースのシャードルックアップにフォールバックします:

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

Bitriseでは、Tuistが`.tuist-shard-matrix.json`（`shard_plan_id`を含む）を`BITRISE_DEPLOY_DIR`に書き込み、下流のパイプラインステージでビルドアーティファクトとして利用できるようにします。各テストワークフローは`envman`を使用してダウンロードしたアーティファクトからプランIDを抽出し、テストコマンドの環境に渡します:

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
> Bitriseはランタイムでの動的な並列ジョブ作成をサポートしていません。パイプラインステージで固定数のシャードワークフローを定義してください。ステージ内のワークフローは自動的に並列で実行されます。

## 共有ボリューム {#shared-volumes}

デフォルトでは、ビルドフェーズで`.xctestproducts`バンドルがリモートストレージにアップロードされ、各シャードランナーがそれをダウンロードします。CIプロバイダーが **共有ボリューム** （ジョブ間でマウントされる永続ストレージ）をサポートしている場合、テスト成果物を共有ファイルシステムを介して渡すことで、このアップロードとダウンロードを完全にスキップできます。

これにより、特に大規模なテストバンドルにおいて、シャードの起動時間を大幅に短縮できます。

共有ボリュームを使用するには:

1. ビルドフェーズで **ビルドフェーズ**, 共有ボリュームを指す`-testProductsPath`を渡し、`--shard-skip-upload`を追加してリモートアップロードをスキップします:

```sh
tuist xcodebuild build-for-testing \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-total 5 \
  --shard-skip-upload \
  -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

2. ビルドフェーズで **テストフェーズ**, 同じ`-testProductsPath`を渡して、Tuistがテスト成果物をダウンロードする代わりにローカルから読み取るようにします:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

> [!IMPORTANT]
> 並行実行間の競合を避けるため、ワークフロー実行ごとに一意のパス（例: CI実行IDを含める）を使用してください。また、ボリューム上に古いデータが蓄積されないよう、シャーディング完了後にテスト成果物をクリーンアップする必要があります。

| フラグ | 環境変数 | 説明 |
|------|---------------------|-------------|
| `--shard-skip-upload` | `TUIST_TEST_SHARD_SKIP_UPLOAD` | テスト成果物バンドルのリモートストレージへのアップロードをスキップする |

## 自己管理アーティファクト {#self-managed-artifacts}

CIプロバイダーにすでにアーティファクトのアップロードとダウンロードのステップがある場合、Tuistにアーカイブと展開を任せ、CIに転送を任せることができます。

1. ビルドフェーズで **ビルドフェーズ**, `--shard-archive-path`を渡して、Tuistがテスト成果物をアップロードする代わりに最適化されたシャードアーカイブをローカルに書き込むようにします:

```sh
tuist xcodebuild build-for-testing \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-total 5 \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

2. CIのネイティブなアーティファクトステップを使用して、そのアーカイブをアップロードします。

3. 各テストフェーズの **テストフェーズ** ジョブで、アーカイブをダウンロードし、同じパスをTuistに再度渡します:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

`--shard-archive-path`が設定されている場合、Tuistはリモートのテスト成果物の転送をスキップし、代わりにローカルアーカイブを使用します。`--shard-skip-upload`も渡した場合、アーカイブパスが優先されます。

### 名前空間 {#namespace}

[名前空間](https://namespace.so) ランナーは GitHub Actions のアーティファクトとスムーズに連携します。`TUIST_TEST_SHARD_ARCHIVE_PATH` を一度設定するだけで、ビルドジョブがシャードアーカイブをローカルに書き出し、それをアップロードし、各シャードジョブで `tuist xcodebuild test` を実行する前にダウンロードできます。:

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
