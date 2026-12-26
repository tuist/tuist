---
{
  "title": "GitHub Actions",
  "titleTemplate": ":title · Провайдеры CI · Раннеры · Возможности · Руководства · Tuist",
  "description": "Запустите свою первую задачу GitHub Actions на раннерах Tuist: подключите GitHub, укажите профиль Tuist в runs-on и отслеживайте выполнение в дашборде."
}
---
# GitHub Actions {#github-actions}

> [!IMPORTANT]
> **Только организации GitHub**
>
> Tuist Runners выполняют задачи только из репозиториев, принадлежащих организации GitHub, а не личным аккаунтам.

Для запуска задачи во флоте достаточно трех изменений: подключите GitHub, направьте `runs-on` на <.localized_link href="/guides/features/runners/profiles">профиль</.localized_link> Tuist и отправьте изменения.

1. **Подключите GitHub** Убедитесь, что ваш проект <.localized_link href="/guides/integrations/gitforge/github">подключен к вашей организации GitHub</.localized_link>. Tuist получает события `workflow_job` для этой организации и направляет соответствующие задачи во флот. Без этого подключения ни одна задача не попадет к вашим раннерам.
2. **Укажите профиль Tuist в `runs-on`** Каждая активированная учетная запись начинает работу с двумя готовыми к использованию <.localized_link href="/guides/features/runners/profiles">профилями</.localized_link>: `linux` и `macos`. Обращайтесь к ним с префиксом `tuist-`:

   ```yaml
   jobs:
     build:
       runs-on: tuist-macos # or tuist-linux
       steps:
         - uses: actions/checkout@v4
         - run: tuist test
   ```

   > [!IMPORTANT]
   > **Выбор Xcode в профиле раннера**
   >
   > Образ раннера macOS содержит только одну версию Xcode, которую Tuist выбирает до начала выполнения задачи на основе профиля. Если вы переходите с раннеров GitHub, удалите шаги, использующие `xcode-select --switch` (или `xcode-select -s`) или другие инструменты и действия для переключения версий Xcode. Эти шаги обычно ссылаются на установки Xcode, специфичные для образов GitHub, и могут завершиться ошибкой на Tuist Runners.
   >
   > Чтобы использовать другую версию Xcode, <.localized_link href="/guides/features/runners/profiles#creating-a-profile">создайте или выберите профиль</.localized_link> с этой версией и обновите `runs-on`, например `runs-on: tuist-xcode-26-4`. `xcodebuild`, После этого `xcrun` и `swift` будут использовать выбранную в профиле версию Xcode без какой-либо дополнительной настройки в рабочем процессе.

3. **Отправьте изменения и наблюдайте** Задача ставится в очередь, захватывается раннером, и ее вывод передается обратно в раздел **Runners** вашего дашборда Tuist, где вы можете следить за логами, шагами и метриками машины.

## Тома кэша {#cache-volumes}

Сохраняйте кэши Xcode, модулей и Gradle, а также другие каталоги между задачами с помощью <.localized_link href="/guides/features/runners/cache-volumes">томов кэша</.localized_link>. Добавляйте их после checkout и перед командами, которые их используют.

Предоставьте задаче разрешение `id-token: write`, чтобы ее тома кэша и кэшированный checkout подключались сразу после запуска. Без этого раннер будет ждать, пока GitHub сообщит, какую задачу он выполняет, и задача, о которой GitHub сообщит с задержкой, запустится с пустыми кэшами. Рабочий процесс, который входит в Tuist через OpenID Connect, уже предоставляет это разрешение.

```yaml
permissions:
  contents: read
  id-token: write
```
