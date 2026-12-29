---
{
  "title": "Xcode Test Parçalama",
  "titleTemplate": ":title · Test Parçalama · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Test Parçalama ile Xcode testlerini birden fazla CI çalıştırıcısına dağıtın."
}
---
# Xcode test parçalama {#xcode-test-sharding}

> [!IMPORTANT]
> **Gereksinimler**
>
> - <.localized_link href="/guides/features/test-insights/xcode">Xcode test içgörüleri</.localized_link> yapılandırılmış olmalı. Parçalama, parçaları dengelemek için son 30 günün test içgörü sürelerini kullanır ve içgörüler olmadan her parça, test paketi bilinmiyormuş gibi çalışır.

Xcode projeleri için test parçalama, bir parça planı oluşturmak için `tuist xcodebuild build-for-testing` ve her parçayı yürütmek için `tuist xcodebuild test` kullanır.

## Nasıl çalışır {#how-it-works}

Test parçalama iki aşamalı bir iş akışını izler:

1. **Derleme aşaması:** Tuist, derlenen `.xctestrun` dosyasından test modüllerini okur ve bir **parça planı** sunucuda oluşturur. Sunucu, her parçanın aşağı yukarı aynı sürede tamamlanması için testleri parçalar arasında dağıtmak üzere son 30 günün geçmiş test süre verilerini kullanır. Derleme aşaması bir **parça matrisi** üretir ve CI sisteminiz bunu paralel çalıştırıcıları başlatmak için kullanır.
2. **Test aşaması:** Her sürekli entegrasyon çalıştırıcısı bir **parça indeksi** ve tam **parça planı tanımlayıcısını**, alır ve ardından o planın test seçimini yürütür.

Test suite granularity'si kullanıldığında sunucu, mevcut `.xctestrun` içindeki her modül için branch'inizdeki son CI çalıştırmalarının bildirdiği test suite'lerini kullanır; branch geçmişi olmayan modüller için ise projenin varsayılan branch'ine döner. Birden fazla çalıştırmayı birleştirmek, parçalanmış veya seçici bir çalıştırmanın en son raporda hariç tuttuğu test suite'lerinin korunmasını sağlar. Sunucu, her test suite'inin süresini sırasıyla branch'inizdeki son 30 günlük CI çalıştırmalarından, varsayılan branch'teki çalıştırmalardan ve her iki branch'te de hiç çalıştırılmamış bir test suite'i için tüm branch'lerdeki çalıştırmalardan tahmin eder; böylece bir test suite'ini bölen veya hızlandıran bir branch, ilk çalıştırmasından sonra kendi zamanlamalarına göre planlanır.

`--shard-granularity suite` kullanıldığında, Tuist bilinen paketleri istenen parça sayısına göre dengeler ve son parçayı genel yakalayıcı olarak kullanır. Örneğin, `--shard-total 5`, `0` ile `4` arasında parça indeksleri üretir ve `4` parça indeksi genel yakalayıcı olarak kullanılır. Normal parçalar, atandıkları paketler için `-only-testing` ile çalışır. Son parça `-only-testing` olmadan çalışır ve daha önceki parçalara atanan her paket için `-skip-testing` parametresini geçirir, böylece planlanan paketlerinin yanı sıra yeni eklenen paketleri veya geçmiş envanterde eksik olan paketleri çalıştırır. Modül ayrıntı düzeyi genel yakalayıcıya ihtiyaç duymaz çünkü `.xctestrun` dosyası modül listesini sağlar.

## Derleme aşaması {#build-phase}

Testlerinizi derleyin ve bir parça planı oluşturun:

```sh
tuist xcodebuild build-for-testing \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-total 5
```

Bu komut:
1. Testlerinizi `xcodebuild build-for-testing` ile derler
2. Geçmiş süre verilerini kullanarak Tuist sunucusunda bir parça planı oluşturur
3. `.xctestproducts` paketini yükler veya parça çalıştırıcılarının kullanımı için bir parça arşivi yazar
4. CI sisteminiz için bir parça matrisi üretir

<!-- @snippet: ./_xcode-build-options -->

## Test aşaması {#test-phase}

Her parça çalıştırıcısı kendisine atanan testleri yürütür:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

<!-- @snippet: ./_xcode-test-options -->

## Sürekli entegrasyon {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

### GitHub Actions {#github-actions}

Parçaları paralel olarak çalıştırmak için bir matris stratejisi kullanın:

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

Tuist, bir `.tuist-shard-child-pipeline.yml` oluşturur ve bunu bir [alt pipeline](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines). Oluşturulan parça işlerinin genişlettiği bir `.tuist-shard` şablon işi tanımlayın:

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

