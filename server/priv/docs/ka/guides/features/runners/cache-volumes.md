---
{
  "title": "ქეშის ტომები",
  "titleTemplate": ":title · Runners · Features · Guides · Tuist",
  "description": "შეინახეთ Xcode-ის, მოდულისა და Gradle-ის ქეში და ნებისმიერი სხვა დირექტორია Tuist-ის Linux ან macOS runner-ების გაშვებებს შორის GitHub Actions, Buildkite და GitLab CI-სთან ერთად."
}
---
# ქეშის ტომები {#cache-volumes}

Tuist-ის runner-ებს შეუძლიათ ქეშის შენახვა დავალებებს შორის, ასე რომ ახალი runner უკვე სრულად მზად იწყებს მუშაობას.
ყოველ დავალებას ერგება ბოლოს შენახული მონაცემების პირადი, ჩაწერადი ასლი.

- **მართული ქეში** ინახავს Xcode-ის კომპილაციის ქეშს, Tuist-ის მოდულის ქეშს და
  Gradle-ის ქეშებს თითოეული ნაბიჯით. Tuist-მა იცის, სად მდებარეობს თითოეული ქეში და
  ინახავს მას საკუთარ საცავში.
- **მორგებული ტომები** ინახავს ნებისმიერ სხვა დირექტორიას, მაგალითად პაკეტების მმართველის
  ჩამოტვირთვის ქეშს, თქვენ მიერ მითითებული გასაღებით.

დაამატეთ ეს ნაბიჯები checkout-ის შემდეგ და ქეშის გამოყენების ბრძანებებამდე. იმ
runner-ებზე, რომლებიც არ არის Tuist-ის runner-ი, ისინი არაფერს აკეთებენ და ქეშის პრობლემა არასდროს
აჩერებს დავალებას: ნაბიჯი აღრიცხავს გაფრთხილებას და დავალება გრძელდება ცარიელი
ქეშით.

> [!NOTE]
> macOS 27-ზე runner-ები ჯერ არ მიამაგრებენ ქეშის ტომებს ან ქეშირებულ checkout-ებს. მათი
> ქეშის ნაბიჯები აღრიცხავენ გაფრთხილებას და დავალება გრძელდება ცარიელი ქეშით, ხოლო
> `actions/checkout` კლონავს რეპოზიტორიას ჩვეულებრივი წესით.

## მართული ქეში {#managed-caches}

ნაბიჯები მხოლოდ წყვეტენ, სად მდებარეობს ქეში. შეინარჩუნეთ თქვენი არსებული ქეშის კონფიგურაცია:
`tuist setup cache` ან ბილდის პარამეტრები, რომლებიც რთავენ კომპილაციის ქეშირებას (იხილეთ
<.localized_link href="/guides/features/cache/xcode-cache">Xcode-ის ქეშის სახელმძღვანელო</.localized_link>),
მოდულის ქეშის ავთენტიფიკაციისთვის და
<.localized_link href="/guides/features/cache/gradle-cache">Tuist Gradle-ის პლაგინი</.localized_link> Gradle-ის დისტანციური ბილდის ქეშისთვის.
GitLab CI-ში, გააერთიანეთ სნიპეტები `!reference`-ით, რადგან `extends` ანაცვლებს
`before_script`.

### Xcode-ის ქეში {#xcode-cache}

ინახავს Xcode-ის კომპილაციის ქეშის საცავს macOS-ის runner-ებზე.

::: code-group

```yaml [GitHub Actions]
jobs:
  build:
    runs-on: tuist-macos
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/xcode-cache@v1
      - run: xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```

```yaml [Buildkite]
steps:
  - label: Build
    agents:
      queue: tuist-macos
    plugins:
      - tuist/xcode-cache#v1: ~
    command: xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/xcode-cache-gitlab/v1/xcode-cache.yml

build:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-xcode-cache, before_script]
  script:
    - xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```
<!-- -->
:::

#### გააზიარეთ ის დისტანციური ქეშის საშუალებით {#xcode-remote-cache}

