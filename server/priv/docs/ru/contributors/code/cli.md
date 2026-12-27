---
{
  "title": "CLI",
  "titleTemplate": ":title · Код · Контрибьюторы · Tuist",
  "description": "Внесите вклад в развитие CLI Tuist."
}
---
# CLI {#cli}

Источник: [github.com/tuist/tuist/tree/main/Tuist](https://github.com/tuist/tuist/tree/main/Tuist) и [github.com/tuist/tuist/tree/main/cli](https://github.com/tuist/tuist/tree/main/cli)

## Назначение {#what-it-is-for}

CLI — это ядро Tuist. Он отвечает за генерацию проектов, автоматизацию рабочих процессов (test, run, graph и inspect) и предоставляет интерфейс к серверу Tuist для таких возможностей, как аутентификация, кэширование, аналитика, превью, реестр и выборочное тестирование.

## Как внести вклад {#how-to-contribute}

### Требования {#requirements}

- macOS 14.0+
- Xcode 26+

### Локальная настройка {#set-up-locally}

- Клонируйте репозиторий: `git clone git@github.com:tuist/tuist.git`
- Установите Mise с помощью [официального скрипта установки](https://mise.jdx.dev/getting-started.html) (не Homebrew) и выполните `mise install`
- Установите зависимости Tuist: `tuist install`
- Сгенерируйте рабочее пространство: `tuist generate`

Сгенерированный проект откроется автоматически. Если вам потребуется открыть его позже, выполните `open Tuist.xcworkspace`.

> [!NOTE]
> **`xed .`**
>
> Если вы попытаетесь открыть проект с помощью `xed .`, откроется пакет, а не рабочее пространство, сгенерированное Tuist. Используйте `Tuist.xcworkspace`.


### Запуск Tuist {#run-tuist}

#### Из Xcode {#from-xcode}

Отредактируйте `tuist` схему и задайте аргументы, например `generate --no-open`. Установите рабочий каталог в корень проекта (или используйте `--path`).

> [!WARNING]
> **Компиляция ProjectDescription**
>
> CLI зависит от `ProjectDescription` сборки. Если не удается запустить, соберите `Tuist-Workspace` сначала схему.


#### Из терминала {#from-the-terminal}

Сначала сгенерируйте рабочее пространство:

```bash
tuist generate --no-open
```

Затем соберите `tuist` исполняемый файл в Xcode и запустите его из DerivedData:

```bash
tuist_build_dir="$(xcodebuild -workspace Tuist.xcworkspace -scheme tuist -configuration Debug -destination 'platform=macOS' -showBuildSettings | awk -F' = ' '/BUILT_PRODUCTS_DIR/{print $2; exit}')"

"$tuist_build_dir/tuist" generate --path /path/to/project --no-open
```

Или через Swift Package Manager:

```bash
swift build --product ProjectDescription
swift run tuist generate --path /path/to/project --no-open
```
