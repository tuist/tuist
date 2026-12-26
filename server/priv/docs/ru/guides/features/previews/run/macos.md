---
{
  "title": "Запуск превью в приложении для macOS",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "Используйте приложение Tuist в строке меню macOS для запуска совместимых превью Apple на устройствах и симуляторах."
}
---
# Запуск превью в приложении для macOS

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/logo.png" style="height: 100px;" />
    <a href="https://tuist.dev/download" style="text-decoration: none;">Download Tuist for macOS</a>
    <img src="/images/guides/features/menu-bar-app.png" style="width: 300px;" />
</div>

Для превью Apple приложение Tuist в строке меню macOS служит альтернативой CLI, независимо от того, выполнена ли сборка в Xcode, Bazel или Struo. Требования к подписи и допуску в рабочем процессе публикации остаются в силе.

## Установка {#install}

[Скачайте приложение](https://tuist.dev/download) или установите его с помощью `brew install --cask tuist/tuist/tuist`.

## Запуск сборки {#run-a-build}

Выберите совместимое устройство или симулятор в приложении строки меню, затем нажмите **Запустить** на странице превью.

Сначала приложение для macOS запрашивает последнее совместимое превью для каждого приложения. На старых серверах, которые выбирают отдельные приложения перед применением фильтров платформ, оно переключается на постраничную историю, не устанавливая отсечку, которая могла бы скрыть доступную сборку.

Информацию о доступе и организации см. в разделе <.localized_link href="/guides/features/previews#visibility">видимость и треки</.localized_link>.
