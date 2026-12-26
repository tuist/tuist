---
{
  "title": "Кэш",
  "titleTemplate": ":title · Возможности · Руководства · Tuist",
  "description": "Оптимизируйте время сборки с помощью кэша Tuist для Xcode, Gradle, Bazel, Elixir, Rust и Struo."
}
---
# Кэш {#cache}

Артефакты сборки не передаются между окружениями, из-за чего приходится снова и снова компилировать один и тот же код. Функция кэширования Tuist позволяет удаленно обмениваться артефактами, чтобы ваша команда и CI собирали проекты быстрее, не пересобирая уже скомпилированное. О том, как работают локальные и удаленные кэши сборок в различных системах сборки и что представляют собой собственные кэши Xcode, см. <.localized_link href="/references/concepts/build-cache">Что такое кэш сборки?</.localized_link>. Чтобы понять, почему сборки выполняются медленно, прежде чем выбирать кэш, см. [Медленные сборки](https://tuist.dev/solutions/slow-builds).

Чтобы получать уведомления при снижении процента попаданий в кэш, настройте <.localized_link href="/guides/features/automations#project-regressions">автоматизацию процента попаданий в кэш</.localized_link>.

Изучите рабочий процесс кэширования, который подходит для вашей модели проекта или развертывания:

<.home_cards>
  <.home_card
    title="Module cache"
    details="Cache individual modules as binaries for projects using Tuist's generated projects. Requires Tuist project generation."
    link="/guides/features/cache/module-cache"
/>
  <.home_card
    title="Xcode cache"
    details="Share Xcode compilation artifacts across environments. Works with any Xcode project, no project generation required."
    link="/guides/features/cache/xcode-cache"
/>
  <.home_card
    title="Gradle cache"
    details="Share Gradle build cache artifacts remotely. Includes build insights for performance visibility."
    link="/guides/features/cache/gradle-cache"
/>
  <.home_card
    title="Bazel cache"
    details="Point Bazel at Tuist's Remote Execution API cache to share action outputs across your team and CI."
    link="/guides/features/cache/bazel-cache"
/>
  <.home_card
    title="Elixir cache"
    details="Enable caching for supported Elixir dependencies and keep using Mix. Inspect cache hits and transfers in the dashboard."
    link="/guides/features/cache/elixir"
/>
  <.home_card
    title="Rust cache (experimental)"
    details="Reuse supported Rust compilation outputs and build-script runs locally and through Kura. Learn how to enable caching and inspect cache activity."
    supported_for="rust"
    link="/guides/features/cache/rust"
/>
  <.home_card
    title="Struo cache"
    details="Share cached script and graph action results across developer machines and CI with Struo's native Tuist provider."
    link="/guides/features/cache/struo"
/>
  <.home_card
    title="Self-hosting"
    details="Run cache nodes close to CI, offices, or regional compute and connect them to hosted or self-hosted Tuist."
    link="/guides/features/cache/self-hosting"
/>
</.home_cards>

> [!TIP]
> **Максимальная скорость на Tuist Runners**
>
> На <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>, кэш размещается в закрытой сети раннера и используется совместно с тем же кэшем, что и на машинах разработчиков, поэтому задачи CI сразу получают попадания в кэш, и не нужно отдельно прогревать кэш для CI.


## Ограничение загрузок только для CI {#restrict-uploads-to-ci}

Администраторы аккаунта могут дать разработчикам доступ только для чтения, разрешив CI загружать артефакты кэша. Откройте в настройках аккаунта **Кэш**  в Tuist и установите для параметра **Доступ на загрузку в кэш**  значение **Только токены CI и аккаунта**. После этого участники, авторизованные через сессии входа, по-прежнему смогут скачивать данные из кэша, но для загрузок потребуется аутентификация CI OIDC или токен аккаунта с правами на запись в кэш, такими как `project:cache:write`  или `ci`.

Используйте эту настройку, если CI является доверенным источником кэша, а локальные машины должны только потреблять кэш. Эта настройка влияет исключительно на авторизацию загрузок в кэш.
