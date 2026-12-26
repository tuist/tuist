---
{
  "title": "Shell 自動補全",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "了解如何設定你嘅 Shell 嚟自動補全 Tuist 指令。"
}
---
# Shell 自動補全 {#shell-completions}

如果你已安裝 Tuist **全域安裝** (例如透過 Homebrew)，
你可以為 Zsh、Bash 同 Fish 安裝 Shell 自動補全，以便自動補全指令同選項。

> [注意]
> **咩係全域安裝**
>
> 全域安裝係指可以喺你 shell 嘅 `$PATH` 環境變數中可用嘅安裝。呢個代表你可以從終端機嘅任何目錄 `tuist` 執行。呢個係 Homebrew 嘅預設安裝方式。


## Zsh {#zsh}

如果你已安裝 [oh-my-zsh](https://ohmyz.sh/) ，你已經有一個自動載入補齊指令碼嘅目錄 — `.oh-my-zsh/completions`。將你新嘅補齊指令碼複製到該目錄中一個名為 `_tuist`:

```bash
tuist --generate-completion-script > ~/.oh-my-zsh/completions/_tuist
```

如果冇 `oh-my-zsh`，你需要將補齊指令碼嘅路徑加入到你嘅 function path，並開啟自動載入補齊指令碼功能。首先，將以下幾行加入 `~/.zshrc`:

```bash
fpath=(~/.zsh/completion $fpath)
autoload -U compinit
compinit
```

接下來，喺 `~/.zsh/completion` 建立一個目錄，並將補齊指令碼複製到新目錄中，同樣命名為 `_tuist`.

```bash
tuist --generate-completion-script > ~/.zsh/completion/_tuist
```

## Bash {#bash}

如果你已安裝 [bash-completion](https://github.com/scop/bash-completion) ，你可以直接將新嘅補齊指令碼複製到 bash-completion 嘅目錄：

```bash
tuist --generate-completion-script bash > "$(brew --prefix)/etc/bash_completion.d/_tuist"
```

如果冇 bash-completion，你需要直接 source 補齊指令碼。將佢寫入例如以下目錄： `~/.bash_completions/`:

```bash
mkdir -p ~/.bash_completions
tuist --generate-completion-script bash > ~/.bash_completions/tuist.bash
```

然後將以下行加入 `~/.bash_profile` 或 `~/.bashrc`:

```bash
source ~/.bash_completions/tuist.bash
```

## Fish {#fish}

如果你使用 [fish shell](https://fishshell.com)，你可以將新嘅補齊指令碼複製到 `~/.config/fish/completions/tuist.fish`:

```bash
mkdir -p ~/.config/fish/completions
tuist --generate-completion-script > ~/.config/fish/completions/tuist.fish
```
