---
{
  "title": "Xcode",
  "titleTemplate": ":title · Удаленные сборки · Возможности · Руководства · Tuist",
  "description": "Собирайте и тестируйте проекты Apple на macOS-раннерах Tuist из Linux или Mac с помощью tuist xcodebuild --remote и получайте приложение в виде Preview для запуска в облачном симуляторе."
}
---
# Удаленные сборки Xcode {#xcode-remote-builds}

`tuist xcodebuild build --remote` собирает схему Xcode на одном из macOS-раннеров Tuist вашего аккаунта, а `tuist xcodebuild test --remote` запускает на нем ее тесты. Команда отправляет вашу рабочую копию как есть, включая незакоммиченные изменения, поэтому ничего не нужно предварительно пушить. Команда транслирует лог сборки в ваш терминал. Если схема собирает приложение, оно публикуется как приватный Preview, который можно установить в облачный симулятор.

Удаленным сборкам не нужен Mac, поэтому вы можете запускать их с:

- **Linux-машин и облачных агентов.** Агент в Linux-контейнере меняет код, собирает iOS-приложение и проверяет его в симуляторе, не владея Mac.
- **Mac.** Запускайте сборку на раннере, если на вашей машине не хватает нужной версии Xcode или ресурсов, или оставьте ее свободной для других задач.

## Требования {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> с хотя бы одним профилем macOS-раннера в аккаунте.
- Проект Tuist, подключенный к своему репозиторию GitHub. Его полный идентификатор читается из `project` в `tuist.toml` или `fullHandle` в `Tuist.swift`.
- Рабочая копия репозитория на Linux или macOS.
- Администратор аккаунта или токен аккаунта с областью действия `account:remote_builds:write` или `account:runners:write`, имеющий доступ к проекту. <.localized_link href="/guides/features/remote-builds#agents">Агенты</.localized_link> в подключенных рабочих пространствах Amp и средах Claude Code имеют такой токен. Каждый участник аккаунта может читать задания и логи удаленных сборок.

## Быстрый старт {#quick-start}

В корне репозитория соберите схему приложения:

```bash
tuist xcodebuild build -scheme App --remote
```

`--remote` используется по умолчанию на Linux и обязателен на Mac, где `tuist xcodebuild` без него выполняет сборку локально. Передайте `-workspace` или `-project` с путем относительно места запуска команды, если в репозитории их больше одного:

```bash
tuist xcodebuild build -workspace ios/App.xcworkspace -scheme App --remote
```

Команда загружает коммит и ваши изменения, ставит задание в очередь, выводит лог задания по мере его выполнения и завершает работу, выдавая ссылки на Preview и задание:

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076
Running build App on Tuist Runners
Checking out https://github.com/acme/app.git at 06daaaa0c591c2f3454062608f24bbc1eec0c8dc
Applied the local changes (1 files)
...
Build Succeeded
Sharing App.app as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076

