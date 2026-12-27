---
{
  "title": "Непрерывная интеграция (CI)",
  "titleTemplate": ":title · Автоматизация · Руководства · Tuist",
  "description": "Узнайте, как использовать Tuist в рабочих процессах CI."
}
---
# Непрерывная интеграция (CI) {#continuous-integration-ci}

Чтобы запускать команды Tuist в ваших [процессах непрерывной интеграции](https://en.wikipedia.org/wiki/Continuous_integration) , вам потребуется установить его в окружении CI. 

Аутентификация необязательна, но требуется для использования серверных возможностей, таких как <.localized_link href="/guides/features/cache">кэш</.localized_link>. Чтобы сократить время прогона CI и снизить его стоимость после установки Tuist, см. разделы [Медленные сборки](https://tuist.dev/solutions/slow-builds) и [Затраты на CI](https://tuist.dev/solutions/ci-costs).

В следующих разделах приведены примеры настройки для различных CI-платформ. Struo подключается через собственный нативный провайдер Tuist и не требует использования CLI Tuist. См. раздел [Struo](#struo) для этого рабочего процесса.

## Struo {#struo}

<a id="once"></a>

Зафиксируйте провайдер и привязку кэша из руководства <.localized_link href="/guides/get-started/struo-project">Начало работы со Struo</.localized_link>. Установите Struo в задании, используя [инструкции по установке Struo](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-ci), затем выполните аутентификацию перед запуском задач, результаты которых можно кэшировать.

GitHub Actions и CircleCI поддерживают вход по OpenID Connect в headless-режиме для Struo. Подключите репозиторий к вашему проекту Tuist, как описано в разделе <.localized_link href="/guides/server/authentication#oidc-tokens">Аутентификация OIDC</.localized_link>. В GitHub Actions предоставьте разрешение identity-token:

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

Выберите ОС с наборами инструментов, которые требуются вашим целям. Замените `MyTarget` на имя вашей цели и зафиксируйте версию Struo через существующий рабочий процесс установки инструментов. Полученная сессия повторно используется для доступа к кэшу, отчетов и публикации артефактов во время выполнения задания.

В других провайдерах задайте для `TUIST_TOKEN` значение <.localized_link href="/guides/server/authentication#account-tokens">токена учетной записи</.localized_link>, авторизованного для необходимых вам операций. Сохраните его в хранилище секретов CI, но никогда не сохраняйте в `struo.star` или исходном коде рабочего процесса. При использовании этого токена интерактивный вход не требуется.

Для многопоточных наборов тестов следуйте руководству <.localized_link href="/guides/features/test-sharding/struo">Шардирование тестов Struo</.localized_link>. Для публикации приложений добавьте явный шаг <.localized_link href="/guides/features/previews/struo">публикации превью Struo</.localized_link>. Обычные сборки не публикуют превью неявно.

## Примеры {#examples}

> [!WARNING]
> **Собственные Mac, выполняющие более одной задачи**
>
> Когда задача устанавливает `TUIST_TOKEN`, сервис, запускаемый командой `tuist setup cache`, сохраняет этот токен, и другие задачи того же пользователя macOS смогут его прочитать. На собственных раннерах GitHub Actions, начиная с версии Tuist 4.222.0, сервис останавливается по завершении задачи, поэтому выполняйте `tuist setup cache` для каждой задачи. На других провайдерах, а также в более ранних версиях Tuist, выполняйте `tuist teardown cache` в конце каждой такой задачи, даже если она завершилась с ошибкой. См. <.localized_link href="/guides/features/cache/xcode-cache#persistent-runners">Раннеры, сохраняющие состояние между задачами</.localized_link>.

### GitHub Actions {#github-actions}

В [GitHub Actions](https://docs.github.com/en/actions) , вы можете использовать <.localized_link href="/guides/server/authentication#oidc-tokens">аутентификацию OIDC</.localized_link> для безопасной аутентификации без использования секретов:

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
> **Настройка OIDC**
>
> Перед использованием аутентификации OIDC необходимо <.localized_link href="/guides/integrations/gitforge/github">подключить репозиторий GitHub</.localized_link> к проекту Tuist. Для работы OIDC требуется разрешение `permissions: id-token: write`. Начиная с Tuist 4.218.0, CLI обменивает токен идентификации при первом запросе, поэтому в рабочем процессе не нужен шаг `tuist auth login`; в более ранних версиях выполняйте `tuist auth login` перед другими командами Tuist. В качестве альтернативы можно использовать <.localized_link href="/guides/server/authentication#account-tokens">токен аккаунта</.localized_link> с секретом `TUIST_TOKEN`.


> [!TIP]
> Рекомендуем использовать `mise use --pin` в проектах Tuist для фиксации версии Tuist во всех окружениях. Эта команда фиксирует версию Tuist в файле `mise.toml`.


### Xcode Cloud {#xcode-cloud}

В [Xcode Cloud](https://developer.apple.com/xcode-cloud/), где проекты Xcode являются источником истины, вам нужно добавить [post-clone](https://developer.apple.com/documentation/xcode/writing-custom-build-scripts#Create-a-custom-build-script) скрипт для установки Tuist и запуска нужных команд, например `tuist generate`:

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
> **Аутентификация**
>
> Используйте <.localized_link href="/guides/server/authentication#account-tokens">токен аккаунта</.localized_link>, установив переменную окружения `TUIST_TOKEN` в настройках рабочего процесса Xcode Cloud.


### CircleCI {#circleci}

В [CircleCI](https://circleci.com) , вы можете использовать <.localized_link href="/guides/server/authentication#oidc-tokens">аутентификацию OIDC</.localized_link> для безопасной аутентификации без использования секретов:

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
> **Аутентификация**
>
> Перед использованием аутентификации OIDC необходимо <.localized_link href="/guides/integrations/gitforge/github">подключить ваш репозиторий GitHub</.localized_link> к проекту Tuist. Токены OIDC CircleCI включают подключенный репозиторий GitHub, который Tuist использует для авторизации доступа к вашим проектам. Начиная с Tuist 4.218.0, CLI обменивает токен идентификации при первом запросе, поэтому шаг `tuist auth login` не требуется; в более ранних версиях выполните `mise exec -- tuist auth login` перед другими командами Tuist. В качестве альтернативы вы можете использовать <.localized_link href="/guides/server/authentication#account-tokens">токен аккаунта</.localized_link> с переменной окружения `TUIST_TOKEN`.


### Bitrise {#bitrise}

В [Bitrise](https://bitrise.io) вы можете использовать <.localized_link href="/guides/server/authentication#bitrise">политику доверия Bitrise</.localized_link> для безопасной аутентификации без использования секретов:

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
> **Аутентификация**
>
> Перед использованием аутентификации OIDC создайте <.localized_link href="/guides/server/authentication#bitrise">политику доверия</.localized_link>, указав в ней имя вашего рабочего пространства или приложения Bitrise, и установите для `TUIST_OIDC_ACCOUNT` значение handle вашего аккаунта Tuist. Tuist не авторизует сборки Bitrise по репозиторию, указанному в их токене, поскольку это задается в настройках приложения Bitrise. Начиная с Tuist 4.218.0, CLI выполняет обмен токена идентификации при первом запросе, поэтому этап `tuist auth login` не требуется; в более ранних версиях выполните `mise exec -- tuist auth login` перед другими командами Tuist. В качестве альтернативы вы можете использовать <.localized_link href="/guides/server/authentication#account-tokens">токен аккаунта</.localized_link> с переменной окружения `TUIST_TOKEN`.


### Codemagic {#codemagic}

В [Codemagic](https://codemagic.io), вы можете добавить дополнительный шаг в свой рабочий процесс для установки Tuist:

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
> **Аутентификация**
>
> Создайте <.localized_link href="/guides/server/authentication#account-tokens">токен аккаунта</.localized_link> и добавьте его как секретную переменную окружения с именем `TUIST_TOKEN`.

### Appcircle {#appcircle}

В [Appcircle](https://appcircle.io), вы можете использовать встроенные [Tuist Install](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-install) и [Tuist Commands](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-commands) шаги рабочего процесса или добавить шаг **Custom Script** после шага **Git Clone** для самостоятельной установки Tuist:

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
> **Шаги рабочего процесса**
>
> Шаг Tuist Install устанавливает Tuist через Homebrew и выполняет `tuist generate`. Укажите **Версия Tuist** чтобы зафиксировать версию, затем добавьте шаг Tuist Commands для выполнения команд, таких как `tuist test` или `tuist build`.

> [!NOTE]
> **Аутентификация**
>
> Создайте <.localized_link href="/guides/server/authentication#account-tokens">токен аккаунта</.localized_link>, добавьте его как переменную с именем `TUIST_TOKEN` в [группу переменных окружения](https://docs.appcircle.io/build/build-environment-variables), и выберите эту группу в конфигурации сборки. Пометьте переменную как секретную с помощью значка замка.

## Форматирование вывода xcodebuild {#xcodebuild-output-formatting}

`tuist build`, `tuist test`, Команды `tuist xcodebuild build` и `tuist xcodebuild test` форматируют вывод `xcodebuild` с помощью форматтера из [xcbeautify](https://github.com/cpisciotta/xcbeautify), поэтому вам не нужно самостоятельно передавать эти команды через xcbeautify. В GitHub Actions, которые определяются по переменной окружения `GITHUB_ACTIONS`, Tuist использует рендерер GitHub Actions от xcbeautify, который выводит предупреждения компилятора, ошибки и сбои тестов в виде аннотаций в сводке запуска и в pull request. Во всех остальных случаях используется терминальный рендерер с цветным выводом, если только вывод не перенаправляется или не установлена переменная `NO_COLOR`.

Передайте `--verbose`, чтобы вывести неформатированный вывод `xcodebuild`, например, когда сборка завершается с ошибкой без понятного сообщения.

Если задача вызывает `xcodebuild` напрямую, а не через Tuist, пропустите её вывод через xcbeautify самостоятельно и установите `pipefail`, чтобы сбой сборки приводил к сбою всего шага:

```bash
set -o pipefail
xcodebuild test -scheme App | xcbeautify --renderer github-actions
```

## Отчёт о запуске {#run-report}

Когда Tuist загружает запуск, URL-адреса панели управления для него выводятся в логи. Чтобы получить их без парсинга логов, например, чтобы отправить ссылку на отчёт о тестировании в Slack при сбое задачи или передать запуск в ваши собственные инструменты, передайте `--run-report-path` (или установите `TUIST_RUN_REPORT_PATH`) в `tuist test`, `tuist xcodebuild test` или `tuist xcodebuild build`. Tuist записывает JSON-отчёт по этому пути после загрузки запуска:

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

| Поле | Тип | Описание |
| - | - | - |
| `runId` | string | Уникальный идентификатор запуска. |
| `status` | string | `"success"` или `"failure"`. |
| `runURL` | string | URL-адрес панели управления для запуска. Присутствует всегда. |
| `testRunURL` | string? | URL-адрес панели управления для прогона тестов, присутствует, если команда выполняла тесты. |
| `buildRunURL` | string? | URL-адрес панели управления для сборки, присутствует, если команда выполняла сборку. |
| `testRuns` | array | Результаты тестов для каждой схемы: `scheme`, `succeeded`, `totalTests`, `skippedTests`, `ranTests`, `failedTestNames`, `ranTestModules` и `skippedTestModules`. Счётчики тестов относятся к тест-кейсам, а `skippedTests` считает те, которые бандл результатов сообщает как пропущенные. `skippedTestModules` считает тестовые модули, пропущенные <.localized_link href="/guides/features/selective-testing">выборочным тестированием</.localized_link>, и опускается, если выборочное тестирование не применялось или запуск является шардом тестов. |
| `buildRuns` | array | Результаты сборки для каждой схемы: `scheme`, `succeeded`, `durationInSeconds`. |

`testRunURL` и `buildRunURL` независимы: команда, которая и собирает, и тестирует, записывает оба URL, чего логи сделать не могут - они выводят только один URL на запуск.

> [!NOTE]
> **Когда записывается отчёт**
>
> Отчёт записывается только для запусков, которые загружаются на сервер, что требует аутентификации и происходит автоматически в CI. Путь очищается в начале каждого запуска, поэтому запуск, не создающий отчёт, не оставляет после себя ничего, а не устаревший отчёт от предыдущего запуска.

В GitLab CI обычно URL передают последующим задачам через [Отчёт `dotenv`](https://docs.gitlab.com/ci/yaml/artifacts_reports/#artifactsreportsdotenv):

```yaml
test:
  script:
    - tuist test --run-report-path tuist-run.json
    - echo "TUIST_TEST_RUN_URL=$(jq -r '.testRunURL // empty' tuist-run.json)" >> run.env
  artifacts:
    reports:
      dotenv: run.env
```
