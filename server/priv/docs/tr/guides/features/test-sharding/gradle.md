---
{
  "title": "Gradle Test Sharding",
  "titleTemplate": ":title · Test Sharding · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Test Sharding ile Gradle testlerini birden fazla CI çalıştırıcısına dağıtın."
}
---
# Gradle test sharding {#gradle-test-sharding}

Tuist Gradle eklentisi, test sharding için yerleşik destek içerir. Projelerinizin test görevlerinin önceki CI çalıştırmalarında Tuist tarafından kaydedilen test paketlerini planlar ve geçmiş süre verilerine dayanarak dengeli shard planları oluşturmak için Tuist sunucusunu kullanır.

> [!IMPORTANT]
> **Gereksinimler**
>
> - <.localized_link href="/guides/features/test-insights/gradle">Test içgörüleri</.localized_link> yapılandırılmış olmalıdır

## Nasıl çalışır {#how-it-works}

Test sharding iki aşamalı bir iş akışını takip eder:

1. **Derleme aşaması:** Tuist bir **shard planı** sunucuda oluşturur. Sunucu, testleri shard'lar arasında dağıtmak ve her shard'ın yaklaşık olarak aynı sürede tamamlanmasını sağlamak için son 30 güne ait geçmiş test süre verilerini kullanır. Derleme aşaması, CI sisteminizin paralel çalıştırıcılar oluşturmak için kullanacağı bir **shard matrisi** çıktısını verir.
2. **Test aşaması:** Her CI çalıştırıcısı bir **shard indeksi** alır ve yalnızca o shard'a atanan testleri çalıştırır. Son shard, başka bir shard'a atanmamış tüm test paketlerini de çalıştırır.

## Derleme aşaması {#build-phase}

`tuistPrepareTestShards` görevini kullanarak test shard'larını hazırlayın:

```sh
./gradlew tuistPrepareTestShards \
  -PtuistShardMax=5
```

Bu görev:
1. Shard edilecek test görevine sahip projeleri, onları derlemeden bulur
2. Son 30 gün içinde bu projeler için kaydedilen test paketlerinden ve sürelerinden yola çıkarak Tuist sunucusunda bir shard planı oluşturur
3. CI sisteminiz için bir shard matrisi çıktısı verir

Henüz hiçbir test paketi kaydedilmemişse, örneğin ilk çalıştırmada, plan tüm testleri çalıştıran tek bir shard'a sahip olur.

### Derleme seçenekleri {#build-options}

Gradle proje özellikleri aracılığıyla sharding'i yapılandırın:

| Özellik | Açıklama |
|----------|-------------|
| `-PtuistShardMax=<N>` | Maksimum shard sayısı (varsayılan: 2) |
| `-PtuistShardMin=<N>` | Minimum shard sayısı |
| `-PtuistShardMaxDuration=<MS>` | Shard başına milisaniye cinsinden hedef maksimum süre |
| `-PtuistShardTestTask=<NAME>` | Testleri shard edilen test görevi, örneğin `testDebugUnitTest`. Varsayılan olarak derlemedeki tüm test görevidir |

Birden fazla derleme varyantına sahip Android projelerinin her varyant için bir birim test görevi vardır. Shard'larınızın çalıştırdığı varyanta `-PtuistShardTestTask` ayarını yapın, böylece yalnızca buna sahip olan projeler planlanır:

```sh
./gradlew tuistPrepareTestShards \
  -PtuistShardMax=5 \
  -PtuistShardTestTask=testDebugUnitTest
```

Shard referansı, CI ortam değişkenlerinden (`GITHUB_RUN_ID`, `CI_PIPELINE_ID` vb.) otomatik olarak türetilir veya `TUIST_SHARD_REFERENCE` ortam değişkeni aracılığıyla açıkça ayarlanabilir.

## Test aşaması {#test-phase}