Next: tuist simulator install <simulator> --preview 01a27421-2de2-7a32-8ea2-fad6d475bd37
```

Установите Preview в облачный симулятор с помощью `tuist simulator install <simulator> --preview <id>`. Команда завершается с ненулевым статусом при сбое задания, а ошибки компилятора указывают на файлы в вашей локальной рабочей копии.

Запустите тесты таким же образом:

```bash
tuist xcodebuild test -scheme AppTests --remote
tuist xcodebuild test -scheme AppTests --remote -only-testing AppTests/LoginTests
```

Без `-destination` тесты запускаются на первом доступном симуляторе iPhone в Xcode раннера. Результаты отображаются в <.localized_link href="/guides/features/test-insights">Test Insights</.localized_link>, а команда выводит ссылку на запуск тестов.

## Что выполняется на раннере {#what-runs}

Каждая удаленная сборка выполняется как задание на новом macOS-раннере:

1. **Извлечение кода.** Задание извлекает коммит, на котором находится ваша рабочая копия, по пути, по которому CI извлекает репозиторий, и применяет ваши незакоммиченные изменения, включая неотслеживаемые файлы. Раннер никогда не клонирует репозиторий: CLI загружает сам коммит, поэтому сборки работают для приватных репозиториев и для коммитов, которые существуют только на вашей машине.
2. **Кэши.** Задание подключает кэш компиляции Xcode репозитория и кэш модулей Tuist, а также [тома кэша, которые вы укажете](#ci-caches). Оно читает их и никогда не сохраняет, потому что ваши изменения еще не были проверены.
3. **Настройка.** Оно запускает ваш [скрипт подготовки](#prepare), затем `tuist install` и `tuist generate`, если в каталоге рабочего пространства или проекта есть `Tuist.swift`, `Project.swift` или `Workspace.swift`. `tuist` - это версия, которую репозиторий фиксирует с помощью mise, или собственная версия раннера, если ничего не зафиксировано.
4. **Сборка.** Оно запускает `tuist xcodebuild` с вашей схемой, конфигурацией `Debug`, если вы не передали `-configuration`, и общим назначением iOS Simulator для сборок.
5. **Preview.** Когда сборка создает приложение для симулятора iOS, оно публикуется как Preview. Это Preview является приватным и не отправляет уведомлений.

Задание может выполняться до 60 минут. Загруженный исходный код удаляется примерно через сутки после сборки.

## Отслеживание, отключение и отмена {#jobs}

Нажмите Ctrl-C, чтобы отменить задачу, пока команда отслеживает её выполнение. Чтобы поставить задачу в очередь и сразу вернуться, передайте флаг `--detach`:

```bash
tuist xcodebuild build -scheme App --remote --detach
```

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076

Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076
Terminal   tuist runner job logs 4000000000000076 --follow
```

Затем отслеживайте её или остановите с любого устройства с помощью команд <.localized_link href="/guides/features/remote-builds#jobs">`tuist runner job`</.localized_link>.

## Использование удаленных сборок из агента {#agents}

Передайте агенту для написания кода следующий промпт, чтобы собрать приложение и показать его в симуляторе:

```text
Build the iOS app with `tuist xcodebuild build -scheme App --remote`
from the repository root. It prints a Preview ID when the build succeeds.
Create a simulator with `tuist simulator create --preview <id>`, launch
the app with `tuist simulator launch`, and take a screenshot with
`tuist simulator screenshot`. If the build fails, fix the error it
points to and build again. You're done when you've shown me a
screenshot of the app and deleted the simulator.
```

## Конфигурация {#configuration}

Удаленные сборки работают без дополнительной конфигурации. Файл `tuist.toml` в корне репозитория может выбирать версию Xcode, подготавливать раннер и подключать кэши CI. CLI отправляет этот файл вместе со сборкой, поэтому изменения в нем применяются до их коммита.

```toml
project = "acme/app"

[sandbox.macos]
xcode = "26.3"
boot = "scripts/prepare-mac"

[remote.macos]
prepare = "scripts/prepare-remote-build"

[[remote.macos.caches]]
key = "spm"
paths = ["~/Library/Caches/org.swift.swiftpm", ".build"]
size = "20gb"
```