ტომი კომპილაციის შედეგებს რანერზე ინახავს, ამიტომ მხოლოდ ის დავალებები, რომლებიც აღადგენენ
„ცხელ“ ტომს, მათ ხელახლა იყენებენ. რანერებს შორის და დეველოპერ
მანქანებზე გასაზიარებლად, ასევე ჩართეთ Tuist-ის
<.localized_link href="/guides/features/cache/xcode-cache">დისტანციურ Xcode ქეშს</.localized_link>:
დააყენეთ `enableCaching` `Tuist.swift`-ში და გაუშვით `tuist setup cache`
კომპილაციამდე. `tuist generate` ამატებს ქეშის პარამეტრებს; პროექტისთვის, რომელსაც Tuist არ
აგენერირებს, დაამატეთ ის პარამეტრები, რომლებსაც `tuist setup cache` გამოიტანს.

::: code-group

```yaml [GitHub Actions]
jobs:
  build:
    runs-on: tuist-macos
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/xcode-cache@v1
      - uses: jdx/mise-action@v4
      - run: tuist auth login
      - run: tuist setup cache
      - run: tuist generate --no-open
      - run: tuist test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-macos
    plugins:
      - tuist/xcode-cache#v1: ~
    command: |
      mise install
      tuist auth login
      tuist setup cache
      tuist generate --no-open
      tuist test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/xcode-cache-gitlab/v1/xcode-cache.yml

test:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-xcode-cache, before_script]
  script:
    - mise install
    - tuist auth login
    - tuist setup cache
    - tuist generate --no-open
    - tuist test
```
<!-- -->
:::

საცავი ტომზე რჩება: დავალება, რომელიც აღადგენს ცხელ ტომს, მას ხელახლა იყენებს
ლოკალურად, ხოლო დავალება, რომელიც ცარიელი ტომით იწყება, შედეგებს იღებს
დისტანციური ქეშიდან. ტომის შენახვამდე, რანერი ელოდება ორ წუთამდე
დავალების ატვირთვებს, რათა მიაღწიონ დისტანციურ ქეშს, ამიტომ შენახული საცავი არასდროს შეიცავს
ისეთ შედეგებს, რომლებიც დისტანციურ ქეშს არ აქვს. თუ ატვირთვა დროზე არ დასრულდება,
დავალების მიერ ტომში შეტანილი ცვლილებები უარყოფილი იქნება. მხოლოდ CI-დან ასატვირთად, იხილეთ
<.localized_link href="/guides/features/cache/xcode-cache#cache-upload-policy">ქეშის ატვირთვის პოლიტიკა</.localized_link>.

### მოდულის ქეში {#module-cache}

ინახავს Tuist-ის ლოკალურ ქეშს macOS-ის runner-ებზე:
<.localized_link href="/guides/features/cache/module-cache">მოდულის ქეშის</.localized_link> ბინარული ფაილები, კომპილირებული მანიფესტები, პლაგინები და შერჩევითი ტესტირების შედეგები.

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-macos
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/module-cache@v1
      - uses: jdx/mise-action@v4
      - run: tuist auth login
      - run: tuist install
      - run: tuist generate --no-open
      - run: tuist test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-macos
    plugins:
      - tuist/module-cache#v1: ~
    command: |
      mise install
      tuist auth login
      tuist install
      tuist generate --no-open
      tuist test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/module-cache-gitlab/v1/module-cache.yml

test:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-module-cache, before_script]
  script:
    - mise install
    - tuist auth login
    - tuist install
    - tuist generate --no-open
    - tuist test
```
<!-- -->
:::

### ცალკეული ქეში თითოეული აპისთვის {#separate-caches-per-app}

ერთი რეპოზიტორიის დავალებები იზიარებენ მის Xcode-ის ქეშს და მოდულის ქეშს. როდესაც დავალებები
ქმნიან სხვადასხვა აპს, მიანიჭეთ თითოეულ აპს საკუთარი ქეში `key`-ით, ასე რომ დავალება აღადგენს
ქეშს, რომელიც მისმა აპმა შეავსო. თითოეული გასაღები არის ცალკეული ტომი, `tuist-xcode-<key>` ან
`tuist-module-<key>`, საკუთარი ტევადობით, შენახვებითა და შენარჩუნებით. გასაღები შეიძლება იყოს მაქსიმუმ
64 ასო, ციფრი, `.`, `_` ან `-`; მათ გარეშე დავალებები აგრძელებენ გაზიარებას
ნაგულისხმევი ქეში.

::: code-group

```yaml [GitHub Actions]
- uses: tuist/xcode-cache@v1
  with:
    key: rider
