---
{
  "title": "Xcode-ის ტესტების შარდირება",
  "titleTemplate": ":title · ტესტების შარდირება · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "Tuist-ის ტესტების შარდირებით Xcode-ის ტესტების განაწილება რამდენიმე CI runner-ზე."
}
---
# Xcode-ის ტესტების შარდირება {#xcode-test-sharding}

> [მნიშვნელოვანი]
> **მოთხოვნები**
>
> - <.localized_link href="/guides/features/test-insights/xcode">Xcode-ის ტესტების ინსაითები</.localized_link> კონფიგურირებული უნდა იყოს. შარდირება იყენებს ტესტების ინსაითების დროის მონაცემებს ბოლო 30 დღის განმავლობაში შარდების დასაბალანსებლად, ხოლო ინსაითების გარეშე თითოეული შარდი ისე გაეშვება, თითქოს სუიტი უცნობი იყოს.

Xcode-ის პროექტების ტესტების შარდირება იყენებს `tuist xcodebuild build-for-testing`-ს შარდის გეგმის შესაქმნელად და `tuist xcodebuild test`-ს თითოეული შარდის შესასრულებლად.

## როგორ მუშაობს {#how-it-works}

ტესტების შარდირება ორფაზიან სამუშაო პროცესს მიჰყვება:

1. **ბილდის ფაზა:** Tuist კითხულობს ტესტების მოდულებს აგებული `.xctestrun` ფაილიდან და ქმნის **შარდის გეგმას** სერვერზე. სერვერი იყენებს ტესტების დროის ისტორიულ მონაცემებს ბოლო 30 დღის განმავლობაში, რათა გაანაწილოს ტესტები შარდებს შორის ისე, რომ თითოეულ შარდს დაახლოებით იგივე დრო დასჭირდეს. ბილდის ფაზა გამოიტანს **შარდების მატრიცას** რომელსაც თქვენი CI სისტემა იყენებს პარალელური runner-ების გასაშვებად.
2. **ტესტების ფაზა:** თითოეული უწყვეტი ინტეგრაციის runner იღებს **შარდის ინდექსს** და ზუსტ **შარდის გეგმის იდენტიფიკატორს**, და შემდეგ ასრულებს ამ გეგმის ტესტების შერჩევას.

სუიტების დონის დეტალიზაციისას, სერვერი იყენებს სუიტებს, რომლებიც თქვენი ბრენჩის ბოლო CI გაშვებებმა აჩვენა მიმდინარე `.xctestrun`-ში არსებული თითოეული მოდულისთვის, ხოლო ბრენჩის ისტორიის არმქონე მოდულებისთვის იყენებს პროექტის ნაგულისხმევ ბრენჩს. რამდენიმე გაშვების გაერთიანება ინარჩუნებს იმ სუიტებს, რომლებიც შარდირებულმა ან შერჩევითმა გაშვებამ უკანასკნელ ანგარიშში არ მოხვდა. სერვერი აფასებს თითოეული სუიტის ხანგრძლივობას თქვენს ბრენჩზე ბოლო 30 დღის განმავლობაში განხორციელებული CI გაშვებების, შემდეგ კი ნაგულისხმევ ბრენჩზე გაშვებების მიხედვით, ხოლო იმ სუიტისთვის, რომელიც არცერთზე არ გაშვებულა — ყველა ბრენჩზე განხორციელებული გაშვებების მიხედვით. ამიტომ, თუ ბრენჩი ყოფს ან აჩქარებს სუიტს, მისი დაგეგმვა საკუთარი ტაიმინგებით ხდება პირველივე გაშვების შემდეგ.

როცა გამოიყენება `--shard-granularity suite`, Tuist აბალანსებს ცნობილ სუიტებს მოთხოვნილი შარდების რაოდენობაზე და იყენებს ბოლო შარდს როგორც catch-all-ს. მაგალითად, `--shard-total 5` ქმნის შარდის ინდექსებს `0`-დან `4`-მდე, სადაც შარდის ინდექსი `4` არის catch-all. ჩვეულებრივი შარდები ეშვება `-only-testing`-ით მათზე მინიჭებული სუიტებისთვის. ბოლო შარდი ეშვება `-only-testing`-ის გარეშე და გადასცემს `-skip-testing`-ს თითოეული სუიტისთვის, რომელიც ადრეულ შარდებს ერგო, ასე რომ ის აშვებს მის დაგეგმილ სუიტებს პლუს ახლად დამატებულ სუიტებს ან სუიტებს, რომლებიც ისტორიულ ინვენტარში არ იყო. მოდულის დეტალიზაციას არ სჭირდება catch-all, რადგან `.xctestrun` ფაილი უზრუნველყოფს მოდულების სიას.

