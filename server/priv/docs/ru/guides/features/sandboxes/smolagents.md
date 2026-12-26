---
{
  "title": "smolagents",
  "titleTemplate": ":title · Песочницы · Возможности · Руководства · Tuist",
  "description": "Запускайте код, который пишет smolagents CodeAgent, в песочницах Tuist Sandboxes на Linux или macOS с Xcode с помощью пакета tuist-smolagents."
}
---
# smolagents {#smolagents}

[smolagents](https://huggingface.co/docs/smolagents) — это библиотека агентов от Hugging Face. Ее `CodeAgent` записывает каждое действие в виде Python-кода, а [исполнитель кода](https://huggingface.co/docs/smolagents/tutorials/secure_code_execution) определяет, где этот код выполняется. Пакет `tuist-smolagents` запускает его в <.localized_link href="/guides/features/sandboxes">песочнице</.localized_link> Tuist на Linux или Mac с Xcode, чтобы `CodeAgent` мог собирать и тестировать код для платформ Apple. Модель по-прежнему работает на вашей машине; в песочницу и из нее передаются только код агента и его выходные данные.

## Установка {#install}

```bash
pip install tuist-smolagents
```

Пакету требуется Python 3.10 или новее и `smolagents` 1.25.0 или новее.

## Аутентификация {#authenticate}

Создайте <.localized_link href="/guides/server/authentication#account-tokens">токен учетной записи</.localized_link> с областью действия `account:sandboxes:write` и укажите его вместе с handle вашей учетной записи:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name smolagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

Их также можно передать в коде как `token` и `account_handle`.

## Запуск CodeAgent в песочнице {#agent}

Передайте `TuistExecutor` агенту в качестве его `executor`. Использование агента в качестве менеджера контекста удаляет песочницу после завершения работы агента. Этот агент проверяет инструментарий Swift на Mac:

```python
from smolagents import CodeAgent, InferenceClientModel
from tuist_smolagents import TuistExecutor

executor = TuistExecutor(platform="darwin", additional_imports=["subprocess"])
with CodeAgent(
    model=InferenceClientModel(),
    tools=[],
    executor=executor,
    additional_authorized_imports=["subprocess"],
) as agent:
    agent.run("Which Swift version is installed? Run `xcrun swift --version`.")
```

Песочница сохраняет один Python-процесс для агента, поэтому переменные и импорты переносятся с одного шага на другой, как и в других исполнителях smolagents. Логи каждого шага включают вывод запущенных им процессов, таких как `xcodebuild` или `swift test`, поэтому агент видит ошибки компиляции. Без менеджера контекста вызовите `agent.cleanup()` или `executor.cleanup()`, чтобы удалить песочницу.

`additional_imports` перечисляет пакеты для `pip install` в песочнице. smolagents не передает `additional_authorized_imports` агента в исполнитель, созданный вами вручную, поэтому укажите их в обоих местах. Модули стандартной библиотеки, такие как `subprocess`, пропускаются.

## Выбор Linux или macOS {#platforms}

Песочницы запускаются на Linux, если вы не установите для `platform` значение `darwin`. `create_kwargs` принимает любые другие поля песочницы, такие как время жизни, размер или версия Xcode:

```python
executor = TuistExecutor(
    platform="darwin",
    create_kwargs={"xcode_version": "26.1.1", "lifetime_seconds": 3600},
)
```

См. <.localized_link href="/guides/features/sandboxes#xcode">Выбор Xcode</.localized_link> и <.localized_link href="/guides/features/sandboxes#platforms">Linux и macOS</.localized_link> для получения информации о доступных версиях и размерах. По умолчанию песочница работает два часа; `lifetime_seconds` устанавливает время до одного дня.

Когда все хосты заняты, исполнитель продолжает запрашивать песочницу до пяти минут; `capacity_wait_seconds` изменяет это время ожидания.

## Ограничения {#limits}

Как и другие удаленные исполнители smolagents, `TuistExecutor` не поддерживает управляемых агентов. Значения, возвращаемые агентом, передаются в виде JSON; установите `allow_pickle=True`, чтобы также принимать значения, которые может переносить только pickle, и делайте это только если вы доверяете коду в песочнице, поскольку распаковка pickle может выполнить произвольный код.