```

```yaml [Buildkite]
plugins:
  - tuist/xcode-cache#v1:
      key: rider
```

```yaml [GitLab CI]
build-rider:
  variables:
    TUIST_XCODE_CACHE_KEY: rider
```
<!-- -->
:::

მოდულის ქეში იღებს იგივე შეყვანას (`TUIST_MODULE_CACHE_KEY` GitLab CI-ში).
Runner-ის გარემოები გასაღების მხარდაჭერის გარეშე გასცემენ გაფრთხილებას და იყენებენ გაზიარებულ ქეშს.

### Gradle-ის ქეში {#gradle-cache}

ინახავს Gradle-ის მომხმარებლის საწყისი კატალოგის `caches` და `wrapper` დირექტორიებს Linux-ზე და
macOS runner-ებზე: დამოკიდებულებები, გარდაქმნილი jar-ფაილები, კომპილირებული ბილდის სკრიპტები და
Gradle-ის დისტრიბუტივები. დააყენეთ `GRADLE_USER_HOME` ნაბიჯის წინ, თუ იყენებთ მას,
და გამორთეთ ამ დირექტორიების სხვა ქეშირება, როგორიცაა `cache: gradle`
`actions/setup-java`.

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: '21'
      - uses: tuist/gradle-cache@v1
      - run: ./gradlew test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-linux
    plugins:
      - tuist/gradle-cache#v1: ~
    command: ./gradlew test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/gradle-cache-gitlab/v1/gradle-cache.yml

test:
  tags: [tuist-linux]
  before_script:
    - !reference [.tuist-gradle-cache, before_script]
  script:
    - ./gradlew test
```
<!-- -->
:::

Gradle-ის ქეში ასევე იღებს `key`-ს (`TUIST_GRADLE_CACHE_KEY` GitLab CI-ში), ამიტომ
ერთი რეპოზიტორიის პროექტები ცალკე ქეშებს ინახავენ (`tuist-gradle-<key>`). Gradle
თავის user home-ს ასუფთავებს მხოლოდ დემონის გაჩერებისას, ამიტომ ეს ნაბიჯი ჯობის
პირველ ბილდს ასუფთავებს ქეშს, მომდევნო ბილდებს კი ხელს არ ახლებს.

## მორგებული ტომები {#custom-volumes}

