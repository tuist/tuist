---
{
  "title": "Установка Tuist",
  "titleTemplate": ":title · Руководства · Tuist",
  "description": "Установите интерфейс командной строки Tuist на macOS или Linux с помощью mise или Homebrew и зафиксируйте версию для команд и непрерывной интеграции."
}
---
# Установка Tuist {#install-tuist}

Интерфейс командной строки Tuist работает на **macOS** и **Linux** и подключает ваши проекты Xcode, сгенерированные, Gradle, Bazel и Rust к кэшу, аналитике и инфраструктуре раннеров Tuist. Хотя вы можете собрать Tuist из [исходного кода](https://github.com/tuist/tuist), мы рекомендуем один из приведенных ниже способов установки, чтобы гарантировать корректную и проверяемую установку. Проекты на Elixir используют пакет `tuist_ex` из Hex вместо CLI и не требуют установки интерфейса командной строки.

## Mise {#recommended-mise}

> [!NOTE]
> Если у вас не установлен Mise, сначала изучите [руководство по началу работы](https://mise.jdx.dev/getting-started.html) . Mise является рекомендуемой альтернативой [Homebrew](https://brew.sh) для команд и организаций, которым необходимо обеспечить детерминированные версии инструментов в различных средах.


В отличие от таких инструментов, как Homebrew, которые устанавливают и активируют одну версию инструмента глобально, **Mise фиксирует версию** глобально или в рамках проекта. Выполните `mise use`, чтобы установить и активировать Tuist:

```bash
mise use tuist@x.y.z          # Install and pin tuist-x.y.z in the current project
mise use tuist@latest          # Install and pin the latest tuist in the current project
mise use -g tuist@x.y.z       # Install and pin tuist-x.y.z as the global default
mise use -g tuist@system       # Use the system's tuist as the global default
```

Если вы клонируете проект, в котором версия Tuist уже зафиксирована в `mise.toml`, выполните `mise install` для ее установки.

> [!TIP]
> `tuist@latest` разрешается до последней **стабильной** версии. Tuist также публикует предварительные канареечные сборки и сборки-кандидаты на выпуск; они подключаются только по желанию и никогда не разрешаются через `latest`. См. <.localized_link href="/cli/release/channels">каналы выпуска</.localized_link>, чтобы узнать, как зафиксировать стабильную линейку версий и как подключить предварительные версии.

<details>
<summary>Linux support</summary>

В Linux Tuist доступен исключительно через Mise. Команды, зависящие от Xcode (например, `tuist generate`), недоступны в Linux, но независимые от платформы команды, такие как `tuist inspect bundle`, работают как ожидается.

</details>


## Homebrew (только для macOS) {#recommended-homebrew}

Вы можете установить Tuist с помощью [Homebrew](https://brew.sh) и [наших формул](https://github.com/tuist/homebrew-tuist):

```bash
brew tap tuist/tuist
brew install --formula tuist
brew install --formula tuist@x.y.z
```

> [!TIP]
> **Проверка подлинности бинарных файлов**
>
> Вы можете убедиться, что бинарные файлы вашей установки были собраны нами, выполнив следующую команду, которая проверяет, что team сертификата равен `U6LC622NKF`:
>
> ```bash
> curl -fsSL "https://tuist.dev/verify.sh" | bash
> ```

## HTTP-прокси {#http-proxy}

Если ваша сеть направляет исходящий трафик через HTTP-прокси, см. <.localized_link href="/guides/integrations/http-proxy">руководство по HTTP-прокси</.localized_link>.

## Следующие шаги {#next-steps}

- Следуйте <.localized_link href="/guides/get-started">руководству по началу работы</.localized_link>, чтобы подключить ваш проект к Tuist.
- Изучите [инфраструктуру сборок Tuist для инженерных команд и кодинг-агентов](https://tuist.dev) для более широкого контекста продукта.
