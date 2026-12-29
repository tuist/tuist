---
{
  "title": "生成されたXcodeプロジェクト",
  "titleTemplate": ":title · テストシャーディング · 機能 · ガイド · Tuist",
  "description": "Tuist Test Shardingを使用して、Tuistで生成されたXcodeプロジェクトのテストを複数のCIランナーに分散します。"
}
---
# 生成されたXcodeプロジェクト {#generated-xcode-project-test-sharding}

生成されたプロジェクトのテストシャーディングでは、ビルドフェーズとテストフェーズの両方に `tuist test` を使用します。

## 仕組み {#how-it-works}

テストシャーディングは2つのフェーズからなるワークフローに従います。

1. **ビルドフェーズ:** Tuistはビルドされた `.xctestrun` ファイルからテストモジュールを読み取り、 **シャードプラン** をサーバー上に作成します。サーバーは過去30日間の履歴テストタイミングデータを使用して、各シャードの処理時間がほぼ均等になるようにテストをシャードに分散します。ビルドフェーズは、 **シャードマトリックス** を出力し、CIシステムがこれを使用して並列ランナーを起動します。
2. **テストフェーズ:** 各CIランナーは **シャードインデックス** と正確な **シャードプラン識別子**, を受け取り、そのプランのテスト選択を実行します。

`--shard-granularity suite` を使用する場合、サーバーは現在の `.xctestrun` に含まれる各モジュールについて、対象ブランチでの直近のCI実行から報告されたスイートを採用します。ブランチの履歴がないモジュールについては、プロジェクトのデフォルトブランチの情報をフォールバックとして使用します。複数の実行を組み合わせることで、シャーディングや選択的テストによって直近のレポートから除外されたスイートも維持されます。サーバーは各スイートの所要時間を、対象ブランチでの過去30日間のCI実行、次にデフォルトブランチでの実行、そしてどちらの履歴もないスイートについては全ブランチでの実行から推定します。これにより、スイートの分割や高速化を行ったブランチは、初回実行以降はそのブランチ独自の計測時間に基づいて計画が立てられます。

Tuistはこれらの既知のスイートを要求されたシャード数に分散し、最後のシャードをキャッチオールとして使用します。たとえば、`--shard-total 5` はシャードインデックス `0` から `4` を生成し、シャードインデックス `4` がキャッチオールとなります。通常のシャードは、割り当てられたスイートに対して `-only-testing` を使用して実行されます。最後のシャードは `-only-testing` を使用せずに実行され、以前のシャードに割り当てられたすべてのスイートに対して `-skip-testing` を渡すため、新しく追加されたスイート、名前が変更されたスイート、または履歴インベントリにないスイートも実行されます。モジュール粒度では `.xctestrun` ファイルがモジュールリストを提供するため、キャッチオールは不要です。

## ビルドフェーズ {#build-phase}

プロジェクトを生成し、テストをビルドして、シャードプランを作成します。

```sh
tuist test --build-only --shard-total 5
```

`--build-only` フラグは、Tuistにテストを実行せずにビルドするよう指示します。シャードプランニングフラグ（`--shard-min`/`--shard-max`/`--shard-total`) が `--build-only` なしで.

このコマンドは以下の処理を行います。
1. マニフェストからXcodeプロジェクトを生成
2. テストをビルド
3. 履歴タイミングデータを使用してTuistサーバー上にシャードプランを作成
4. `.xctestproducts` バンドルをアップロードするか、シャードランナーが使用するためのシャードアーカイブを書き込み
5. CIシステム用のシャードマトリックスを出力
6. 該当する場合は<.localized_link href="/guides/features/selective-testing">選択的テスト</.localized_link>グラフを永続化し、シャードランナーがプロジェクトを再生成しないようにする

<!-- @snippet: ./_xcode-build-options -->

## テストフェーズ {#test-phase}

各シャードランナーは割り当てられたテストを実行します。

```sh
tuist test --without-building
```

`--without-building` フラグは、Tuistに再ビルドせずに以前ビルドされた成果物を使用してテストを実行するよう指示します。`TUIST_SHARD_INDEX` / `--shard-index` が `--without-building` なしで設定されています.

<!-- @snippet: ./_xcode-test-options -->

> [!TIP]
> **選択的テスト**
>
> テストシャーディングは<.localized_link href="/guides/features/selective-testing">選択的テスト</.localized_link>とシームレスに連携します。選択的テストグラフはビルドフェーズ中に永続化され、各シャードのために復元されるため、ランナーはプロジェクトを再生成する必要がありません。

## 継続的インテグレーション {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

### GitHub Actions {#github-actions}

マトリックス戦略を使用してシャードを並列実行します。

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

Tuist は `.tuist-shard-child-pipeline.yml` を生成し、 [子パイプライン](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines)。生成されたシャードジョブが継承する `.tuist-shard` テンプレートジョブを定義します:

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

