---
{
  "title": "Аналитика сборок Xcode",
  "titleTemplate": ":title · Аналитика сборок · Возможности · Руководства · Tuist",
  "description": "Отслеживайте аналитику сборок Xcode в панели управления Tuist для мониторинга производительности локальных сборок и сборок в CI."
}
---
# Аналитика сборок Xcode {#xcode-build-insights}

Работа над крупными проектами не должна требовать многократной пересборки одного и того же кода. Tuist Build Insights позволяет отслеживать аналитику сборок, чтобы вы могли выявлять тенденции до того, как время локальных сборок и сборок в CI станет узким местом.

Сбор аналитики сборок выполняется с помощью команды `tuist inspect build` , которая обычно добавляется в post-action вашей схемы.

Чтобы начать отслеживать время локальных сборок, вы можете использовать команду `tuist inspect build` , добавив её в post-action вашей схемы:

![Post-action для анализа сборок](/images/guides/features/build-insights/inspect-build-scheme-post-action.png)

> [!NOTE]
> Установите в поле "Provide build settings from" значение executable или основную цель сборки, чтобы зафиксировать конфигурацию сборки.

> [!NOTE]
> Post-scheme action не выполняется, если сборка завершается с ошибкой.
>
> Вы можете выполнить его в этом случае, установив `runPostActionsOnFailure` в `YES` в `<BuildAction>` элементе файла `.xcscheme` схемы:
>
> ```diff
> <BuildAction
>    buildImplicitDependencies="YES"
>    parallelizeBuildables="YES"
> +  runPostActionsOnFailure="YES">
> ```

Для [Mise](https://mise.jdx.dev/), активируйте `tuist` в окружении post-action:

```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
```

> [!TIP]
> **Разрешение путей Mise**
>
> Путь вашего окружения `PATH` не наследуется post-action схемы, поэтому используйте абсолютный путь к Mise. Это зависит от того, как вы установили Mise. Настройки сборки должны наследоваться от цели, чтобы `mise` мог запускаться из `$SRCROOT`.

Для [Homebrew](https://brew.sh/), добавьте пути Homebrew в окружение post-action:

```sh
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
tuist inspect build
```

После входа локальные сборки отслеживаются и становятся доступны в панели управления Tuist:

> [!TIP]
> Чтобы быстро открыть панель управления, выполните `tuist project show --web` из CLI.

![Панель управления с аналитикой сборок](/images/guides/features/build-insights/builds-dashboard.png)

<!-- @snippet: ./_xcode-ci -->

<!-- @snippet: ./_xcode-network-trusted -->

<!-- @snippet: ./_xcode-machine-metrics -->

<!-- @snippet: ./_xcode-actor-claim -->

<!-- @snippet: ./_xcode-custom-metadata -->
