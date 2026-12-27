---
{
  "title": "Gradle-ის ტესტების შარდირება",
  "titleTemplate": ":title · ტესტების შარდირება · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "Tuist-ის ტესტების შარდირებით ნაწილდება Gradle-ის ტესტები რამდენიმე CI რანერზე."
}
---
# Gradle-ის ტესტების შარდირება {#gradle-test-sharding}

Tuist-ის Gradle პლაგინი შეიცავს ტესტების შარდირების ჩაშენებულ მხარდაჭერას. ის გეგმავს ტესტების ნაკრებებს, რომლებიც Tuist-მა ჩაიწერა თქვენი პროექტების სატესტო ამოცანების წინა CI გაშვებებისას და იყენებს Tuist სერვერს ისტორიული დროის მონაცემებზე დაყრდნობით შარდების დაბალანსებული გეგმების შესაქმნელად.

> [!IMPORTANT]
> **მოთხოვნები**
>
> - <.localized_link href="/guides/features/test-insights/gradle">ტესტების ინსაითები</.localized_link> უნდა იყოს კონფიგურირებული

## როგორ მუშაობს {#how-it-works}

ტესტების შარდირება ორფაზიან სამუშაო პროცესს მიჰყვება:

1. **აგების ფაზა:** Tuist ქმნის **შარდის გეგმას** სერვერზე თქვენი პროექტებისთვის ჩაწერილი ტესტების ნაკრებებიდან. სერვერი იყენებს ტესტების შესრულების ისტორიულ მონაცემებს ბოლო 30 დღის განმავლობაში, რათა გაანაწილოს ტესტები შარდებს შორის ისე, რომ თითოეულ შარდს დაახლოებით იგივე დრო დასჭირდეს. აგების ფაზა გამოიტანს **შარდების მატრიცას** რომელსაც თქვენი CI სისტემა იყენებს პარალელური რანერების გასაშვებად.
2. **ტესტირების ფაზა:** თითოეული CI რანერი იღებს **შარდის ინდექსს** და ასრულებს მხოლოდ იმ ტესტებს, რომლებიც მინიჭებულია ამ შარდს. ბოლო შარდი ასევე აშვებს ყველა ტესტის ნაკრებს, რომელიც სხვა შარდს არ არის მინიჭებული.

## აგების ფაზა {#build-phase}

მოამზადეთ ტესტების შარდები `tuistPrepareTestShards` ამოცანის გამოყენებით:

```sh
./gradlew tuistPrepareTestShards \
  -PtuistShardMax=5
```

ეს ამოცანა:
1. პოულობს პროექტებს, რომლებსაც აქვთ დასაშარდებად განკუთვნილი სატესტო ამოცანა, მათი კომპილირების გარეშე
2. ქმნის შარდის გეგმას Tuist სერვერზე ბოლო 30 დღის განმავლობაში ამ პროექტებისთვის ჩაწერილი ტესტების ნაკრებებიდან და დროის მონაცემებიდან
3. გამოიტანს შარდების მატრიცას თქვენი CI სისტემისთვის

როდესაც ტესტების ნაკრებები ჯერ არ არის ჩაწერილი, მაგალითად, პირველი გაშვებისას, გეგმას აქვს ერთი შარდი, რომელიც აშვებს ყველა ტესტს.

### აგების პარამეტრები {#build-options}

შარდირების კონფიგურაცია Gradle-ის პროექტის თვისებების მეშვეობით:

| თვისება | აღწერა |
|----------|-------------|
| `-PtuistShardMax=<N>` | შარდების მაქსიმალური რაოდენობა (ნაგულისხმევი: 2) |
| `-PtuistShardMin=<N>` | შარდების მინიმალური რაოდენობა |
| `-PtuistShardMaxDuration=<MS>` | მაქსიმალური სამიზნე ხანგრძლივობა თითოეული შარდისთვის მილიწამებში |
| `-PtuistShardTestTask=<NAME>` | სატესტო ამოცანა, რომლის ტესტებიც იშარდება, მაგალითად `testDebugUnitTest`. ნაგულისხმევად არის აგების ყველა სატესტო ამოცანა |

მრავალი აგების ვარიანტის მქონე Android პროექტებს აქვთ ერთი ერთეული ტესტის ამოცანა თითოეული ვარიანტისთვის. დააყენეთ `-PtuistShardTestTask` იმ ვარიანტზე, რომელზეც თქვენი შარდები გაეშვება, რათა დაგეგმილი იქნას მხოლოდ ის პროექტები, რომლებსაც ის გააჩნიათ:

```sh
./gradlew tuistPrepareTestShards \
  -PtuistShardMax=5 \
  -PtuistShardTestTask=testDebugUnitTest
```

შარდის ბმული ავტომატურად მიიღება CI გარემოს ცვლადებიდან (`GITHUB_RUN_ID`, `CI_PIPELINE_ID` და ა.შ.) ან შეიძლება პირდაპირ დაყენდეს `TUIST_SHARD_REFERENCE` გარემოს ცვლადის მეშვეობით.

## ტესტირების ფაზა {#test-phase}

