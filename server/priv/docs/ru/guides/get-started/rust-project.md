---
{
  "title": "Проект на Rust",
  "titleTemplate": ":title · Начало работы · Руководства · Tuist",
  "description": "Подключите проект на Rust к Tuist, чтобы отслеживать сборки и тесты, включая doctests, и находить нестабильные тесты."
}
---
# Проект на Rust {#rust-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/rust-project
```

:::

## Предварительные требования

- Проект на Rust, собранный с помощью Cargo.
- CLI Tuist и аккаунт Tuist.

Tuist работает с вашим существующим проектом Cargo. Не нужно добавлять зависимость Rust или изменять процесс сборки проекта.

## Подключение проекта

Установите <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link> и Rust. Создайте или используйте существующий проект через <.localized_link href="/guides/get-started#account-and-project">настройку аккаунта и проекта MCP</.localized_link> с параметром `build_system: "cargo"`; в панели управления **Cargo (Rust)** доступна альтернативная опция. Добавьте полученный handle проекта в корневой `Cargo.toml` рабочего пространства:

```toml
[workspace.metadata.tuist]
project = "account/project"
# url = "https://your-tuist-server.example.com"
```

Cargo игнорирует таблицы `metadata`, поэтому это не влияет на процесс сборки проекта. Для одного крейта без таблицы `[workspace]` используйте `[package.metadata.tuist]`. Таблица принимает те же настройки, что и файл `tuist.toml`, который можно использовать вместо неё, например, если в репозитории есть проекты для других систем сборки. Если существуют оба файла, приоритет имеет `tuist.toml`.

Укажите авторизованный `TUIST_TOKEN` или поддерживаемый идентификатор рабочей нагрузки для запуска без входа через браузер. Аутентификация MCP не аутентифицирует обертку Tuist для Cargo. Для интерактивного использования без предоставления учетных данных можно использовать `tuist auth login`. Используйте ограниченные учетные данные CI вместо личного логина; см. <.localized_link href="/guides/server/authentication#account-tokens">токены аккаунта</.localized_link>. Также можно задать `TUIST_PROJECT` вместо добавления файла конфигурации и `TUIST_URL`, если вы используете собственный сервер.

```sh
tuist cargo build --workspace
tuist cargo check --all-targets
tuist cargo test --workspace
```

Используйте те же аргументы, что вы обычно передаете в Cargo, включая features, toolchains и фильтры тестов. Cargo сохраняет свой стандартный вывод и код завершения, даже если Tuist не может загрузить отчет.

## Продолжайте вводить команды Cargo

С [обертками команд mise](https://mise.jdx.dev/dev-tools/shims.html#command-wrappers) добавьте следующее в `mise.toml`:

```toml
[wrappers.cargo]
command = "tuist"
args = ["cargo"]
```

Выполните `mise reshim` после добавления обертки. После этого можно использовать `cargo build`, `cargo check` и `cargo test` как обычно. Mise будет запускать их через Tuist.

> [!TIP] Агенты для написания кода
> Это полезно при работе с агентами для написания кода: они могут продолжать запускать `cargo build` и `cargo test`, не вспоминая о необходимости добавлять префикс `tuist`.

## Кэш компиляции

`tuist cargo build` автоматически кэширует подходящие компиляции, зависимости и запуски скриптов сборки локально и через удаленный кэш Kura. Никаких дополнительных инструментов или настроек кэша не требуется. Кэш является экспериментальным, проверен на Mac с Apple Silicon и пока не охватывает все компиляции. См. <.localized_link href="/guides/features/cache/rust">Кэш Rust</.localized_link> для получения информации о поддерживаемых компиляциях, аутентификации и проверке повторного использования.

## Аналитика сборок

Откройте **Сборки** в панели управления, чтобы увидеть, сколько времени занимают сборки, и сравнить локальные сборки со сборками в CI. Выберите сборку, чтобы найти крейты, компиляция которых заняла больше всего времени, и проверить её предупреждения и ошибки.

Время компиляции указывается для крейтов, а не для отдельных исходных файлов. См. <.localized_link href="/guides/features/build-insights/rust">Аналитика сборок Rust</.localized_link> для получения дополнительной информации о чтении отчетов о сборке.

## Аналитика тестов

Запускайте тесты как обычно:

```sh
tuist cargo test --workspace
```

Откройте **Тесты** в панели управления, чтобы увидеть пройденные, упавшие и проигнорированные тесты, включая doctests. Cargo сообщает длительность выполнения наборов тестов, но стабильная версия libtest не предоставляет время выполнения отдельных тестов.

Чтобы запустить только doctests:

```sh
tuist cargo test --doc
```

Подробнее см. в разделах <.localized_link href="/guides/features/test-insights/rust">Аналитика тестов Rust</.localized_link> и <.localized_link href="/guides/features/test-insights/flaky-tests/rust">Нестабильные тесты в Rust</.localized_link>.

## Товарные знаки {#trademarks}

Rust и Cargo являются товарными знаками Rust Foundation. Tuist не связан и не одобрен Rust Project или Rust Foundation. Логотип Rust в этих руководствах © Rust Foundation, используется на условиях [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) и отображается одним цветом, соответствующим теме страницы.
