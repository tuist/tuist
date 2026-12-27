---
{
  "title": "Autocompletado de la shell",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Aprende a configurar tu shell para autocompletar comandos de Tuist."
}
---
# Autocompletado de la shell {#shell-completions}

Si tienes Tuist **instalado globalmente** (por ejemplo, mediante Homebrew),
puedes instalar el autocompletado de la shell para Zsh, Bash y Fish para autocompletar comandos y opciones.

> [!NOTE]
> **Qué es una instalación global**
>
> Una instalación global es una instalación disponible en la variable de `$PATH` entorno de tu shell. Esto significa que puedes ejecutar `tuist` desde cualquier directorio en tu terminal. Este es el método de instalación predeterminado para Homebrew.


## Zsh {#zsh}

Si tienes [oh-my-zsh](https://ohmyz.sh/) instalado, ya cuentas con un directorio de scripts de autocompletar de carga automática  `.oh-my-zsh/completions`. Copia tu nuevo script de autocompletar en un archivo nuevo en ese directorio llamado `_tuist`:

```bash
tuist --generate-completion-script > ~/.oh-my-zsh/completions/_tuist
```

Sin `oh-my-zsh`, tendrás que añadir una ruta para los scripts de autocompletar a tu ruta de funciones y activar la carga automática de scripts de autocompletar. Primero, añade estas líneas a `~/.zshrc`:

```bash
fpath=(~/.zsh/completion $fpath)
autoload -U compinit
compinit
```

A continuación, crea un directorio en `~/.zsh/completion` y copia el script de autocompletar en el nuevo directorio, de nuevo en un archivo llamado `_tuist`.

```bash
tuist --generate-completion-script > ~/.zsh/completion/_tuist
```

## Bash {#bash}

Si tienes [bash-completion](https://github.com/scop/bash-completion) instalado, simplemente puedes copiar tu nuevo script de autocompletar al directorio de bash-completion:

```bash
tuist --generate-completion-script bash > "$(brew --prefix)/etc/bash_completion.d/_tuist"
```

Sin bash-completion, tendrás que cargar el script de autocompletar directamente. Escríbelo en un directorio como `~/.bash_completions/`:

```bash
mkdir -p ~/.bash_completions
tuist --generate-completion-script bash > ~/.bash_completions/tuist.bash
```

Luego añade la siguiente línea a `~/.bash_profile` o `~/.bashrc`:

```bash
source ~/.bash_completions/tuist.bash
```

## Fish {#fish}

Si usas [fish shell](https://fishshell.com), puedes copiar tu nuevo script de autocompletar a `~/.config/fish/completions/tuist.fish`:

```bash
mkdir -p ~/.config/fish/completions
tuist --generate-completion-script > ~/.config/fish/completions/tuist.fish
```
