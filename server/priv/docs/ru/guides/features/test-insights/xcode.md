---
{
  "title": "Test Insights для Xcode",
  "titleTemplate": ":title · Test Insights · Возможности · Руководства · Tuist",
  "description": "Отслеживайте аналитику тестов Xcode, чтобы выявлять медленные и нестабильные тесты с помощью Tuist Test Insights."
}
---
# Аналитика тестов Xcode {#xcode-test-insights}

Tuist Test Insights предоставляет аналитику тестов Xcode для мониторинга состояния набора тестов, позволяя выявлять медленные тесты и быстро понимать причины сбоев в CI. По мере роста набора тестов становится всё сложнее замечать такие тенденции, как постепенное замедление тестов или периодические сбои. Tuist Test Insights даёт вам необходимую видимость для поддержания быстрого и надёжного набора тестов.

С помощью Test Insights вы можете ответить на такие вопросы, как:
- Стали ли мои тесты выполняться дольше? Какие именно?
- Какие тесты нестабильны и требуют внимания?
- Почему запуск в CI завершился сбоем?

## Настройка {#setup}

Чтобы начать отслеживание тестов, вы можете использовать команду `tuist inspect test`, добавив её в post-action тестирования вашей схемы:

![Post-action для анализа тестов](/images/guides/features/build-insights/inspect-test-scheme-post-action.png)

Если вы используете [Mise](https://mise.jdx.dev/), вашему скрипту потребуется активировать `tuist` в окружении post-action:
```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
```

> [!TIP]
> **Mise и пути к проекту**
>
> Переменная окружения `PATH` не наследуется post-action схемы, поэтому вам необходимо использовать абсолютный путь к Mise,
> который зависит от способа установки Mise. Кроме того, не забудьте наследовать настройки сборки из таргета в вашем проекте, чтобы
> вы могли запускать Mise из директории, на которую указывает $SRCROOT.

Запуски ваших тестов теперь отслеживаются, пока вы вошли в свой аккаунт Tuist. Вы можете получить доступ к аналитике тестов в панели управления Tuist и наблюдать за их изменением со временем:

![Панель управления с аналитикой тестов](/images/guides/features/build-insights/tests-dashboard.png)

Помимо общих тенденций, вы также можете детально анализировать каждый отдельный тест, например, при отладке сбоев или медленных тестов в CI:

![Детали теста](/images/guides/features/build-insights/test-detail.png)

## Сгенерированные проекты {#generated-projects}

> [!NOTE]
> Автосгенерированные схемы автоматически включают post-action `tuist inspect test`.
>
> Если вы не заинтересованы в отслеживании аналитики тестов в автосгенерированных схемах, отключите её с помощью опции [testInsightsDisabled](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) генерации.

Если вы используете сгенерированные проекты с пользовательскими схемами, вы можете настроить post-actions для аналитики тестов:

```swift
let project = Project(
    name: "MyProject",
    targets: [
        // Your targets
    ],
    schemes: [
        .scheme(
            name: "MyApp",
            shared: true,
            buildAction: .buildAction(targets: ["MyApp"]),
            testAction: .testAction(
                targets: ["MyAppTests"],
                postActions: [
                    // Test insights: Track test duration and flakiness
                    .executionAction(
                        title: "Inspect Test",
                        scriptText: """
                        $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
                        """,
                        target: "MyAppTests"
                    )
                ]
            ),
            runAction: .runAction(configuration: "Debug")
        )
    ]
)
```

Если вы не используете Mise, ваши скрипты можно упростить до:

```swift
testAction: .testAction(
    targets: ["MyAppTests"],
    postActions: [
        .executionAction(
            title: "Inspect Test",
            scriptText: "tuist inspect test"
        )
    ]
)
```

## Непрерывная интеграция {#continuous-integration}

Для отслеживания аналитики тестов в CI вам необходимо убедиться, что ваш CI <.localized_link href="/guides/server/authentication#continuous-integration">аутентифицирован</.localized_link>.

Кроме того, вам потребуется либо:
- Использовать команду <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> при вызове действий `xcodebuild`.
- Добавить `-resultBundlePath` к вызову `xcodebuild`.

Когда `xcodebuild` тестирует ваш проект без `-resultBundlePath`, необходимые файлы result bundle не генерируются. Post-action `tuist inspect test` требует эти файлы для анализа ваших тестов.

### История Git {#git-history}

В CI Tuist также загружает историю коммитов текущего чекаута: SHA коммитов, их родительские коммиты, даты коммитов и ветку, в которой находился запуск, а также базовую ветку его pull request. Содержимое файлов, сообщения коммитов или авторы не загружаются. Это позволяет Tuist узнать, какие коммиты попали в вашу ветку по умолчанию, например, те, которые тестировала очередь слияния. Tuist читает историю, которая уже есть в чекауте, а если в чекауте нет базовой ветки, запрашивает у удаленного репозитория её последний коммит (`git ls-remote`). Вне покрытия кода он не загружает историю. При наличии покрытия кода неглубокий чекаут углубляется, без содержимого файлов, чтобы найти, где отпочковался pull request, и достичь коммитов, которые уже есть у Tuist, поэтому коммит никогда не загружается без своего родителя.

| Переменная | Эффект |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | Не читает и не выгружает историю Git. |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | Считывает только checkout, не обращаясь к удаленному репозиторию. |
| `TUIST_GIT_BRANCH=<branch>` | Задает имя ветки для запуска, переопределяя значения CI-провайдера и checkout. Установите этот параметр для CI-систем, которые Tuist не распознает и которые выполняют checkout коммита, а не ветки, иначе их запуски останутся без имени ветки. |
