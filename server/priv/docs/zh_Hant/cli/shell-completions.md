---
{
  "title": "Shell 自動補全",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "瞭解如何設定你的 Shell 以自動補全 Tuist 指令。"
}
---
# Shell 自動補全 {#shell-completions}

如果你已安裝 Tuist **全域安裝** （例如透過 Homebrew），
你可以為 Zsh、Bash 和 Fish 安裝 Shell 自動補全腳本，以自動補全指令和選項。

> [!NOTE]
> **何謂全域安裝**
>
> 全域安裝是指可於你 shell 的 `$PATH` 環境變數中使用的安裝方式。這表示你可以執行 `tuist` 自終端機的任何目錄。這是 Homebrew 的預設安裝方式。


## Zsh {#zsh}

如果你已安裝 [oh-my-zsh](https://ohmyz.sh/) ，你已經擁有一個會自動載入補全指令碼的目錄 — `.oh-my-zsh/completions`。請將你的新補全指令碼複製到該目錄中一個名為 `_tuist`:

```bash
tuist --generate-completion-script > ~/.oh-my-zsh/completions/_tuist
```

如果沒有 `oh-my-zsh`，你需要將補全指令碼的路徑新增至你的函式路徑，並開啟補全指令碼的自動載入功能。首先，將以下幾行新增至 `~/.zshrc`:

```bash
fpath=(~/.zsh/completion $fpath)
autoload -U compinit
compinit
```

接下來，在以下位置建立目錄 `~/.zsh/completion` 並將補全指令碼複製到新目錄中，同樣命名為 `_tuist`.

```bash
tuist --generate-completion-script > ~/.zsh/completion/_tuist
```

## Bash {#bash}

如果你已安裝 [bash-completion](https://github.com/scop/bash-completion) ，你可以直接將新的補全指令碼複製到 bash-completion 的目錄：

```bash
tuist --generate-completion-script bash > "$(brew --prefix)/etc/bash_completion.d/_tuist"
```

如果沒有 bash-completion，你需要直接 source 補全指令碼。請將其寫入例如以下目錄 `~/.bash_completions/`:

```bash
mkdir -p ~/.bash_completions
tuist --generate-completion-script bash > ~/.bash_completions/tuist.bash
```

然後將以下行新增至 `~/.bash_profile` 或 `~/.bashrc`:

```bash
source ~/.bash_completions/tuist.bash
```

## Fish {#fish}

如果你使用 [fish shell](https://fishshell.com)，你可以將新的補全指令碼複製到 `~/.config/fish/completions/tuist.fish`:

```bash
mkdir -p ~/.config/fish/completions
tuist --generate-completion-script > ~/.config/fish/completions/tuist.fish
```