## ბილდის ფაზა {#build-phase}

ააგეთ ტესტები და შექმენით შარდის გეგმა:

```sh
tuist xcodebuild build-for-testing \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-total 5
```

ეს ბრძანება:
1. აგებს თქვენს ტესტებს `xcodebuild build-for-testing`-ით
2. ქმნის შარდის გეგმას Tuist-ის სერვერზე ისტორიული დროის მონაცემების გამოყენებით
3. ტვირთავს `.xctestproducts` ბანდლს ან წერს შარდის არქივს შარდების runner-ების მიერ გამოსაყენებლად
4. გამოიტანს შარდების მატრიცას თქვენი CI სისტემისთვის

<!-- @snippet: ./_xcode-build-options -->

## ტესტების ფაზა {#test-phase}

თითოეული შარდის runner ასრულებს მასზე მინიჭებულ ტესტებს:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

<!-- @snippet: ./_xcode-test-options -->

## უწყვეტი ინტეგრაცია {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

### GitHub Actions {#github-actions}

გამოიყენეთ matrix სტრატეგია შარდების პარალელურად გასაშვებად:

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

Tuist გენერირებს `.tuist-shard-child-pipeline.yml`-ს, რომელსაც თქვენ შეგიძლიათ გაუშვათ როგორც [შვილობილი pipeline](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines). განსაზღვრეთ `.tuist-shard` შაბლონური ჯობი, რომელსაც გენერირებული შარდის ჯობები გააფართოვებენ:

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

