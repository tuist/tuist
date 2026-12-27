---
{
  "title": "Oluşturulan Xcode projesi",
  "titleTemplate": ":title · Test parçalama · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Test Parçalama ile Tuist tarafından oluşturulan bir Xcode projesindeki testleri birden fazla CI çalıştırıcısına dağıtın."
}
---
# Oluşturulan Xcode projesi {#generated-xcode-project-test-sharding}

Oluşturulan projeler için test parçalama, hem derleme hem de test aşamalarında `tuist test` komutunu kullanır.

## Nasıl çalışır {#how-it-works}

Test parçalama iki aşamalı bir iş akışını takip eder:

1. **Derleme aşaması:** Tuist, derlenen `.xctestrun` dosyasından test modüllerini okur ve bir **shard planı** oluşturur. Sunucu, son 30 güne ait geçmiş test süreleri verilerini kullanarak testleri shard'lar arasında dağıtır, böylece her shard yaklaşık olarak aynı sürede tamamlanır. Derleme aşaması bir **shard matrisi** çıktısı verir ve CI sisteminiz bu matrisi paralel çalıştırıcılar oluşturmak için kullanır.
2. **Test aşaması:** Her sürekli entegrasyon çalıştırıcısı bir **shard indeksi** ve tam **shard plan tanımlayıcısını**, alır ve ardından o planın test seçimini çalıştırır.

`--shard-granularity suite` kullanıldığında sunucu, mevcut `.xctestrun` içindeki her modül için branch'inizdeki son CI çalıştırmalarının raporladığı suite'leri kullanır; branch geçmişi bulunmayan modüller için ise projenin varsayılan branch'ine geri döner. Birden fazla çalıştırmanın birleştirilmesi, parçalanmış veya seçici bir çalıştırmanın en son raporda yer vermediği suite'lerin korunmasını sağlar. Sunucu, her suite'in süresini branch'inizdeki son 30 günlük CI çalıştırmalarından, ardından varsayılan branch'teki çalıştırmalardan ve her iki branch'te de çalıştırılmamış bir suite için tüm branch'lerdeki çalıştırmalardan tahmin eder; böylece bir suite'i bölen veya hızlandıran bir branch, ilk çalıştırmasının ardından kendi sürelerine göre planlanır.

Tuist, bu bilinen suite'leri istenen shard sayısına göre dengeler ve son shard'ı kapsayıcı olarak kullanır. Örneğin, `--shard-total 5`, shard indeksi `4` kapsayıcı olacak şekilde `0` ile `4` arasındaki shard indekslerini üretir. Normal shard'lar, atandıkları suite'ler için `-only-testing` ile çalışır. Son shard, `-only-testing` olmadan çalışır ve önceki shard'lara atanan her suite için `-skip-testing` parametresini iletir; böylece yeni eklenen, yeniden adlandırılan veya geçmiş envanterde bulunmayan suite'leri de çalıştırır. Modül granülerliği, `.xctestrun` dosyası modül listesini sağladığı için kapsayıcıya ihtiyaç duymaz.

## Derleme aşaması {#build-phase}

Projenizi oluşturun, testlerinizi derleyin ve bir shard planı oluşturun:

```sh
tuist test --build-only --shard-total 5
```

`--build-only` bayrağı, Tuist'e testleri çalıştırmadan derlemesini söyler. Shard planlama bayraklarını (`--shard-min`/`--shard-max`/`--shard-total`) `--build-only` olmadan geçirirseniz Tuist hata verir.

Bu komut:
1. Manifestlerinizden Xcode projesini oluşturur
2. Testlerinizi derler
3. Geçmiş süre verilerini kullanarak Tuist sunucusunda bir shard planı oluşturur
4. `.xctestproducts` paketini yükler veya shard çalıştırıcılarının kullanımı için bir shard arşivi yazar
5. CI sisteminiz için bir shard matrisi çıktısı verir
6. <.localized_link href="/guides/features/selective-testing">seçici test</.localized_link> grafiğini (varsa) kalıcı hale getirir, böylece shard çalıştırıcılarının projeyi yeniden oluşturmasına gerek kalmaz

<!-- @snippet: ./_xcode-build-options -->

## Test aşaması {#test-phase}

Her shard çalıştırıcısı kendisine atanan testleri çalıştırır:

```sh
tuist test --without-building
```

`--without-building` bayrağı, Tuist'e yeniden derlemek yerine önceden derlenmiş ürünleri kullanarak testleri çalıştırmasını söyler. `TUIST_SHARD_INDEX` / `--shard-index` `--without-building` olmadan ayarlanırsa Tuist hata verir.

<!-- @snippet: ./_xcode-test-options -->

> [!TIP]
> **Seçici test**
>
> Test parçalama, <.localized_link href="/guides/features/selective-testing">seçici test</.localized_link> ile sorunsuz çalışır. Seçici test grafiği derleme aşamasında kalıcı hale getirilir ve her shard için geri yüklenir, böylece çalıştırıcıların projeyi yeniden oluşturmasına gerek kalmaz.

## Sürekli entegrasyon {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

### GitHub Actions {#github-actions}

Shard'ları paralel olarak çalıştırmak için bir matris stratejisi kullanın:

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

Tuist, bir `.tuist-shard-child-pipeline.yml` dosyası oluşturur ve bunu bir [alt pipeline](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines). Oluşturulan shard işlerinin genişlettiği bir `.tuist-shard` şablon işi tanımlayın:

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

