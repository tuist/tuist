---
{
  "title": "გენერირებული Xcode-ის პროექტი",
  "titleTemplate": ":title · ტესტების შარდირება · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "Tuist Test Sharding-ის გამოყენებით, გაანაწილეთ ტესტები Tuist-ის მიერ გენერირებულ Xcode-ის პროექტში რამდენიმე CI რანერზე."
}
---
# გენერირებული Xcode-ის პროექტი {#generated-xcode-project-test-sharding}

გენერირებული პროექტების ტესტების შარდირება იყენებს `tuist test`-ს როგორც კომპილაციის, ასევე ტესტირების ფაზებისთვის.

## როგორ მუშაობს {#how-it-works}

ტესტების შარდირება ორფაზიან სამუშაო პროცესს მიჰყვება:

1. **კომპილაციის ფაზა:** Tuist კითხულობს ტესტის მოდულებს აგებული `.xctestrun` ფაილიდან და ქმნის **შარდირების გეგმას** სერვერზე. სერვერი იყენებს ტესტების დროის ისტორიულ მონაცემებს ბოლო 30 დღის განმავლობაში, რათა გაანაწილოს ტესტები შარდებს შორის ისე, რომ თითოეულ შარდს დაახლოებით ერთი და იგივე დრო დასჭირდეს. კომპილაციის ფაზა გამოიტანს **შარდების მატრიცას** რომელსაც თქვენი CI სისტემა იყენებს პარალელური რანერების გასაშვებად.
2. **ტესტირების ფაზა:** თითოეული უწყვეტი ინტეგრაციის რანერი იღებს **შარდის ინდექსს** და ზუსტ **შარდირების გეგმის იდენტიფიკატორს**, და შემდეგ ასრულებს ამ გეგმის მიერ შერჩეულ ტესტებს.

როდესაც გამოიყენება `--shard-granularity suite`, სერვერი იყენებს იმ სატესტო სუიტებს, რომლებიც თქვენი ბრენჩის ბოლო CI გაშვებების ანგარიშებში ფიგურირებს მიმდინარე `.xctestrun`-ის თითოეული მოდულისთვის. იმ მოდულებისთვის, რომლებსაც ბრენჩის ისტორია არ აქვთ, სერვერი პროექტის ნაგულისხმევ ბრენჩს ეყრდნობა. რამდენიმე გაშვების მონაცემების გაერთიანება უზრუნველყოფს იმ სუიტების შენარჩუნებას, რომლებიც შარდირებულმა ან შერჩევითმა გაშვებამ უახლესი ანგარიშიდან გამორიცხა. სერვერი თითოეული სუიტის ხანგრძლივობას აფასებს თქვენს ბრენჩზე ბოლო 30 დღის განმავლობაში განხორციელებული CI გაშვებების მიხედვით, შემდეგ ნაგულისხმევ ბრენჩზე, და ბოლოს ყველა ბრენჩზე განხორციელებული გაშვებების მიხედვით იმ სუიტებისთვის, რომლებიც არცერთზე არ გაშვებულა. შესაბამისად, თუ ბრენჩი სუიტს ყოფს ან აჩქარებს, მისი დაგეგმვა საკუთარი ბრენჩის დროებითი მონაცემებით ხდება პირველივე გაშვების შემდეგ.

Tuist აბალანსებს ამ ცნობილ სუიტებს მოთხოვნილი შარდების რაოდენობის მიხედვით და იყენებს ბოლო შარდს, როგორც შემკრებს. მაგალითად, `--shard-total 5` ქმნის შარდის ინდექსებს `0`-დან `4`-მდე, სადაც შარდის ინდექსი `4` არის შემკრები. ჩვეულებრივი შარდები ეშვება `-only-testing` პარამეტრით მათთვის მინიჭებული სუიტებისთვის. ბოლო შარდი ეშვება `-only-testing`-ის გარეშე და გადასცემს `-skip-testing`-ს ყველა სუიტისთვის, რომელიც მინიჭებულია წინა შარდებზე, ასე რომ ის ასევე აშვებს ახლად დამატებულ სუიტებს, სახელშეცვლილ სუიტებს ან სუიტებს, რომლებიც აკლია ისტორიულ ინვენტარს. მოდულის გრანულარობას არ სჭირდება შემკრები, რადგან `.xctestrun` ფაილი უზრუნველყოფს მოდულების სიას.

## კომპილაციის ფაზა {#build-phase}

დაგენერირეთ თქვენი პროექტი, ააგეთ თქვენი ტესტები და შექმენით შარდირების გეგმა:

```sh
tuist test --build-only --shard-total 5
```

`--build-only` დროშა ეუბნება Tuist-ს, ააგოს ტესტები მათი გაშვების გარეშე. Tuist გამოიტანს შეცდომას, თუ გადასცემთ შარდირების დაგეგმვის დროშებს (`--shard-min`/`--shard-max`/`--shard-total`) `--build-only`-ის გარეშე.

