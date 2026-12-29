---
{
  "title": "シェル補完",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Tuistコマンドを自動補完するようにシェルを設定する方法について学びます。"
}
---
# シェル補完 {#shell-completions}

Tuistを **グローバルにインストールしており** （例：Homebrew経由）、
Zsh、Bash、Fish用のシェル補完をインストールして、コマンドとオプションを自動補完できます。

> [!NOTE]
> **グローバルインストールとは**
>
> グローバルインストールとは、シェルの `$PATH` 環境変数にパスが通っているインストールのことです。これにより、 `tuist` ターミナルの任意のディレクトリから実行できます。これはHomebrewでのデフォルトのインストール方法です。


## Zsh {#zsh}

もし [oh-my-zsh](https://ohmyz.sh/) がインストールされている場合、補完スクリプトを自動的に読み込むディレクトリがすでに存在します。 `.oh-my-zsh/completions`。新しい補完スクリプトを、そのディレクトリ内の新しいファイルにコピーします。ファイル名は `_tuist`:

```bash
tuist --generate-completion-script > ~/.oh-my-zsh/completions/_tuist
```

もし `oh-my-zsh`の場合、補完スクリプトのパスを関数パスに追加し、補完スクリプトの自動読み込みを有効にする必要があります。まず、次の行を `~/.zshrc`:

```bash
fpath=(~/.zsh/completion $fpath)
autoload -U compinit
compinit
```

に追加します。次に、 `~/.zsh/completion` にディレクトリを作成し、補完スクリプトを新しいディレクトリにコピーします。再度、ファイル名は `_tuist`.

```bash
tuist --generate-completion-script > ~/.zsh/completion/_tuist
```

## Bash {#bash}

もし [bash-completion](https://github.com/scop/bash-completion) がインストールされている場合、新しい補完スクリプトをbash-completionのディレクトリにコピーするだけです。

```bash
tuist --generate-completion-script bash > "$(brew --prefix)/etc/bash_completion.d/_tuist"
```

bash-completionがない場合、補完スクリプトを直接ソースする必要があります。次のようなディレクトリに書き込みます。 `~/.bash_completions/`:

```bash
mkdir -p ~/.bash_completions
tuist --generate-completion-script bash > ~/.bash_completions/tuist.bash
```

次に、次の行を `~/.bash_profile` または `~/.bashrc`:

```bash
source ~/.bash_completions/tuist.bash
```

## Fish {#fish}

もし [fish shell](https://fishshell.com)を使用している場合、新しい補完スクリプトを `~/.config/fish/completions/tuist.fish`:

```bash
mkdir -p ~/.config/fish/completions
tuist --generate-completion-script > ~/.config/fish/completions/tuist.fish
```
