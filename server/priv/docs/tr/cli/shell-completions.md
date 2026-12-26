---
{
  "title": "Shell tamamlamaları",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Tuist komutlarını otomatik tamamlamak üzere shell'inizi nasıl yapılandıracağınızı öğrenin."
}
---
# Shell tamamlamaları {#shell-completions}

Tuist yüklüyse **global olarak yüklediyseniz** (örneğin Homebrew aracılığıyla),
komutları ve seçenekleri otomatik tamamlamak için Zsh, Bash ve Fish için shell tamamlamalarını yükleyebilirsiniz.

> [!NOTE]
> **Global kurulum nedir**
>
> Genel kurulum, shell'inizin `$PATH` ortam değişkeninde bulunan bir kurulumdur. Bu, şunu çalıştırabileceğiniz anlamına gelir: `tuist` terminalinizdeki herhangi bir dizinden çalıştırabilirsiniz. Bu, Homebrew için varsayılan kurulum yöntemidir.


## Zsh {#zsh}

Eğer [oh-my-zsh](https://ohmyz.sh/) kuruluysa, otomatik yüklenen tamamlama betikleri için bir dizine zaten sahipsiniz — `.oh-my-zsh/completions`. Yeni tamamlama betiğinizi, o dizinde şu adla yeni bir dosyaya kopyalayın: `_tuist`:

```bash
tuist --generate-completion-script > ~/.oh-my-zsh/completions/_tuist
```

Olmadan `oh-my-zsh`, tamamlama betikleri için bir yolu işlev yolunuza eklemeniz ve tamamlama betiği otomatik yüklemeyi etkinleştirmeniz gerekir. İlk olarak, şu satırları şuraya ekleyin: `~/.zshrc`:

```bash
fpath=(~/.zsh/completion $fpath)
autoload -U compinit
compinit
```

Ardından, şu konumda bir dizin oluşturun `~/.zsh/completion` ve tamamlama betiğini yeni dizine, yine şu adlı bir dosyaya kopyalayın: `_tuist`.

```bash
tuist --generate-completion-script > ~/.zsh/completion/_tuist
```

##  konumunda bir dizin oluşturun ve tamamlama betiğini yeni dizine, yine  {#bash}

Eğer [Eğer ](https://github.com/scop/bash-completion) kuruluysa, yeni tamamlama betiğinizi doğrudan bash-completion dizinine kopyalayabilirsiniz:

```bash
tuist --generate-completion-script bash > "$(brew --prefix)/etc/bash_completion.d/_tuist"
```

bash-completion olmadan, tamamlama betiğini doğrudan source komutuyla yüklemeniz gerekir. Betiği şunun gibi bir dizine yazın: `~/.bash_completions/`:

```bash
mkdir -p ~/.bash_completions
tuist --generate-completion-script bash > ~/.bash_completions/tuist.bash
```

Ardından aşağıdaki satırı şuraya ekleyin: `~/.bash_profile` veya `~/.bashrc`:

```bash
source ~/.bash_completions/tuist.bash
```

##  veya  {#fish}

Eğer [Eğer ](https://fishshell.com), kullanıyorsanız yeni tamamlama betiğinizi şuraya kopyalayabilirsiniz: `~/.config/fish/completions/tuist.fish`:

```bash
mkdir -p ~/.config/fish/completions
tuist --generate-completion-script > ~/.config/fish/completions/tuist.fish
```