ეს ბრძანება:
1. აგენერირებს Xcode-ის პროექტს თქვენი მანიფესტებიდან
2. აკომპილირებს თქვენს ტესტებს
3. ქმნის შარდირების გეგმას Tuist-ის სერვერზე ისტორიული დროის მონაცემების გამოყენებით
4. ტვირთავს `.xctestproducts` ბანდლს ან წერს შარდის არქივს შარდის რანერების მიერ გამოსაყენებლად
5. გამოიტანს შარდების მატრიცას თქვენი CI სისტემისთვის
6. ინახავს <.localized_link href="/guides/features/selective-testing">შერჩევითი ტესტირების</.localized_link> გრაფს (თუ ეს შესაძლებელია), რათა შარდის რანერებს არ დასჭირდეთ პროექტის ხელახლა გენერირება

<!-- @snippet: ./_xcode-build-options -->

## ტესტირების ფაზა {#test-phase}

თითოეული შარდის რანერი ასრულებს მისთვის მინიჭებულ ტესტებს:

```sh
tuist test --without-building
```

`--without-building` დროშა ეუბნება Tuist-ს, გაუშვას ტესტები ადრე აგებული პროდუქტების გამოყენებით ხელახალი აგების ნაცვლად. Tuist გამოიტანს შეცდომას, თუ `TUIST_SHARD_INDEX` / `--shard-index` დაყენებულია `--without-building`-ის გარეშე.

<!-- @snippet: ./_xcode-test-options -->

> [!TIP]
> **შერჩევითი ტესტირება**
>
> ტესტების შარდირება უწყვეტად მუშაობს <.localized_link href="/guides/features/selective-testing">შერჩევით ტესტირებასთან</.localized_link>. შერჩევითი ტესტირების გრაფი ინახება კომპილაციის ფაზის დროს და აღდგება თითოეული შარდისთვის, ასე რომ რანერებს არ დასჭირდეთ პროექტის ხელახლა გენერირება.

## უწყვეტი ინტეგრაცია {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

### GitHub Actions {#github-actions}

გამოიყენეთ მატრიცის სტრატეგია შარდების პარალელურად გასაშვებად:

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

Tuist ქმნის `.tuist-shard-child-pipeline.yml`-ს, რომელსაც იყენებთ როგორც [შვილობილ პაიპლაინს](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines). განსაზღვრეთ `.tuist-shard` შაბლონური ჯობი, რომელსაც გენერირებული შარდ-ჯობები გააფართოვებენ:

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

