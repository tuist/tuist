---
{
  "title": "Установка плагина Gradle",
  "titleTemplate": ":title · Руководства · Tuist",
  "description": "Узнайте, как установить и настроить плагин Gradle для Tuist в вашем проекте."
}
---
# Установка плагина Gradle {#install-the-gradle-plugin}

Tuist предоставляет плагин Gradle, который интегрируется с вашим проектом Gradle и включает такие возможности, как <.localized_link href="/guides/features/cache/gradle-cache">удаленное кэширование сборок</.localized_link> и <.localized_link href="/guides/features/build-insights/gradle">аналитика сборок</.localized_link>. В этом руководстве описано, как установить и настроить плагин.

Для работы плагина требуется Gradle 8.12.1 или более поздней версии.

## 1. Инициализация Tuist {#initialize-tuist}

Выполните следующую команду в корневом каталоге вашего проекта Gradle:

::: code-group

```bash [Mise]
mise x tuist@latest -- tuist init
```

```bash [Global Tuist (Homebrew)]
tuist init
```
<!-- -->
:::

Команда проведет вас через процесс аутентификации, создания или выбора проекта Tuist и генерации конфигурации для вашего проекта Gradle.

## 2. Подключение плагина {#apply-the-plugin}

После выполнения `tuist init` вам нужно будет добавить плагин Tuist в `settings.gradle.kts`, как указано в выводе команды:

<!-- @snippet: ./_gradle-plugin-block -->

## 3. Аутентификация команды и непрерывной интеграции {#authenticate}

Хотя `tuist init` выполняет локальную аутентификацию, вашим коллегам и средам <.localized_link href="/guides/integrations/continuous-integration">непрерывной интеграции</.localized_link> потребуется пройти аутентификацию отдельно.

Каждый участник команды должен выполнить следующую команду, чтобы получить доступ к возможностям Tuist на своей машине:

```bash
tuist auth login
```

Если вы используете локальный или самостоятельно размещенный сервер Tuist, передайте тот же базовый URL, который настроен в `tuist.toml`:

```bash
tuist auth login --url http://localhost:8080
tuist auth whoami --url http://localhost:8080
```

Соблюдайте единообразие в написании имени хоста. Например, учетные данные, сохраненные для `localhost`, отличаются от сохраненных для `127.0.0.1`.

Для автоматизированных раннеров следуйте <.localized_link href="/guides/server/authentication#continuous-integration">руководству по аутентификации в непрерывной интеграции</.localized_link>, чтобы настроить аутентификацию для вашей среды.

В GitHub Actions и CircleCI, а также в Bitrise с <.localized_link href="/guides/server/authentication#bitrise">политикой доверия</.localized_link> и `TUIST_OIDC_ACCOUNT`, плагин самостоятельно аутентифицируется с помощью <.localized_link href="/guides/server/authentication#oidc-tokens">токена OpenID Connect</.localized_link> провайдера CI, поэтому CI не нужны ни секрет `TUIST_TOKEN`, ни CLI Tuist. В GitHub Actions и CircleCI подключите репозиторий к проекту Tuist и предоставьте заданию токен идентификации. В GitHub Actions это `permissions: id-token: write`:

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v5
        with:
          distribution: temurin
          java-version: "21"
      - run: ./gradlew build
