---
{
  "title": "Claude",
  "titleTemplate": ":title · Песочницы · Возможности · Руководства · Tuist",
  "description": "Запускайте сеансы Claude Managed Agents и облачные сеансы Claude Code (claude.ai, настольные и мобильные приложения, а также claude --cloud) в песочницах Tuist на Linux или macOS."
}
---
# Claude {#claude}

Anthropic управляет циклом агента Claude, а *собственная среда* определяет, где выполняются инструменты Claude. Подключите ее к Tuist, и каждый сеанс в ней получит собственную <.localized_link href="/guides/features/sandboxes">песочницу</.localized_link> Tuist на Linux или macOS. Tuist запускает воркеры и раннеры, необходимые этим средам, поэтому вам не нужно ничего хостить самостоятельно.

Существует два типа сред, по одному для каждого продукта Claude:

- **[Claude Managed Agents](#managed-agents)**: сеансы, которые вы запускаете через Claude API или API agent-sessions Tuist. Вы создаете среду (`env_…`) в [Claude Console](https://platform.claude.com/environments), и для каждого сеанса можно выбрать Linux или macOS.
- **[Claude Code](#claude-code)**: облачные сеансы, которые разработчики запускают из claude.ai, настольных и мобильных приложений Claude, а также через `claude --cloud`. Владелец Claude Team или Enterprise создает среды (`ccpool_…`) в настройках администратора claude.ai, по одной для каждой платформы, а разработчики выбирают Linux или macOS, выбирая соответствующую среду.

Оба типа подключаются через API Tuist администратором учетной записи. Авторизуйтесь с помощью `tuist auth login`, затем:

```bash
export TUIST_TOKEN=$(tuist auth token)
```

## Claude Managed Agents {#managed-agents}

### Подключение среды {#managed-agents-connect}

Подключите в разделе **Настройки → Интеграции → Claude**. Форма запрашивает собственную среду и учетные данные, с которыми Tuist начинает сеансы:

1. **Создайте среду.** В Claude Console создайте собственную среду на странице [Среды](https://platform.claude.com/environments) , откройте ее и нажмите **Сгенерировать ключ среды**. Anthropic генерирует ключи среды только в Console.
2. **Выберите учетные данные** с помощью селектора в верхней части формы (см. ниже).
3. **Вставьте ID и ключ среды** и выберите платформу и конфигурацию песочниц среды.

Tuist получает среду по учетным данным перед сохранением, поэтому неверные учетные данные, ID или рабочая область вызовут ошибку в форме. Ключи хранятся в зашифрованном виде и больше не отображаются. В течение минуты Tuist начинает обслуживать сеансы среды. См. раздел <.localized_link href="/guides/features/sandboxes#platforms">Linux и macOS</.localized_link> для информации о конфигурациях.

#### С API-ключом {#managed-agents-connect-api-key}

Это вариант по умолчанию и самый быстрый способ попробовать песочницы. Вставьте API-ключ с ролью разработчика в рабочем пространстве среды. Интеграция помечает среды, использующие API-ключ; прежде чем полагаться на него, подключите среду через федеративную идентификацию, чтобы в Tuist не хранился долговременный ключ.

#### С федеративной идентификацией {#managed-agents-connect-federated}

Tuist проходит аутентификацию с помощью [Федерация идентификаторов рабочей нагрузки](https://platform.claude.com/docs/en/manage-claude/workload-identity-federation), чтобы никогда не передавать ей API-ключ Anthropic. Вам нужна роль администратора в вашей организации Anthropic.

1. **Доверять Tuist.** В форме отображаются URL-адрес издателя и префикс субъекта вашей учетной записи. В консоли Claude Console откройте [Идентификатор рабочей нагрузки](https://platform.claude.com/settings/workload-identity-federation), нажмите **Подключить рабочую нагрузку**, выберите **Custom OIDC**, и введите их с областью видимости `workspace:developer`. Добавьте сервисный аккаунт, созданный мастером, в рабочее пространство среды.
2. **Введите идентификаторы.** Идентификатор организации находится в разделе **Настройки → Организация** , а идентификатор рабочего пространства - в разделе **Настройки → Рабочие пространства**. После завершения действия «Подключить рабочую нагрузку» отображаются идентификаторы сервисного аккаунта и правила федерации, а на странице правила в разделе «Идентификатор рабочей нагрузки» они показываются снова. Никто из них не является секретом. Если Anthropic отклоняет токен Tuist, в разделе консоли [история аутентификации](https://platform.claude.com/settings/workload-identity-federation?tab=history) показывается причина.

#### Работа с API {#managed-agents-connect-api}

Чтобы подключиться из системы автоматизации, создайте среду с собственным хостингом в [Claude Console](https://platform.claude.com/environments), сгенерируйте ее ключ и отправьте оба значения в Tuist:

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "anthropic_environment_id": "env_...",
    "environment_key": "<environment key>"
  }'
```

Чтобы запускать сессии через API Tuist, также отправьте либо четыре идентификатора федерации (см. [Подключение без API-ключа](#managed-agents-federation)) или `anthropic_api_key`. Среда работает в Linux, если вы не передадите `"platform": "darwin"`; `vcpus`, `memory_mb` и `workspace_gb` изменяют параметры ее песочниц, а `xcode_version` - версию [Xcode](#xcode) ее песочниц macOS.

### Запуск сессии {#managed-agents-sessions}

Каждая сессия работает на платформе среды, если только в запросе сессии не указана другая платформа.

**Работа с Claude API**, создайте сессию как обычно, используя идентификатор среды, и установите для `tuist_platform` в метаданных сессии значение `macos` или `linux`:

```bash
curl https://api.anthropic.com/v1/sessions \
  -H "x-api-key: $ANTHROPIC_API_KEY" \
  -H "anthropic-version: 2023-06-01" \
  -H "anthropic-beta: managed-agents-2026-04-01" \
  -H "content-type: application/json" \
  -d '{
    "agent": "agent_...",
    "environment_id": "env_...",
    "metadata": {
      "tuist_platform": "macos",
      "repository_url": "https://github.com/my-org/my-app"
    }
  }'
```

`repository_url` и, при необходимости, `repository_ref` (ветка или коммит) указывают Tuist клонировать публичный репозиторий в песочницу перед первым ходом агента.

**Работа с API agent-sessions Tuist**, Tuist создает агента и сессию за вас, а также клонирует приватные репозитории GitHub, подключенные к вашей учетной записи Tuist:

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-sessions" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "prompt": "Fix the failing snapshot tests",
    "platform": "darwin",
    "repository_url": "https://github.com/my-org/my-app",
    "repository_ref": "main"
  }'
```

Если в учетной записи более одной среды, передайте `agent_environment_id`. Вы можете отслеживать сессию с помощью `GET /agent-sessions/{id}/events`, отвечать с помощью `POST /agent-sessions/{id}/messages` и завершать ее с помощью `POST /agent-sessions/{id}/archive`.

Репозиторий выгружается в `/workspace` в Linux и в `/Users/runner/work` в macOS. Песочница сессии приостанавливается после завершения хода агентом и возобновляет работу при следующем сообщении.

### Выбор Xcode для сессии {#managed-agents-xcode}

Mac сессии загружается до того, как Claude запускает какой-либо инструмент, поэтому Claude не может выбрать свою версию Xcode. Тот, кто создает сессию, выбирает ее так же, как выбирает macOS. Tuist использует первое из следующих установленных значений:

1. `xcode_version` в API agent-sessions Tuist, рядом с `platform`. Если вы укажете версию, которую Tuist не поддерживает, при создании сессии будет получен отказ со списком доступных для выбора версий.
2. `tuist_xcode_version` в метаданных сессии при её создании через Claude API:

   ```json
   "metadata": { "tuist_platform": "macos", "tuist_xcode_version": "26.1.1" }
   ```

3. `xcode_version` среды, если сессия выполняется на платформе этой среды.
4. Xcode по умолчанию.

Для Xcode без указанной платформы запрашивается macOS. Несколько важных моментов:

- **Сессия сохраняет свою версию Xcode.** Песочница загружается один раз, и последующие сообщения или измененные метаданные не перемещают её. Используйте новую сессию для другой версии Xcode.
- **Tuist проверяет метаданные при поступлении первого хода.** Если `tuist_xcode_version` указывает на версию Xcode, которую Tuist не поддерживает, Tuist останавливает этот ход без запуска песочницы и логирует доступные для выбора версии. Используйте API agent-sessions Tuist, чтобы получить ошибку при создании сессии.
- **В среде macOS Tuist ожидает, а не делает предположений.** Если Tuist не может прочитать метаданные новой сессии, он приостанавливает ход и повторяет попытку вместо загрузки Xcode среды.

> [!WARNING]
> Любой, кто может создавать сессии в рабочем пространстве Claude, которому принадлежит среда, может запускать сессии в вашем аккаунте Tuist, а также запрашивать macOS и его версию Xcode через метаданные сессии. Соответственно ограничьте доступ к этому рабочему пространству.

### Подключение без API-ключа {#managed-agents-federation}

Панель управления настраивает это за вас. При работе через API Tuist действует так же: у каждого аккаунта есть собственный издатель OpenID Connect в Tuist, `https://tuist.dev/oidc/accounts/<account id>`, который подписывает краткосрочный токен для каждого вызова Anthropic и обменивает его на токен доступа Anthropic, действующий несколько минут. Правило федерации, доверяющее вашему издателю, никогда не принимает токены, которые Tuist подписывает для других аккаунтов.

- Каждый ответ среды агента включает `federation_issuer_url` и `federation_subject` (`account:123:agent-environment:456`). В мастере Custom OIDC консоли используйте URL издателя и либо этот точный subject, чтобы допустить только эту среду, либо `account:123:*`, чтобы допустить все среды аккаунта. Проверки настройки панели управления используют subject `account:123:setup`, который допускается только этим префиксом. Используйте область `workspace:developer`.
- Отправьте идентификаторы организации, рабочего пространства, сервисного аккаунта и правила как `anthropic_organization_id`, `anthropic_workspace_id`, `anthropic_service_account_id` и `anthropic_federation_rule_id` при создании или через `PATCH /agent-environments/{id}`. Если у среды есть и идентификаторы, и API-ключ, Tuist использует федерацию.

> [!NOTE]
> Anthropic получает ключи издателя по HTTPS на порту 443 с публичного хоста. Если ваш самостоятельно размещенный сервер Tuist недоступен из интернета, выберите **встроенный** источник JWKS в консоли и вставьте набор ключей, который ваш сервер отдает по адресу `<issuer>/jwks.json`. Вставляйте его заново при каждом изменении ключа подписи Tuist, что происходит при изменении `TUIST_SECRET_KEY_TOKENS` сервера (или `TUIST_SECRET_KEY_BASE`, если первый не задан).

## Claude Code {#claude-code}

Облачные сессии Claude Code - это те, которые разработчики запускают из [claude.ai/code](https://claude.ai/code), десктопных и мобильных приложений Claude, а также через `claude --cloud`. Они выбирают, где выполняется сессия, по её среде, поэтому подключите одну среду для каждой платформы, которую хотите предложить.

### Подключение сред {#claude-code-connect}

1. Владелец организации Claude включает **Разрешить самостоятельно размещенные среды** на странице [Облачные среды](https://claude.ai/admin-settings/cloud-environments) администратора. Для этого требуется тариф Team или Enterprise; см. руководство Anthropic [по самостоятельно размещенным средам](https://code.claude.com/docs/en/self-hosted-environments) руководство.
2. На той же странице создайте самостоятельно размещенную среду для каждой платформы с именем, которое будут видеть разработчики, например **Tuist Linux** и **Tuist macOS**. Скопируйте идентификатор `ccpool_…` каждой среды и её ключ среды, который показывается только один раз.
3. Подключите каждую среду к вашему аккаунту Tuist, установив `kind` в значение `claude_code` и указав её платформу:

   ```bash
   curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
     -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
     -d '{
       "kind": "claude_code",
       "platform": "darwin",
       "name": "Tuist macOS",
       "anthropic_environment_id": "ccpool_...",
       "environment_key": "<environment key>"
     }'
   ```

   Повторите с `"platform": "linux"` и идентификатором и ключом другой среды.

Менее чем через минуту среды будут готовы принимать сессии. Неактивная сессия держит свою песочницу запущенной в течение 30 минут, а затем приостанавливает её; следующее сообщение сессии возобновляет работу той же песочницы. Измените время ожидания с помощью `max_idle_seconds` (до 3600).

### Выбор Linux или macOS {#claude-code-choose}

Разработчики выбирают среду, а вместе с ней и платформу, при запуске облачной сессии:

- **claude.ai, настольные и мобильные приложения:** выберите **Tuist Linux** или **Tuist macOS** в средстве выбора среды для новой сессии.
- **Claude Code CLI:** выполните `/remote-env` в `claude` и выберите среду по имени. `claude --cloud "<task>"` затем запустится в ней. Чтобы выбрать среду для одной сессии, передайте её ID: `claude --cloud "<task>" --environment ccpool_...`.
- **Для всей команды или репозитория:** задайте ID среды по умолчанию в Claude Code [настройках](https://code.claude.com/docs/en/settings), например, в `.claude/settings.json` репозитория:

  ```json
  { "remote": { "defaultEnvironmentId": "ccpool_..." } }
  ```

Сессии в этих средах используют лимиты Claude Code вашей организации в обычном режиме, а их песочницы учитываются в вашем аккаунте Tuist.

### Выбор Xcode {#xcode}

Каждая среда macOS загружает одну версию <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>, по умолчанию, если вы не укажете её через `xcode_version`, например `"xcode_version": "26.1.1"`. Чтобы предложить несколько версий, подключите среду для каждой и назовите их соответственно, например **Tuist macOS · Xcode 26.1.1**. Затем разработчики выбирают Xcode, выбирая среду.

Чтобы перевести среду на другую версию Xcode, обновите её:

```bash
curl -X PATCH "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments/<id>" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "xcode_version": "27.0" }'
```

Новые сессии получают новую версию Xcode, а сессии с уже запущенной песочницей сохраняют свою. `null` возвращает значение по умолчанию. То же самое относится к средам Managed Agents, сессии в которых также могут [выбирать свои](#managed-agents-xcode).

### Ускоренный запуск сессий и сборок {#claude-code-caching}

- **Кэш Tuist:** сессии получают `TUIST_URL` и, если в вашем аккаунте есть кэш в той же стойке, `TUIST_CACHE_ENDPOINT`. Tuist CLI и Mix-задачи `tuist_ex` в сессии самостоятельно входят в систему с помощью токена идентификации сессии. См. <.localized_link href="/guides/server/authentication#claude-code-sessions">Сессии Claude Code</.localized_link> в руководстве по аутентификации.
- **Кэшированные рабочие копии:** если приложение Tuist GitHub вашего аккаунта может читать репозиторий сессии, новая сессия стартует из той же кэшированной рабочей копии, которую используют ваши раннеры Tuist, поэтому она загружает только недостающие коммиты вместо полного клонирования. Когда сессия завершается, она возвращает объекты последнего коммита ветки по умолчанию, что поддерживает актуальность кэшированной рабочей копии даже для репозиториев, не запускающих CI в Tuist. Её обновляет только тот коммит, который GitHub сообщает для ветки по умолчанию; собственные ветки сессии этого не делают. Отключите песочницы или удалите приложение, чтобы прекратить это.
- **macOS:** Mac предоставляет общий доступ к сборкам Claude Code для сессий на каждой ВМ, поэтому новой сессии не нужно их скачивать.

## Используйте Mac sidecar из любой сессии Claude Code {#remote-mac}

Сессии Claude Code, работающие в Linux, например облачные сессии в среде, размещенной Anthropic, по-прежнему могут собирать и тестировать код для платформ Apple на песочнице Tuist macOS, используемой в качестве Mac sidecar, как описано в разделе <.localized_link href="/guides/features/sandboxes#coding-agents">Mac sidecar для агентов разработки</.localized_link>. В отличие от **Tuist macOS** , сессия сохраняет свою собственную среду.

В среде **Tuist Linux** не нужно ничего настраивать: Tuist CLI и MCP-сервер Tuist уже установлены и входят в систему с идентификатором сессии.

Для облачных сессий в среде, размещенной Anthropic:

1. Сделайте <.localized_link href="/guides/features/agentic-coding/mcp">MCP-сервер Tuist</.localized_link> доступным для сессий: добавьте `https://tuist.dev/mcp` в качестве коннектора в claude.ai и включите его для сессии, или объявите его в зафиксированном `.mcp.json` репозитория.
2. Установите CLI Tuist в скрипте [настройки окружения](https://code.claude.com/docs/en/cloud-environments#setup-scripts), например, с помощью `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist`.
3. Создайте <.localized_link href="/guides/server/authentication#account-tokens">токен аккаунта</.localized_link> с областью действий `account:sandboxes:write` и добавьте его в [переменные окружения](https://code.claude.com/docs/en/cloud-environments#set-environment-variables) как `TUIST_TOKEN`. Все, кто использует это окружение, смогут его прочитать, поэтому не назначайте ему других областей действий, если им не нужен доступ к вашему кэшу: команды на Mac получают <.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">доступ к кэшу</.localized_link> только в пределах прав токена, поэтому добавьте `ci`, чтобы сборки на Mac могли читать и записывать ваш кэш.
4. Разрешите окружению доступ к Tuist. Стандартный **доверенный** сетевой доступ не включает `tuist.dev`, поэтому выберите **Пользовательский**, , оставьте домены по умолчанию и добавьте `tuist.dev` в **Разрешенные домены**. CLI загружает файлы сессии на Mac через `tuist.dev`, поэтому другие домены не требуются.

На Mac установлен CLI Tuist, который запускает собственную версию проекта, если она закреплена через mise; Tuist 4.218.0 и более поздние версии самостоятельно входят в кэш вашего аккаунта при выполнении каждой команды.

### Готовые Mac {#remote-mac-snapshots}

Зафиксируйте настройку `[sandbox.macos]` в репозитории для <.localized_link href="/guides/features/sandboxes#ready-macs">готовых Mac</.localized_link>, которые работают для любого агента и имеют приоритет. В качестве альтернативы, окружение **Tuist Linux** может подготовить эти Mac заранее. Настройте его скрипт настройки macOS через API (`macos_setup_script` в `PATCH /api/accounts/{account}/sandboxes/agent-environments/{id}`), например:

```bash
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App -destination 'platform=iOS Simulator,name=iPhone 17'
```

Когда Claude создает Mac для репозитория, подключенного к одному из ваших проектов Tuist, `create_sandbox` получает репозиторий, и Mac загружается из снимка этого репозитория для своего Xcode: ветка по умолчанию клонируется в `~/work/<name>`, скрипт уже выполнен там, и продукты сборки на месте. Первая команда `tuist sandbox sync` отправляет только файлы, отличающиеся от этого коммита, поэтому Xcode пересобирает только то, что они изменили. Первый Mac репозитория и Xcode загружаются пустыми, и их снимок собирается на неактивном Mac в течение часа для последующих Mac. Изменение скрипта, Xcode или образа приводит к их пересборке. Снимок сохраняет симуляторы из образа и удаляет те, что были созданы скриптом, и каждый из этих Mac начинает загружать новейший Pro iPhone из образа (iPhone 18 Pro в Xcode 27.2) сразу после запуска, чтобы он был готов к моменту окончания первой сборки; выполните сборку для этого симулятора и в скрипте, чтобы сборки сессии для него использовали снимок.

Claude удаляет Mac после завершения задачи. Mac, оставшийся после выполнения задачи, приостанавливается при простое и удаляется через 30 дней простоя. Созданные таким образом Mac учитываются в вашем аккаунте Tuist наравне с любыми другими песочницами.
