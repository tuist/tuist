---
{
  "title": "Сгенерированный проект Xcode",
  "titleTemplate": ":title · Шардирование тестов · Возможности · Руководства · Tuist",
  "description": "Распределяйте тесты в сгенерированном Tuist проекте Xcode между несколькими раннерами CI с помощью шардирования тестов Tuist."
}
---
# Сгенерированный проект Xcode {#generated-xcode-project-test-sharding}

Шардирование тестов для сгенерированных проектов использует `tuist test` как для этапа сборки, так и для этапа тестирования.

## Как это работает {#how-it-works}

Шардирование тестов выполняется в два этапа:

1. **Этап сборки:** Tuist считывает модули тестов из собранного файла `.xctestrun` и создает **план шардирования** на сервере. Сервер использует исторические данные о времени выполнения тестов за последние 30 дней, чтобы распределить тесты по шардам так, чтобы каждый шард выполнялся примерно одинаковое время. На этапе сборки формируется **матрица шардирования** , которую ваша система CI использует для запуска параллельных раннеров.
2. **Этап тестирования:** Каждый раннер непрерывной интеграции получает **индекс шарда** и точный **идентификатор плана шардирования**, , а затем выполняет выборку тестов из этого плана.

При использовании `--shard-granularity suite` сервер использует наборы тестов, которые были зафиксированы в недавних запусках CI в вашей ветке для каждого модуля в текущем `.xctestrun`, а для модулей без истории в ветке обращается к ветке по умолчанию. Объединение результатов нескольких запусков позволяет сохранить наборы тестов, которые были исключены из последнего отчета при шардированном или выборочном запуске. Сервер оценивает длительность выполнения каждого набора тестов на основе запусков CI за последние 30 дней в вашей ветке, затем в ветке по умолчанию, а для наборов, которые не запускались ни в одной из них, использует данные запусков во всех ветках. Благодаря этому, если ветка разделяет набор на части или ускоряет его, планирование после первого запуска будет опираться на фактические замеры времени именно для этой ветки.

Tuist равномерно распределяет известные наборы тестов по запрошенному количеству шардов и использует последний шард как универсальный. Например, `--shard-total 5` создает индексы шардов от `0` до `4`, где шард с индексом `4` является универсальным. Обычные шарды запускаются с флагом `-only-testing` для назначенных им наборов тестов. Последний шард запускается без `-only-testing` и передает `-skip-testing` для каждого набора тестов, назначенного предыдущим шардам, поэтому он также запускает новые, переименованные наборы тестов или наборы, отсутствующие в исторической инвентаризации. Гранулярность на уровне модулей не требует универсального шарда, поскольку файл `.xctestrun` предоставляет список модулей.

## Этап сборки {#build-phase}

Сгенерируйте проект, соберите тесты и создайте план шардирования:

```sh
tuist test --build-only --shard-total 5
```

Флаг `--build-only` указывает Tuist собрать тесты без их запуска. Tuist выдаст ошибку, если вы передадите флаги планирования шардирования (`--shard-min`/`--shard-max`/`--shard-total`) без `--build-only`.

Эта команда:
1. Генерирует проект Xcode из ваших манифестов
2. Собирает ваши тесты
3. Создает план шардирования на сервере Tuist, используя исторические данные о времени выполнения
4. Загружает бандл `.xctestproducts` или записывает архив шарда для использования раннерами шардов
5. Выводит матрицу шардирования для вашей системы CI
6. Сохраняет граф <.localized_link href="/guides/features/selective-testing">выборочного тестирования</.localized_link> (если применимо), чтобы раннерам шардов не нужно было регенерировать проект

<!-- @snippet: ./_xcode-build-options -->

## Этап тестирования {#test-phase}

Каждый раннер шарда выполняет назначенные ему тесты:

```sh
tuist test --without-building
```

Флаг `--without-building` указывает Tuist запускать тесты, используя ранее собранные продукты, вместо повторной сборки. Tuist выдаст ошибку, если `TUIST_SHARD_INDEX` / `--shard-index` установлен без `--without-building`.

<!-- @snippet: ./_xcode-test-options -->

> [!TIP]
> **Выборочное тестирование**
>
> Шардирование тестов отлично работает с <.localized_link href="/guides/features/selective-testing">выборочным тестированием</.localized_link>. Граф выборочного тестирования сохраняется на этапе сборки и восстанавливается для каждого шарда, поэтому раннерам не нужно регенерировать проект.

## Непрерывная интеграция {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

### GitHub Actions {#github-actions}

Используйте матричную стратегию для параллельного запуска шардов:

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

Tuist генерирует файл `.tuist-shard-child-pipeline.yml`, который запускается как [дочерний конвейер](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines). Определите шаблонную задачу `.tuist-shard`, которую наследуют сгенерированные задачи шардов:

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

