---
{
  "title": "Кэшируемые тома",
  "titleTemplate": ":title · Раннеры · Возможности · Руководства · Tuist",
  "description": "Сохраняйте кэши Xcode, модулей и Gradle, а также любые другие каталоги между заданиями раннеров Tuist для Linux или macOS с помощью GitHub Actions, Buildkite и GitLab CI."
}
---
# Кэшируемые тома {#cache-volumes}

Раннеры Tuist могут сохранять кэши между заданиями, поэтому новый раннер сразу начинает работу с прогретым кэшем.
Каждое задание получает приватную копию последнего сохраненного содержимого с правами на запись.

- **Управляемые кэши** сохраняют кэш компиляции Xcode, кэш модулей Tuist и
  кэши Gradle с помощью одного шага каждый. Tuist знает, где находится каждый кэш, и
  хранит его в своем хранилище.
- **Пользовательские тома** сохраняют любой другой каталог, например,
  кэш загрузок менеджера пакетов, под выбранным вами ключом.

Добавьте эти шаги после checkout и перед командами, использующими кэши. На
раннерах, не являющихся раннерами Tuist, они ничего не делают, а проблема с кэшем никогда
не прерывает задание: шаг записывает предупреждение в лог, и задание продолжается с пустым
кэшем.

> [!NOTE]
> Раннеры на macOS 27 пока не подключают кэшируемые тома или кэшированные checkout. Их
> шаги кэширования записывают предупреждение в лог, и задание продолжается с пустым кэшем, а
> `actions/checkout` клонирует репозиторий в обычном режиме.

## Управляемые кэши {#managed-caches}

Эти шаги только определяют, где будут храниться кэши. Сохраните существующую настройку кэширования:
`tuist setup cache` или настройки сборки, включающие кэширование компиляции (см.
руководство <.localized_link href="/guides/features/cache/xcode-cache">по кэшу Xcode</.localized_link>),
аутентификацию для кэша модулей и
<.localized_link href="/guides/features/cache/gradle-cache">плагин Tuist Gradle</.localized_link> для удаленного кэша сборок Gradle.
В GitLab CI объединяйте сниппеты с помощью `!reference`, так как `extends` заменяет
`before_script`.

### Кэш Xcode {#xcode-cache}

Сохраняет хранилище кэша компиляции Xcode на раннерах macOS.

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

#### Сделайте его доступным через удаленный кэш {#xcode-remote-cache}

Том хранит результаты компиляции на раннере, поэтому только задачи, которые восстанавливают
прогретый том, могут повторно использовать их. Чтобы предоставить к ним доступ между раннерами и машинами разработчиков,
также включите
<.localized_link href="/guides/features/cache/xcode-cache">удаленный кэш Xcode</.localized_link>:
задайте `enableCaching` в `Tuist.swift` и выполните `tuist setup cache` перед
сборкой. `tuist generate` добавляет настройки кэша; для проекта, который Tuist не
генерирует, добавьте те, которые выводит `tuist setup cache`.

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

Хранилище сохраняется на томе: задание, восстанавливающее прогретый том, повторно использует его
локально, а начинающееся с пустого тома извлекает результаты из
удаленного кэша. Перед сохранением тома раннер ожидает до двух минут, пока
загружаемые заданием данные достигнут удаленного кэша, поэтому сохраненное хранилище никогда не ссылается на
результаты, которых нет в удаленном кэше. Если загрузки не завершатся вовремя,
изменения задания в томе отменяются. Чтобы загружать данные только из CI, см.
<.localized_link href="/guides/features/cache/xcode-cache#cache-upload-policy">Политика загрузки в кэш</.localized_link>.

### Кэш модулей {#module-cache}

Сохраняет локальный кэш Tuist на раннерах macOS:
бинарные файлы <.localized_link href="/guides/features/cache/module-cache">кэша модулей</.localized_link>, скомпилированные манифесты, плагины и результаты выборочного тестирования.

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

### Отдельные кэши для каждого приложения {#separate-caches-per-app}

