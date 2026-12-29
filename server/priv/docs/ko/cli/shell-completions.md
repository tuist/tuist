---
{
  "title": "셸 자동 완성",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "셸에서 Tuist 명령어를 자동 완성하도록 구성하는 방법을 알아보세요."
}
---
# 셸 자동 완성 {#shell-completions}

Tuist를 **전역에 설치했다면** (예: Homebrew를 통해),
Zsh, Bash, Fish용 셸 자동 완성을 설치하여 명령어와 옵션을 자동 완성할 수 있습니다.

> [!NOTE]
> **전역 설치란?**
>
> 전역 설치는 셸의 `$PATH` 환경 변수에 등록되어 `tuist` 터미널의 모든 디렉터리에서 실행할 수 있음을 의미합니다. 이는 Homebrew의 기본 설치 방법입니다.


## Zsh {#zsh}

만약 [oh-my-zsh](https://ohmyz.sh/) 이 설치되어 있다면, 자동 완성 스크립트가 자동으로 로드되는 디렉터리가 이미 있습니다 — `.oh-my-zsh/completions`. 해당 디렉터리에 다음 이름의 새 파일로 `_tuist`:

```bash
tuist --generate-completion-script > ~/.oh-my-zsh/completions/_tuist
```

만약 `oh-my-zsh`, 자동 완성 스크립트 경로를 함수 경로에 추가하고 자동 완성 스크립트 자동 로드를 켜야 합니다. 먼저 다음 줄을 `~/.zshrc`:

```bash
fpath=(~/.zsh/completion $fpath)
autoload -U compinit
compinit
```

그 다음, 다음 경로에  `~/.zsh/completion` 디렉터리를 생성하고 자동 완성 스크립트를 해당 디렉터리의 다음 이름의 파일로 `_tuist`.

```bash
tuist --generate-completion-script > ~/.zsh/completion/_tuist
```

##  파일로 복사하세요. {#bash}

만약 [만약 ](https://github.com/scop/bash-completion) 이 설치되어 있다면, 새 자동 완성 스크립트를 bash-completion의 디렉터리에 복사하면 됩니다.

```bash
tuist --generate-completion-script bash > "$(brew --prefix)/etc/bash_completion.d/_tuist"
```

bash-completion이 없다면 자동 완성 스크립트를 직접 불러와야 합니다. 다음과 같은 디렉터리에 저장합니다. `~/.bash_completions/`:

```bash
mkdir -p ~/.bash_completions
tuist --generate-completion-script bash > ~/.bash_completions/tuist.bash
```

그 다음 다음 줄을 `~/.bash_profile` 또는 `~/.bashrc`:

```bash
source ~/.bash_completions/tuist.bash
```

##  또는  {#fish}

만약 [만약 ](https://fishshell.com), 새 자동 완성 스크립트를 `~/.config/fish/completions/tuist.fish`:

```bash
mkdir -p ~/.config/fish/completions
tuist --generate-completion-script > ~/.config/fish/completions/tuist.fish
```
