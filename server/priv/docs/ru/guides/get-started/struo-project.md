---
{
  "title": "Проект Struo",
  "titleTemplate": ":title · Начало работы · Руководства · Tuist",
  "description": "Подключите Struo к Tuist для общего кэширования, получения аналитики сборок и тестов в реальном времени, шардирования тестов и предпросмотра приложений."
}
---
# Проект Struo {#struo-project}

<a id="once-project"></a>

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/struo-project
```

:::

[Struo](https://struo.run/?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) Выполняет кэшируемые скрипты и графы сборки. Подключите его к Tuist, чтобы совместно использовать результаты кэширования на разных машинах, отслеживать запуски в реальном времени и публиковать приложения для тестирования командой. Сохраните существующие исходные файлы проекта и определения сборки; интеграция находится в `struo.star` в корне вашего репозитория.

## Требования

- [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) или более поздней версии, а также рабочее пространство или кэшируемый скрипт. Следуйте [руководству по установке](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started), или закрепите версию с помощью mise:

  ```bash
  mise use -g github:tuist/struo@4.4.0
  ```

- Учетная запись Tuist. CLI Tuist не требуется для интеграции со Struo.

## Обновление с struo.toml {#upgrading-from-struo-toml}

В Struo 4.4.0 файл `struo.toml` заменен на единый `struo.star` в корне репозитория. Файлы `struo.toml` игнорируются без предупреждения, поэтому проект, в котором они остались, потеряет связь с Tuist при обновлении. Перед обновлением перенесите настройки и таргеты из каждого `struo.toml` в корневой `struo.star`. См. [Один struo.star для всего репозитория](https://struo.run/changelog/2026-12-24-one-struo-star?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) чтобы узнать, как объявлять таргеты в подпапках.

## Обновление с Once {#upgrading-from-once}

Struo — это новое название Once. Перенесите настройки и таргеты из ваших файлов `once.toml` в один файл `struo.star` в корне репозитория, обновите закрепленные версии mise с `github:tuist/once` на `github:tuist/struo` и замените команды `once` на `struo`. Обновите заголовки скриптов с `# once` на `# struo` и шебанги на `#!/usr/bin/env -S struo exec -- bash`. Переименуйте переменные окружения `ONCE_*` в `STRUO_*`, например `STRUO_CACHE_PROVIDER`; учетные данные Tuist по-прежнему используют `TUIST_TOKEN`.

Замените записи `.once/` в файлах игнорирования на `.struo/`. Результаты теперь сохраняются в `.struo/out/`, а общий локальный кэш контента использует `$XDG_CACHE_HOME/struo/cas` (по умолчанию `~/.cache/struo/cas`). Ключи кэша и локальное хранилище используют новое имя, поэтому после обновления ожидайте холодный локальный кэш, а не перенос старых записей. Выполните повторный вход с помощью `struo auth login --provider tuist`.