Задания одного репозитория используют общий кэш Xcode и кэш модулей. Когда задания
собирают разные приложения, назначьте каждому приложению собственный кэш с помощью `key`, чтобы задание восстанавливало
кэш, заполненный его приложением. Каждый ключ представляет собой отдельный том, `tuist-xcode-<key>` или
`tuist-module-<key>`, со своей емкостью, сохранениями и сроком хранения. Ключ может содержать до
64 букв, цифр, `.`, `_` или `-`; задания без ключа продолжают использовать общий
кэш по умолчанию.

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

Кэш модулей принимает те же входные данные (`TUIST_MODULE_CACHE_KEY` в GitLab CI).
Образы раннеров без поддержки ключей выдают предупреждение и используют общий кэш.

### Кэш Gradle {#gradle-cache}

Сохраняет директории `caches` и `wrapper` из домашнего каталога пользователя Gradle в Linux и
macOS: зависимости, преобразованные jar-файлы, скомпилированные скрипты сборки и
дистрибутивы Gradle. Установите `GRADLE_USER_HOME` перед шагом, если вы его используете,
и отключите другое кэширование этих директорий, например `cache: gradle` в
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

Кэш Gradle также принимает `key` (`TUIST_GRADLE_CACHE_KEY` в GitLab CI), поэтому
проекты одного репозитория хранят отдельные кэши (`tuist-gradle-<key>`). Gradle
очищает домашнюю директорию пользователя только при остановке демона, поэтому шаг выполняет очистку при
первой сборке задания, а последующие сборки не трогает.

## Пользовательские тома {#custom-volumes}

