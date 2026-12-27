---
{
  "title": "Автодополнение командной оболочки",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Узнайте, как настроить автодополнение команд Tuist в вашей командной оболочке."
}
---
# Автодополнение командной оболочки {#shell-completions}

Если у вас установлен Tuist **установлен глобально** (например, через Homebrew),
вы можете установить скрипты автодополнения для Zsh, Bash и Fish, чтобы автоматически дополнять команды и параметры.

> [!NOTE]
> **Что такое глобальная установка**
>
> Глобальная установка — это установка, доступная в `$PATH` переменной окружения оболочки. Это означает, что вы можете запускать `tuist` из любого каталога в терминале. Это метод установки по умолчанию для Homebrew.


## Zsh {#zsh}

Если у вас установлен [oh-my-zsh](https://ohmyz.sh/) , у вас уже есть каталог автоматически загружаемых скриптов автодополнения — `.oh-my-zsh/completions`. Скопируйте новый скрипт автодополнения в новый файл в этом каталоге с именем `_tuist`:

```bash
tuist --generate-completion-script > ~/.oh-my-zsh/completions/_tuist
```

Без `oh-my-zsh`, вам потребуется добавить путь к скриптам автодополнения в путь функций и включить автозагрузку скриптов автодополнения. Сначала добавьте следующие строки в `~/.zshrc`:

```bash
fpath=(~/.zsh/completion $fpath)
autoload -U compinit
compinit
```

Затем создайте каталог по пути `~/.zsh/completion` и скопируйте скрипт автодополнения в новый каталог, снова в файл с именем `_tuist`.

```bash
tuist --generate-completion-script > ~/.zsh/completion/_tuist
```

## Bash {#bash}

Если у вас установлен [bash-completion](https://github.com/scop/bash-completion) , вы можете просто скопировать новый скрипт автодополнения в каталог bash-completion:

```bash
tuist --generate-completion-script bash > "$(brew --prefix)/etc/bash_completion.d/_tuist"
```

Без bash-completion вам потребуется подключать скрипт автодополнения напрямую. Сохраните его в каталог, например `~/.bash_completions/`:

```bash
mkdir -p ~/.bash_completions
tuist --generate-completion-script bash > ~/.bash_completions/tuist.bash
```

Затем добавьте следующую строку в `~/.bash_profile` или `~/.bashrc`:

```bash
source ~/.bash_completions/tuist.bash
```

## Fish {#fish}

Если вы используете [fish shell](https://fishshell.com), вы можете скопировать новый скрипт автодополнения в `~/.config/fish/completions/tuist.fish`:

```bash
mkdir -p ~/.config/fish/completions
tuist --generate-completion-script > ~/.config/fish/completions/tuist.fish
```