Переименование не влияет на конечные точки совместимости Tuist: отчеты в реальном времени по-прежнему используют `once.events.v1`, а существующие маршруты `/api/.../once` продолжают поддерживаться. См. [руководство по переименованию](https://struo.run/changelog/2026-11-18-once-is-now-struo?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started).

## Подключение проекта {#connect-the-project}

Для автоматизированной настройки выполните <.localized_link href="/guides/get-started#account-and-project">создание учетной записи и проекта MCP</.localized_link> с параметром `build_system: "once"` (значение совместимости Struo), затем используйте ручную привязку провайдера, описанную ниже. Укажите авторизованный `TUIST_TOKEN` или поддерживаемую Struo headless OIDC-аутентификацию. Аутентификация MCP не выполняет вход в Struo; браузер или CLI Tuist не требуются, если учетные данные для сборки уже доступны.

Для интерактивной настройки выполните из корня репозитория:

```bash
struo connect --provider tuist --create
```

Struo выполняет вход, когда это необходимо, создает проект Tuist в вашей личной учетной записи и записывает привязку провайдера в `struo.star`. См. [Подключение проекта](https://struo.run/docs/guide/infrastructure/connect?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) , чтобы выбрать другую учетную запись или существующий проект.

Для существующего проекта Tuist настройте провайдер и привязку кэша самостоятельно:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
    # url = "https://your-tuist-server.example.com",
)

use_infrastructure(cache = {"provider": "tuist"})
```

Замените `acme` и `app` на идентификаторы вашей учетной записи и проекта. Если авторизованные учетные данные для сборки предоставлены, выполняйте команды напрямую; в противном случае выполните интерактивную аутентификацию:

```bash
struo auth login --provider tuist
```

Зафиксируйте `struo.star`, чтобы ваши коллеги и CI использовали общее назначение, а не ваши учетные данные. Каждый разработчик выполняет вход на своей машине.

## Общий кэш

Локальный кэш помогает только той машине, которая его заполнила. При настроенном Tuist Struo может восстанавливать совпадающие результаты, полученные другим разработчиком или CI, вместо повторного выполнения той же работы.

Запустите кэшируемый скрипт или цель графа как обычно:

```bash
struo build MyApplication
```

Откройте **Struo Cache** в панели управления, чтобы проверить активность удаленного кэша. См. <.localized_link href="/guides/features/cache/struo">Кэш Struo</.localized_link> для настройки и проверки повторного использования на разных машинах.

## Аналитика сборок

Struo выводит ссылку на панель управления при запуске. Откройте её, чтобы отслеживать граф, статус действий и решения кэша по мере выполнения. Используйте **Сборки** для сравнения производительности локальных сборок и CI, а также анализа неудачных действий. Сохраняйте логи CI для полного вывода процесса; загрузка сырых логов действий в настоящее время недоступна.

См. <.localized_link href="/guides/features/build-insights/struo">Аналитика сборок Struo</.localized_link>, чтобы узнать, какие данные записываются и как получить к ним доступ из агентов кодирования или Grafana.

## Аналитика и шардирование тестов

Запустите цели тестов Struo:

```bash
struo test
```

Откройте **Тесты** для просмотра отчетов по наборам тестов, тест-кейсам, времени выполнения и сбоям. Результаты зависят от возможностей формирования отчетов в цели тестирования; действие, запускающее процесс тестирования, не формирует автоматически отчет по каждому тест-кейсу.

Когда набор тестов становится слишком большим для одной машины, создайте план шардирования и распределите его батчи по воркерам CI. См. <.localized_link href="/guides/features/test-insights/struo">Аналитика тестов Struo</.localized_link> и <.localized_link href="/guides/features/test-sharding/struo">Шардирование тестов Struo</.localized_link>.

## Превью и размер бандла

Добавьте привязку артефактов к тому же провайдеру, чтобы публиковать поддерживаемые приложения для Android, симулятора Apple и macOS. Struo принимает только один вызов `use_infrastructure`, поэтому добавьте `artifacts` к уже существующему:

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo artifact publish MyApplication --track review
```

Возвращаемая ссылка открывает превью вашего проекта; обработка может занять некоторое время. См. <.localized_link href="/guides/features/previews/struo">Превью Struo</.localized_link> для ознакомления с требованиями к подписыванию и необязательной публикации после сборок.

Для отслеживания размера бандла используйте Tuist CLI отдельно для собранного `.app`, `.ipa`, `.xcarchive`, `.apk` или `.aab`. Следуйте <.localized_link href="/guides/features/bundle-insights">руководству по аналитике бандлов Apple или Android</.localized_link>; публикация артефакта Struo не приводит к автоматической загрузке отчета о размере бандла.

## Непрерывная интеграция

Используйте токен аккаунта с правами на операции с проектом в переменной `TUIST_TOKEN` или аутентифицируйтесь через идентификатор OpenID Connect поддерживаемого CI-провайдера:

```bash
struo auth login --provider tuist --no-browser
struo build MyApplication
struo test
```

В GitHub Actions предоставьте заданию права `id-token: write` и `contents: read`. См. <.localized_link href="/guides/integrations/continuous-integration#struo">Struo в непрерывной интеграции</.localized_link> в качестве примера. Личный логин разработчика не является учетными данными для CI.

## Удаленное выполнение

Аккаунты с включенным удаленным выполнением также могут запускать подходящие действия команд графа на Linux-воркерах Tuist. Это не связано с использованием общих результатов кэша и запуском всего CI-воркфлоу. См. <.localized_link href="/guides/features/runners/struo">Удаленное выполнение Struo</.localized_link> для ознакомления с требованиями к воркерам и их настройкой.
