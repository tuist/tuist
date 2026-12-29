---
{
  "title": "Gradle",
  "titleTemplate": ":title · Удаленные сборки · Возможности · Руководства · Tuist",
  "description": "Запускайте задачи Gradle для проекта Android на Linux-раннерах Tuist с помощью команды tuist gradle --remote и получайте APK в виде Preview."
}
---
# Удалённые сборки Gradle {#gradle-remote-builds}

`tuist gradle <tasks> --remote` запускает Gradle wrapper вашего проекта с переданными задачами на одном из Linux-раннеров Tuist вашего аккаунта, которые поставляются с Android SDK. Он отправляет ваш checkout в том виде, в котором он есть, включая незакоммиченные изменения, поэтому ничего не нужно предварительно пушить. Команда транслирует вывод Gradle в ваш терминал. Когда сборка создает APK, она публикует APK как приватный Preview, который можно установить на Android-телефон.

## Требования {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> с хотя бы одним профилем Linux-раннера в аккаунте.
- Проект Tuist, подключенный к своему репозиторию GitHub. Его полный идентификатор считывается из `project` в `tuist.toml`.
- Локальная копия репозитория Git с Gradle wrapper (`gradlew`) на Linux или macOS.
- Администратор аккаунта или токен аккаунта с областью действия `account:remote_builds:write` или `account:runners:write`, имеющий доступ к проекту. <.localized_link href="/guides/features/remote-builds#agents">Агенты</.localized_link> в подключенных рабочих пространствах Amp и средах Claude Code имеют такой токен.

## Быстрый старт {#quick-start}

Из директории с Gradle wrapper или любой вложенной директории передайте задачи для выполнения:

```bash
tuist gradle :app:assembleDebug --remote
```

```text
✔ Sent 06daaaa0c5 (4.1 MB) and 2 changed files (612 bytes)
✔ Queued job 4000000000000091
Running gradle :app:assembleDebug on Tuist Runners
Applied the local changes (2 files)
Tuist cache volume attached (warm=true)
openjdk version "17.0.13" 2024-10-15
...
BUILD SUCCESSFUL in 41s
Sharing app-debug.apk as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000091/jobs/4000000000000091
```

Каждый аргумент передается в wrapper в том виде, в котором вы его ввели, поэтому тесты и другие задачи запускаются так же:

```bash
tuist gradle :app:testDebugUnitTest --remote
tuist gradle :app:lintDebug -Pci=true --info --remote
```

`--remote` обязателен: запустите `./gradlew` для локальной сборки. Команда завершается с ненулевым статусом при сбое задачи, а пути в выводе Gradle указывают на ваш локальный checkout.

## Что выполняется на раннере {#what-runs}

1. **Checkout.** Задача переключается на тот же коммит, что и ваш локальный checkout, и применяет незакоммиченные изменения, включая неотслеживаемые файлы. Раннер никогда не клонирует репозиторий.
2. **Кэши.** Задача подключает кэши Gradle и дистрибутивы wrapper, которые ваш CI хранит в <.localized_link href="/guides/features/runners/cache-volumes">томе кэша</.localized_link> `tuist-gradle`, а также [указанные вами](#configuration). Он читает их и никогда не сохраняет. Когда проект применяет <.localized_link href="/guides/features/cache/gradle-cache">плагин Tuist Gradle</.localized_link>, Gradle также читает свой удаленный кэш сборок.
3. **JDK.** Устанавливается Temurin JDK 17 или зафиксированная вами версия, если только в образе раннера уже есть JDK, а вы не указали свою версию. Tuist фиксирует точный релиз каждой версии и проверяет контрольную сумму перед распаковкой.
4. **Подготовка.** Он запускает ваш скрипт подготовки, если он есть.
5. **Сборка.** Он запускает `./gradlew` с вашими аргументами в директории wrapper, ближайшей к месту запуска команды. При использовании плагина Tuist Gradle сборка и ее тесты отображаются в <.localized_link href="/guides/features/build-insights/gradle">Build Insights</.localized_link> и <.localized_link href="/guides/features/test-insights">Test Insights</.localized_link>.
6. **Preview.** Если сборка создала ровно один подписанный APK, например `app-debug.apk`, она публикует его как приватный Preview без отправки уведомлений. Тестовые и неподписанные APK не учитываются. Если было создано несколько APK, например по одному на вариант, выполните сборку одного варианта, чтобы получить Preview.

Задача может выполняться до 60 минут. Android App Bundles (`.aab`) не публикуются, и пока ни одно облачное Android-устройство не запускает Preview.

## Конфигурация {#configuration}

Удалённые сборки Gradle работают без конфигурации. Корневой `tuist.toml` репозитория может выбирать профиль раннера и JDK, подготавливать раннер и подключать дополнительные кэши CI:

```toml
project = "acme/app"

[remote.linux]
profile = "linux-large"
java = "21"
prepare = "scripts/prepare-remote-build"

[[remote.linux.caches]]
key = "npm"
paths = ["~/.npm"]
```

| Ключ | Описание |
| --- | --- |
| `[remote.linux] profile` | Профиль Linux-раннера для сборки |
| `[remote.linux] java` | Основная версия Temurin JDK: `"8"`, `"11"` или от `"16"` до `"27"`. По умолчанию используется `"17"`, если в образе раннера нет JDK |
| `[remote.linux] prepare` | Скрипт относительно корня репозитория, который запускается перед Gradle |
| `[[remote.linux.caches]]` | Кэши CI для подключения, как в <.localized_link href="/guides/features/remote-builds/xcode#ci-caches">удалённых сборках Xcode</.localized_link> |

Без `profile` сборка выполняется в первом по алфавиту Linux-профиле аккаунта, использующем образ Tuist с Android SDK. По умолчанию `prepare` равен `[sandbox.linux] boot`. <.localized_link href="/guides/features/remote-builds#secrets">Секретные данные аккаунта</.localized_link>, которые могут использоваться в удаленных сборках проекта, передаются в виде переменных окружения, например, для чтения приватного репозитория Maven.

## Справочник команд {#reference}

```bash
tuist gradle <tasks and options> --remote [--detach] [--no-preview] [--path <directory>]
```

| Опция | Описание |
| --- | --- |
| `--remote` | Сборка на раннерах Tuist. Обязательный параметр. |
| `--detach` | Поставить задачу в очередь и выйти, не отслеживая её выполнение. |
| `--no-preview` | Не публиковать APK как Preview. |
| `--path` | Каталог с `tuist.toml` и обёрткой. По умолчанию используется текущий каталог. |
