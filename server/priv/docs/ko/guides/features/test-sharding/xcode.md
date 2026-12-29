---
{
  "title": "Xcode 테스트 샤딩",
  "titleTemplate": ":title · 테스트 샤딩 · 기능 · 가이드 · Tuist",
  "description": "Tuist 테스트 샤딩으로 Xcode 테스트를 여러 CI 러너에 분산하세요."
}
---
# Xcode 테스트 샤딩 {#xcode-test-sharding}

> [!IMPORTANT]
> **필수 조건**
>
> - <.localized_link href="/guides/features/test-insights/xcode">Xcode 테스트 인사이트</.localized_link>가 구성되어 있어야 합니다. 샤딩은 최근 30일간의 테스트 인사이트 실행 시간을 사용하여 샤드를 균형 있게 분할하며, 인사이트가 없으면 모든 샤드가 스위트가 알려지지 않은 상태로 실행됩니다.

Xcode 프로젝트의 테스트 샤딩은 `tuist xcodebuild build-for-testing`를 사용하여 샤드 계획을 생성하고, `tuist xcodebuild test`를 사용하여 각 샤드를 실행합니다.

## 작동 방식 {#how-it-works}

테스트 샤딩은 두 단계의 워크플로를 따릅니다.

1. **빌드 단계:** Tuist는 빌드된 `.xctestrun` 파일에서 테스트 모듈을 읽고 **샤드 계획** 을 서버에 생성합니다. 서버는 최근 30일간의 과거 테스트 실행 시간 데이터를 사용하여 각 샤드가 대략 동일한 시간이 걸리도록 테스트를 샤드에 분배합니다. 빌드 단계는 **샤드 매트릭스** 를 출력하며, CI 시스템은 이를 사용하여 병렬 러너를 생성합니다.
2. **테스트 단계:** 각 CI 러너는 **샤드 인덱스** 와 정확한 **샤드 계획 식별자**, 를 전달받은 후 해당 계획의 테스트 선택을 실행합니다.

스위트 단위 세분화를 사용하면, 서버는 현재 `.xctestrun`의 각 모듈에 대해 현재 브랜치에서 최근 CI 실행이 보고한 스위트를 사용하며, 브랜치 기록이 없는 모듈의 경우 프로젝트의 기본 브랜치 기록을 대체로 사용합니다. 여러 실행 결과를 종합하면 샤딩이나 선택적 테스트로 인해 최신 보고서에서 제외된 스위트도 유지할 수 있습니다. 서버는 각 스위트의 소요 시간을 현재 브랜치의 최근 30일간 CI 실행 기록을 바탕으로 추정하며, 해당 기록이 없으면 기본 브랜치 기록을, 그것도 없으면 모든 브랜치의 실행 기록을 참조합니다. 이를 통해 스위트를 분할하거나 실행 속도를 변경한 브랜치는 첫 실행 이후 자체 소요 시간을 기준으로 계획할 수 있습니다.

`--shard-granularity suite`를 사용하면, Tuist는 알려진 스위트를 요청된 샤드 수에 맞게 균형 있게 분배하고 마지막 샤드를 포괄 샤드로 사용합니다. 예를 들어, `--shard-total 5`는 샤드 인덱스 `0`부터 `4`까지를 생성하며, 샤드 인덱스 `4`가 포괄 샤드가 됩니다. 일반 샤드는 할당된 스위트에 대해 `-only-testing`를 사용하여 실행됩니다. 마지막 샤드는 `-only-testing` 없이 실행되고 이전 샤드에 할당된 모든 스위트에 대해 `-skip-testing`를 전달하므로, 계획된 스위트와 새로 추가된 스위트 또는 과거 인벤토리에 없는 스위트를 실행합니다. 모듈 세분화는 `.xctestrun` 파일이 모듈 목록을 제공하므로 포괄 샤드가 필요하지 않습니다.

## 빌드 단계 {#build-phase}

테스트를 빌드하고 샤드 계획을 생성합니다.

```sh
tuist xcodebuild build-for-testing \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-total 5
```

이 명령어는 다음 작업을 수행합니다.
1. `xcodebuild build-for-testing`로 테스트를 빌드합니다.
2. 과거 실행 시간 데이터를 사용하여 Tuist 서버에 샤드 계획을 생성합니다.
3. `.xctestproducts` 번들을 업로드하거나 샤드 러너에서 사용할 수 있도록 샤드 아카이브를 기록합니다.
4. CI 시스템용 샤드 매트릭스를 출력합니다.

<!-- @snippet: ./_xcode-build-options -->

## 테스트 단계 {#test-phase}

각 샤드 러너는 할당된 테스트를 실행합니다.

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

<!-- @snippet: ./_xcode-test-options -->

## 지속적 통합 {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

### GitHub Actions {#github-actions}

매트릭스 전략을 사용하여 샤드를 병렬로 실행합니다.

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

Tuist는 `.tuist-shard-child-pipeline.yml`을 생성하며, 이를 [자식 파이프라인](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines)으로 트리거합니다. 생성된 샤드 작업이 확장할 `.tuist-shard` 템플릿 작업을 정의합니다.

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