Выберите стабильный `key` и `path`, затем подключите том перед установкой
зависимостей. Путь должен быть пустым или отсутствовать. Удалите любой кэш архивов или
восстановление артефактов, которое записывает в ту же директорию. Чтобы сохранить несколько директорий
в одном томе, см.
[Несколько директорий в одном томе](#several-directories-in-one-volume).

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

### Несколько директорий в одном томе {#several-directories-in-one-volume}

Том может содержать несколько директорий. В GitHub Actions укажите один путь на
строку; в Buildkite задайте `path` как список; в GitLab CI передавайте `--path` один раз для
каждой директории. Пустые строки и окружающие пробелы игнорируются.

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

- **Общий объем.** Все пути используют общий объем тома и восстанавливаются
  и сохраняются вместе.
- **Объединяйте небольшие связанные директории.** Выделите большую или часто изменяющуюся директорию
  в отдельный том.
- **Без вложенности.** Пути в одном томе не должны содержать друг друга.
- **Изменение списка приводит к холодному старту.** Каждый путь сохраняется в своей собственной директории
  внутри тома, идентифицируемой по тому, как записан путь. Переключение между
  одним и несколькими путями, а также добавление, удаление или изменение пути меняет эту
  структуру: первое задание после изменения начинается с холодного старта для затронутых путей.
  Содержимое путей, которые больше не указаны, остается в томе, пока вы
  не удалите его.

### Как работают ключи {#how-keys-work}

Ключ именует том, который меняется со временем; это не имя фиксированного
снимка, как ключ `actions/cache`.

- **Один том на каждый ключ.** Каждый ключ привязан к репозиторию (на Buildkite
  к пайплайну; на GitLab CI к проекту), платформе, архитектуре процессора и пользователю.
  Каждая задача, подключающая его, начинает работу с последнего сохраненного содержимого, а подходящие
  задачи сохраняют свои изменения обратно в этот же том.
- **Сохраняйте ключи стабильными.** Не добавляйте версии или хэши lock-файлов в ключ. При использовании
  `actions/cache` ключ вида `deps-${{ hashFiles('Package.resolved') }}`
  создает новую запись при каждом изменении, а `restore-keys` откатывается к более старой
  записи. Здесь новый ключ означает новый пустой том: первая задача после любого изменения
  начинается с нуля, а старые тома остаются до истечения срока их действия. Оставьте ключ
  неизменным и позвольте инструменту обновлять содержимое; менеджеры пакетов повторно используют то, что
  все еще актуально.
- **Никаких частичных совпадений.** Здесь нет restore-keys. Ключ, который еще не был
  сохранен, начинается пустым.
- **Ключи, начинающиеся с `tuist-`, зарезервированы** для собственных кэшей Tuist и
  отклоняются до подключения тома.
- **Начинайте с нуля намеренно.** Измените ключ или удалите том, если
  хотите, чтобы задача начиналась с пустого состояния.
- **Оставьте ключи с `tuist-` для Tuist.** Управляемые кэши используют ключи, начинающиеся
  с `tuist-`, поэтому выберите другое имя для своих собственных томов.

В Linux пути монтируются как обычные директории, поэтому инструменты могут использовать свои стандартные расположения,
такие как `deps`, `_build` и `node_modules`. Сохраняйте ваши обычные правила `.gitignore`.
В macOS пути являются символическими ссылками: используйте кэши загрузок, такие как `~/.npm`;
`node_modules` и инструменты, заменяющие свою директорию кэша,
не поддерживаются. Игнорируйте ссылки рабочего пространства без завершающего слэша в `.gitignore`.

## Сохранение изменений {#saving-changes}

Управляемые кэши и пользовательские тома сохраняют изменения успешных задач из
вашего собственного репозитория, в любой ветке:

| Провайдер | Задачи, сохраняющие изменения |
| --- | --- |
| GitHub Actions | Задачи push, schedule, manual dispatch, pull request и merge queue из самого репозитория |
| Buildkite | Сборки по вебхуку и расписанию для репозитория пайплайна, включая его pull requests |
| GitLab CI | Push-, schedule- и web-пайплайны проекта, а также пайплайны его собственных merge request'ов, если у подключения есть <.localized_link href="/guides/features/runners/ci-providers/gitlab-ci#merge-request-pipelines">токен доступа к API</.localized_link> |

Другие задачи могут использовать кэш, но их изменения отбрасываются. К ним относятся
pull request из форков, задачи merge queue, собирающие pull request форка,
задачи `pull_request_target`, сборки Buildkite, запущенные из
API или дашборда, merge request из форков в GitLab, конвейеры merge train
собирающие один из них, merge request в GitLab без токена доступа к API, а также сборки тегов в Buildkite и GitLab. В GitHub Actions задачи
пуша тега сохраняют данные так же, как задачи пуша ветки. Задача, не изменяющая том, оставляет сохраненную
версию без изменений. В профиле раннера можно сузить список веток, выполняющих сохранение; см.
[Выбор веток для сохранения](#choose-which-branches-save).

Параллельные задачи работают независимо; изменения из разных задач не объединяются.
Никогда не кэшируйте учетные данные или невосстановимые данные.

### Выбор веток для сохранения {#choose-which-branches-save}

Можно изменить, какие ветки сохраняют управляемые кэши и пользовательские тома. Откройте
**Раннеры → Профили**, отредактируйте профиль, который используют ваши задачи, и разверните **Сохранение кэша
из**. Задачи используют запрашиваемый ими профиль: в `runs-on:` для GitHub Actions, как
очередь в Buildkite или в `tags:` для GitLab CI. Настройки применяются ко всем
томам, используемым задачами в этом профиле, включая тома, созданные позже.

![Форма профиля раннера с развернутым разделом «Сохранение кэша из», в котором включена опция «Ветка по умолчанию», а develop и release/* добавлены как дополнительные ветки](/images/guides/features/runners/save-cache-from.png)

По умолчанию каждая успешно выполненная задача из репозитория сохраняет свои изменения. Чтобы сохранять
только из некоторых веток, включите **Ограничить конкретными ветками**:

- **Ветка по умолчанию** позволяет задачам в ветке по умолчанию каждого репозитория сохранять изменения. Выключите её,
  чтобы сохранять данные только из дополнительных веток.
- В разделе **Дополнительные ветки**, добавьте до 20 имен веток, которые также будут сохранять данные. Используйте
  `*` в качестве маски: `release/*` соответствует `release/1.0`.

Задачи, перечисленные в [Сохранение изменений](#saving-changes) сохраняют свои изменения, когда
их ветка совпадает. При push и ручном запуске в GitHub Actions тег
с совпадающим именем также учитывается.

При **Ограничить конкретными ветками** включенной функции, задачи merge queue в GitHub Actions сохраняют только
когда дополнительная ветвь именует очередь, как это делает `gh-readonly-queue/*`; `*`
сама по себе не включает их. Задача merge queue ничего не сохраняет, если любой поставленный в очередь pull
request, который она собирает, поступает из форка, или если Tuist не может подтвердить через GitHub,
что ни один из них не поступает из форка.

Задачи в других ветках по-прежнему могут использовать кэш, но их изменения
отбрасываются. Задачи, которые никогда не сохраняют данные, например pull request'ы из форков, не сохраняют их даже в
совпадающей ветке. Сужение этих настроек или удаление профиля
отменяет ожидающие изменения, которые больше не разрешены; при удалении профиля выполняется откат к
сохранению из каждой ветки.

## Емкость и срок хранения {#capacity-and-retention}

Начальный размер кэша Xcode составляет **30 ГБ**. Кэш модулей, кэш Gradle и
каждый пользовательский том начинаются с **20 ГБ**. Укажите размер, чтобы задать для кэша или тома
другую емкость — целое число ГБ от `1gb` до `100gb`:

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

Кэш Gradle и пользовательские тома принимают одинаковый входной параметр `size`
(`TUIST_GRADLE_CACHE_SIZE` и `TUIST_VOLUME_SIZE` в GitLab CI, `--size` для
`tuist-cache-volume`).
Увеличение размера расширяет том, сохраняя его содержимое, начиная со следующего задания.
Уменьшение применяется после следующего удаления или истечения срока действия тома. Если задания запрашивают
разные размеры для одного кэша, применяется наибольший, поэтому указывайте каждый размер в
одном месте.

Срок их действия истекает через **7 дней без монтирования в задании**, и следующее задание
начинается с пустого тома после истечения срока. Tuist очищает кэши Xcode и модулей
в пределах их емкости, а на шаге кэширования Gradle Gradle удаляет
записи, не использовавшиеся в течение семи дней после первой сборки каждого задания.

Пользовательские тома не очищают старые зависимости: используйте настройки очистки вашего инструмента,
чтобы поддерживать их небольшой объем. Запись в заполненный том может привести к сбою задания. Когда сохраненное
содержимое достигает **80%** емкости тома, и в задании заканчивается свободное место на
нем, следующее задание начинается с пустого тома, а его изменения начинают новое
сохраненное состояние.

## Проверка и удаление томов {#inspecting-and-clearing-volumes}

Откройте **Runners → Volumes** чтобы проверить используемое пространство, частоту попаданий в кэш и историю заданий.
Кэши Xcode, модулей и Gradle также отображаются здесь.

Администраторы аккаунта могут выбрать **Удалить том** чтобы удалить том и его
сохраненное содержимое. Выполняющиеся задания сохраняют свои приватные копии, но не могут сохранить их
обратно, а следующее задание, использующее тот же ключ, начинается с пустого тома.
Удаленные тома больше не отображаются в списке.

Чтобы удалить том из терминала или рабочего процесса, найдите его ID и передайте его
`tuist runner volume delete`:

```bash
tuist runner volume list --account my-org --name gradle-build-cache --json
tuist runner volume delete <volume-id> --account my-org --yes
```

Та же операция доступна через
[API](https://tuist.dev/api/docs#tag/runners) как `DELETE /api/accounts/{account_handle}/runners/volumes/{volume_id}`
и через [MCP-сервер](/guides/features/agentic-coding/mcp) как
`delete_runner_volume`. Все они требуют прав администратора аккаунта или токена
с областью действия `account:runners:write`.
