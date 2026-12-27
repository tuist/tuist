---
{
  "title": "Gemini",
  "titleTemplate": ":title · Песочницы · Возможности · Руководства · Tuist",
  "description": "Запускайте управляемых агентов Google Gemini в песочницах Tuist на Linux или macOS с Xcode и симуляторами iOS."
}
---
# Gemini {#gemini}

Google управляет циклом рассуждений и моделью управляемых агентов Gemini, а [собственная среда](https://aistudio.google.com/docs/agent-environment#self-hosted-environments) определяет, где выполняются инструменты оболочки и файлы агента. Подключите собственную среду к Tuist, и каждое взаимодействие с ней будет выполняться в постоянной <.localized_link href="/guides/features/sandboxes">песочнице</.localized_link> Tuist на Linux или macOS, включая Xcode и симуляторы iOS.

Tuist берет на себя запуск опросника панели управления и гостевого воркера:

- **Автоматическая пауза между взаимодействиями.** Tuist опрашивает эндпоинт `environments:leaseInteractions` Google со своей панели управления, возобновляет работу песочницы среды при поступлении взаимодействия и снова приостанавливает ее по завершении цикла. Вы не платите за простаивающую виртуальную машину только для поддержания работы опросника.
- **Никаких долгоживущих ключей внутри песочницы.** Tuist хранит ваш `environment_key` в зашифрованном виде на панели управления и передает гостевому воркеру только короткоживущий `lease_token`, ограниченный рамками одного взаимодействия. Ни ваш `GEMINI_API_KEY`, ни `GEMINI_ENVIRONMENT_KEY` никогда не попадают в виртуальную машину.
- **Linux и macOS.** Запускайте стандартные рабочие нагрузки Linux на микровиртуальных машинах Firecracker или подключайте песочницу macOS с Xcode и симуляторами iOS для сборок и тестов под платформы Apple.

## Подключить среду {#connect}

Подключитесь через **Настройки → Интеграции → Gemini**:

1. Нажмите **Подключить** чтобы открыть диалоговое окно Gemini.
2. Вставьте [ключ API Gemini](https://aistudio.google.com/apikey), выберите **формат песочницы** (Linux или macOS) и нажмите **Подключить**. Tuist использует ключ API один раз для создания среды `self_hosted` через API Google, сохраняет только возвращенный `environment_key` в зашифрованном виде, сразу начинает опрос и никогда не сохраняет ваш ключ API.
3. Скопируйте **идентификатор среды** отображаемый на карточке Gemini.

Если вы предпочитаете не отправлять ключ API Gemini в Tuist, переключите диалоговое окно на **Существующая среда**, создайте среду самостоятельно через Google (`POST https://generativelanguage.googleapis.com/v1beta/environments` с `{"mode": "self_hosted"}`) и вставьте её **идентификатор среды** и **ключ среды**.

### Через API {#connect-api}

Чтобы подключиться из автоматизации, аутентифицируйтесь как администратор аккаунта (`export TUIST_TOKEN=$(tuist auth token)`) и вызовите эндпоинт agent-environments:

```bash
curl -fsSL -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
  -H "Authorization: Bearer $TUIST_TOKEN" \
  -H "Content-Type: application/json" \
  -d "{
    \"kind\": \"gemini_managed_agents\",
    \"gemini_api_key\": \"$GEMINI_API_KEY\",
    \"name\": \"Gemini macOS\",
    \"platform\": \"darwin\",
    \"xcode_version\": \"26.1.1\"
  }"
```

`vcpus`, `memory_mb` и `workspace_gb` настраивают формат песочницы, а `pause_grace_seconds` управляет тем, сколько времени песочница остается активной после завершения взаимодействия перед приостановкой. См. <.localized_link href="/guides/features/sandboxes#platforms">Linux и macOS</.localized_link> для получения информации о поддерживаемых форматах и версиях Xcode.

## Запуск взаимодействий {#run-interactions}

Передайте идентификатор среды в качестве параметра `environment` в [Google GenAI SDK](https://aistudio.google.com/docs/agent-environment) или CLI `gemini-api`.

### Python SDK {#python-sdk}

```python
from google import genai

client = genai.Client(http_options={"api_version": "v1beta"})

# First interaction boots the sandbox and runs tools inside it
interaction = client.interactions.create(
    agent="antigravity-preview-09-2026",
    input="Clone https://github.com/my-org/my-app into the workspace and run the test suite.",
    environment="YOUR_GEMINI_ENVIRONMENT_ID",
)
print(interaction.output_text)

# Follow-up interaction resumes the same sandbox with all files and build caches intact
follow_up = client.interactions.create(
    agent="antigravity-preview-09-2026",
    input="Fix the failing test and re-run it.",
    environment="YOUR_GEMINI_ENVIRONMENT_ID",
    previous_interaction_id=interaction.id,
)
print(follow_up.output_text)
```

### Gemini API CLI {#gemini-cli}

```bash
gemini-api agent run \
  "Create hello.txt and run uname -a in bash." \
  --agent antigravity-preview-09-2026 \
  --body "{\"environment\": \"$GEMINI_ENVIRONMENT_ID\"}"
```

Рабочее пространство агента: `/workspace` в Linux и `/Users/runner/work` в macOS. Каждый встроенный инструмент среды Gemini (`execute_bash`, `view_file`, `write_to_file`, `replace_file_content`, `list_dir`, `grep_search` и `find_by_name`) выполняется внутри песочницы, при этом файловые инструменты ограничены каталогом рабочего пространства.

## Постоянное состояние и жизненный цикл {#lifecycle}

Все взаимодействия с одним идентификатором среды работают в одной сохраняемой песочнице:

1. **Первое взаимодействие:** Tuist запускает песочницу с платформой среды, версией Xcode (для macOS) и конфигурацией ресурсов, поддерживая аренду взаимодействия активной с помощью фоновых сигналов, пока загружается виртуальная машина.
2. **Активный ход:** `sbx-worker` в гостевой среде подключается к Gemini по исходящему HTTPS/WebSocket, используя только кратковременный `lease_token`, выполняет вызовы инструментов и завершает работу по окончании хода.
3. **Приостановка при простое:** По истечении `pause_grace_seconds` (по умолчанию 30 секунд) Tuist приостанавливает работу песочницы, чтобы она перестала потреблять вычислительные ресурсы.
4. **Последующие взаимодействия:** Следующее взаимодействие возобновляет работу приостановленной песочницы с сохранением диска, клонированных репозиториев, установленных пакетов и DerivedData.

## Отключить среду {#disconnect}

Нажмите **Отключить** рядом со средой в разделе **Настройки → Интеграции → Gemini** (или `DELETE /api/accounts/{account_handle}/sandboxes/agent-environments/{id}`), чтобы остановить опрос и удалить сохраненный ключ.