Tuist は `.tuist-shard-continuation.json` を生成し、 [continuation orb](https://circleci.com/developer/orbs/orb/circleci/continuation)。`shard-plan-id` パラメータは継続後の設定で宣言する必要があります:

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

Tuist はシャードごとに 1 つのステップを持つ `.tuist-shard-pipeline.yml` を生成します。`buildkite-agent pipeline upload` でアップロードします。:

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

生成された各ステップの環境には `TUIST_SHARD_INDEX` と `TUIST_SHARD_PLAN_ID` が設定されています。共有スクリプトを使用して、各シャードステップにテストコマンドを追加します:

```bash
# .buildkite/shard-step.sh
#!/bin/bash
tuist auth login
tuist test --without-building
```

### Codemagic {#codemagic}

Codemagic は動的マトリクスジョブをサポートしていないため、シャードごとに個別のワークフローを定義します。Tuist はビルドワークフロー内で使用するために `TUIST_SHARD_MATRIX` と `TUIST_SHARD_COUNT` を `CM_ENV` ファイルに書き込みます。Codemagic の `CM_ENV` はワークフロー単位でスコープされるため、正確なシャードプラン識別子はワークフロー境界を越えません。テストワークフローはリファレンスベースのシャードルックアップにフォールバックします:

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

Bitrise では、Tuist は `.tuist-shard-matrix.json`（`shard_plan_id` を含む）を `BITRISE_DEPLOY_DIR` に書き込み、下流のパイプラインステージでビルドアーティファクトとして利用できるようにします。各テストワークフローは、ダウンロードしたアーティファクトから `envman` を使用してプラン ID を抽出し、テストコマンドの環境に渡します:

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
> Bitrise は実行時の動的な並列ジョブ作成をサポートしていません。パイプラインステージで固定数のシャードワークフローを定義してください。ステージ内のワークフローは自動的に並列で実行されます。

## 共有ボリューム {#shared-volumes}

デフォルトでは、ビルドフェーズで `.xctestproducts` バンドルをリモートストレージにアップロードし、各シャードランナーがそれをダウンロードします。CIプロバイダーが **共有ボリューム** （ジョブ間でマウントされる永続ストレージ）をサポートしている場合、テスト成果物を共有ファイルシステム経由で渡すことで、このアップロードとダウンロードを完全にスキップできます。

これにより、特に大規模なテストバンドルにおいて、シャードの起動時間を大幅に短縮できます。

共有ボリュームを使用するには:

1. における **ビルドフェーズ**, で、共有ボリュームを指す `-testProductsPath` を（`--` の後に）渡し、リモートアップロードをスキップするために `--shard-skip-upload` を追加します:

```sh
tuist test \
  --build-only \
  --shard-total 5 \
  --shard-skip-upload \
  -- \
  -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

2. における **テストフェーズ**, で、Tuistがテスト成果物をダウンロードする代わりにローカルから読み取れるよう、同じ `-testProductsPath` を渡します:

```sh
tuist test --without-building -- -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

| フラグ | 環境変数 | 説明 |
|------|---------------------|-------------|
| `--shard-skip-upload` | `TUIST_TEST_SHARD_SKIP_UPLOAD` | テスト成果物バンドルのリモートストレージへのアップロードをスキップ |

## 自己管理アーティファクト {#self-managed-artifacts}

CIプロバイダーにすでにアーティファクトのアップロードとダウンロードのステップがある場合、Tuistにアーカイブと展開を任せ、CIに転送を任せることができます。

1. における **ビルドフェーズ**, で、Tuistがテスト成果物をアップロードする代わりに最適化されたシャードアーカイブをローカルに書き込むよう、`--shard-archive-path` を渡します:

```sh
tuist test \
  --build-only \
  --shard-total 5 \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

2. CIのネイティブなアーティファクトステップを使用して、そのアーカイブをアップロードします。

3. 各 **テストフェーズ** ジョブでアーカイブをダウンロードし、同じパスを Tuist に渡します:

```sh
tuist test \
  --without-building \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

`--shard-archive-path` を設定すると、Tuist はリモートへのテスト成果物の転送をスキップし、代わりにローカルのアーカイブを使用します。`--shard-skip-upload` も併せて指定した場合、アーカイブパスが優先されます。

選択的テストですべてのテストターゲットがスキップされた場合など、実行するテストがない場合、ビルドフェーズは空のシャードマトリクスを出力し、アーカイブは書き込みません。マトリクスにシャードが含まれている場合にのみ、アップロードステップを実行してください。

> [!IMPORTANT]
> 並行実行間の競合を避けるため、ワークフロー実行ごとに一意のパスを使用してください（例：CI 実行 ID を含める）。また、ランナーに古いデータが蓄積されるのを防ぐため、シャーディング完了後にシャードアーカイブをクリーンアップしてください。

### 名前空間 {#namespace}

[名前空間](https://namespace.so) ランナーは GitHub Actions の成果物とスムーズに連携します。`TUIST_TEST_SHARD_ARCHIVE_PATH` を一度設定してビルドジョブでシャードアーカイブをローカルに書き込み、アップロードした後、`tuist test` を実行する前に各シャードジョブでダウンロードしてください。:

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