Tuist გენერირებს `.tuist-shard-continuation.json`-ს პარამეტრებით [გაგრძელების ორბი](https://circleci.com/developer/orbs/orb/circleci/continuation). პარამეტრი `shard-plan-id` უნდა იყოს გამოცხადებული თქვენს გაგრძელებად კონფიგურაციაში:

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

Tuist ქმნის `.tuist-shard-pipeline.yml` ფაილს თითოეული შარდისთვის ერთი ბიჯით. ატვირთეთ იგი `buildkite-agent pipeline upload` ბრძანებით:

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

თითოეულ შექმნილ ბიჯს გარემოში აქვს დაყენებული `TUIST_SHARD_INDEX` და `TUIST_SHARD_PLAN_ID`. დაამატეთ ტესტის ბრძანება თითოეულ შარდის ბიჯზე გაზიარებული სკრიპტის გამოყენებით:

```bash
# .buildkite/shard-step.sh
#!/bin/bash
tuist auth login
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

### Codemagic {#codemagic}

Codemagic-ს არ აქვს დინამიური მატრიცული დავალებების მხარდაჭერა, ამიტომ განსაზღვრეთ ცალკეული სამუშაო პროცესი თითოეული შარდისთვის. Tuist წერს `TUIST_SHARD_MATRIX` და `TUIST_SHARD_COUNT` მნიშვნელობებს `CM_ENV` ფაილში ბილდის სამუშაო პროცესში გამოსაყენებლად. Codemagic-ის `CM_ENV` შეზღუდულია სამუშაო პროცესის ფარგლებში, ამიტომ შარდის გეგმის ზუსტი იდენტიფიკატორი არ კვეთს სამუშაო პროცესების საზღვრებს; სატესტო სამუშაო პროცესები ბრუნდებიან მითითებებზე დაფუძნებულ შარდების ძიებაზე:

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

Bitrise-ზე, Tuist წერს `.tuist-shard-matrix.json`-ს (`shard_plan_id`-ის ჩათვლით) `BITRISE_DEPLOY_DIR`-ში, რაც მას ხელმისაწვდომს ხდის როგორც ბილდის არტეფაქტს შემდგომი პაიპლაინის ეტაპებისთვის. თითოეული სატესტო სამუშაო პროცესი გამოაქვს გეგმის ID ჩამოტვირთული არტეფაქტიდან `envman`-ის გამოყენებით, რათა ის მოხვდეს ტესტის ბრძანების გარემოში:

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

> [რჩევა]
> Bitrise-ს არ აქვს გაშვებისას დინამიური პარალელური დავალებების შექმნის მხარდაჭერა. განსაზღვრეთ შარდების სამუშაო პროცესების ფიქსირებული რაოდენობა თქვენს პაიპლაინის ეტაპებზე — ერთ ეტაპზე არსებული სამუშაო პროცესები ავტომატურად პარალელურად გაეშვება.

## გაზიარებული ტომები {#shared-volumes}

ნაგულისხმევად, ბილდის ფაზა ტვირთავს `.xctestproducts` ბანდლს დაშორებულ საცავში და თითოეული შარდის გამშვები მას ჩამოტვირთავს. თუ თქვენი CI პროვაიდერი მხარს უჭერს **გაზიარებულ ტომებს** (მუდმივი საცავი, რომელიც მიმაგრებულია დავალებებს შორის), შეგიძლიათ მთლიანად გამოტოვოთ ეს ატვირთვა/ჩამოტვირთვა სატესტო პროდუქტების გაზიარებული ფაილური სისტემით გადაცემით.

ეს მნიშვნელოვნად შეამცირებს შარდის გაშვების დროს, განსაკუთრებით დიდი სატესტო ბანდლების შემთხვევაში.

გაზიარებული ტომების გამოსაყენებლად:

1. მოცემულ **ბილდის ფაზაში**, გადაეცით `-testProductsPath`, რომელიც მიუთითებს გაზიარებულ ტომზე და დაამატეთ `--shard-skip-upload` დაშორებული ატვირთვის გამოტოვებისთვის:

```sh
tuist xcodebuild build-for-testing \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-total 5 \
  --shard-skip-upload \
  -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

2. მოცემულ **სატესტო ფაზაში**, გადაეცით იგივე `-testProductsPath`, რათა Tuist წაიკითხოს სატესტო პროდუქტები ლოკალურად მათი ჩამოტვირთვის ნაცვლად:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

> [მნიშვნელოვანი]
> გამოიყენეთ უნიკალური ბილიკი თითოეული სამუშაო პროცესის გაშვებისთვის (მაგ. ჩართეთ CI გაშვების ID) პარალელური გაშვებებს შორის კოლიზიების თავიდან ასაცილებლად. ასევე უნდა გაასუფთაოთ სატესტო პროდუქტები შარდირების დასრულების შემდეგ, რათა თავიდან აიცილოთ მოძველებული მონაცემების დაგროვება ტომზე.

| ფლაგი | გარემოს ცვლადი | აღწერა |
|------|---------------------|-------------|
| `--shard-skip-upload` | `TUIST_TEST_SHARD_SKIP_UPLOAD` | გამოტოვეთ სატესტო პროდუქტების ბანდლის დაშორებულ საცავში ატვირთვა |

## არტეფაქტების საკუთარი მართვა {#self-managed-artifacts}

თუ თქვენს CI პროვაიდერს უკვე აქვს არტეფაქტების ატვირთვისა და ჩამოტვირთვის ბიჯები, შეგიძლიათ Tuist-ს დაავალოთ არქივაცია და გაშლა, ხოლო თქვენს CI-ს — ტრანსპორტირება.

1. მოცემულ **ბილდის ფაზაში**, გადაეცით `--shard-archive-path`, რათა Tuist ჩაწეროს ოპტიმიზებული შარდის არქივი ლოკალურად სატესტო პროდუქტების ატვირთვის ნაცვლად:

```sh
tuist xcodebuild build-for-testing \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-total 5 \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

2. ატვირთეთ ეს არქივი თქვენი CI-ის სტანდარტული არტეფაქტების ბიჯის გამოყენებით.

3. თითოეულ **სატესტო ფაზაში** დავალებაში, ჩამოტვირთეთ არქივი და გადაეცით იგივე ბილიკი უკან Tuist-ს:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

როცა `--shard-archive-path` დაყენებულია, Tuist ტოვებს სატესტო პროდუქტების დაშორებულ გადაცემას და იყენებს ლოკალურ არქივს. თუ ასევე გადაეცით `--shard-skip-upload`, არქივის ბილიკს ექნება პრიორიტეტი.

### სახელთა სივრცე {#namespace}

[სახელთა სივრცე](https://namespace.so) რანერები კარგად მუშაობენ GitHub Actions-ის არტეფაქტებთან. მიუთითეთ `TUIST_TEST_SHARD_ARCHIVE_PATH` ერთხელ, რათა ბილდის სამუშაომ შარდის არქივი ლოკალურად ჩაწეროს, ატვირთოთ ის და ჩამოტვირთოთ თითოეულ შარდის სამუშაოში `tuist xcodebuild test`-ის გაშვებამდე.:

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
