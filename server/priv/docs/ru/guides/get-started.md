---
{
  "title": "Начало работы",
  "titleTemplate": ":title · Руководства · Tuist",
  "description": "Выберите путь Tuist, который соответствует тому, как ваше приложение собирается сегодня: Xcode, генерируемые Xcode-проекты, Gradle, Elixir, Rust, Bazel или Struo."
}
---
# Начало работы {#get-started}

Выберите путь, который соответствует тому, как ваше приложение собирается сегодня. В каждом из них описано, что нужно установить, как включить кэширование, аналитику и возможности тестирования, а также как проверить настройку от начала до конца. Вы можете внедрять их независимо или комбинировать, если выпускаете обновления для нескольких платформ.

Большинство путей используют <.localized_link href="/guides/install-tuist">интерфейс командной строки Tuist</.localized_link>. Elixir использует пакет Hex, а Struo подключается через свой нативный провайдер Tuist; ни один из них не требует CLI Tuist для интеграции.

## Создание аккаунта и проекта с помощью MCP {#account-and-project}

Агенты могут настраивать Tuist через <.localized_link href="/guides/features/agentic-coding/mcp#configuration">эндпоинт MCP</.localized_link> по адресу `https://tuist.dev/mcp`, без установки CLI Tuist и использования панели управления:

1. Аутентифицируйте подключение MCP от имени пользователя. Идентификатор подключенного рабочего пространства с правами только для чтения, анонимная регистрация или токен сборки/CI не могут создавать аккаунты или проекты. В руководстве по аутентификации MCP описана авторизация через браузер и поддерживаемые утверждения `auth.md` для headless-режима; согласие пользователя и корпоративный SSO по-прежнему применяются.
2. Вызовите `list_accounts` и выберите нужный личный аккаунт или аккаунт организации с `can_create_projects: true`. Когда требуется новый аккаунт команды, `create_organization` с согласованным `handle` создает его для вошедшего пользователя; это не замена регистрации пользователя. Используйте существующий аккаунт, а не создавайте дубликат.
3. Вызовите `list_projects`, чтобы проверить наличие нужного проекта. Если его нет, вызовите `create_project` с `account_handle`, `project_handle` и явным `build_system`, затем прочитайте его с помощью `get_project`. Допустимые значения: `xcode`, `gradle`, `bazel`, `mix`, `cargo` и `once` (Struo). Явный выбор системы сборки позволяет избежать создания Xcode-проекта по умолчанию.
4. Настройте соответствующую нативную интеграцию, отредактировав репозиторий и запустив его инструменты сборки. MCP управляет размещенными ресурсами; он не редактирует рабочую копию и не запускает локальную сборку. Gradle и Bazel также предоставляют `get_gradle_integration_guide` и `get_bazel_integration_guide` через MCP.
5. Укажите отдельные <.localized_link href="/guides/server/authentication#continuous-integration">учетные данные для сборки</.localized_link> и подтвердите фактические отчеты о сборке/тестировании через MCP. Учетные данные MCP не выполняют вход в локальные инструменты сборки. Поддерживаемый идентификатор рабочей нагрузки или ограниченный `TUIST_TOKEN` позволяет избежать входа через браузер; нативная интеграция определяет, нужен ли CLI.

Администратор аккаунта может использовать `connect_amp_workspace` для авторизации рабочего пространства Amp, при необходимости ограниченного одним проектом Amp, для аутентификации сборки. Это предоставляет CI доступ, включая загрузку в кэш, к **всем текущим и будущим проектам Tuist в аккаунте**, поэтому администратор должен одобрить это доверительное соединение. Это не предоставляет права администрирования аккаунта или проекта orb. См. <.localized_link href="/guides/server/authentication#oidc-tokens">аутентификацию OpenID Connect</.localized_link> для получения информации о поддерживаемых средах и обновлении.

## Xcode-проект {#existing-xcode-project}

Сохраните существующий Xcode-проект или рабочее пространство и добавляйте возможности Tuist по одной. Генерация проекта не требуется.

<.localized_link href="/guides/get-started/existing-xcode-project">Начать с Xcode-проекта →</.localized_link>

## Генерируемый Xcode-проект {#generated-xcode-project}

Позвольте Tuist определить и сгенерировать ваш Xcode-проект из Swift-манифестов. Генерируемые проекты сжимают сложность модульных Xcode-проектов в лаконичное декларативное описание графа и являются строгим требованием для <.localized_link href="/guides/features/cache/module-cache">кэша модулей</.localized_link> и <.localized_link href="/guides/features/selective-testing/generated-xcode-project">выборочного тестирования</.localized_link>.

<.localized_link href="/guides/get-started/generated-xcode-project">Начать с генерируемого проекта →</.localized_link>

## Gradle-проект {#gradle-project}

Подключите Gradle-проект к удаленному кэшу Tuist, аналитике сборок и аналитике тестов с помощью плагина `dev.tuist` для Gradle.

<.localized_link href="/guides/get-started/gradle-project">Начать с Gradle-проекта →</.localized_link>

## Elixir-проект {#elixir-project}

Подключите Elixir-проект к аналитике сборок, аналитике тестов, обнаружению нестабильных тестов и шардированию тестов с помощью пакета `tuist_ex` для Hex.

<.localized_link href="/guides/get-started/elixir-project">Начать с Elixir-проекта →</.localized_link>

## Rust-проект {#rust-project}

Запускайте Cargo через CLI Tuist для отправки отчетов о сборках и результатах отдельных тестов, включая doctests, и исследования нестабильных тестов.

<.localized_link href="/guides/get-started/rust-project">Начать с Rust-проекта →</.localized_link>

## Bazel-проект {#bazel-project}

Направьте рабочее пространство Bazel на кэш Remote Execution API Tuist и Build Event Service, чтобы совместно использовать попадания в кэш и аналитику в вашей команде и CI.

<.localized_link href="/guides/get-started/bazel-project">Начать с Bazel-проекта →</.localized_link>

## Struo-проект {#struo-project}

<a id="once-project"></a>

Подключите кэшируемые скрипты и графы сборки Struo к Tuist для общего кэширования, аналитики сборок и тестов в реальном времени, хостинг-шардирования тестов и превью приложений.

<.localized_link href="/guides/get-started/struo-project">Начать с Struo-проекта →</.localized_link>