Tuist, bir `.tuist-shard-continuation.json` dosyası oluşturur [continuation orb](https://circleci.com/developer/orbs/orb/circleci/continuation). `shard-plan-id` parametresi devam eden yapılandırmanızda bildirilmelidir:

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

Tuist, her shard için bir adım içeren bir `.tuist-shard-pipeline.yml` dosyası oluşturur. Bunu `buildkite-agent pipeline upload` ile yükleyin:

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

Oluşturulan her adımın ortamında `TUIST_SHARD_INDEX` ve `TUIST_SHARD_PLAN_ID` ayarlanır. Paylaşılan bir komut dosyası kullanarak her shard adımına test komutunu ekleyin:

```bash
# .buildkite/shard-step.sh
#!/bin/bash
tuist auth login
tuist test --without-building
```

### Codemagic {#codemagic}

Codemagic dinamik matris işlerini desteklemez, bu nedenle her shard için ayrı bir iş akışı tanımlayın. Tuist, derleme iş akışı içinde kullanılmak üzere `TUIST_SHARD_MATRIX` ve `TUIST_SHARD_COUNT` değerlerini `CM_ENV` dosyasına yazar. Codemagic'in `CM_ENV` değeri iş akışı kapsamındadır, bu nedenle tam shard plan tanımlayıcısı iş akışı sınırlarını aşmaz; test iş akışları referans tabanlı shard aramasına geri döner:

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

Bitrise'ta Tuist, `.tuist-shard-matrix.json` dosyasını (`shard_plan_id` dahil) `BITRISE_DEPLOY_DIR` dizinine yazar ve bunu aşağı akış pipeline aşamaları için bir derleme artefaktı olarak kullanılabilir hale getirir. Her test iş akışı, `envman` kullanarak indirilen artefaktten plan kimliğini çıkarır ve böylece test komutunun ortamına ulaşmasını sağlar:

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
> Bitrise, çalışma zamanında dinamik paralel iş oluşturmayı desteklemez. Pipeline aşamalarınızda sabit sayıda shard iş akışı tanımlayın; bir aşamadaki iş akışları otomatik olarak paralel çalışır.

## Paylaşılan birimler {#shared-volumes}

Varsayılan olarak, derleme aşaması `.xctestproducts` paketini uzak depolamaya yükler ve her shard çalıştırıcısı bunu indirir. CI sağlayıcınız **paylaşılan birimleri** (işler arasında bağlanan kalıcı depolama) destekliyorsa, test ürünlerini paylaşılan bir dosya sistemi üzerinden geçirerek bu yükleme/indirme işlemini tamamen atlayabilirsiniz.

Bu, özellikle büyük test paketleri için shard başlangıç süresini önemli ölçüde azaltabilir.

Paylaşılan birimleri kullanmak için:

1. Şu **derleme aşamasında**, paylaşılan bir birimi işaret eden `-testProductsPath` parametresini (`--` sonrasında) iletin ve uzak yüklemeyi atlamak için `--shard-skip-upload` ekleyin:

```sh
tuist test \
  --build-only \
  --shard-total 5 \
  --shard-skip-upload \
  -- \
  -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

2. Şu **test aşaması**, aynı `-testProductsPath` parametresini iletin, böylece Tuist test ürünlerini indirmek yerine yerel olarak okur:

```sh
tuist test --without-building -- -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

| Bayrak | Ortam değişkeni | Açıklama |
|------|---------------------|-------------|
| `--shard-skip-upload` | `TUIST_TEST_SHARD_SKIP_UPLOAD` | Test ürünleri paketinin uzak depolamaya yüklenmesini atla |

## Kendi yönettiğiniz artefaktlar {#self-managed-artifacts}

CI sağlayıcınızda zaten artefakt yükleme ve indirme adımları varsa, Tuist'in arşivleme ve çıkarma işlemlerini yönetmesine izin verebilir ve taşıma işlemini CI'ınıza bırakabilirsiniz.

1. Şu **derleme aşamasında**, test ürünlerini yüklemek yerine Tuist'in optimize edilmiş shard arşivini yerel olarak yazması için `--shard-archive-path` parametresini iletin:

```sh
tuist test \
  --build-only \
  --shard-total 5 \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

2. Bu arşivi CI'ınızın yerel artefakt adımıyla yükleyin.

3. Her **test aşaması** işinde, arşivi indirin ve aynı yolu Tuist'e geri iletin:

```sh
tuist test \
  --without-building \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

`--shard-archive-path` ayarlandığında, Tuist uzak test ürünleri aktarımını atlar ve bunun yerine yerel arşivi kullanır. Ayrıca `--shard-skip-upload` parametresini de geçirirseniz, arşiv yolu öncelik kazanır.

Çalıştırılacak test olmadığında, örneğin seçici test her bir test hedefini atladığında, derleme aşaması boş bir shard matrisi çıktısı verir ve herhangi bir arşiv yazmaz. Yükleme adımını yalnızca matriste shard bulunduğunda çalıştırın.

> [!ÖNEMLİ]
> Eşzamanlı çalıştırmalar arasında çakışmaları önlemek için her iş akışı çalıştırmasında benzersiz bir yol kullanın (ör. CI çalıştırma kimliğini ekleyin). Runner'da eski verilerin birikmesini önlemek için shard işlemi tamamlandıktan sonra shard arşivini de temizlemelisiniz.

### İsim Alanı {#namespace}

[İsim Alanı](https://namespace.so) runner'lar GitHub Actions artefaktlarıyla iyi çalışır. Derleme işinin shard arşivini yerel olarak yazması için `TUIST_TEST_SHARD_ARCHIVE_PATH` değişkenini bir kez ayarlayın, arşivi yükleyin ve `tuist test` komutunu çalıştırmadan önce her shard işinde indirin.:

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
