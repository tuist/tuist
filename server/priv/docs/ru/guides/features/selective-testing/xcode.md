---
{
  "title": "Xcode",
  "titleTemplate": ":title · Выборочное тестирование · Возможности · Руководства · Tuist",
  "description": "Пропускайте тесты, на которые не влияют изменения, в проектах Xcode, которые Tuist не генерирует, используя покрытие, записанное каждым тестом при выполнении tuist xcodebuild test."
}
---
# Выборочное тестирование для Xcode {#selective-testing-for-xcode}

В проектах Xcode, которые Tuist не генерирует, `tuist xcodebuild test` записывает, какие файлы выполнял каждый тест в предыдущих запусках, и в последующих запусках пропускает те тесты, в код которых не были внесены изменения. Это работает с тестами XCTest и XCUITest.

> [!TIP]
> Если вы генерируете проект с помощью Tuist, следуйте <.localized_link href="/guides/features/selective-testing/generated-xcode-project">руководству по сгенерированным проектам</.localized_link>: оно также пропускает целые тестовые таргеты, хеш которых уже прошел, до начала сборки.

## Требования {#requirements}

- <.localized_link href="/guides/features/test-code-coverage/xcode">Покрытие кода</.localized_link>, загружаемое во время запусков в CI. Запуски, выполняющие все тесты, записывают, какие файлы затрагивает каждый тест.
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 или новее** подключается к вашим тестовым таргетам. В Xcode добавьте пакет и добавьте `TestCoverageAttribution` в *Link Binary With Libraries* фазу. Никогда не подключайте его к таргету приложения. Таргет без него всегда выполняется.
- **macOS или симулятор.** Tuist записывает выполнение каждого теста на macOS и в симуляторах iOS, tvOS, watchOS и visionOS, а не на устройствах. Для симуляторов tvOS, watchOS и visionOS требуется Tuist CLI 4.221.0-rc.4 или более поздней версии.
- **Достаточно частые полные запуски тестов.** Запуск всех тестов становится базовым уровнем, а выборочный запуск сравнивается с недавним запуском из истории коммитов для той же схемы и платформы. В Tuist CLI 4.221.0-rc.1 и новее <.localized_link href="/guides/features/selective-testing#branch-rules">правила для веток</.localized_link> вашего проекта определяют, какие именно запуски в CI используются: по умолчанию это каждый запуск в основной ветке. В более ранних версиях запускайте их самостоятельно с флагом `--no-selective-testing`, как показано ниже.

## Настройка {#setup}

Задайте стратегию покрытия в `Tuist.swift`, рядом с загрузкой покрытия:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

Затем запускайте тесты через `tuist xcodebuild` с указанием схемы, используя одну и ту же команду для каждой ветки:

```sh
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

Локальный запуск выполняет все тесты, если не передать `.coverage(local: true)` или не установить `TUIST_TEST_SELECTIVE_TESTING_LOCAL=1`.

Tuist выбирает тестовые таргеты из тестового плана схемы (`-testPlan`, иначе используется план по умолчанию) или, если тестовых планов нет, из тестового действия, сужая выбор с помощью `-only-testing` и `-skip-testing`. Тестовые таргеты без выбранных тестов пропускаются с помощью `-skip-testing`, поэтому xcodebuild все равно их собирает; отдельные тесты пропускаются с помощью TestCoverageAttribution в процессе тестирования. В выводе указывается, сколько тестов было выбрано, или почему запускаются все тесты. Если все тесты пропущены, xcodebuild не запускается, и Tuist сообщает о пустом, успешно завершенном прогоне.

### Правила для веток в CI {#branch-rules-on-ci}

В CI <.localized_link href="/guides/features/selective-testing#branch-rules">правила для веток</.localized_link> вашего проекта определяют, будет ли каждый запуск выбирать тесты или выполнять их все, а также будет ли он записывать, какие файлы затрагивает каждый тест, благодаря чему одна и та же команда `tuist xcodebuild test` работает в любой ветке. По умолчанию запуски в основной ветке выполняют все тесты и записывают затронутые файлы, когда эти данные необходимо обновить, а запуски во всех остальных ветках выбирают тесты. Измените правила в разделе **Настройки проекта → Выбор тестов** на панели управления. В разделе <.localized_link href="/guides/features/selective-testing#branch-rules">Правила для веток</.localized_link> приведены примеры для команд, которые отправляют изменения напрямую в основную ветку, используют ветки релизов и очереди слияния.

Для работы правил требуется Tuist CLI 4.221.0-rc.1 или новее. В более ранних версиях каждый запуск в CI выбирает тесты, поэтому выполняйте все тесты самостоятельно, как описано в разделе [Самостоятельный запуск всех тестов](#running-every-test-yourself) описано.

### Отслеживаемые файлы {#tracked-files}

Измененный файл, который не входит в покрытие ни одного теста, например README, не выбирает ни одного теста. Некоторые файлы могут влиять на тесты, не отображаясь в их покрытии: фикстуры, которые читает тест, ресурсы, загружаемые во время выполнения, или сгенерированные файлы. Укажите их как отслеживаемые файлы с помощью glob-шаблонов относительно директории `Tuist.swift`, и изменение любого из них приведет к запуску всех тестов:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
]))
```