Tuist ქმნის `.tuist-shard-continuation.json`-ს პარამეტრებით [continuation orb](https://circleci.com/developer/orbs/orb/circleci/continuation). პარამეტრი `shard-plan-id` უნდა იყოს გამოცხადებული თქვენს გაგრძელებად კონფიგურაციაში:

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

Tuist ქმნის `.tuist-shard-pipeline.yml`-ს თითოეული შარდისთვის ერთი ნაბიჯით. ატვირთეთ იგი `buildkite-agent pipeline upload` ბრძანებით:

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

თითოეულ გენერირებულ ნაბიჯს გარემოში მითითებული აქვს `TUIST_SHARD_INDEX` და `TUIST_SHARD_PLAN_ID`. დაამატეთ ტესტის ბრძანება თითოეულ შარდ-ნაბიჯს გაზიარებული სკრიპტის გამოყენებით:

```bash
# .buildkite/shard-step.sh
#!/bin/bash
tuist auth login
tuist test --without-building
```

### Codemagic {#codemagic}

Codemagic არ უჭერს მხარს დინამიურ მატრიცულ ჯობებს, ამიტომ განსაზღვრეთ ცალკეული სამუშაო პროცესი თითოეული შარდისთვის. Tuist წერს `TUIST_SHARD_MATRIX`-სა და `TUIST_SHARD_COUNT`-ს `CM_ENV` ფაილში ბილდის სამუშაო პროცესში გამოსაყენებლად. Codemagic-ის `CM_ENV` შეზღუდულია სამუშაო პროცესით, ამიტომ შარდის გეგმის ზუსტი იდენტიფიკატორი არ კვეთს სამუშაო პროცესების საზღვრებს; სატესტო სამუშაო პროცესები იყენებენ რეფერენსებზე დაფუძნებულ შარდის ძიებას:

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

Bitrise-ზე, Tuist წერს `.tuist-shard-matrix.json`-ს (რომელიც შეიცავს `shard_plan_id`-ს) `BITRISE_DEPLOY_DIR`-ში, რაც მას ხელმისაწვდომს ხდის როგორც ბილდის არტეფაქტს მომდევნო პაიპლაინის ეტაპებისთვის. თითოეული სატესტო სამუშაო პროცესი გამოყოფს გეგმის ID-ს ჩამოტვირთული არტეფაქტიდან `envman`-ის გამოყენებით, რათა ის მოხვდეს ტესტის ბრძანების გარემოში:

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
> Bitrise არ უჭერს მხარს დინამიურ პარალელური ჯობების შექმნას გაშვებისას. განსაზღვრეთ შარდების სამუშაო პროცესების ფიქსირებული რაოდენობა თქვენს პაიპლაინის ეტაპებზე - ერთ ეტაპზე არსებული სამუშაო პროცესები ავტომატურად პარალელურად გაეშვება.

## გაზიარებული ტომები {#shared-volumes}

ნაგულისხმევად, ბილდის ფაზა ტვირთავს `.xctestproducts` ბანდლს დაშორებულ საცავში და თითოეული შარდის რანერი მას ჩამოტვირთავს. თუ თქვენი CI პროვაიდერი უჭერს მხარს **გაზიარებულ ტომებს** (მუდმივი საცავი, რომელიც მონტირდება ჯობებს შორის), შეგიძლიათ მთლიანად გამოტოვოთ ეს ატვირთვა/ჩამოტვირთვა ტესტის პროდუქტების გაზიარებული ფაილური სისტემის გავლით გადაცემით.

ამან შეიძლება მნიშვნელოვნად შეამციროს შარდის გაშვების დრო, განსაკუთრებით დიდი სატესტო ბანდლებისთვის.

გაზიარებული ტომების გამოსაყენებლად:

1. -ში **ბილდის ფაზაში**, გადაეცით `-testProductsPath` (`--`-ის შემდეგ), რომელიც მიუთითებს გაზიარებულ ტომზე და დაამატეთ `--shard-skip-upload` დაშორებული ატვირთვის გამოსატოვებლად:

```sh
tuist test \
  --build-only \
  --shard-total 5 \
  --shard-skip-upload \
  -- \
  -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

2. -ში **ტესტების ფაზა**, გადაეცით იგივე `-testProductsPath`, რათა Tuist-მა წაიკითხოს ტესტის პროდუქტები ლოკალურად მათი ჩამოტვირთვის ნაცვლად:

```sh
tuist test --without-building -- -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

| დროშა | გარემოს ცვლადი | აღწერა |
|------|---------------------|-------------|
| `--shard-skip-upload` | `TUIST_TEST_SHARD_SKIP_UPLOAD` | ტესტის პროდუქტების ბანდლის დაშორებულ საცავში ატვირთვის გამოტოვება |

## საკუთარი მართვის არტეფაქტები {#self-managed-artifacts}

თუ თქვენს CI პროვაიდერს უკვე აქვს არტეფაქტების ატვირთვისა და ჩამოტვირთვის ნაბიჯები, შეგიძლიათ არქივაცია და ამოარქივება Tuist-ს დაავალოთ, ხოლო ტრანსპორტირება თქვენს CI-ს დატოვოთ.

1. -ში **ბილდის ფაზაში**, გადაეცით `--shard-archive-path`, რათა Tuist-მა დაწეროს თავისი ოპტიმიზებული შარდის არქივი ლოკალურად ტესტის პროდუქტების ატვირთვის ნაცვლად:

```sh
tuist test \
  --build-only \
  --shard-total 5 \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

2. ატვირთეთ ეს არქივი თქვენი CI-ის ნატიური არტეფაქტების ნაბიჯის გამოყენებით.

3. თითოეულ **ტესტების ფაზა** ჯობში, ჩამოტვირთეთ არქივი და გადაეცით იგივე ბილიკი უკან Tuist-ს:

```sh
tuist test \
  --without-building \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

როდესაც `--shard-archive-path` მითითებულია, Tuist გამოტოპებს ტესტის პროდუქტების დისტანციურ გადაცემას და მის ნაცვლად გამოიყენებს ლოკალურ არქივს. თუ ასევე გადასცემთ `--shard-skip-upload`-ს, არქივის ბილიკს ექნება უპირატესობა.

როდესაც გასაშვები ტესტები არ არის, მაგალითად, როცა შერჩევითმა ტესტირებამ გამოტოპა ყველა ტესტის სამიზნე, ბილდის ფაზა გამოიტანს ცარიელ შარდების მატრიცას და არქივს არ ჩაწერს. ატვირთვის ნაბიჯი გაუშვით მხოლოდ მაშინ, როცა მატრიცა შეიცავს შარდებს.

> [!მნიშვნელოვანი]
> გამოიყენეთ უნიკალური ბილიკი თითოეული სამუშაო პროცესის გაშვებისთვის (მაგალითად, მიუთითეთ CI გაშვების ID), რათა თავიდან აიცილოთ კოლიზიები პარალელური გაშვებებისას. შარდირების დასრულების შემდეგ ასევე უნდა გაასუფთაოთ შარდების არქივი, რათა რანერზე მოძველებული მონაცემები არ დაგროვდეს.

### სახელთა სივრცე {#namespace}

[სახელთა სივრცე](https://namespace.so) რანერები კარგად მუშაობენ GitHub Actions არტეფაქტებთან. დააყენეთ `TUIST_TEST_SHARD_ARCHIVE_PATH` ერთხელ, რათა ბილდის ჯობმა შარდების არქივი ლოკალურად ჩაწეროს, შემდეგ ატვირთეთ იგი და ჩამოტვირთეთ თითოეულ შარდის ჯობში `tuist test`-ის გაშვებამდე.:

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