Tuist, şunun için parametreler içeren bir `.tuist-shard-continuation.json` oluşturur [devam orbu](https://circleci.com/developer/orbs/orb/circleci/continuation). `shard-plan-id` parametresi devam yapılandırmanızda tanımlanmalıdır:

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

Tuist, her shard için bir adım içeren bir `.tuist-shard-pipeline.yml` oluşturur. Bunu `buildkite-agent pipeline upload` komutuyla yükleyin:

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

Oluşturulan her adımın ortamında `TUIST_SHARD_INDEX` ve `TUIST_SHARD_PLAN_ID` ayarlanır. Paylaşılan bir komut dosyası kullanarak her shard adımına test komutunu ekleyin:

```bash
# .buildkite/shard-step.sh
#!/bin/bash
tuist auth login
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

### Codemagic {#codemagic}

Codemagic dinamik matris işlerini desteklemez, bu nedenle her shard için ayrı bir iş akışı tanımlayın. Tuist, derleme iş akışında kullanılmak üzere `TUIST_SHARD_MATRIX` ve `TUIST_SHARD_COUNT` değerlerini `CM_ENV` dosyasına yazar. Codemagic'in `CM_ENV` değeri iş akışı kapsamındadır, bu nedenle tam shard plan tanımlayıcısı iş akışı sınırlarını aşmaz; test iş akışları referans tabanlı shard aramasına geri döner:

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

Bitrise'ta Tuist, `.tuist-shard-matrix.json` dosyasını (`shard_plan_id` dahil) `BITRISE_DEPLOY_DIR` dizinine yazar ve bunu aşağı akış ardışık düzen aşamaları için bir derleme yapısı olarak kullanılabilir hale getirir. Her test iş akışı, test komutunun ortamına aktarılması için `envman` kullanarak indirilen yapıdan plan kimliğini çıkarır:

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
> Bitrise, çalışma zamanında dinamik paralel iş oluşturmayı desteklemez. Ardışık düzen aşamalarınızda sabit bir sayıda shard iş akışı tanımlayın — bir aşamadaki iş akışları otomatik olarak paralel çalışır.

## Paylaşılan birimler {#shared-volumes}

Varsayılan olarak, derleme aşaması `.xctestproducts` paketini uzak depolamaya yükler ve her shard çalıştırıcısı bunu indir. CI sağlayıcınız **paylaşılan birimleri** (işler arasında bağlanan kalıcı depolama) destekliyorsa, test ürünlerini paylaşılan bir dosya sistemi üzerinden geçirerek bu yükleme/indirme işlemini tamamen atlayabilirsiniz.

Bu, özellikle büyük test paketleri için shard başlangıç süresini önemli ölçüde kısaltabilir.

Paylaşılan birimleri kullanmak için:

1. Şurada: **derleme aşamasında**, paylaşılan bir birimi işaret eden `-testProductsPath` parametresini iletin ve uzak yüklemeyi atlamak için `--shard-skip-upload` ekleyin:

```sh
tuist xcodebuild build-for-testing \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-total 5 \
  --shard-skip-upload \
  -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

2. Şurada: **test aşaması**, aynı `-testProductsPath` parametresini iletin, böylece Tuist test ürünlerini indirmek yerine yerel olarak okur:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

> [!IMPORTANT]
> Eşzamanlı çalıştırmalar arasındaki çakışmaları önlemek için her iş akışı çalıştırması için benzersiz bir yol kullanın (örn. CI çalıştırma kimliğini ekleyin). Birimde eski verilerin birikmesini önlemek için shard işlemi tamamlandıktan sonra test ürünlerini de temizlemelisiniz.

| Bayrak | Ortam değişkeni | Açıklama |
|------|---------------------|-------------|
| `--shard-skip-upload` | `TUIST_TEST_SHARD_SKIP_UPLOAD` | Test ürünleri paketini uzak depolamaya yüklemeyi atla |

## Kendi yönettiğiniz yapılar {#self-managed-artifacts}

CI sağlayıcınızda zaten yapı yükleme ve indirme adımları varsa, Tuist'in arşivlemeyi ve çıkarmayı yönetmesine izin verebilir, taşıma işlemini CI'ınıza bırakabilirsiniz.

1. Şurada: **derleme aşamasında**, test ürünlerini yüklemek yerine Tuist'in optimize edilmiş shard arşivini yerel olarak yazması için `--shard-archive-path` parametresini iletin:

```sh
tuist xcodebuild build-for-testing \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-total 5 \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

2. Bu arşivi CI'ınızın yerel yapı adımı kullanarak yükleyin.

3. Her bir **test aşaması** işinde, arşivi indirin ve aynı yolu Tuist'e geri iletin:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

`--shard-archive-path` ayarlandığında, Tuist uzak test ürünleri aktarımını atlar ve bunun yerine yerel arşivi kullanır. Ayrıca `--shard-skip-upload` parametresini de iletirseniz, arşiv yolu öncelik kazanır.

### İsim alanı {#namespace}

[İsim alanı](https://namespace.so) Runner'lar GitHub Actions artifact'larıyla uyumlu çalışır. `TUIST_TEST_SHARD_ARCHIVE_PATH` değişkenini bir kez ayarlayarak build job'ının shard arşivini yerel olarak yazmasını sağlayın, bunu yükleyin ve `tuist xcodebuild test` komutunu çalıştırmadan önce her shard job'ında indirin.:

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
