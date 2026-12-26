---
{
  "title": "tuist.toml",
  "titleTemplate": ":title · Справочник · Tuist",
  "description": "Справочник по формату конфигурационного файла tuist.toml."
}
---

# tuist.toml {#tuist-toml}

`tuist.toml` — это конфигурационный файл, не зависящий от системы сборки, и развитие `Tuist.swift`. В отличие от `Tuist.swift`, он не требует Swift, что позволяет использовать его на любой платформе и в любой системе сборки. Он идеально подходит для сред, где Swift недоступен, например, для CI-раннеров на базе Linux, или когда нужно настроить только серверные параметры без полного манифеста `Tuist.swift`.

Tuist ищет `tuist.toml`, поднимаясь по иерархии каталогов от текущего рабочего каталога и останавливаясь на первом совпадении. Это означает, что вы можете поместить его в корень проекта и запускать команды Tuist из любого подкаталога.

## Поддерживаемые ключи {#supported-keys}

| Ключ | Тип | Обязательно | По умолчанию | Описание |
| --- | --- | --- | --- | --- |
| `project` | `String` | Да | — | Полный идентификатор вашего проекта (например, `"tuist/tuist"`). |
| `url` | `String` | Нет | `https://tuist.dev` | URL-адрес сервера Tuist. |

### Сеть {#network}

Таблица `[network]` настраивает исходящие HTTP-соединения Tuist.

| Ключ | Тип | Обязательно | По умолчанию | Описание |
| --- | --- | --- | --- | --- |
| `proxy` | `Boolean` | Нет | `true` | Если `true`, Tuist использует прокси, заданный в `HTTPS_PROXY`/`HTTP_PROXY`, если задан. См. <.localized_link href="/guides/integrations/http-proxy">руководство по HTTP-прокси</.localized_link>. |
| `ca_certificate` | `String` | Нет | — | Путь к набору CA-сертификатов PEM или DER, которым нужно доверять в дополнение к системному корневому хранилищу, например, для self-hosted сервера с собственным CA. Переменная окружения `TUIST_CA_CERTIFICATE` имеет приоритет. См. <.localized_link href="/cli/debugging#trusting-a-custom-ca-certificate">доверие пользовательскому CA-сертификату</.localized_link>. |

### Песочница {#sandbox}

Таблица `[sandbox.macos]` подготавливает <.localized_link href="/guides/features/sandboxes#ready-macs">готовые Mac</.localized_link>, которые агенты создают для репозитория. Tuist читает её из `tuist.toml` в корне ветки по умолчанию репозитория на GitHub или GitLab, поэтому она вступает в силу после слияния.

| Ключ | Тип | Обязательно | По умолчанию | Описание |
| --- | --- | --- | --- | --- |
| `prebuild` | `String` | Нет | — | Исполняемый файл относительно корня репозитория, который сборочный Mac запускает в клоне ветки по умолчанию перед сохранением снимка, с которого загружаются Mac репозитория. |
| `boot` | `String` | Нет | — | Исполняемый файл относительно корня репозитория, который каждый Mac репозитория запускает от имени своего пользователя перед выполнением первой команды после холодной загрузки. |
| `xcode` | `String` | Нет | — | Точная версия <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>, например `"27.2"`, которую Mac и предварительные сборки репозитория используют, если не указана другая. Без неё используется Xcode по умолчанию. |
| `os` | `String` | Нет | — | <.localized_link href="/guides/features/sandboxes#macos-version">Версия macOS</.localized_link>, например `"macos-26"`, которую используют раннеры Mac и пребилды репозитория, если она не задана явно. Если версия не указана, используется macOS, на которой построен образ Xcode. |

Пара значений `xcode` и `os`, которую Tuist не поддерживает, <.localized_link href="/guides/features/sandboxes#repository-toolchain">отклоняется</.localized_link> при создании раннера Mac или пребилда для репозитория. Частота запуска новых пребилдов здесь не задается: так как каждый пребилд оплачивается, расписание выбирается в <.localized_link href="/guides/features/sandboxes#prebuild-schedule">настройках проекта</.localized_link>..

## Пример {#example}

```toml
project = "tuist/tuist"
url = "https://tuist.dev"

[network]
proxy = true
ca_certificate = "/etc/ssl/certs/self-hosted-ca.pem"

[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
boot = "scripts/sandbox-boot"
xcode = "27.2"
os = "macos-26"
```

## Приоритет конфигурации {#configuration-precedence}

Если одна и та же настройка задана в нескольких местах, Tuist определяет её итоговое значение в следующем порядке приоритета (от высшего к низшему):

1. **Флаги CLI**
2. **Переменные окружения**
3. **Tuist.swift**
4. **tuist.toml**
5. **Значения по умолчанию**