Tuist는 다음을 위한 매개변수가 포함된 `.tuist-shard-continuation.json`을 생성합니다. [continuation orb](https://circleci.com/developer/orbs/orb/circleci/continuation). `shard-plan-id` 매개변수는 이어지는 구성에서 선언해야 합니다:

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

Tuist는 샤드당 하나의 단계로 `.tuist-shard-pipeline.yml`을 생성합니다. `buildkite-agent pipeline upload`로 업로드하세요.:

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

생성된 각 단계의 환경에는 `TUIST_SHARD_INDEX`와 `TUIST_SHARD_PLAN_ID`가 설정됩니다. 공유 스크립트를 사용하여 각 샤드 단계에 테스트 명령어를 추가하세요.

```bash
# .buildkite/shard-step.sh
#!/bin/bash
tuist auth login
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

### Codemagic {#codemagic}

Codemagic은 동적 매트릭스 잡을 지원하지 않으므로 샤드별로 별도의 워크플로를 정의해야 합니다. Tuist는 빌드 워크플로 내에서 사용할 수 있도록 `TUIST_SHARD_MATRIX`와 `TUIST_SHARD_COUNT`를 `CM_ENV` 파일에 기록합니다. Codemagic의 `CM_ENV`는 워크플로 범위로 지정되므로 정확한 샤드 플랜 식별자가 워크플로 경계를 넘지 않습니다. 따라서 테스트 워크플로는 참조 기반 샤드 조회로 대체됩니다.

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

Bitrise에서 Tuist는 `shard_plan_id`를 포함한 `.tuist-shard-matrix.json`을 `BITRISE_DEPLOY_DIR`에 기록하여 다운스트림 파이프라인 단계에서 빌드 아티팩트로 사용할 수 있게 합니다. 각 테스트 워크플로는 `envman`을 사용하여 다운로드한 아티팩트에서 플랜 ID를 추출하고, 이를 테스트 명령어의 환경으로 전달합니다.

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
> Bitrise는 런타임에 동적 병렬 잡 생성을 지원하지 않습니다. 파이프라인 단계에 고정된 수의 샤드 워크플로를 정의하세요. 단계 내 워크플로는 자동으로 병렬 실행됩니다.

## 공유 볼륨 {#shared-volumes}

기본적으로 빌드 단계에서는 `.xctestproducts` 번들을 원격 스토리지에 업로드하고, 각 샤드 러너가 이를 다운로드합니다. CI 제공업체가 **공유 볼륨** (잡 간에 마운트되는 영구 스토리지)을 지원하는 경우, 공유 파일시스템을 통해 테스트 산출물을 전달하여 이 업로드/다운로드 과정을 완전히 건너뛸 수 있습니다.

이렇게 하면 특히 대규모 테스트 번들의 경우 샤드 시작 시간을 크게 단축할 수 있습니다.

공유 볼륨을 사용하려면:

1. 다음  **빌드 단계**, 에서 공유 볼륨을 가리키도록 `-testProductsPath`를 전달하고 `--shard-skip-upload`을 추가하여 원격 업로드를 건너뜁니다.

```sh
tuist xcodebuild build-for-testing \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-total 5 \
  --shard-skip-upload \
  -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

2. 다음  **테스트 단계**, 에서 동일한 `-testProductsPath`를 전달하여 Tuist가 테스트 산출물을 다운로드하지 않고 로컬에서 읽도록 합니다.

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

> [!IMPORTANT]
> 동시 실행 간의 충돌을 방지하려면 워크플로 실행마다 고유한 경로를 사용하세요(예: CI 실행 ID 포함). 또한 볼륨에 오래된 데이터가 누적되는 것을 방지하기 위해 샤딩이 완료된 후 테스트 산출물을 정리해야 합니다.

| 플래그 | 환경 변수 | 설명 |
|------|---------------------|-------------|
| `--shard-skip-upload` | `TUIST_TEST_SHARD_SKIP_UPLOAD` | 테스트 산출물 번들을 원격 스토리지에 업로드하지 않음 |

## 자체 관리 아티팩트 {#self-managed-artifacts}

CI 제공업체에 이미 아티팩트 업로드 및 다운로드 단계가 있는 경우, Tuist가 아카이브 및 압축 해제를 처리하고 CI가 전송을 처리하도록 할 수 있습니다.

1. 다음  **빌드 단계**, 에서 `--shard-archive-path`를 전달하여 Tuist가 테스트 산출물을 업로드하는 대신 최적화된 샤드 아카이브를 로컬에 기록하도록 합니다.

```sh
tuist xcodebuild build-for-testing \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-total 5 \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

2. CI의 기본 아티팩트 단계를 사용하여 해당 아카이브를 업로드합니다.

3. 각  **테스트 단계**  잡에서 아카이브를 다운로드하고 동일한 경로를 Tuist에 다시 전달합니다.

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

`--shard-archive-path`가 설정되면 Tuist는 원격 테스트 산출물 전송을 건너뛰고 로컬 아카이브를 대신 사용합니다. `--shard-skip-upload`도 함께 전달하면 아카이브 경로가 우선 적용됩니다.

### 네임스페이스 {#namespace}

[네임스페이스](https://namespace.so) 러너는 GitHub Actions 아티팩트와 원활하게 연동됩니다. 빌드 잡에서 샤드 아카이브를 로컬에 생성하도록 `TUIST_TEST_SHARD_ARCHIVE_PATH`를 한 번 설정한 후 업로드하고, 각 샤드 잡에서 `tuist xcodebuild test`를 실행하기 전에 다운로드하세요.:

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