აირჩიეთ სტაბილური `key` და `path`, შემდეგ მიამაგრეთ ტომი დამოკიდებულებების დაყენებამდე
დამოკიდებულებები. ბილიკი უნდა იყოს ცარიელი ან არარსებული. წაშალეთ ნებისმიერი არქივის ქეში ან
არტეფაქტის აღდგენა, რომელიც იგივე დირექტორიაში წერს. რამდენიმე დირექტორიის შესანახად
ერთ ტომში, იხილეთ
[რამდენიმე დირექტორია ერთ ტომში](#several-directories-in-one-volume).

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: npm
          path: ~/.npm
      - run: npm ci
      - run: npm test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-linux
    plugins:
      - tuist/cache-volume#v1:
          volumes:
            - key: npm
              path: ~/.npm
    command: |
      npm ci
      npm test
```

```yaml [GitLab CI]
test:
  tags: [tuist-linux]
  before_script:
    - tuist-cache-volume --key npm --path ~/.npm
  script:
    - npm ci
    - npm test
```
<!-- -->
:::

### რამდენიმე დირექტორია ერთ ტომში {#several-directories-in-one-volume}

ტომს შეუძლია შეინახოს რამდენიმე დირექტორია. GitHub Actions-ში ჩამოწერეთ ერთი ბილიკი თითო
ხაზს; Buildkite-ში დააყენეთ `path` სიად; GitLab CI-ში გადაეცით `--path` თითოეული
დირექტორიისთვის ერთხელ. ცარიელი ხაზები და გარშემო არსებული გამოტოვებები უგულებელყოფილია.

::: code-group

```yaml [GitHub Actions]
jobs:
  lint:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: python-tools
          path: |
            ~/.cache/pip
            ~/.cache/pre-commit
      - run: pip install pre-commit
      - run: pre-commit run --all-files
```

```yaml [Buildkite]
steps:
  - label: Lint
    agents:
      queue: tuist-linux
    plugins:
      - tuist/cache-volume#v1:
          volumes:
            - key: python-tools
              path:
                - ~/.cache/pip
                - ~/.cache/pre-commit
    command: |
      pip install pre-commit
      pre-commit run --all-files
```

```yaml [GitLab CI]
lint:
  tags: [tuist-linux]
  before_script:
    - tuist-cache-volume --key python-tools --path ~/.cache/pip --path ~/.cache/pre-commit
  script:
    - pip install pre-commit
    - pre-commit run --all-files
```
<!-- -->
:::

- **გაზიარებული ტევადობა.** ყველა ბილიკი იზიარებს ტომის ტევადობას და აღდგება
  და ინახება ერთად.
- **დააჯგუფეთ მცირე, დაკავშირებული დირექტორიები.** მიანიჭეთ დიდი ან სწრაფად ცვლადი დირექტორიისთვის
  საკუთარი ტომი.
- **ჩადების გარეშე.** ერთი ტომის ბილიკები არ უნდა შეიცავდნენ ერთმანეთს.
- **სიის ცვლილება იწყება ცივი სტარტით.** თითოეული ბილიკი ინახება საკუთარ დირექტორიაში
  ტომის შიგნით, რომელიც იდენტიფიცირდება ბილიკის ჩაწერის ფორმით. გადართვა
  ერთ ბილიკსა და რამდენიმე ბილიკს შორის, ან ბილიკის დამატება, წაშლა ან გადაწერა ცვლის ამ
  სტრუქტურას: ცვლილების შემდეგ პირველი დავალება იწყება ცივი სტარტით შესაბამისი ბილიკებისთვის.
  ბილიკების შიგთავსი, რომლებიც აღარ არის ჩამოთვლილი, რჩება ტომში, სანამ არ
  წაშლით მას.

### როგორ მუშაობს გასაღებები {#how-keys-work}

გასაღები არქმევს ტომს, რომელიც დროთა განმავლობაში იცვლება; ეს არ არის ფიქსირებული
სნიპშოტის სახელი, როგორიცაა `actions/cache` გასაღები.

- **ერთი ტომი თითოეული გასაღებისთვის.** თითოეული გასაღების მოქმედების არეალი შემოიფარგლება რეპოზიტორიით (Buildkite-ზე,
  პაიპლაინით; GitLab CI-ზე - პროექტით), პლატფორმით, CPU არქიტექტურითა და მომხმარებლით.
  ყოველი ჯობი, რომელიც მას მიმაგრდება, იწყება ბოლოს შენახული შინაარსით, და შესაბამისი
  ჯობები ინახავენ ცვლილებებს იმავე ტომში.
- **გასაღებები სტაბილურად შეინარჩუნეთ.** გასაღებში ნუ ჩასვამთ ვერსიებს ან lockfile-ის ჰეშებს. 
  `actions/cache`-ის შემთხვევაში, გასაღები, როგორიცაა `deps-${{ hashFiles('Package.resolved') }}`
  ქმნის ახალ ჩანაწერს ყოველი ცვლილებისთვის, ხოლო `restore-keys` ბრუნდება ძველ
  ჩანაწერზე. აქ კი ახალი გასაღები ნიშნავს ახალ, ცარიელ ტომს: ყოველი ცვლილების შემდეგ პირველი ჯობი
  იწყება ცივად, და ძველი ტომები რჩება მათი ვადის გასვლამდე. შეინარჩუნეთ გასაღები
  და აცადეთ თქვენს ინსტრუმენტს შინაარსის განახლება; პაკეტების მენეჯერები იყენებენ ხელახლა ყველაფერს,
  რაც კიდევ ვალიდურია.
- **ნაწილობრივი დამთხვევები არ არსებობს.** არ არსებობს restore keys. გასაღები, რომელიც ჯერ არ არის
  შენახული, იწყება ცარიელი.
- **`tuist-`-ით დაწყებული გასაღებები რეზერვირებულია** Tuist-ის საკუთარი ქეშებისთვის და
  უარყოფილია ტომის მიმაგრებამდე.
- **მიზანმიმართულად თავიდან დაწყება.** შეცვალეთ გასაღები ან წაშალეთ ტომი, როდესაც
  გსურთ, რომ ჯობი ცარიელით დაიწყოს.
- **`tuist-` გასაღებები Tuist-ს დაუტოვეთ.** მართული ქეშები იყენებენ გასაღებებს, რომლებიც იწყება
  `tuist-`-ით, ამიტომ აირჩიეთ სხვა სახელი თქვენი საკუთარი ტომებისთვის.

Linux-ზე ბილიკები მიმაგრდება ჩვეულებრივ დირექტორიებად, ასე რომ ინსტრუმენტებს შეუძლიათ გამოიყენონ თავიანთი ჩვეულებრივი მდებარეობები,
როგორიცაა `deps`, `_build` და `node_modules`. შეინარჩუნეთ თქვენი ჩვეულებრივი `.gitignore` წესები.
macOS-ზე ბილიკები სიმბმულებია: გამოიყენეთ ჩამოტვირთვის ქეშები, როგორიცაა `~/.npm`;
`node_modules` და ინსტრუმენტები, რომლებიც ცვლიან თავიანთ ქეშის დირექტორიას,
მხარდაუჭერელია. `.gitignore`-ში დააიგნორეთ სამუშაო სივრცის სიმბმულები ბოლო სლეშის გარეშე..

## ცვლილებების შენახვა {#saving-changes}

მართული ქეშები და მორგებული ტომები ინახავენ წარმატებული ჯობების ცვლილებებს
თქვენი საკუთარი რეპოზიტორიიდან, ნებისმიერ ბრანჩზე:

| პროვაიდერი | ჯობები, რომლებიც ინახავენ ცვლილებებს |
| --- | --- |
| GitHub Actions | Push, schedule, manual dispatch, pull request და merge queue-ის ჯობები თავად რეპოზიტორიიდან |
| Buildkite | Webhook და schedule ბილდები პაიპლაინის რეპოზიტორიისთვის, მათი pull request-ების ჩათვლით |
| GitLab CI | პროექტის Push, schedule და web პაიპლაინები, ასევე საკუთარი merge request-ების პაიპლაინები, როცა კავშირს აქვს <.localized_link href="/guides/features/runners/ci-providers/gitlab-ci#merge-request-pipelines">API წვდომის ტოკენი</.localized_link> |

სხვა ჯობებს შეუძლიათ ქეშის გამოყენება, მაგრამ მათი ცვლილებები არ ინახება. ესენია:
fork-ების pull request-ები, merge queue-ის ჯობები, რომლებიც ფორკის pull request-ს აგებენ,
`pull_request_target` ჯობები, Buildkite-ის ბილდები, რომლებიც დაწყებულია
API-დან ან dashboard-იდან, GitLab-ის merge request-ები ფორკებიდან, merge train
პაიპლაინები, რომლებიც მას აგებენ, GitLab-ის merge request-ები API access token-ის გარეშე და Buildkite-ისა და GitLab-ის ტეგ ბილდები. GitHub Actions-ზე, ჯობები
ტეგის push-ისას ინახება ისევე, როგორც ბრანჩის push-ის ჯობები. ჯობი, რომელიც არ ცვლის volume-ს, ტოვებს შენახულ
ვერსიას უცვლელად. შეგიძლიათ შეზღუდოთ, რომელი ბრანჩები ინახება runner-ის პროფილზე; იხილეთ
[აირჩიეთ, რომელი ბრანჩები ინახება](#choose-which-branches-save).

პარალელური ჯობები მუშაობენ დამოუკიდებლად; სხვადასხვა ჯობების ცვლილებები არ ერწყმის ერთმანეთს.
არასდროს შეინახოთ ქეშში ავტორიზაციის მონაცემები ან შეუცვლელი მონაცემები.

### აირჩიეთ, რომელი ბრანჩები ინახება {#choose-which-branches-save}

შეგიძლიათ შეცვალოთ, რომელი ბრანჩები ინახავენ მართულ ქეშებს და მორგებულ volume-ებს. გახსენით
**Runners → Profiles**, თქვენი ჯობების მიერ გამოყენებული პროფილი და გაშალეთ **ქეშის შენახვა
წყაროდან**. ჯობები იყენებენ პროფილს, რომელსაც ითხოვენ: `runs-on:`-ით GitHub Actions-ზე, როგორც
რიგი Buildkite-ზე, ან `tags:`-ით GitLab CI-ზე. პარამეტრები ვრცელდება ყველა
volume-ზე, რომელსაც იყენებენ ჯობები ამ პროფილზე, მოგვიანებით შექმნილი volume-ების ჩათვლით.

![Runner-ის პროფილის ფორმა გაშლილი 'ქეშის შენახვა წყაროდან' სექციით, სადაც Default branch ჩართულია და develop და release/* დამატებულია როგორც დამატებითი ბრანჩები](/images/guides/features/runners/save-cache-from.png)

ნაგულისხმევად, რეპოზიტორიიდან ყველა წარმატებული ჯობი ინახავს თავის ცვლილებებს. რომ შეინახოს
მხოლოდ ზოგიერთი ბრანჩიდან, ჩართეთ **შეზღუდვა კონკრეტულ ბრანჩებამდე**:

- **ნაგულისხმევი ბრანჩი** აძლევს საშუალებას თითოეული რეპოზიტორიის ნაგულისხმევ ბრანჩზე ჯობებს შეინახონ. გამორთეთ ის
  იმისთვის, რომ შეინახოს მხოლოდ დამატებითი ბრანჩებიდან.
- სექციაში **დამატებითი ბრანჩები**, დაამატეთ 20-მდე ბრანჩის სახელი, რომლებიც ასევე ინახავენ. გამოიყენეთ
  `*` როგორც wildcard: `release/*` ემთხვევა `release/1.0`-ს.

ჯობები, რომლებიც ჩამოთვლილია [ცვლილებების შენახვა](#saving-changes) ინახავენ თავიანთ ცვლილებებს, როცა
მათი ბრანჩი ემთხვევა. GitHub Actions-ის push და manual-dispatch გაშვებებისას, ტეგი
შესაბამისი სახელით ასევე ემთხვევა.

როდესაც **შეზღუდვა კონკრეტულ ბრანჩებამდე** ჩართული, GitHub Actions-ის merge queue-ის ჯობები ინახავენ მხოლოდ
როდესაც დამატებითი ბრენჩი მიუთითებს რიგზე, როგორც `gh-readonly-queue/*`; `*`
მარტო მათ არ მოიცავს. Merge queue-ის ჯობი არაფერს ინახავს, როდესაც რიგში მყოფი რომელიმე pull
request-ი, რომელსაც ის აგებს, მოდის ფორკიდან, ან როდესაც Tuist-ს არ შეუძლია GitHub-თან დაადასტუროს
რომ არცერთი არ მოდის.

სხვა ბრანჩებზე ჯობებს კვლავ შეუძლიათ ქეშის გამოყენება, მაგრამ მათი ცვლილებები
უარყოფილია. ჯობები, რომლებიც არასდროს ინახავენ, როგორიცაა fork pull request-ები, არ ინახავენ
შესაბამის ბრანჩზეც კი. ამ პარამეტრების შეზღუდვა ან პროფილის წაშლა
შლის მოლოდინში მყოფ ცვლილებებს, რომლებსაც ისინი აღარ დაუშვებენ; წაშლილი პროფილი ბრუნდება
შენახვას ყველა ტოტისგან.

## მოცულობა და შენახვის ვადა {#capacity-and-retention}

Xcode-ის ქეში იწყება **30 გბ**. მოდულის ქეში, Gradle-ის ქეში და
თითოეული მორგებული მოცულობა იწყება **20 გბ**. დააყენეთ ზომა, რომ მისცეთ ქეშს ან მოცულობას
სხვა ტევადობა, გბ-ების მთელი რიცხვი `1gb`-დან `100gb`-მდე:

::: code-group

```yaml [GitHub Actions]
- uses: tuist/xcode-cache@v1
  with:
    size: 50gb
- uses: tuist/module-cache@v1
  with:
    size: 40gb
```

```yaml [Buildkite]
plugins:
  - tuist/xcode-cache#v1:
      size: 50gb
  - tuist/module-cache#v1:
      size: 40gb
```

```yaml [GitLab CI]
build:
  variables:
    TUIST_XCODE_CACHE_SIZE: 50gb
    TUIST_MODULE_CACHE_SIZE: 40gb
```
<!-- -->
:::

Gradle-ის ქეში და მორგებული მოცულობები იღებენ იგივე `size` პარამეტრს
(`TUIST_GRADLE_CACHE_SIZE` და `TUIST_VOLUME_SIZE` GitLab CI-ში, `--size` კი
`tuist-cache-volume`).
უფრო დიდი ზომა ზრდის მოცულობას, მისი შიგთავსის შენარჩუნებით, მისი შემდეგი დავალებიდან. 
უფრო მცირე ზომა კი ძალაში შედის მოცულობის შემდეგი წაშლის ან ვადის გასვლის შემდეგ. როდესაც დავალებები ითხოვენ
ერთი ქეშის სხვადასხვა ზომებს, ძალაში შედის უდიდესი, ამიტომ გამოაცხადეთ თითოეული ზომა
ერთ ადგილას.

ყველა მათგანის ვადა იწურება **7 დღე დავალების მიერ მონტირების გარეშე**, და შემდეგი დავალება
იწყება ცარიელი მოცულობით ვადის გასვლის შემდეგ. Tuist ასუფთავებს Xcode-ის და მოდულის
ქეშებს მათი ტევადობის შესაბამისად, ხოლო Gradle-ის ქეშის ნაბიჯი აიძულებს Gradle-ს წაშალოს
ჩანაწერებს, რომლებიც თითოეული ჯობის პირველი ბილდის შემდეგ შვიდი დღის განმავლობაში გამოუყენებელია.

მორგებული მოცულობები არ ასუფთავებენ ძველ დამოკიდებულებებს: გამოიყენეთ თქვენი ინსტრუმენტის დასუფთავების პარამეტრები
რომ შეინარჩუნოთ ისინი მცირე ზომის. სავსე მოცულობაში ჩაწერამ შეიძლება დავალების ჩაშლა გამოიწვიოს. როდესაც შენახული
შიგთავსი აღწევს **80%** მოცულობის ტევადობას და დავალებას ეზღუდება სივრცე
მათზე, შემდეგი დავალება იწყება ცარიელი მოცულობით და მისი ცვლილებები იწყებს ახალ
შენახულ მდგომარეობას.

## მოცულობების ინსპექტირება და წაშლა {#inspecting-and-clearing-volumes}

გახსენით **Runners → მოცულობები** გამოყენებული სივრცის, ქეშში მოხვედრის მაჩვენებლისა და დავალებების ისტორიის სანახავად.
Xcode-ის, მოდულისა და Gradle-ის ქეშებიც იქ ჩანს.

ანგარიშის ადმინისტრატორებს შეუძლიათ აირჩიონ **მოცულობის წაშლა** მოცულობისა და მისი
შენახული შიგთავსის წასაშლელად. გაშვებული დავალებები ინახავენ მათ პირად ასლებს, მაგრამ არ შეუძლიათ მათი შენახვა
უკან, და შემდეგი დავალება, რომელიც იყენებს იგივე გასაღებს, იწყება ცარიელი მოცულობით.
წაშლილი ტომები აღარ ჩანს სიაში.

ტომის ტერმინალიდან ან სამუშაო პროცესიდან წასაშლელად, იპოვეთ მისი ID და გადაეცით
`tuist runner volume delete`:

```bash
tuist runner volume list --account my-org --name gradle-build-cache --json
tuist runner volume delete <volume-id> --account my-org --yes
```

იგივე ოპერაცია ხელმისაწვდომია
[API](https://tuist.dev/api/docs#tag/runners) როგორც `DELETE /api/accounts/{account_handle}/runners/volumes/{volume_id}`
და [MCP სერვერი](/guides/features/agentic-coding/mcp) როგორც
`delete_runner_volume`. ყველა მათგანს სჭირდება ანგარიშის ადმინისტრირება ან ტოკენი
`account:runners:write` სკოპით.