Ваши шаблоны дополняют стандартные шаблоны Tuist: `Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved` и `.xcode-version`. Шаблон, начинающийся с `!`, исключает соответствующие ему файлы, включая стандартные файлы Tuist.

> [!NOTE]
> **`project.pbxproj` — отслеживаемый файл**
>
> Изменение в нем приводит к запуску всех тестов, так как там хранятся настройки сборки. В проекте со ссылками на файлы он меняется при добавлении, удалении или переименовании файла. В проектах с синхронизированными папками, которые создают Xcode 16 и новее, он меняется гораздо реже.

> [!NOTE]
> **Стандартные шаблоны срабатывают везде, ваши шаблоны срабатывают в вашем проекте**
>
> - **Стандартные шаблоны Tuist** срабатывают на любой глубине репозитория, поэтому `Package.resolved` отслеживается в вашем проекте, в любой директории выше него и в любом другом проекте репозитория. Исключение составляет `.xcode-version`, который отслеживается только в корне репозитория.
> - **Ваши шаблоны**, , включая исключения, относятся к директории `Tuist.swift`. Если `Tuist.swift` находится в `ios/`, `Tests/Fixtures/**` отслеживает `ios/Tests/Fixtures/**`, а `!**/project.pbxproj` прекращает отслеживание файлов `project.pbxproj` только в директории `ios/`.

На вкладке Config вкладки Selective Testing для запуска перечислены все шаблоны, использованные при запуске, включая стандартные шаблоны Tuist, и отмечен тот, которому соответствует измененный файл.

### Монорепозитории {#monorepos}

Стандартные отслеживаемые файлы срабатывают на любой глубине, поэтому в репозитории, содержащем другие проекты, изменение `Package.resolved` или `.xcconfig` другого проекта приведет к запуску всех ваших тестов. Укажите файлы, принадлежащие вашему проекту, с помощью <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">путей покрытия</.localized_link>:

```swift
let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

Tuist применяет их в два этапа:

1. **Сначала пути.** Измененные файлы за пределами ваших путей игнорируются: они не выбирают ни одного теста и никогда не запускают все тесты.
2. **Отслеживаемые файлы для оставшегося.** Шаблоны отслеживаемых файлов, включая стандартные шаблоны Tuist, сопоставляются с оставшимися измененными файлами.

`paths` не отключает стандартные шаблоны; он определяет, какие файлы они видят. Для проекта в `ios/` с `paths: ["**"]` изменение `backend/Package.resolved` будет отброшено на первом шаге, тогда как изменение `ios/Package.resolved` по-прежнему будет соответствовать стандартному шаблону и приведет к запуску всех тестов. Чтобы прекратить отслеживание одного из ваших собственных файлов, добавьте шаблон с `!` в [`trackedFiles`](#tracked-files).

Локальные Swift-пакеты, на которые ссылается ваш проект изнутри репозитория, автоматически добавляются к вашим путям. Тест, выполняющий код за пределами ваших путей, не будет выбран при изменении этого кода, поэтому укажите общий код, который выполняют ваши тесты. Без указания `paths` учитывается весь репозиторий.

### Самостоятельный запуск всех тестов {#running-every-test-yourself}

В Tuist CLI версии ниже 4.221.0-rc.1 каждый запуск в CI выбирает тесты, поэтому выполняйте все тесты самостоятельно там, где должны формироваться базовые уровни, например в основной ветке:

```sh
# Default branch: runs every test and records what each executed
tuist xcodebuild test --no-selective-testing -scheme MyScheme -enableCodeCoverage YES

# Pull requests: runs only the tests the change can affect
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

> [!WARNING]
> **Эти настройки переопределяют правила для веток**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` и `scope` в `Tuist.swift` имеют приоритет над решениями правил для веток вашего проекта. Используйте их с Tuist CLI версии ниже 4.221.0-rc.1, которая игнорирует эти правила, или чтобы намеренно изменить поведение одной задачи.

`TUIST_TEST_COVERAGE` и `TUIST_TEST_COVERAGE_SCOPE` работают так же, как описано в <.localized_link href="/guides/features/selective-testing/generated-xcode-project#recording-what-each-test-executed">руководстве по сгенерированным проектам</.localized_link>.

## Разделение задач сборки и тестирования {#separate-build-and-test-jobs}

`tuist xcodebuild build-for-testing` принимает решение до сборки и сохраняет выбор вместе с тестовыми продуктами, поэтому `tuist xcodebuild test-without-building` для тех же продуктов применяет этот выбор:

```sh
tuist xcodebuild build-for-testing -scheme MyScheme -enableCodeCoverage YES -testProductsPath MyScheme.xctestproducts
tuist xcodebuild test-without-building -testProductsPath MyScheme.xctestproducts
```

При использовании <.localized_link href="/guides/features/test-sharding">шардирования тестов</.localized_link> каждый шард пропускает свою часть выбранных тестов.
