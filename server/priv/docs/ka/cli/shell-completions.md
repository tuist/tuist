---
{
  "title": "გარსის ავტოშევსება",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "ისწავლეთ, როგორ მოირგოთ თქვენი გარსი Tuist-ის ბრძანებების ავტომატური შევსებისთვის."
}
---
# გარსის ავტოშევსება {#shell-completions}

თუ გაქვთ Tuist **გლობალურად გაქვთ დაყენებული** (მაგალითად, Homebrew-ით),
შეგიძლიათ დააყენოთ გარსის ავტოშევსება Zsh, Bash და Fish-ისთვის, რათა ავტომატურად შეივსოს ბრძანებები და პარამეტრები.

> [!NOTE]
> **რა არის გლობალური დაყენება**
>
> გლობალური ინსტალაცია არის ინსტალაცია, რომელიც ხელმისაწვდომია თქვენი shell-ის `$PATH` გარემოს ცვლადში. ეს ნიშნავს, რომ შეგიძლიათ გაუშვათ `tuist` ტერმინალის ნებისმიერი დირექტორიიდან. ეს არის Homebrew-ის ნაგულისხმევი ინსტალაციის მეთოდი.


## Zsh {#zsh}

თუ გაქვთ [oh-my-zsh](https://ohmyz.sh/) ინსტალირებული, თქვენ უკვე გაქვთ ავტომატურად ჩატვირთვადი ავტოდასრულების სკრიპტების დირექტორია — `.oh-my-zsh/completions`. დააკოპირეთ თქვენი ახალი ავტოდასრულების სკრიპტი ამ დირექტორიაში ახალ ფაილში, სახელად `_tuist`:

```bash
tuist --generate-completion-script > ~/.oh-my-zsh/completions/_tuist
```

გარეშე `oh-my-zsh`, მოგიწევთ დაამატოთ ავტოდასრულების სკრიპტების ბილიკი თქვენს function path-ში და ჩართოთ ავტოდასრულების სკრიპტების ავტომატური ჩატვირთვა. ჯერ დაამატეთ ეს ხაზები `~/.zshrc`:

```bash
fpath=(~/.zsh/completion $fpath)
autoload -U compinit
compinit
```

შემდეგ, შექმენით დირექტორია მისამართზე `~/.zsh/completion` და დააკოპირეთ ავტოდასრულების სკრიპტი ახალ დირექტორიაში, ისევ ფაილში, სახელად `_tuist`.

```bash
tuist --generate-completion-script > ~/.zsh/completion/_tuist
```

## Bash {#bash}

თუ გაქვთ [bash-completion](https://github.com/scop/bash-completion) ინსტალირებული, შეგიძლიათ უბრალოდ დააკოპიროთ თქვენი ახალი ავტოდასრულების სკრიპტი bash-completion-ის დირექტორიაში:

```bash
tuist --generate-completion-script bash > "$(brew --prefix)/etc/bash_completion.d/_tuist"
```

bash-completion-ის გარეშე, მოგიწევთ ავტოდასრულების სკრიპტის პირდაპირ ჩატვირთვა. შეინახეთ იგი დირექტორიაში, როგორიცაა `~/.bash_completions/`:

```bash
mkdir -p ~/.bash_completions
tuist --generate-completion-script bash > ~/.bash_completions/tuist.bash
```

შემდეგ დაამატეთ შემდეგი ხაზი ფაილში `~/.bash_profile` ან `~/.bashrc`:

```bash
source ~/.bash_completions/tuist.bash
```

## Fish {#fish}

თუ იყენებთ [fish shell](https://fishshell.com), შეგიძლიათ დააკოპიროთ თქვენი ახალი ავტოდასრულების სკრიპტი `~/.config/fish/completions/tuist.fish`:

```bash
mkdir -p ~/.config/fish/completions
tuist --generate-completion-script > ~/.config/fish/completions/tuist.fish
```