```

Если отсутствуют и `TUIST_TOKEN`, и данные входа из `tuist auth login`, плагин обменивает токен идентификации при первом запросе к Tuist и сохраняет полученную сессию в памяти на время сборки. Он никогда не записывает эту сессию на диск. Идентификатор рабочей нагрузки от другого провайдера можно передать через `TUIST_OIDC_TOKEN` вместе с `TUIST_OIDC_ACCOUNT`, как описано в разделе <.localized_link href="/guides/server/authentication#workload-identity-trust-policies">политики доверия к идентификаторам рабочих нагрузок</.localized_link>.

## Кэш конфигурации и изолированные проекты {#configuration-cache-and-isolated-projects}

Плагин поддерживает кэш конфигурации Gradle и [Изолированные проекты](https://docs.gradle.org/current/userguide/isolated_projects.html). Оставьте плагин в `settings.gradle.kts`; вам не нужно подключать его отдельно к каждому подпроекту.

Tuist не включает ни одну из этих функций автоматически. Чтобы активировать их, добавьте следующее в `gradle.properties`:

```properties
org.gradle.configuration-cache=true
org.gradle.unsafe.isolated-projects=true
```

Ваши скрипты сборки и другие плагины также должны поддерживать эти функции. Gradle сообщает о проблемах совместимости при сохранении кэша конфигурации.

## Публикация превью {#publish-previews}

Для модулей приложений Android плагин регистрирует задачи `tuistShare<Variant>`:

```bash
./gradlew :app:tuistShareDebug --track nightly
```

Задача собирает и проверяет один подписанный APK, а затем публикует его с использованием вашей существующей аутентификации Tuist. Вызов этой задачи является способом включения: обычные задачи `assemble`, `build` и задачи тестирования не публикуют превью. Загрузка через CLI не требуется. Подробнее о требованиях, воспроизведении из кэша и поведении при сбоях см. в разделе <.localized_link href="/guides/features/previews/gradle">превью для Gradle</.localized_link>.

## Справочник по конфигурации {#configuration-reference}

В блоке расширения `tuist` в `settings.gradle.kts` доступны следующие параметры::

| Параметр | Тип | По умолчанию | Описание |
| --- | --- | --- | --- |
| `project` | `String?` | `null` (необязательно) | Идентификатор проекта в формате `account/project`. Если не задан, плагин считывает его из `tuist.toml`. |
| `url` | `String?` | `null` | Базовый URL сервера Tuist. Если не задан, по умолчанию используется `"https://tuist.dev"` или значение, определенное в `tuist.toml`. |
| `uploadInBackground` | `Boolean?` | `null` | Загружать ли аналитику сборок и тестов в фоновом режиме. Если `null` (по умолчанию), загрузка выполняется в фоновом режиме для локальных сборок и в активном режиме для раннеров непрерывной интеграции. |
| `stressNewTests.mode` | `String?` | `null` | `"report"` или `"enforce"`. Повторно запускает тест-кейсы, добавленные сборкой, и помечает те, что окажутся нестабильными; см. <.localized_link href="/guides/features/test-insights/flaky-tests/gradle#stress-testing-new-tests">нагрузочное тестирование новых тестов</.localized_link>. Отключено, если не задано. |
| `coverage.enabled` | `Boolean?` | `null` | Измеряет покрытие тестов с помощью JaCoCo и загружает его при каждом запуске тестов. Отключено, если не задано. Переопределяется переменной окружения `TUIST_TEST_COVERAGE`; см. <.localized_link href="/guides/features/test-code-coverage/gradle">покрытие кода в Gradle</.localized_link>. |

Для локального сервера, использующего URL с `http://`, разрешите небезопасный протокол только в этой локальной конфигурации:

```kotlin
tuist {
    buildCache {
        allowInsecureProtocol = true
    }
}
```

Не включайте `allowInsecureProtocol` для размещенных или других серверов `https://`.

> [!NOTE]
> **Tuist.toml**
>
> Рекомендуемый способ настройки `project` (и, при необходимости, `url`) - использование файла `tuist.toml` в корне проекта. В этом случае конфигурация будет общей для интерфейса командной строки Tuist и плагина Gradle. При необходимости вы можете переопределить эти значения в `settings.gradle.kts`.

```toml
project = "account/project"
url = "https://tuist.dev"
```

## HTTP-прокси {#http-proxy}

Если ваша сеть направляет исходящий трафик через HTTP-прокси, см. <.localized_link href="/guides/integrations/http-proxy">руководство по HTTP-прокси</.localized_link>.

## Следующие шаги {#next-steps}

После установки и настройки плагина вы можете включить:

- <.localized_link href="/guides/features/cache/gradle-cache">Удаленный кэш сборок</.localized_link> для обмена артефактами сборки между членами команды и раннерами непрерывной интеграции.
- <.localized_link href="/guides/features/build-insights/gradle">Аналитику сборок</.localized_link> для отслеживания времени выполнения задач и поведения кэша в панели управления Tuist.
- <.localized_link href="/guides/features/test-insights/gradle">Аналитику тестов</.localized_link> для отслеживания производительности тестов и выявления нестабильных тестов.
- <.localized_link href="/guides/features/test-insights/flaky-tests">Нестабильные тесты</.localized_link> для автоматического обнаружения, отслеживания и изоляции нестабильных тестов.
- <.localized_link href="/guides/features/test-code-coverage/gradle">Покрытие кода</.localized_link> для отслеживания покрытия тестов по коммитам, проектам и файлам.