| Ключ | Описание |
| --- | --- |
| `[sandbox.macos] xcode` | Версия Xcode, например `"26.3"` |
| `[sandbox.macos] os` | Релиз macOS, например `"macos-26"` |
| `[remote.macos] prepare` | Скрипт, который [подготавливает раннер](#prepare) |
| `[[remote.macos.caches]]` | [Кэши CI](#ci-caches) для подключения |

Сборка выполняется в первом профиле раннера macOS для аккаунта, по имени, с закрепленной версией Xcode и релизом macOS, или в первом профиле, если в файле ничего не закреплено. По умолчанию `prepare` имеет значение `[sandbox.macos] boot`, что также подготавливает <.localized_link href="/guides/features/sandboxes">песочницы</.localized_link>.

### Подготовка раннера {#prepare}

Скрипт подготовки устанавливает всё, что нужно для сборки, помимо Xcode и Tuist, например инструменты mise из репозитория, Ruby-гемы, CocoaPods или генератор кода. Он запускается после подключения кэшей, с shim-ами mise в `PATH`, поэтому инструменты, установленные командой `mise install`, также будут доступны в последующих шагах:

```bash
#!/bin/bash
set -euo pipefail
mise install
bundle install
bundle exec pod install
```

Укажите путь относительно корня репозитория и сделайте файл исполняемым (`chmod +x`). Если скрипт завершается с ошибкой, сборка также завершается с ошибкой.

### Повторное использование кэшей CI {#ci-caches}

Кэш компиляции Xcode и кэш модулей Tuist подключаются всегда. Чтобы повторно использовать другие кэши, которые ваш CI хранит на раннерах Tuist, перечислите те же ключи, которые используются в шагах <.localized_link href="/guides/features/runners/cache-volumes">тома кэша</.localized_link> вашего CI, вместе с путями, которые каждый из них содержит: до 16 кэшей по 8 путей в каждом. Пути указываются относительно корня репозитория или начинаются с `~/`. Ключи не могут начинаться с `tuist-`, так как этот префикс используется для собственных кэшей Tuist. Параметр `size` принимает значения, например `"20gb"` или `"500mb"`.

Если ваш CI устанавливает зависимости с помощью <.localized_link href="/guides/features/projects/best-practices">`tuist/install`</.localized_link>, укажите используемый им ключ, а в качестве пути укажите директорию `.build` пакета. Тогда удаленные сборки будут устанавливать пакеты из него так же, как это делает CI. Ключ имеет вид `install-v1-<job>`, за которым следует директория пакета, если она не является корнем репозитория, если только в шаге не задан `cache-key`:

```toml
[[remote.macos.caches]]
key = "install-v1-build"
paths = [".build"]
```

Удаленная сборка только читает том кэша и никогда его не сохраняет, поэтому его прогревают только сборки CI для веток и pull-реквестов репозитория. Проблема с кэшем никогда не приводит к сбою сборки: задача логирует предупреждение и выполняет сборку без кэша.

> [!NOTE]
> Раннеры на macOS 27 пока не подключают тома кэша, поэтому сборки на них запускаются без кэшей. Закрепите версию Xcode, работающую на macOS 26, с помощью `[sandbox.macos]`, чтобы использовать их.

### Секреты сборки {#secrets}

Приватные Swift-пакеты и репозитории CocoaPods требуют учетных данных. Сохраните их как <.localized_link href="/guides/features/remote-builds#secrets">секреты</.localized_link> учетной записи и разрешите удаленным сборкам проекта использовать их. Сборка получает их в виде переменных окружения, которые может прочитать скрипт подготовки, например, чтобы предоставить Git доступ к приватным пакетам:

```bash
git config --global url."https://x-access-token:${GITHUB_TOKEN}@github.com/".insteadOf "https://github.com/"
```

## Справочник команд {#reference}

```bash
tuist xcodebuild build|test -scheme <scheme> [xcodebuild options] \
  [--remote] [--detach] [--no-preview] [--path <directory>]
```

| Опция | Описание |
| --- | --- |
| `-scheme` | Схема для сборки или тестирования. Обязательно. |
| `-workspace`, `-project` | Рабочее пространство или проект относительно текущей директории. |
| `-configuration` | Конфигурация сборки. По умолчанию `Debug`. |
| `-destination` | Назначение. По умолчанию симулятор iOS. |
| `-only-testing` | Тесты для запуска, можно повторять. Только для тестов. |
| `--remote` | Сборка на раннерах Tuist. По умолчанию для Linux. |
| `--detach` | Поставить задачу в очередь и вернуться, не отслеживая её выполнение. |
| `--no-preview` | Не публиковать приложение как Previews. |
| `--path` | Директория с `tuist.toml`. По умолчанию текущая. |

По умолчанию сборки используют `generic/platform=iOS Simulator`, а тесты — первый доступный симулятор iPhone. Другие опции `xcodebuild` пока не поддерживаются, и команда завершается с ошибкой, в которой они перечислены.
