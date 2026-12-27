---
{
  "title": "Установка Hex-пакета",
  "titleTemplate": ":title · Руководства · Tuist",
  "description": "Узнайте, как установить и настроить Hex-пакет Tuist в вашем проекте на Elixir."
}
---
# Установка Hex-пакета {#install-the-hex-package}

Tuist предоставляет [Hex](https://hex.pm/packages/tuist_ex) -пакет `tuist_ex`, который интегрируется с вашим проектом на Elixir и включает такие возможности, как <.localized_link href="/guides/features/build-insights/elixir">аналитика сборок</.localized_link> и <.localized_link href="/guides/features/test-insights/elixir">аналитика тестов</.localized_link>. В этом руководстве описана его установка и настройка.

Для пакета требуется Elixir 1.18 или новее. Интерфейс командной строки Tuist не требуется.

## 1. Создание проекта {#create-the-project}

Создайте или используйте существующий проект через MCP: `list_accounts` выбирает авторизованный аккаунт, `create_organization` создает аккаунт команды при необходимости, а `create_project` с параметрами `account_handle`, `project_handle` и `build_system: "mix"` создает проект. Перед созданием проверьте `list_projects` и подтвердите результат с помощью `get_project`. Инструкции по аутентификации и разрешениям MCP см. в разделе <.localized_link href="/guides/get-started#account-and-project">настройка аккаунта и проекта</.localized_link>. CLI Tuist не требуется. Альтернатива — панель управления. Handle `account/project` связывает ваш проект Mix с ним.

## 2. Добавление пакета {#add-the-package}

Добавьте `tuist_ex` в зависимости в вашем `mix.exs`:

<!-- @snippet: ./_tuist-ex-dependency -->

Затем загрузите его:

```bash
mix deps.get
```

`runtime: false` исключает Tuist из работающего приложения. Перейдите к руководству <.localized_link href="/guides/get-started/elixir-project#set-up-tuist">Начало работы с Elixir</.localized_link>, чтобы совместно настроить кэширование, аналитику сборок и аналитику тестов. В разделах ниже подробно описаны аутентификация и параметры конфигурации.

## 3. Аутентификация команды и непрерывной интеграции {#authenticate}

Каждый участник команды выполняет следующую команду, чтобы получить доступ к возможностям Tuist на своей машине:

```bash
mix tuist.login
```

Если уже указан авторизованный `TUIST_TOKEN` или поддерживаемый идентификатор OpenID Connect, команда входа не требуется: компиляция и тесты проходят аутентификацию автоматически. Подключение Tuist MCP не передает учетные данные локальным задачам Mix.

Команда выводит короткий код входа, открывает браузер для его ввода и ожидает вашей авторизации. Чтобы войти без браузера, передайте свои учетные данные:

```bash
mix tuist.login --email person@example.com --password secret
```

При использовании локального или размещенного на собственном хостинге сервера Tuist, укажите его базовый URL в `mix.exs` или передайте его с помощью `--url`:

```bash
mix tuist.login --url http://localhost:8080
```

Соблюдайте единообразие в написании имени хоста. Например, данные входа для `localhost` хранятся отдельно от данных для `127.0.0.1`.

В GitHub Actions и CircleCI, а также в Bitrise при наличии <.localized_link href="/guides/server/authentication#bitrise">политики доверия</.localized_link> и `TUIST_OIDC_ACCOUNT`, непрерывная интеграция не требует этапа входа. При первой отправке отчета задача обменивает токен OpenID Connect провайдера на токен Tuist. В GitHub Actions и CircleCI <.localized_link href="/guides/integrations/gitforge/github">подключите репозиторий GitHub</.localized_link> к проекту Tuist, а в GitHub Actions предоставьте заданию разрешение `id-token: write`:

```yaml
jobs:
  test:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          elixir-version: '1.18'
          otp-version: '27'
      - run: mix deps.get
      - run: mix test
```

Для любого другого провайдера идентификации OpenID Connect, такого как Fly.io Machines, настройте политику доверия идентификации рабочей нагрузки в разделе **Идентификация рабочих нагрузок** на странице **Настройки → Аутентификация** вашего аккаунта, что предоставляет CI доступ ко всем текущим и будущим проектам этого аккаунта. Установите для `TUIST_OIDC_ACCOUNT` значение аккаунта Tuist, которому принадлежит проект, и передайте только что созданный токен идентификации с аудиторией политики через `TUIST_OIDC_TOKEN`. Интеграция обменивает его автоматически, если токен аккаунта или действительный сохраненный логин недоступны; `mix tuist.login` также принимает его вне CI. Автоматические обмены повторно используют неистекшую сессию только для того же сервера, аккаунта и переданного токена идентификации. Изменение этой идентификации запускает новый обмен, а пустой переданный идентификатор приводит к сбою вместо повторного использования предыдущей сессии. Сессии Tuist длятся один час без токенов обновления, поэтому для долго выполняемых рабочих нагрузок создайте новый токен идентификации и снова выполните `mix tuist.login` до истечения срока действия сессии. Следуйте инструкциям по <.localized_link href="/guides/server/authentication#workload-identity-trust-policies">настройке идентификации рабочей нагрузки</.localized_link> и <.localized_link href="/guides/server/authentication#flyio-machines">примеру для Fly.io</.localized_link>.

Pull-запросы из форков не получают токен OpenID Connect, поэтому их запуски не отчетятся и по-прежнему завершаются успехом или сбоем в обычном режиме. Для других провайдеров установите для переменной окружения `TUIST_TOKEN` значение токена аккаунта. Следуйте <.localized_link href="/guides/server/authentication#continuous-integration">руководству по аутентификации непрерывной интеграции</.localized_link>, чтобы создать его.

## 4. Продолжайте использовать `mix test` и `mix compile` {#aliases}

<.localized_link href="/guides/get-started/elixir-project#set-up-tuist">Общая настройка</.localized_link> устанавливает для вас алиасы компиляции и тестирования. `mix test test/my_app_test.exs:12 --trace` отправляет отчет о запуске с тем же выводом и кодом выхода, а интеграция компиляции охватывает сборки, запускаемые с помощью `mix test` или `mix phx.server`. Компиляция, которая не находит задач для выполнения, не отчетится.

Задачи также работают, если вызывать их по собственному имени. Mix запускает задачу, набранную таким образом, в окружении `dev`, поэтому задаче приходится запускаться заново во втором процессе для тестового окружения. Добавьте задачи в предпочтительные окружения, чтобы пропустить это:

```elixir
def cli do
  [preferred_envs: ["tuist.test": :test, "tuist.test.build": :test]]
end
```

## Справочник конфигурации {#configuration-reference}

Следующие параметры доступны в разделе `tuist` в настройках проекта `mix.exs`:

| Параметр | Тип | По умолчанию | Описание |
| --- | --- | --- | --- |
| `project` | `String` | нет (обязательно) | Идентификатор проекта в формате `account/project`. |
| `url` | `String` | `"https://tuist.dev"` | Базовый URL сервера Tuist. |
| `cache` | `boolean` или список ключевых слов | отключено | Настройка включает кэширование зависимостей. Исключения и дополнительные входные данные см. в разделе <.localized_link href="/guides/features/cache/elixir">Кэш Elixir</.localized_link>. |
| `test_retries` | `integer` | `0` | Сколько раз повторять тесты, завершившиеся ошибкой; см. <.localized_link href="/guides/features/test-insights/flaky-tests/elixir#test-retries">повторные запуски тестов</.localized_link>. |
| `tags` | список `String` | `[]` | Теги, прикрепляемые к каждой сборке; см. <.localized_link href="/guides/features/build-insights/elixir#custom-metadata">пользовательские метаданные</.localized_link>. |
| `values` | map | `%{}` | Данные в формате ключ-значение, прикрепляемые к каждой сборке. |

Переменные окружения имеют приоритет над `mix.exs`:

| Переменная | Описание |
| --- | --- |
| `TUIST_PROJECT` | Идентификатор проекта в формате `account/project`. |
| `TUIST_URL` | Базовый URL сервера Tuist. |
| `TUIST_TOKEN` | Токен для аутентификации вместо сохраненных учетных данных. |
| `TUIST_OIDC_TOKEN` | Только что полученный токен идентификации OpenID Connect, который обменивается на токен Tuist. Его audience должен быть `tuist` для GitHub Actions или совпадать с идентификатором рабочей нагрузки аккаунта для других провайдеров. Используется командой `mix tuist.login` или как резервный вариант, если токен аккаунта или действительные сохраненные учетные данные недоступны. |
| `TUIST_OIDC_ACCOUNT` | Идентификатор аккаунта Tuist, которому принадлежит проект. Требуется при обмене токена через workload identity аккаунта. Выбирает среди существующих workload identity и сам по себе не предоставляет доступ. |
| `TUIST_TEST_RETRIES` | Сколько раз повторять тесты, завершившиеся ошибкой. |
| `TUIST_TAGS` | Теги, разделенные запятыми, для прикрепления к сборке. |
| `TUIST_VALUES` | Разделенные запятыми пары `key=value` для прикрепления к сборке. |
| `TUIST_DEBUG` | Установите значение `1`, чтобы выводить причину, по которой не удалось отправить отчет. |

Отправка отчетов никогда не изменяет код завершения `mix test` или `mix compile`. Если отчет не удалось отправить, задача ничего не выводит, если не установлено `TUIST_DEBUG=1`.

## Следующие шаги {#next-steps}

После установки и настройки пакета вы можете использовать:

- <.localized_link href="/guides/features/cache/elixir">Кэширование зависимостей</.localized_link> для повторного использования скомпилированных зависимостей локально и в сборках CI.
- <.localized_link href="/guides/features/build-insights/elixir">Аналитика сборок</.localized_link> для отслеживания времени компиляции, предупреждений и факторов, замедляющих ваши сборки.
- <.localized_link href="/guides/features/test-insights/elixir">Аналитика тестов</.localized_link> для отслеживания производительности тестов вплоть до каждого отдельного теста.
- <.localized_link href="/guides/features/test-insights/flaky-tests/elixir">Нестабильные тесты</.localized_link> для обнаружения и отслеживания тестов, которые периодически завершаются ошибкой.
- <.localized_link href="/guides/features/test-sharding/elixir">Шардирование тестов</.localized_link> для распределения тестов по раннерам непрерывной интеграции.