Her shard çalıştırıcısı, standart `test` görevini kullanarak kendisine atanan testleri çalıştırır. `TUIST_SHARD_INDEX` ayarlandığında, eklenti sunucudan shard atamasını otomatik olarak alır ve test yürütmesini yalnızca atanan test paketlerini içerecek şekilde filtreler. Shard'a atanmış paketi olmayan projelerdeki test görevleri atlanır.

Son shard her test görevini çalıştırır ve diğer shard'lara atanan paketleri hariç tutar, böylece henüz kaydedilmiş çalıştırması olmayan paketler, örneğin yeni eklenenler, yine de çalıştırılır.

```sh
TUIST_SHARD_INDEX=0 ./gradlew test
```

Derleme aşamasında `-PtuistShardTestTask` ayarladıysanız, her shard'da aynı görevi çalıştırın, örneğin `./gradlew testDebugUnitTest`.

## Sürekli entegrasyon {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

Her derleme ve parçalama işinin kimlik doğrulaması yapması gerekir. GitHub Actions ve CircleCI'da ve Bitrise'ta bir <.localized_link href="/guides/server/authentication#bitrise">güven politikası</.localized_link> ile eklenti, etkinleştirildiğinde işin OIDC kimliğiyle oturum açar; örneğin GitHub Actions'ta `permissions: id-token: write` izniyle. Aksi takdirde, bir hesap belirtecini `TUIST_TOKEN` olarak tanımlayın. <.localized_link href="/guides/server/authentication#gradle-plugin-authentication">Gradle eklentisi kimlik doğrulaması</.localized_link> bölümüne bakın. Aşağıdaki örnekler bu adımı atlamaktadır.

### GitHub Actions {#github-actions}

Shard'ları paralel olarak çalıştırmak için bir matrix stratejisi kullanın:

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

Tuist, bir `.tuist-shard-child-pipeline.yml` dosyası oluşturur; bunu bir [alt pipeline olarak tetikleyebilirsiniz](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines). Oluşturulan shard işlerinin genişlettiği bir `.tuist-shard` şablon işi tanımlayın:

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

Alt pipeline bir `.tuist-shard` iş şablonuna ihtiyaç duyar:

```yaml
# .gitlab/shard-template.yml
.tuist-shard:
  script:
    - ./gradlew test
```

### CircleCI {#circleci}

Tuist, bir `.tuist-shard-continuation.json` dosyası oluşturur [continuation orb için parametreler içerir](https://circleci.com/developer/orbs/orb/circleci/continuation):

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

Tuist, shard başına bir adım içeren bir `.tuist-shard-pipeline.yml` dosyası oluşturur. `buildkite-agent pipeline upload` ile yükleyin:

```yaml
# pipeline.yml
steps:
  - label: "Build test shards"
    command: |
      ./gradlew tuistPrepareTestShards -PtuistShardMax=5
      buildkite-agent pipeline upload .tuist-shard-pipeline.yml
```

Oluşturulan her adımın ortamında `TUIST_SHARD_INDEX` ayarlanır. Paylaşılan bir komut dosyası kullanarak her shard adımına test komutunu ekleyin:

```bash
# .buildkite/shard-step.sh
#!/bin/bash
./gradlew test
```

### Codemagic {#codemagic}

Codemagic dinamik matrix işlerini desteklemez, bu nedenle shard başına ayrı bir iş akışı tanımlayın. Tuist, her iş akışında kullanılmak üzere `TUIST_SHARD_MATRIX` ve `TUIST_SHARD_COUNT` değerlerini `CM_ENV` dosyasına yazar:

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

Bitrise'ta Tuist, `.tuist-shard-matrix.json` dosyasını `BITRISE_DEPLOY_DIR` dizinine yazar ve bunu aşağı akış pipeline aşamaları için bir derleme çıktısı olarak kullanıma sunar. Önceden tanımlanmış paralel iş akışlarıyla Bitrise Pipelines kullanın:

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
> Bitrise, çalışma zamanında dinamik paralel iş oluşturmayı desteklemez. Pipeline aşamalarınızda sabit sayıda shard iş akışı tanımlayın - bir aşamadaki iş akışları otomatik olarak paralel çalışır.