თითოეული შარდის რანერი ასრულებს მისთვის მინიჭებულ ტესტებს სტანდარტული `test` ამოცანის გამოყენებით. როდესაც `TUIST_SHARD_INDEX` დაყენებულია, პლაგინი ავტომატურად იღებს შარდის მინიჭებას სერვერიდან და ფილტრავს ტესტის შესრულებას ისე, რომ შეიტანოს მხოლოდ მინიჭებული ტესტების ნაკრებები. სატესტო ამოცანები პროექტებში, რომლებსაც შარდისთვის არ აქვთ მინიჭებული ნაკრებები, გამოტოვებულია.

ბოლო შარდი აშვებს ყველა სატესტო ამოცანას და გამორიცხავს სხვა შარდებისთვის მინიჭებულ ნაკრებებს, ასე რომ ნაკრებები, რომლებსაც ჯერ არ აქვთ ჩაწერილი გაშვებები, როგორიცაა ახლად დამატებული, მაინც გაეშვება.

```sh
TUIST_SHARD_INDEX=0 ./gradlew test
```

თუ აგების ფაზაში დააყენებთ `-PtuistShardTestTask`-ს, გაუშვით იგივე ამოცანა თითოეულ შარდში, მაგალითად `./gradlew testDebugUnitTest`.

## უწყვეტი ინტეგრაცია {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

ყოველი ბილდისა და შარდირების დავალებისთვის ავთენტიფიკაცია აუცილებელია. GitHub Actions-სა და CircleCI-ზე, და Bitrise-ზე <.localized_link href="/guides/server/authentication#bitrise">ნდობის პოლიტიკით</.localized_link>, პლაგინი ავთენტიფიცირდება დავალების OIDC იდენტობით მისი ჩართვისთანავე, მაგალითად, `permissions: id-token: write` პარამეტრით GitHub Actions-ზე. წინააღმდეგ შემთხვევაში, ანგარიშის ტოკენი განსაზღვრეთ როგორც `TUIST_TOKEN`. იხილეთ <.localized_link href="/guides/server/authentication#gradle-plugin-authentication">Gradle-ის პლაგინის ავთენტიფიკაცია</.localized_link>. ქვემოთ მოყვანილ მაგალითებში ეს ნაბიჯი გამოტოვებულია.

### GitHub Actions {#github-actions}

გამოიყენეთ matrix სტრატეგია shard-ების პარალელურად გასაშვებად:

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

Tuist ქმნის `.tuist-shard-child-pipeline.yml` ფაილს, რომელსაც თქვენ ჩართავთ როგორც [შვილობილ პაიპლაინს](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines). განსაზღვრეთ `.tuist-shard` შაბლონური დავალება, რომელსაც გენერირებული shard-ის დავალებები გააფართოვებენ:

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

შვილობილ პაიპლაინს სჭირდება `.tuist-shard` დავალების შაბლონი:

```yaml
# .gitlab/shard-template.yml
.tuist-shard:
  script:
    - ./gradlew test
```

### CircleCI {#circleci}

Tuist ქმნის `.tuist-shard-continuation.json` ფაილს პარამეტრებით [continuation orb-ისთვის](https://circleci.com/developer/orbs/orb/circleci/continuation):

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

Tuist ქმნის `.tuist-shard-pipeline.yml` ფაილს თითოეული shard-ისთვის ერთი ბიჯით. ატვირთეთ ის `buildkite-agent pipeline upload` ბრძანებით:

```yaml
# pipeline.yml
steps:
  - label: "Build test shards"
    command: |
      ./gradlew tuistPrepareTestShards -PtuistShardMax=5
      buildkite-agent pipeline upload .tuist-shard-pipeline.yml
```

თითოეულ გენერირებულ ბიჯს აქვს `TUIST_SHARD_INDEX` დაყენებული მის გარემოში. დაამატეთ ტესტის ბრძანება თითოეულ shard-ის ბიჯზე გაზიარებული სკრიპტის გამოყენებით:

```bash
# .buildkite/shard-step.sh
#!/bin/bash
./gradlew test
```

### Codemagic {#codemagic}

Codemagic არ უჭერს მხარს დინამიურ matrix დავალებებს, ამიტომ განსაზღვრეთ ცალკეული სამუშაო პროცესი თითოეული shard-ისთვის. Tuist წერს `TUIST_SHARD_MATRIX` და `TUIST_SHARD_COUNT` ცვლადებს `CM_ENV` ფაილში თითოეულ სამუშაო პროცესში გამოსაყენებლად:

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

Bitrise-ზე, Tuist წერს `.tuist-shard-matrix.json` ფაილს `BITRISE_DEPLOY_DIR` დირექტორიაში, რაც მას ხელმისაწვდომს ხდის როგორც ბილდის არტეფაქტი მომდევნო პაიპლაინის ეტაპებისთვის. გამოიყენეთ Bitrise Pipelines წინასწარ განსაზღვრული პარალელური სამუშაო პროცესებით:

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
> Bitrise არ უჭერს მხარს დინამიურ პარალელურ დავალებების შექმნას გაშვებისას. განსაზღვრეთ shard-ების სამუშაო პროცესების ფიქსირებული რაოდენობა თქვენი პაიპლაინის ეტაპებში - ერთ ეტაპზე არსებული სამუშაო პროცესები ავტომატურად გაეშვება პარალელურად.

