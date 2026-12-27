---
{
  "title": "Rex",
  "titleTemplate": ":title · Песочницы · Возможности · Руководства · Tuist",
  "description": "Открывайте песочницы Tuist для Mac и Linux, а также живой симулятор iOS на панели Rex рядом с вашим ИИ-агентом."
}
---
# Rex {#rex}

Откройте <.localized_link href="/guides/features/sandboxes">песочницу</.localized_link> Tuist на панели [Rex](https://www.superlogical.com/rex) терминала рядом с вашим ИИ-агентом: оболочка на Mac с Xcode, оболочка на Linux или живой симулятор iOS, где можно нажимать на экран и вводить текст.

## Установка {#install}

Вам понадобятся Rex, Node.js 22.19 или новее, и <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link>, авторизованный с помощью `tuist auth login`. Затем выполните:

```bash
curl -fsSL https://raw.githubusercontent.com/tuist/tuist/main/rex/install.sh | sh
```

Установщик добавляет пакет `@tuist/rex`, одну строку в ваш `init.lua` для Rex и навык, который обучает ваш агент работать с ним.

## Открытие панели {#open}

Нажмите <.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key>, затем <.shortcut_key size="small">O</.shortcut_key> и выберите Mac, Linux-машину или симулятор. <.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key>, затем <.shortcut_key size="small">M</.shortcut_key>, <.shortcut_key size="small">L</.shortcut_key> или <.shortcut_key size="small">S</.shortcut_key> открывает его напрямую.

На панели симулятора нажимайте для касания, перетаскивайте для свайпа, нажимайте <.shortcut_key size="small">I</.shortcut_key> для ввода текста (<.shortcut_key size="small">Esc</.shortcut_key> отменяет ввод), <.shortcut_key size="small">H</.shortcut_key> для возврата на главный экран и <.shortcut_key size="small">Q</.shortcut_key> для закрытия. Экран обновляется примерно четыре раза в секунду.

Ваш агент может открывать те же панели с помощью `tuist-rex open mac` и `tuist-rex open sim`.

## Приостановка {#pausing}

Когда вы закрываете последнюю панель, использующую песочницу, плагин приостанавливает её и сохраняет файлы. Следующая панель возобновит её работу. Выполните `tuist-rex pause`, чтобы приостановить все песочницы сейчас, или `tuist-rex delete <id>`, чтобы удалить одну.