Tuist генерирует файл `.tuist-shard-continuation.json` с параметрами для [orb продолжения](https://circleci.com/developer/orbs/orb/circleci/continuation). Параметр `shard-plan-id` должен быть объявлен в вашей конфигурации продолжения:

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

Tuist генерирует файл `.tuist-shard-pipeline.yml` с одним шагом на каждый шард. Загрузите его с помощью `buildkite-agent pipeline upload`:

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

В окружение каждого сгенерированного шага добавляются переменные `TUIST_SHARD_INDEX` и `TUIST_SHARD_PLAN_ID`. Добавьте команду тестирования в каждый шаг шарда, используя общий скрипт:

```bash
# .buildkite/shard-step.sh
#!/bin/bash
tuist auth login
tuist test --without-building
```

### Codemagic {#codemagic}

Codemagic не поддерживает динамические матричные задачи, поэтому определите отдельный рабочий процесс для каждого шарда. Tuist записывает `TUIST_SHARD_MATRIX` и `TUIST_SHARD_COUNT` в файл `CM_ENV` для использования в рабочем процессе сборки. Область действия `CM_ENV` в Codemagic ограничена рабочим процессом, поэтому точный идентификатор плана шардирования не передается между рабочими процессами; рабочие процессы тестирования используют поиск шардов по ссылке:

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

В Bitrise Tuist записывает `.tuist-shard-matrix.json` (включая `shard_plan_id`) в `BITRISE_DEPLOY_DIR`, делая его доступным как артефакт сборки для последующих этапов конвейера. Каждый рабочий процесс тестирования извлекает идентификатор плана из загруженного артефакта с помощью `envman`, чтобы передать его в окружение команды тестирования:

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
> Bitrise не поддерживает динамическое создание параллельных задач во время выполнения. Определите фиксированное количество рабочих процессов шардирования на этапах конвейера — рабочие процессы в рамках одного этапа запускаются параллельно автоматически.

## Общие тома {#shared-volumes}

По умолчанию фаза сборки загружает пакет `.xctestproducts` в удаленное хранилище, и каждый раннер шарда скачивает его. Если ваш провайдер CI поддерживает **общие тома** (постоянное хранилище, смонтированное для всех задач), вы можете полностью пропустить эту загрузку и скачивание, передавая продукты тестирования через общую файловую систему.

Это может значительно сократить время запуска шардов, особенно для больших пакетов тестов.

Чтобы использовать общие тома:

1. В **фазе сборки**, передайте `-testProductsPath` (после `--`), указывающий на общий том, и добавьте `--shard-skip-upload`, чтобы пропустить удаленную загрузку:

```sh
tuist test \
  --build-only \
  --shard-total 5 \
  --shard-skip-upload \
  -- \
  -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

2. В **этап тестирования**, передайте тот же `-testProductsPath`, чтобы Tuist читал продукты тестирования локально, а не скачивал их:

```sh
tuist test --without-building -- -testProductsPath /path/to/shared/volume/$UNIQUE_ID/MyScheme.xctestproducts
```

| Флаг | Переменная окружения | Описание |
|------|---------------------|-------------|
| `--shard-skip-upload` | `TUIST_TEST_SHARD_SKIP_UPLOAD` | Пропустить загрузку пакета продуктов тестирования в удаленное хранилище |

## Собственные артефакты {#self-managed-artifacts}

Если у вашего провайдера CI уже есть шаги для загрузки и скачивания артефактов, вы можете поручить Tuist архивацию и распаковку, а провайдеру CI — транспортировку.

1. В **фазе сборки**, передайте `--shard-archive-path`, чтобы Tuist записывал свой оптимизированный архив шарда локально, вместо загрузки продуктов тестирования:

```sh
tuist test \
  --build-only \
  --shard-total 5 \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

2. Загрузите этот архив, используя встроенный шаг артефактов вашего CI.

3. В каждом **этап тестирования** задаче, загрузите архив и передайте тот же путь обратно в Tuist:

```sh
tuist test \
  --without-building \
  --shard-archive-path /tmp/shards/${UNIQUE_ID}/bundle.aar
```

Если задан `--shard-archive-path`, Tuist пропускает удаленную передачу тестовых артефактов и использует локальный архив. Если также передать `--shard-skip-upload`, путь к архиву имеет приоритет.

Если тестов для запуска нет, например, потому что выборочное тестирование пропустило все цели тестирования, этап сборки выводит пустую матрицу шардов и не записывает архив. Запускайте шаг выгрузки только если в матрице есть шарды.

> [!ВАЖНО]
> Используйте уникальный путь для каждого запуска воркфлоу (например, добавьте ID запуска в CI), чтобы избежать коллизий между параллельными запусками. Также следует очищать архив шардов после завершения шардирования, чтобы избежать накопления устаревших данных на раннере.

### Пространство имен {#namespace}

[Пространство имен](https://namespace.so) раннеры хорошо работают с артефактами GitHub Actions. Задайте `TUIST_TEST_SHARD_ARCHIVE_PATH` один раз, чтобы задача сборки записывала архив шардов локально, выгрузите его, а затем загрузите в каждой задаче шарда перед запуском `tuist test`:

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
