---
{
  "title": "უწყვეტი ინტეგრაცია (CI)",
  "titleTemplate": ":title · ავტომატიზაცია · სახელმძღვანელოები · Tuist",
  "description": "ისწავლეთ Tuist-ის გამოყენება თქვენს CI სამუშაო პროცესებში."
}
---
# უწყვეტი ინტეგრაცია (CI) {#continuous-integration-ci}

Tuist-ის ბრძანებების გასაშვებად თქვენს [უწყვეტი ინტეგრაციის](https://en.wikipedia.org/wiki/Continuous_integration) სამუშაო პროცესებში, საჭიროა მისი ინსტალაცია თქვენს CI გარემოში. 

ავთენტიფიკაცია არასავალდებულოა, მაგრამ საჭიროა, თუ გსურთ გამოიყენოთ სერვერის მხარის ფუნქციები, როგორიცაა <.localized_link href="/guides/features/cache">ქეში</.localized_link>. Tuist-ის ინსტალაციის შემდეგ CI გაშვებების შესამცირებლად და ხარჯების დასაკლებლად, იხილეთ [ნელი ბილდები](https://tuist.dev/solutions/slow-builds) და [CI ხარჯები](https://tuist.dev/solutions/ci-costs).

შემდეგი სექციები მოგაწვდით მაგალითებს, თუ როგორ გააკეთოთ ეს სხვადასხვა CI პლატფორმაზე. Struo უკავშირდება საკუთარი ნატიური Tuist პროვაიდერის საშუალებით; მას არ სჭირდება Tuist CLI. იხილეთ [Struo](#struo) ამ სამუშაო პროცესისთვის.

## Struo {#struo}

<a id="once"></a>

დააკომიტეთ პროვაიდერი და ქეშის მიბმა <.localized_link href="/guides/get-started/struo-project">Struo-ს დაწყება</.localized_link>-დან. დააინსტალირეთ Struo ჯობში, გამოყენებით [Struo-ის ინსტალაციის ინსტრუქცია](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-ci), შემდეგ კი გაიარეთ ავთენტიფიკაცია ქეშირებადი სამუშაოს გაშვებამდე.

GitHub Actions-სა და CircleCI-ს აქვთ Struo-ს არაინტერაქტიული OpenID Connect შესვლის მხარდაჭერა. დააკავშირეთ რეპოზიტორია თქვენს Tuist-ის პროექტთან, როგორც ეს აღწერილია <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC ავთენტიფიკაციაში</.localized_link>. GitHub Actions-ზე მიანიჭეთ identity-token ნებართვა:

```yaml
permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v6
      - uses: jdx/mise-action@v2
      # Pin Struo in your repository's mise.toml.
      - run: struo auth login --provider tuist --no-browser
      - run: struo build MyTarget
      - run: struo test
```

აირჩიეთ ოპერაციული სისტემა თქვენი სამიზნეებისთვის საჭირო ტულჩეინებით. შეცვალეთ `MyTarget` თქვენი სამიზნით და დააპინეთ Struo თქვენი არსებული ინსტრუმენტების ინსტალაციის სამუშაო პროცესის საშუალებით. მიღებული სესია თავიდან გამოიყენება ქეშზე წვდომისთვის, ანგარიშგებისთვის და არტეფაქტების გამოქვეყნებისთვის ჯობის განმავლობაში.

სხვა პროვაიდერების შემთხვევაში, `TUIST_TOKEN`-ად დააყენეთ <.localized_link href="/guides/server/authentication#account-tokens">ანგარიშის ტოკენი</.localized_link>, რომელსაც აქვს თქვენთვის საჭირო ოპერაციების შესრულების ნებართვა. შეინახეთ იგი CI-ის საიდუმლოებების საცავში, არასდროს `struo.star`-ში ან ვორქფლოუს წყაროში. ამ ტოკენის გამოყენებისას ინტერაქტიული შესვლის ნაბიჯი არ არის საჭირო.

მრავალ-მუშაკიანი სუიტებისთვის, მიჰყევით <.localized_link href="/guides/features/test-sharding/struo">Struo ტესტების შარდინგს</.localized_link>. აპლიკაციების გამოსაქვეყნებლად, დაამატეთ <.localized_link href="/guides/features/previews/struo">Struo პრევიუების გამოქვეყნების</.localized_link> ცხადი ნაბიჯი. ჩვეულებრივი ბილდები პრევიუებს იმპლიციტურად არ აქვეყნებს.

## მაგალითები {#examples}

> [!გაფრთხილება]
> **საკუთარი Mac-ები, რომლებიც ერთზე მეტ დავალებას ასრულებენ**
>
> როდესაც დავალება ადგენს `TUIST_TOKEN`-ს, სერვისი, რომელსაც `tuist setup cache` უშვებს, ტოკენს ინახავს და ერთი და იგივე macOS მომხმარებლის სხვა დავალებებს მისი წაკითხვა შეუძლიათ. საკუთარ GitHub Actions რანერებზე, Tuist 4.222.0-იდან, სერვისი ჩერდება დავალების დასრულებისას, ამიტომ გაუშვით `tuist setup cache` თითოეულ დავალებაში. სხვა პროვაიდერებზე და Tuist-ის უფრო ადრეულ ვერსიებზე, გაუშვით `tuist teardown cache` თითოეული ამ დავალების ბოლოს, მაშინაც კი, თუ ისინი შეცდომით სრულდება. იხილეთ <.localized_link href="/guides/features/cache/xcode-cache#persistent-runners">რანერები, რომლებიც ინარჩუნებენ მდგომარეობას დავალებებს შორის</.localized_link>.

### GitHub Actions {#github-actions}

პლატფორმაზე [GitHub Actions](https://docs.github.com/en/actions) შეგიძლიათ გამოიყენოთ <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC ავთენტიფიკაცია</.localized_link> უსაფრთხო, უსაიდუმლო ავთენტიფიკაციისთვის:

::: code-group
```yaml [OIDC (Mise)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist setup cache
```
```yaml [OIDC (Homebrew)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - run: brew install --formula tuist@x.y.z
      - run: tuist setup cache
```
```yaml [Account token (Mise)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

env:
  TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist setup cache
```
```yaml [Account token (Homebrew)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

env:
  TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - run: brew install --formula tuist@x.y.z
      - run: tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **OIDC-ის კონფიგურაცია**
>
> OIDC ავთენტიფიკაციის გამოყენებამდე, თქვენი <.localized_link href="/guides/integrations/gitforge/github">GitHub რეპოზიტორი</.localized_link> უნდა დააკავშიროთ თქვენს Tuist პროექტთან. `permissions: id-token: write` აუცილებელია OIDC-ის მუშაობისთვის. Tuist 4.218.0-დან, CLI ცვლის იდენტობის ტოკენს თავისი პირველი მოთხოვნისას, ამიტომ სამუშაო პროცესს არ სჭირდება `tuist auth login` ნაბიჯი; უფრო ადრეულ ვერსიებზე, გაუშვით `tuist auth login` სხვა Tuist ბრძანებებზე ადრე. ალტერნატიულად, შეგიძლიათ გამოიყენოთ <.localized_link href="/guides/server/authentication#account-tokens">ანგარიშის ტოკენი</.localized_link> `TUIST_TOKEN` საიდუმლოსთან ერთად.


> [!TIP]
> გირჩევთ გამოიყენოთ `mise use --pin` თქვენს Tuist პროექტებში, რათა დააფიქსიროთ Tuist-ის ვერსია გარემოებს შორის. ეს ბრძანება აფიქსირებს Tuist-ის ვერსიას თქვენს `mise.toml` ფაილში.


### Xcode Cloud {#xcode-cloud}

პლატფორმაზე [Xcode Cloud](https://developer.apple.com/xcode-cloud/), რომელიც იყენებს Xcode პროექტებს როგორც ჭეშმარიტების წყაროს, დაგჭირდებათ დაამატოთ [post-clone](https://developer.apple.com/documentation/xcode/writing-custom-build-scripts#Create-a-custom-build-script) სკრიპტი Tuist-ის დასაყენებლად და საჭირო ბრძანებების გასაშვებად, მაგალითად `tuist generate`:

::: code-group

```bash [Mise]
#!/bin/sh

# Mise installation taken from https://mise.jdx.dev/continuous-integration.html#xcode-cloud
curl https://mise.run | sh # Install Mise
export PATH="$HOME/.local/bin:$PATH"

mise install # Installs the version from mise.toml

# Runs the version of Tuist indicated in the mise.toml file
mise exec -- tuist install --path ../ # `--path` needed as this is run from within the `ci_scripts` directory
mise exec -- tuist generate -p ../ --no-open # `-p` needed as this is run from within the `ci_scripts` directory
```
```bash [Homebrew]
#!/bin/sh
brew install --formula tuist@x.y.z

tuist generate
```
<!-- -->
:::

> [!NOTE]
> **ავთენტიფიკაცია**
>
> გამოიყენეთ <.localized_link href="/guides/server/authentication#account-tokens">ანგარიშის ტოკენი</.localized_link> `TUIST_TOKEN` გარემო ცვლადის დაყენებით თქვენი Xcode Cloud-ის სამუშაო ნაკადის პარამეტრებში.


### CircleCI {#circleci}

პლატფორმაზე [CircleCI](https://circleci.com) შეგიძლიათ გამოიყენოთ <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC ავთენტიფიკაცია</.localized_link> უსაფრთხო, უსაიდუმლო ავთენტიფიკაციისთვის:

::: code-group
```yaml [OIDC (Mise)]
version: 2.1
jobs:
  build:
    macos:
      xcode: "15.0.1"
    steps:
      - checkout
      - run:
          name: Install Mise
          command: |
            curl https://mise.jdx.dev/install.sh | sh
            echo 'export PATH="$HOME/.local/bin:$PATH"' >> $BASH_ENV
      - run:
          name: Install Tuist
          command: mise install
      - run:
          name: Build
          command: mise exec -- tuist setup cache
```
```yaml [Account token (Mise)]
version: 2.1
jobs:
  build:
    macos:
      xcode: "15.0.1"
    environment:
      TUIST_TOKEN: $TUIST_TOKEN
    steps:
      - checkout
      - run:
          name: Install Mise
          command: |
            curl https://mise.jdx.dev/install.sh | sh
            echo 'export PATH="$HOME/.local/bin:$PATH"' >> $BASH_ENV
      - run:
          name: Install Tuist
          command: mise install
      - run:
          name: Build
          command: mise exec -- tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **ავთენტიფიკაცია**
>
> OIDC ავთენტიფიკაციის გამოყენებამდე, თქვენ უნდა <.localized_link href="/guides/integrations/gitforge/github">დააკავშიროთ თქვენი GitHub რეპოზიტორია</.localized_link> თქვენს Tuist პროექტთან. CircleCI-ის OIDC ტოკენები შეიცავს თქვენს დაკავშირებულ GitHub რეპოზიტორიას, რომელსაც Tuist იყენებს თქვენს პროექტებზე წვდომის ავტორიზაციისთვის. Tuist 4.218.0-დან, CLI ცვლის იდენტობის ტოკენს თავისი პირველი მოთხოვნისას, ასე რომ `tuist auth login` ნაბიჯი არ არის საჭირო; უფრო ადრეულ ვერსიებზე, გაუშვით `mise exec -- tuist auth login` სხვა Tuist ბრძანებებამდე. ალტერნატიულად, შეგიძლიათ გამოიყენოთ <.localized_link href="/guides/server/authentication#account-tokens">ანგარიშის ტოკენი</.localized_link> `TUIST_TOKEN` გარემო ცვლადთან ერთად.


### Bitrise {#bitrise}

პლატფორმაზე [Bitrise](https://bitrise.io) შეგიძლიათ გამოიყენოთ <.localized_link href="/guides/server/authentication#bitrise">Bitrise-ის ნდობის პოლიტიკა</.localized_link> უსაფრთხო, საიდუმლო კოდების გარეშე ავთენტიფიკაციისთვის:

::: code-group
```yaml [OIDC (Mise)]
app:
  envs:
    - TUIST_OIDC_ACCOUNT: <account-handle>
workflows:
  build:
    steps:
      - git-clone@8: {}
      - script@1:
          title: Install Mise
          inputs:
            - content: |
                curl https://mise.jdx.dev/install.sh | sh
                echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
      - script@1:
          title: Install Tuist
          inputs:
            - content: mise install
      - get-identity-token@0:
          inputs:
          - audience: tuist
      - script@1:
          title: Build
          inputs:
            - content: mise exec -- tuist setup cache
```
```yaml [Account token (Mise)]
workflows:
  build:
    steps:
      - git-clone@8: {}
      - script@1:
          title: Install Mise
          inputs:
            - content: |
                curl https://mise.jdx.dev/install.sh | sh
                echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
      - script@1:
          title: Install Tuist
          inputs:
            - content: mise install
      - script@1:
          title: Build
          inputs:
            - content: mise exec -- tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **ავთენტიფიკაცია**
>
> OIDC ავთენტიფიკაციის გამოყენებამდე, შექმენით <.localized_link href="/guides/server/authentication#bitrise">ნდობის პოლიტიკა</.localized_link>, რომელიც მოიცავს თქვენი Bitrise-ის სამუშაო სივრცის ან აპის სახელს, და დააყენეთ `TUIST_OIDC_ACCOUNT` თქვენი Tuist-ის ანგარიშის იდენტიფიკატორზე. Tuist არ ავტორიზებს Bitrise-ის ბილდებს იმ რეპოზიტორიის მიხედვით, რომელსაც მათი ტოკენი ასახელებს, რადგან ამას Bitrise-ის აპის პარამეტრები განსაზღვრავს. Tuist 4.218.0-იდან, CLI ახდენს იდენტიფიკაციის ტოკენის გაცვლას პირველივე მოთხოვნისას, რის გამოც `tuist auth login` ნაბიჯი საჭირო აღარ არის; უფრო ადრინდელ ვერსიებზე, გაუშვით `mise exec -- tuist auth login` სხვა Tuist-ის ბრძანებებამდე. ალტერნატიულად, შეგიძლიათ გამოიყენოთ <.localized_link href="/guides/server/authentication#account-tokens">ანგარიშის ტოკენი</.localized_link> `TUIST_TOKEN` გარემოს ცვლადთან ერთად.


### Codemagic {#codemagic}

პლატფორმაზე [Codemagic](https://codemagic.io), შეგიძლიათ დაამატოთ დამატებითი ნაბიჯი თქვენს სამუშაო ნაკადში Tuist-ის დასაყენებლად:

::: code-group
```yaml [Mise]
workflows:
  build:
    name: Build
    max_build_duration: 30
    environment:
      xcode: 15.0.1
      vars:
        TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
    scripts:
      - name: Install Mise
        script: |
          curl https://mise.jdx.dev/install.sh | sh
          mise install # Installs the version from mise.toml
      - name: Build
        script: mise exec -- tuist setup cache
```
```yaml [Homebrew]
workflows:
  build:
    name: Build
    max_build_duration: 30
    environment:
      xcode: 15.0.1
      vars:
        TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
    scripts:
      - name: Install Tuist
        script: |
          brew install --formula tuist@x.y.z
      - name: Build
        script: tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **ავთენტიფიკაცია**
>
> შექმენით <.localized_link href="/guides/server/authentication#account-tokens">ანგარიშის ტოკენი</.localized_link> და დაამატეთ ის საიდუმლო გარემო ცვლადის სახით, სახელად `TUIST_TOKEN`.

### Appcircle {#appcircle}

პლატფორმაზე [Appcircle](https://appcircle.io), შეგიძლიათ გამოიყენოთ ჩაშენებული [Tuist Install](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-install) და [Tuist Commands](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-commands) სამუშაო ნაკადის ნაბიჯები, ან დაამატეთ **Custom Script** ნაბიჯი **Git Clone** ნაბიჯი Tuist-ის ხელით დასაყენებლად:

::: code-group
```bash [Mise]
cd $AC_REPOSITORY_DIR
curl https://mise.jdx.dev/install.sh | sh
export PATH="$HOME/.local/bin:$PATH"
mise install
mise exec -- tuist setup cache
```
```bash [Homebrew]
cd $AC_REPOSITORY_DIR
brew install --formula tuist@x.y.z
tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **სამუშაო ნაკადის ნაბიჯები**
>
> Tuist Install ნაბიჯი აყენებს Tuist-ს Homebrew-ის საშუალებით და უშვებს `tuist generate`-ს. დააყენეთ **Tuist-ის ვერსია** შეყვანა ვერსიის დასაფიქსირებლად, შემდეგ კი დაამატეთ Tuist Commands ნაბიჯი ისეთი ბრძანებების გასაშვებად, როგორიცაა `tuist test` ან `tuist build`.

> [!NOTE]
> **ავთენტიფიკაცია**
>
> შექმენით <.localized_link href="/guides/server/authentication#account-tokens">ანგარიშის ტოკენი</.localized_link>, დაამატეთ ის როგორც ცვლადი სახელით `TUIST_TOKEN` [გარემოს ცვლადების ჯგუფში](https://docs.appcircle.io/build/build-environment-variables), და აირჩიეთ ეს ჯგუფი თქვენი ბილდის კონფიგურაციაში. მონიშნეთ ცვლადი როგორც საიდუმლო ჩაკეტილი ხატულის მეშვეობით.

## xcodebuild-ის გამოტანის ფორმატირება {#xcodebuild-output-formatting}

`tuist build`, `tuist test`, `tuist xcodebuild build` და `tuist xcodebuild test` აფორმატებენ `xcodebuild`-ის გამოტანას ფორმატერით, რომელიც მოდის [xcbeautify](https://github.com/cpisciotta/xcbeautify), ასე რომ თქვენ არ გჭირდებათ ამ ბრძანებების xcbeautify-ში გატარება. GitHub Actions-ზე, რომელსაც Tuist ამოიცნობს `GITHUB_ACTIONS` გარემოს ცვლადით, Tuist იყენებს xcbeautify-ის GitHub Actions რენდერერს, რომელიც აჩენს კომპილატორის გაფრთხილებებს, შეცდომებს და ტესტების წარუმატებლობებს ანოტაციების სახით გაშვების შეჯამებასა და პულ-რეკვესტზე. ყველა სხვა ადგილას ის იყენებს ტერმინალის რენდერერს, შეფერილს, თუ გამოტანა არ გადის პაიპში ან `NO_COLOR` არ არის დაყენებული.

გადაეცით `--verbose` `xcodebuild`-ის დაუფორმატებელი გამოტანის დასაბეჭდად, მაგალითად, როდესაც ბილდი წყდება ცალსახა შეცდომის გარეშე.

თუ ჯობი `xcodebuild`-ს პირდაპირ იძახებს Tuist-ის ნაცვლად, გაატარეთ ის xcbeautify-ში თავად და დააყენეთ `pipefail`, რომ წარუმატებელმა ბილდმა მაინც ჩაშალოს ნაბიჯი:

```bash
set -o pipefail
xcodebuild test -scheme App | xcbeautify --renderer github-actions
```

## გაშვების ანგარიში {#run-report}

როდესაც Tuist ტვირთავს გაშვებას, მისი dashboard-ის URL-ები იბეჭდება ჟურნალებში. მათ მისაღებად ჟურნალების გარჩევის გარეშე - მაგალითად, ტესტის ანგარიშის ბმულის Slack-ში გასაგზავნად ჯობის ჩაშლისას, ან გაშვების თქვენს საკუთარ ხელსაწყოებში გადასაცემად - გადაეცით `--run-report-path` (ან დააყენეთ `TUIST_RUN_REPORT_PATH`) `tuist test`-სთვის, `tuist xcodebuild test` ან `tuist xcodebuild build`. Tuist წერს JSON ანგარიშს მითითებულ ბილიკზე გაშვების ატვირთვის შემდეგ:

```json
{
  "runId": "0193f8c1-...",
  "status": "success",
  "runURL": "https://tuist.dev/acme/app/runs/0193f8c1-...",
  "testRunURL": "https://tuist.dev/acme/app/tests/test-runs/...",
  "buildRunURL": "https://tuist.dev/acme/app/builds/build-runs/...",
  "testRuns": [
    {
      "scheme": "App",
      "succeeded": true,
      "totalTests": 42,
      "skippedTests": 0,
      "ranTests": 42,
      "failedTestNames": [],
      "ranTestModules": 3,
      "skippedTestModules": 5
    }
  ],
  "buildRuns": [
    { "scheme": "App", "succeeded": true, "durationInSeconds": 12.3 }
  ]
}
```

| ველი | ტიპი | აღწერა |
| - | - | - |
| `runId` | string | გაშვების უნიკალური იდენტიფიკატორი. |
| `status` | string | `"success"` ან `"failure"`. |
| `runURL` | string | dashboard-ის URL გაშვებისთვის. ყოველთვის არსებობს. |
| `testRunURL` | string? | dashboard-ის URL ტესტების გაშვებისთვის. არსებობს, როცა ბრძანებამ გაუშვა ტესტები. |
| `buildRunURL` | string? | dashboard-ის URL ბილდის გაშვებისთვის. არსებობს, როცა ბრძანებამ შეასრულა ბილდი. |
| `testRuns` | array | თითოეული სქემის ტესტის შედეგები: `scheme`, `succeeded`, `totalTests`, `skippedTests`, `ranTests`, `failedTestNames`, `ranTestModules` და `skippedTestModules`. ტესტების რაოდენობა არის სატესტო შემთხვევები, ხოლო `skippedTests` ითვლის მათ, რომლებსაც შედეგების ბანდლი აჩვენებს როგორც გამოტოვებულს. `skippedTestModules` ითვლის ტესტის მოდულებს, რომლებიც <.localized_link href="/guides/features/selective-testing">შერჩევითმა ტესტირებამ</.localized_link> გამოტოვა და იგი არ შედის, როცა შერჩევითი ტესტირება არ გამოყენებულა ან გაშვება არის ტესტის შარდი. |
| `buildRuns` | array | თითოეული სქემის ბილდის შედეგები: `scheme`, `succeeded`, `durationInSeconds`. |

`testRunURL` და `buildRunURL` დამოუკიდებელია: ბრძანება, რომელიც ასრულებს ბილდს და ტესტს, წერს ორივეს, რაც ჟურნალებს არ შეუძლიათ - ისინი ბეჭდავენ მხოლოდ ერთ URL-ს თითოეულ გაშვებაზე.

> [!NOTE]
> **როდის იწერება ანგარიში**
>
> ანგარიში იწერება მხოლოდ იმ გაშვებებისთვის, რომლებიც აიტვირთება სერვერზე, რაც მოითხოვს ავთენტიფიკაციას და ავტომატურად ხდება CI-ზე. ბილიკი იწმინდება ყოველი გაშვების დასაწყისში, ასე რომ გაშვება, რომელიც არ ქმნის ანგარიშს, არ ტოვებს არაფერს, ნაცვლად იმისა, რომ დატოვოს ძველი ანგარიში წინა გაშვებიდან.

GitLab CI-ზე, გავრცელებული გამოყენებაა URL-ის გადაცემა მომდევნო ჯობებისთვის [`dotenv` ანგარიში](https://docs.gitlab.com/ci/yaml/artifacts_reports/#artifactsreportsdotenv):

```yaml
test:
  script:
    - tuist test --run-report-path tuist-run.json
    - echo "TUIST_TEST_RUN_URL=$(jq -r '.testRunURL // empty' tuist-run.json)" >> run.env
  artifacts:
    reports:
      dotenv: run.env
```
