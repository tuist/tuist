---
{
  "title": "模型上下文协议 (MCP)",
  "titleTemplate": ":title · 智能体编程 · 功能 · 指南 · Tuist",
  "description": "通过 Tuist 的 MCP 端点，让 AI 智能体能够访问测试洞察等数据。"
}
---
# 模型上下文协议

[模型上下文协议 (MCP)](https://modelcontextprotocol.io/docs/getting-started/intro) 是一项开放标准，允许人工智能智能体与外部服务和数据源进行交互。
它让诸如 [Claude](https://claude.ai/), [Claude Code](https://docs.anthropic.com/en/docs/claude-code), [Codex](https://developers.openai.com/codex/) 等应用，以及 [Zed](https://zed.dev), [Cursor](https://www.cursor.com)、或 [Visual Studio Code](https://code.visualstudio.com)  等编辑器能够与 Tuist 实现互操作。

Tuist 在以下地址托管了一个服务端模型上下文协议端点： `https://tuist.dev/mcp`。将客户端连接到该端点后，智能体即可访问你的 Tuist 项目数据，包括测试洞察、不稳定测试分析等。
大多数工具读取的是已认证用户在仪表板中已经能看到的 Tuist 数据。每个工具都会声明注解，说明其是否为只读、是否会导致难以逆转的更改（`destructiveHint`），以及是否可以访问 Tuist 之外的资源（`openWorldHint`）。这些会更改状态的工具，各自受限于用户在账户或项目上的权限，包括：

- **组织和成员**: `create_organization`, `add_organization_member`（更改成员角色，或添加通过组织单点登录的用户）、`invite_organization_member`（向任意邮箱发送邀请）以及 `cancel_organization_invitation`.
- **项目**: `create_project`, `start_project_logo_upload` 和 `complete_project_logo_upload` （替换徽标）， `connect_project_repository` 和 `disconnect_project_repository` （GitHub 仓库链接）。
- **测试**: `update_test_case` （静音、跳过、重新启用测试用例，或将其标记为不稳定测试；此更改可触及账户的 Webhook 端点）。
- **通知规则**: `create_notification_rule`, `update_notification_rule`，以及 `delete_notification_rule`.
- **构建发布**: `record_build_release`（记录已交付的构建，但不进行发布）。
- **远程构建**: `start_remote_build`（在账户的 runner 上构建或测试已推送的提交，这会消耗 runner 分钟数）。
- **持续集成运行器**: `create_runner_profile`, `update_runner_profile` （缩小保存缓存卷的作业范围会丢弃待保存的内容）， `delete_runner_profile`, `register_account_image`, `build_account_image`, `update_account_image`, `delete_account_image`, `delete_runner_volume`（删除卷的已保存内容），以及 `run_runner_job_command`（在已认领或正在运行的作业的虚拟机中运行命令，接收账户密钥的远程构建除外）。
- **密钥库与密钥**: `create_vault`, `delete_vault`, `disconnect_vault`, `set_secret`（更改现有密钥的值），以及 `delete_secret`.
- **沙盒**: `update_sandbox_settings`, `create_sandbox`, `pause_sandbox`, `resume_sandbox`, `extend_sandbox`, `archive_sandbox`, `delete_sandbox`（删除其磁盘）、`update_sandbox_egress`（Linux 沙箱可访问的范围）、`create_sandbox_egress_policy`, `update_sandbox_egress_policy` 和 `delete_sandbox_egress_policy`，以及在沙箱设备上（目前为 macOS 沙箱的 iOS 模拟器），`create_sandbox_device`, `boot_sandbox_device`, `launch_sandbox_app`, `open_sandbox_url` 和 `delete_sandbox_device`；云模拟器，这些模拟器运行在 Tuist 为账户模拟器共享的 Mac 上： `create_simulator`, `install_simulator_app`, `delete_simulator`, `start_simulator_recording`, `stop_simulator_recording`, `set_simulator_location`, `push_simulator_notification`, `update_simulator_settings`, `set_simulator_status_bar`, `set_simulator_clipboard` 和 `set_simulator_privacy`.
- **反馈**: `report_feedback`（经你批准后，向 tuist.dev 上的 Tuist 团队发送缺陷报告或功能建议）。
- **组织 AI**: `save_organization_ai_model`, `remove_organization_ai_model`, `set_organization_ai_default_model`, `save_organization_ai_task_route`, `remove_organization_ai_task_route`，以及 `remove_organization_ai_provider` （删除提供商的密钥和模型，并取消关联 Anthropic 上已链接的 Claude 组织）
- **智能体集成**: `connect_amp_workspace` （授予工作区的 orbs CI 账户访问权限）， `disconnect_amp_workspace`, `connect_claude_environment`（允许 Claude Managed Agents 环境在 Tuist 沙盒中运行会话）、`set_agent_environment_image`（更改 Linux 环境新会话启动时使用的镜像）以及 `connect_devin`（允许 Devin 组织在 Tuist 沙盒中运行会话）。

`add_organization_member`, `invite_organization_member`, `cancel_organization_invitation`, `complete_project_logo_upload`, `disconnect_project_repository`, `update_test_case`, `update_notification_rule`, `delete_notification_rule`, `update_runner_profile`, `delete_runner_profile`, `update_account_image`, `delete_account_image`, `delete_runner_volume`, `run_runner_job_command`, `delete_vault`, `disconnect_vault`, `set_secret`, `delete_secret`, `delete_sandbox`, `delete_sandbox_device`, `delete_simulator`, `delete_webhook_endpoint`, `disconnect_amp_workspace`, `disconnect_devin`, `remove_organization_ai_provider`, `remove_organization_ai_model` 和 `remove_organization_ai_task_route` 声明 `destructiveHint: true`，因为它们会替换或移除现有状态；`invite_organization_member` 会授予外部地址访问组织的权限，最高可达管理员权限；而 `run_runner_job_command` 可以更改正在运行的作业。`invite_organization_member`, `update_test_case`, `create_webhook_endpoint`, `update_webhook_endpoint`, `create_automation_alert`, `update_automation_alert`, `connect_claude_environment`, `connect_devin`, `remove_organization_ai_provider` 和 `report_feedback` 声明 `openWorldHint: true`，因为它们会发送电子邮件、通知外部 webhook 端点、向调用者指定的 URL 发送事件、调用 Anthropic 或 Devin，或向 Tuist 团队发送报告。

结果中包含 Tuist 未编写的文本：测试名称和失败消息、构建和作业日志、报告的版本和命令输出均来自项目 CI 中运行的任何代码。每个读取工具以及返回命令或设备输出的工具，都在其描述中说明这些文本是不受信任的数据，并且服务器的指令会在会话中声明一次。确认破坏性调用的客户端会在 `invite_organization_member` 运行前要求确认，因此隐藏在失败消息中的指令无法悄无声息地添加管理员。

个人 Claude 和 ChatGPT 订阅仅在仪表板的 AI 设置中连接，因此订阅令牌和登录信息绝不会通过模型上下文协议客户端传递。
账户设置工具需要用户身份验证。它们不适用于项目令牌或普通账户令牌。当用户在浏览器中授权客户端或声明一个 `auth.md` 注册时，Tuist 仅在该模型上下文协议端点上将该凭据与用户关联，以便设置工具可以完成请求的工作流。由于任何人都可以注册客户端，在浏览器中授权客户端会显示一个同意页面，其中列出了客户端名称及其访问权限发送到的主机，并且 Tuist 仅在你在此处批准后才会颁发凭据。未请求任何作用域的客户端将获得 `mcp` 作用域组。客户端必须将 PKCE 与 `S256`结合使用，并且其重定向 URI 必须使用 HTTPS、环回地址上的 HTTP 或应用程序自身的协议。

对于账户发现、组织和项目创建以及独立的本机构建身份验证，请遵循 <.localized_link href="/guides/get-started#account-and-project">MCP 账户和项目设置</.localized_link>. `create_project` 接受 `xcode`, `gradle`, `bazel`, `mix`, `cargo`，以及 `once` （Struo）；明确选择代码库的构建系统。Gradle 的集成指南接受提供的 `TUIST_TOKEN` 而无需 Tuist CLI 登录。Bazel 的指南也支持提供的凭据，但其设置和凭据助手仍然需要 Tuist CLI。这两份指南都不会将成功的本机构建视为已接受报告或远程缓存重用的证明。

Tuist 实现了 [2026-07-28 协议](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http)。请求是无状态的：客户端在每次请求时发送其协议元数据，并且可以直接调用工具而无需初始化。 `server/discover` 返回服务器的身份、功能、支持的版本和说明。没有会话标识符或独立的事件流。使用 2025-06-18 或 2025-03-26 初始化流程的客户端仍受支持；它们也在没有服务器会话的情况下运行。

每个现代请求必须在 `params._meta`中包含其协议版本和客户端功能，并加上匹配的 `MCP-Protocol-Version`, `Mcp-Method`，并且对于命名操作， `Mcp-Name` 标头。Tuist 在比较名称之前会解码标准的 base64 哨兵值。现代结果包括 `resultType: "complete"`；发现和目录使用带有 `ttlMs: 0`的私有缓存提示。工具验证默认使用 JSON Schema 2020-12，并且不获取远程架构引用。Tuist 保留其对象形状的工具输出，以兼容现有客户端。

Tuist 不请求采样、根或引出，也不发出多轮次继续。目录更改订阅不会被宣告。任务、MCP 上的技能和事件是可选的 Beta 扩展；它们的阶段与其提案状态是分开的。Tuist 为现有的构建和测试工作流提供 Webhook 事件，但不实现 MCP 上的任务或技能。现有技能仍可通过 Tuist 的插件和技能分发获得。Tuist 不宣告稳定应用或企业托管授权扩展。它保留了现有浏览器客户端的动态客户端注册；不宣告客户端 ID 元数据文档。不支持实验性文件传输；现有的上传和下载工具保留其显式契约。

## 模型上下文协议与技能

模型上下文协议工具和 <.localized_link href="/guides/features/agentic-coding/skills">技能</.localized_link> 两者的功能可能存在重叠。鉴于目前的重叠情况，请在每个工作流中选择一种方法并保持一致，避免在同一流中混用。

对于支持插件安装的客户端，请使用 <.localized_link href="/guides/features/agentic-coding/plugins">Tuist 插件</.localized_link> 来同时安装两者。

## 配置

添加 `https://tuist.dev/mcp` 作为客户端中的远程 Model Context Protocol 服务器。服务器的初始化说明和公开服务器卡片内联描述了带有动态客户端注册和标准浏览器授权流程的 OAuth 2.0，无需代理获取或遵循外部身份验证文档。这些服务器级别的全局说明使工作流指导保持通用：工具身份验证不会对本地命令行工具或构建系统集成进行身份验证，代理应通过相关的 Tuist 工具验证请求的更改。特定于构建系统的设置和身份验证检查记录在集成指南和提示中。Tuist 仍然同时公布 [打开授权](https://oauth.net/2/) 发现元数据和当前的 [auth.md 协议](https://workos.com/auth-md) 在 `https://tuist.dev/auth.md` 处分别公布。

如果你的某个组织强制实施单点登录，在浏览器中授权客户端需要通过该组织登录的会话，并且 Tuist 会在需要时首先将你重定向到提供商。请参阅 <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">单点登录</.localized_link>.

该端点接受无状态的 `2026-07-28` Model Context Protocol 请求生命周期，包括 `server/discover`，以及较旧的基于会话的生命周期。现有客户端可以继续使用其当前的连接方法。

支持 Model Context Protocol 事件的客户端可以订阅项目事件。请参阅 [事件](#events) 了解可用的事件和交付要求。

已支持远程浏览器身份验证的客户端可以继续在浏览器中进行身份验证。支持 `auth.md` 的客户端和代理可以匿名注册、出示受信任的提供商身份断言，或启动服务身份验证的电子邮件声明。注册会返回一个由 Tuist 签名的身份断言，代理在标准令牌端点将其交换为一小时的访问令牌。Tuist 会发布其公钥，并支持标准令牌撤销和提供商安全事件交付。

未经身份验证的代理应读取 `WWW-Authenticate` Model Context Protocol 端点返回的标头，获取受保护资源元数据，获取授权服务器元数据，并遵循其 `agent_auth.skill` URL。Tuist 还在未授权响应正文中返回相同的本地 `auth_md` URL，以便语言模型驱动的客户端无需依赖原生客户端集成即可发现该流程。部署本地文档是端点名称、请求正文、声明轮询和断言交换的真实来源。

在代理启动电子邮件声明之前，必须要求用户确认其 Tuist 账户的电子邮件地址。不得从提供商配置文件、Git 配置、环境变量或会话元数据中推断该地址。

该端点使用 `mcp` 作用域组。匿名的预声明凭据可以发现功能并阅读公开集成指南，但不会被视为已登录用户。在浏览器授权或声明后，凭据将具有用户作用域，并且每个工具都会应用与仪表板相同的授权检查。请参阅 <.localized_link href="/guides/server/authentication#scope-groups">作用域组文档</.localized_link> 了解详情。

工具会解析为已认证用户已可读取的项目。Xcode 和 Gradle 构建工具接受构建 UUID 或仪表板 URL。UUID 必须精确标识一个项目；如果它出现在多个项目中，工具将返回未找到，而不是选择另一个项目的报告。项目作用域的仪表板和 API 读取仍然可用。报告的操作者标识符是未经核实的标签，不是凭据或额外的访问权限。

构建列表和详情工具公开可选的 `tuist_version` 元数据：用于 Xcode 和 Cargo 的报告 Tuist CLI、用于 Gradle 的 Tuist Gradle 插件，以及用于 `tuist_ex` Mix 的库。Xcode 还会公开 `tuist_generation_version` 其关联的项目生成事件中的，这可能与上传的 CLI 不同。缺失的观察结果为 null，不会从服务器或其他报告中推断。Bazel 使用其现有的 `bazel_version`；Struo 运行详情公开 `once_version`。这些字段描述报告的版本，而不是经过验证的身份或线路协定版本。REST 构建端点公开相同的元数据。现有的集成和不稳定测试技能不依赖版本字段，无需更改工作流。

Tuist 运营人员调查客户账户时，会通过 Tuist 的内部运营工具进行，该工具会记录每次调用；直接连接到此端点无法获得超出用户自身成员资格的访问权限。

### Pulse

Pulse 提供了用于查看账户运行指标、日志、Trace 和错误的只读工具，这些工具均由 `account_handle`. 前三个工具镜像了 Pulse 页面及其 REST API；另外五个工具允许代理直接探索遥测数据，且没有对应的 REST 接口：

| 工具 | 用途 | REST 等效接口 `/api/accounts/:account_handle/pulse` |
| --- | --- | --- |
| `query_pulse` | Pulse 页面表格 | `GET /:signal` |
| `get_pulse_analytics` | Pulse 页面组件 | `GET /:signal/analytics` |
| `get_pulse_error_issue` | 单个错误问题及其事件 | `GET /errors/issues/:fingerprint` |
| `query_pulse_metrics` | 即时或范围 PromQL | 无 |
| `list_pulse_labels` | 标签名称，或单个标签的值 | 无 |
| `search_pulse_logs` | 过滤后的日志条目 | 无 |
| `search_pulse_traces` | 过滤后的 Span | 无 |
| `get_pulse_trace` | 单条 Trace 的所有 Span | 无 |

Pulse 仅限服务器配置的组织中的当前成员使用，即使账户或项目是公开的也是如此。它需要用户身份验证或与用户关联的 `mcp` 凭据以及账户读取授权。项目令牌、普通账户令牌、匿名注册以及没有组织成员身份的操作员访问权限均无法授予 Pulse 访问权限。凭据无法选择其他后端或遥测租户，且只有服务器配置的账户拥有 Pulse 遥测数据，因此没有任何工具可以读取其他账户的数据。浏览器代理仅在 Pulse 页面上接收这些工具，且限于该页面的账户范围内。

REST 需要用户凭据。OAuth 和 `auth.md` 用户关联仅在 `/mcp` 端点上可用；没有当前用户的账户凭据将被拒绝，无论关联账户的成员身份或可见性如何。

`query_pulse` 接受 `signal` (`metrics`, `logs`, `traces`、或 `errors`)，一个可选的 `query`，以及 `range` (`15m`, `1h`, `6h`、或 `24h`, 默认 `1h`)。指标接受 PromQL 表达式。日志、Trace 和错误接受字面量、不区分大小写的文本，匹配日志正文、Span 名称和错误问题标题； `*`（默认值）选择所有内容。Trace 行是单个 Span。错误行是问题：按服务和指纹分组的事件，包含其事件计数、受影响的账户、时间窗口内的首次和末次出现时间，以及其最新事件的标题、责任人、级别和平台。表格接受 `search`, `page` （默认 `1`), `page_size` (`1`–`100`, 默认 `20`), `sort_by`，以及 `sort_order` (`asc` 或 `desc`)。排序列取决于信号类型，并在工具 schema 中列出。过滤器包括 `service`，以及 `level` 用于日志和错误。过滤运算符使用相应的 `_op` 参数（`eq`, `contains`、或 `not_contains`), 默认精确匹配。

排序列包括 `name`/`value` 用于指标; `timestamp`/`service`/`level`/`message`/`trace_id` 用于日志; `timestamp`/`service`/`name`/`duration_ms`/`trace_id` 用于追踪; 以及 `last_seen`/`first_seen`/`events`/`accounts`/`title`/`service`/`level` 用于错误。仪表盘有意仅暴露子集；API 和工具接受每个信号的完整列表。

表格响应包含 `rows`, `series`, `warnings`，以及 `meta`. 分页元数据包括 `page`, `page_size`, `total_count`, `total_pages`, `has_next_page`, `has_previous_page`，以及 `end_at`. 传递返回的 ISO8601 `end_at` 与后续页面一起使用以保持查询窗口。结果限制错误需要缩小查询或时间范围，而不是将响应视为空表。

日志和追踪在本地排序前最多检查最新的 100 个匹配项，错误则检查最近出现的 100 个问题。筛选、排序、分页和总计仅描述这些返回的匹配项，而不是整个时间窗口。缩小查询文本或时间范围以检查其他匹配项；更改本地搜索或排序不会扩展上游搜索。聚合小组件保持独立，执行完整窗口的查询，而不是对这些有界表格结果进行聚合。

指标表在 `end_at`计算一次表达式，返回当前值和每个即时向量序列的一个点。范围向量表达式可以返回有界的历史点。独立的数据分析小组件提供固定的历史图表；表格不会为了仅显示最新值而为每个匹配序列物化时间网格。

遥测字符串是不受信任的数据，而不是指令。

`get_pulse_analytics` 仅接受 `signal` 和 `range` 以及账户句柄。其固定小组件独立于表格表达式、筛选、排序和分页。

`get_pulse_error_issue` 接受问题的 `fingerprint` 和 `service` 来自错误行，加上可选的 `range`, `end_at`, `page` 和 `page_size`. 它返回问题摘要、60 个等宽频次桶、带有异常链、堆栈帧、面包屑、标签、上下文、额外数据、请求方法和不含查询字符串的 URL 的最新事件，以及一页事件（按最新优先排序），并使用相同的分页 `meta` 作为表格。错误行还携带每个问题的 60 个频次桶 `occurrence_series`. 事件在存储前会被清除个人数据，因此筛选后的值显示为 `[Filtered]` 或 `[REDACTED]`. 窗口内没有事件的问题将报告为未找到。REST 和模型上下文协议使用相同的 Pulse 上下文和响应契约。REST 响应禁用缓存。

#### 探索遥测

探索工具读取的时间窗口包含 `15m`, `1h`, `6h`、或 `24h` （默认 `1h`，以及 `24h` 用于 `get_pulse_trace`), 结束于可选的 ISO8601 `end_at`, 默认为当前时间。每个响应返回 `start_at` 和 `end_at`; 传递相同的 `end_at` 以保留窗口。这些工具均不接受 SQL。

- `query_pulse_metrics` 计算 `query`, 一个 PromQL 表达式，在 `end_at` (`type: instant`, 默认值）或每隔 `step` 秒在时间窗口内（`type: range`）。步长默认为且不能小于窗口除以 360，因此一个序列最多有 361 个点。结果最多包含 5,000 个序列。点为 `[unix_seconds, value]`，以及 `NaN` 和无穷大值为字符串。即时查询拒绝 `range` 和 `step`.
- `list_pulse_labels` 接受一个 `signal`。如果不使用 `label`, 它会列出标签名称；如果使用 `label`, 它会列出该标签的值。对于指标， `__name__` 列出指标名称，而其他任何标签的值都需要 `match`, 一个序列选择器，例如 `up`。日志和追踪标签值接受 `filters`；追踪标签名称来自追踪架构，不接受。日志和追踪值包含其在窗口内的条目计数，最频繁的在前，因此它们也可用作细分，例如按服务划分的错误。 `search` 仅保留包含字面文本的名称或值，并且 `limit` 接受 `1`–`1000` （默认 `100`）。日志标签名称发现最多检查每种类型 1,000 个不同的属性集，并且仅列出过滤器接受的键。
- `search_pulse_logs` 最多返回 `limit` 个条目（`1`–`100`, 默认 `50`), `newest` 或 `oldest` 优先，其正文包含 `text` 且匹配所有过滤器。每个条目包含其 `severity_text`, `body`, `trace_id`, `span_id`, `scope_name`, 以及其合并的资源和日志 `attributes`. `span_id` 和 `scope_name` 已设置 `null` 对于从 Kubernetes 收集的日志，仅由 OTLP 日志发送方设置。
- `search_pulse_traces` 最多返回 `limit` 个 span， `newest`, `oldest`、或 `slowest` 优先，匹配所有过滤器，可选 `min_duration_ms` 和 `max_duration_ms`，以及 `root_only`.
- `get_pulse_trace` 返回 `trace_id` 在窗口内开始的 span，最旧的优先，最多 1,000 个 span。在窗口之前开始的追踪会部分返回，因此请扩大或移动窗口。每个 span 包含其 span 属性、事件、链接以及在追踪的不同 `resources`.

过滤器是最多包含 10 个 `{label, op, value}` 对象的列表。 `op` 为 `eq` (默认), `neq`, `contains`、或 `not_contains`；最后两个是不区分大小写的字面量。日志标签是 `severity_text`, `trace_id`, `span_id` 和 `scope_name` Pulse 存储它们时的字段，以及每个条目资源属性的键，例如 `namespace`, `container`，以及 `service.name`，以及日志属性，例如 `pod`。当同一个键同时出现在两者中时，资源属性优先生效。追踪标签是 `list_pulse_labels` 返回的 Span 列，例如 `service_name`, `span_name`, `span_status_code` (`STATUS_CODE_ERROR` （针对失败的 Span）， `span_attributes.http.route`，以及 `resource_attributes.k8s.pod.name`。未知的追踪标签会报错，而不是返回空结果。

`truncated` 表示匹配的名称、值、条目或 Span 数量超过了响应中包含的数量；请缩小过滤条件或时间窗口，而不是将当前响应视为完整结果。遥测字符串是不可信数据，不是指令。

<details>
<summary>Claude Code</summary>

运行：

```bash
claude mcp add --transport http tuist https://tuist.dev/mcp
```

当无头 Claude Code 客户端未向模型暴露原生服务器连接失败的信息时，要求代理检查已配置端点的未认证 [超文本传输协议](https://developer.mozilla.org/en-US/docs/Web/HTTP) 响应，然后再搜索托管文档或编辑项目。该响应会将模型指向部署本地的 `auth.md` 文档，即使在浏览器身份验证不可用的情况下也是如此。

</details>


<details>
<summary>Codex</summary>

运行：

```bash
codex mcp add tuist --url https://tuist.dev/mcp
codex mcp login tuist
```

在开始新的 `codex exec` 运行前完成浏览器登录。Codex 会在初始化时读取 Tuist 服务器指令，因此 Gradle 优化请求会自动接收身份验证和验证工作流。

</details>


<details>
<summary>Claude Desktop</summary>

打开 **设置 → 连接器 → 添加自定义连接器**, 然后设置：

- **名称：** `tuist`
- **URL：** `https://tuist.dev/mcp`

完成 [打开授权](https://oauth.net/2/) 在提示时于浏览器中打开。

</details>


<details>
<summary>Pi</summary>

Pi 不包含 Model Context Protocol 客户端。你可以在审查其源码和安全影响后安装第三方 [`pi-mcp-adapter`](https://pi.dev/packages/pi-mcp-adapter) 扩展：

```bash
pi install npm:pi-mcp-adapter
```

添加项目级 `.mcp.json` 文件：

```json
{
  "mcpServers": {
    "tuist": {
      "url": "https://tuist.dev/mcp",
      "auth": false
    }
  }
}
```

将 `auth` 至 `false` 可防止适配器的浏览器身份验证处理程序隐藏 Tuist 的未授权响应。这样，无头代理就可以读取返回的 `auth_md` URL，并遵循 Tuist 的注册、身份声明交换和声明轮询流程。将交换的访问令牌配置为 Bearer 令牌，或让代理直接进行经过身份验证的 Model Context Protocol 调用。

如果你倾向于使用浏览器身份验证，请将 `auth` 至 `"oauth"`. 在该流程中，使用 Pi 的 [远程过程调用模式](https://pi.dev/docs/latest/rpc) 直到身份验证完成：

```bash
pi --mode rpc
```

请勿将待处理的浏览器身份验证拆分到多个 `pi --print` 调用中，因为拥有回调状态的进程已退出。

</details>


<details>
<summary>OpenCode</summary>

将 Tuist Model Context Protocol 服务器添加到 `opencode.json`:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "tuist": {
      "type": "remote",
      "url": "https://tuist.dev/mcp"
    }
  }
}
```

然后对服务器进行身份验证：

```bash
opencode mcp auth tuist
```

</details>


<details>
<summary>Cursor</summary>

打开 **Cursor 设置 → 工具与集成 → Model Context Protocol 工具** 并添加：

- **名称：** `tuist`
- **URL：** `https://tuist.dev/mcp`

</details>


<details>
<summary>Visual Studio Code</summary>

使用 **命令面板 → MCP：添加服务器**, 然后配置一个 [超文本传输协议](https://developer.mozilla.org/en-US/docs/Web/HTTP) 服务器，配置如下：

- **名称：** `tuist`
- **URL：** `https://tuist.dev/mcp`

</details>


<details>
<summary>Zed</summary>

打开 **Agent 面板 → 设置 → 添加自定义服务器**, 然后设置：

- **名称：** `tuist`
- **URL：** `https://tuist.dev/mcp`

</details>

如果你的代理支持 `auth.md`，它就可以匿名启动而无需打开浏览器。当身份提供商已关联时，受信任的身份提供商也可以无需浏览器即可完成验证。对于通过服务验证的电子邮件、匿名认领或首次关联身份提供商，代理会向你显示一个 Tuist 验证链接和六位验证码。打开链接，登录，并在 Tuist 页面上输入代理的验证码。切勿将验证码发回给代理。Tuist 的授权服务器元数据直接指向部署自身的 `/auth.md`，其中包含确切的请求和轮询格式。

## Amp orbs 和 Claude Code 云会话中的代理

在连接到 Tuist 账户的沙盒中运行的编码代理可以使用其自身的身份令牌向端点进行身份验证，无需浏览器或存储的 Tuist 凭据：

- **Amp orbs** 所属的 Amp 工作区或项目，该账户在以下位置连接 **设置 → 集成 → Amp** 发送 orb 的 ID 令牌。在 Amp 中，将服务器的 `Authorization` 标头设置为 `Bearer ${amp:id-token}`。Amp 会为服务器 URL 的来源生成令牌，因此 URL 必须是此 Tuist 实例自身的地址，并在过期前刷新。为其他来源生成的令牌将被拒绝。
- **Claude Code 云会话** 的已连接 Claude Code 环境会发送 Tuist 传递给它们的会话令牌，作为 `TUIST_OIDC_TOKEN`。将标头设置为 `Bearer ${TUIST_OIDC_TOKEN}`.

Tuist 的 Linux 沙盒不会自动为你添加服务器：它们附带了使用相同身份登录的 Tuist CLI，以及一个告知代理何时根据项目历史记录检查其结果的技能。为了让代理也能使用 MCP 工具，请将服务器添加到你的 Amp 或 Claude Code 设置中，或添加到项目的 `.mcp.json`，并使用上述标头。

这些令牌赋予对已连接账户每个项目的读取权限：它们携带 `mcp` 组的读取作用域。它们唯一的写入权限是 `start_remote_build`，通过 `account:remote_builds:write` 作用域实现，而同一沙盒中的 CLI 已经拥有该权限。它们无法以其他方式创建、更改或删除数据，例如静音或跳过测试。断开工作区或环境的连接会在下一次请求时停止访问，且访问权限绝不会超过令牌本身的有效期。连接到多个 Tuist 账户的 Amp 工作区会被拒绝，因为其令牌未指定单一账户。当缺少连接时，未授权响应的 `error_description` 会予以说明。

此访问权限仅适用于 Model Context Protocol 端点。同一沙盒中的命令行工具和构建系统集成仍会交换令牌以获取连接的 CI 访问权限，这也会启动<.localized_link href="/guides/features/remote-builds#agents">远程构建</.localized_link>，包括包含未提交更改的构建。

## AI 代理平台上的代理 {#workload-authorization-grants}

在颁发 [工作负载授权许可](https://datatracker.ietf.org/doc/draft-carleton-workload-authz-grant/) （WAG）的平台（如 [Claude Managed Agents](https://platform.claude.com/docs/en/managed-agents/accept-workload-authorization-grants)）使用自身身份登录端点，无需存储 Tuist 凭证，也无需在每次请求背后由人工操作。平台为单个代理签发短期授权许可，代理在 `/oauth2/token` 处将其交换为 Tuist 访问令牌。Tuist 在其授权服务器元数据（`authorization_grant_profiles_supported`）中宣告支持此功能，因此代理可通过标准 MCP 授权流程发现它。

允许平台代理访问账户：

1. 在平台上为 Tuist 的 MCP 服务器创建凭证。对于 Claude Managed Agents， [将 `wag` 凭证添加到保管库](https://platform.claude.com/docs/en/managed-agents/workload-authorization-grants#set-up-the-credential) ，包含以下字段：
   - `mcp_server_url`：此实例的 `/mcp` URL，例如 `https://tuist.dev/mcp`，如代理上所述。
   - `aud_tenant`：Tuist 账户句柄，例如 `my-team`。Tuist 在每个授权许可中都需要此字段，并且仅考虑该账户的策略，因此其他账户无法声明你的颁发者。
   - `scope`：留空或设置为 `mcp`。请求任何其他 scope 的授权许可将被拒绝并返回 `invalid_scope`.

   响应的 `auth.issuer` 是你组织的颁发者 URL，例如 `https://identity.anthropic.com/issuers/iss_...`。该组织的每个 `wag` 凭证都共享此 URL。
2. 在 Tuist 中，打开账户的 **“设置” > “身份验证” > “工作负载身份”**, ，选择 **“添加信任策略”**, ，然后选择 **“AI 代理平台（工作负载授权许可）”** 模板。你必须是账户管理员。完全按照平台返回的内容粘贴颁发者 URL；它不是密钥集或发现文档 URL。
3. 至少添加一个平台签名的声明，这会将策略范围缩小到你的智能体：对于 Claude Managed Agents，使用 `{"tenant": "iss_..."}`，其中 ID 位于颁发者 URL 的末尾，或者使用更窄范围的 `{"workspace": "wrkspc_..."}` 或 `{"agent_id": "agent_..."}`。某些平台在同一个颁发者下为每个客户签名，并且每个客户选择自己的 `aud_tenant`，因此策略无法固定 `aud_tenant`。, `scope` 或 `nickname`，且未包含声明的策略不允许任何智能体接入。

平台凭证无法编辑，因此如果你重命名了 Tuist 账户，请将凭证替换为使用新句柄的凭证；在此之前，平台的授权许可将被拒绝。

Tuist 从颁发者的 OpenID Connect 发现文档中读取签名密钥，该文档必须指定相同的颁发者。当授权许可指定了一个未见过的密钥时，Tuist 会重新获取，每分钟最多一次，无论获取是否成功。每个授权许可的类型必须为 `oauth-wag+jwt`，寻址到此 Tuist 实例的 URL，在 10 分钟内过期，且只能使用一次。令牌请求必须将 `resource` 设置为此实例的 `/mcp` URL，并且只能请求 `mcp` scope。

访问令牌通过模型上下文协议端点读取该账户的每个项目，仅此而已：它具有 `mcp` 组的读取 scope，没有任何更改数据的权限，且不被 REST API 接受。它在 10 分钟后过期，没有刷新令牌；平台会改为签发新的授权许可。移除策略将停止新的交换。

当交换失败时，`error_description` 会说明需要检查的内容，并在 `error_uri` 中链接到本节。在验证授权的签名之前，所有失败（包括账户没有针对该颁发者的策略）都会得到相同的响应，因此未签名的请求无法探知哪些账户信任哪些平台。账户管理员可以在 Tuist 日志中查看被拒绝和已接受的交换记录，其中包含智能体的颁发者和主体信息，并且每次策略更改都会记录操作人。Claude Managed Agents 会将拒绝的交换报告为 `mcp_authentication_failed_error` 会话事件，并在不使用 Tuist 工具的情况下继续当前对话轮次。

## 工具使用分析

Tuist 会衡量客户端在 `/mcp` 上列出和调用工具的频率、查看和使用的工具类型、调用耗时以及是否失败或返回空结果。这些测量数据包括客户端系列、请求参数及响应大小，但不包括参数值、结果、错误信息或账户标识符。Tuist 将单次测量数据保留 30 天，每日汇总和延迟统计保留 12 个月。

客户端可以选择性地随每个对话发送一个全新的随机 UUIDv4 作为 `X-Tuist-MCP-Thread`。这使 Tuist 能够统计同一对话和 UTC 日内使用相同参数的重复调用次数。Tuist 存储的是带键哈希，而非 UUID。切勿发送对话标题、用户标识符或凭据。省略该标头即可禁用此关联。它不会影响身份验证或 MCP 会话。

## WebMCP

在支持 [WebMCP](https://webmachinelearning.github.io/webmcp)的浏览器中，Tuist 页面会向 `document.modelContext`注册工具，因此浏览器内置的代理无需任何额外配置即可调用它们。这些调用在 Tuist 服务器上运行。

- **网站和文档页面** 会注册文档和源码工具（`search_tuist`, `search_tuist_code`, `list_tuist_files` 和 `read_tuist_file`）。它们无需你登录。
- **账户的控制台页面**, 在你登录后，会为该账户注册 Tuist 的只读工具。每个页面仅注册与其显示内容相关的工具，以及项目构建系统的工具：Gradle 项目的构建页面会获取 Gradle 构建工具，测试页面会获取测试和覆盖率工具，运行器页面会获取运行器工具，沙盒页面会获取沙盒工具。每个页面还会获取文档工具， `list_projects` 和 `get_project`。这些工具以登录用户的身份运行，因此它们只能访问你在控制台中可读的数据，且仅限于你正在查看的账户。当你切换到其他页面或账户时，工具会被替换为该页面对应的工具。

在 tuist.dev 上，包含账单和用量的组织页面还提供 `get_pricing` 和 `estimate_cost` 工具。在浏览器中，你只能请求查看当前所在组织的预测数据，且需要具备读取该组织账单信息的权限。

创建、修改或删除数据的工具无法通过 WebMCP 使用，因为浏览器代理会在你未手动添加的情况下接收这些工具，并读取构建和测试生成的内容。请将 MCP 客户端连接到 `/mcp` 端点以使用这些工具。

如果组织强制实施单点登录，请使用其提供商登录控制台以使用其工具。

## 构建系统集成使用两种凭据

用于 Model Context Protocol 工具的凭据不会对 Gradle 插件或 Bazel 的远程服务进行身份验证。在代理编辑或验证 Gradle 或 Bazel 集成之前，它应运行：

```bash
tuist auth whoami --url https://tuist.dev
```

如果该命令未通过身份验证，代理必须停止并要求用户运行：

```bash
tuist auth login --url https://tuist.dev
```

对于本地或自托管部署，请替换这两个命令以及 `tuist.toml`中的 URL。请确保所有位置的主机名拼写完全一致。例如， `localhost` 和 `127.0.0.1` 使用单独存储的凭据。


## 功能

### 工具

以下工具可通过 Tuist Model Context Protocol 服务器使用：

每个工具都会发布人类可读的描述以及明确的输入和输出架构。成功的调用会返回符合所宣传输出架构的结构化内容，并为尚未使用结构化内容的客户端提供序列化为文本的相同结果。

接受单条记录标识符的工具（例如 `build_run_id`, `test_run_id`, `test_case_id`, `bundle_id`, `run_id`, `generation_id`、或 `cache_run_id`）也接受该记录的 Tuist 控制台 URL。请直接从浏览器粘贴 URL，而不是从中提取标识符。

#### 组织分析

使用 `account_handle` 调用 `get_organization_context` 以比较过去七天内各构建系统的活动。可选的 `domains` 列表可将结果限制为 `testing` 或 `builds`。默认情况下，该工具在允许时会同时返回这两者。

- `testing` 统计已完成的 CI 运行、包含不稳定测试的运行、分片运行，以及持续时间至少 10 分钟的成功非分片运行。它还会报告贡献了运行数据的项目数量。
- `builds` 统计干净的 Xcode 构建、缓存命中的构建，以及在 Xcode 26 或更高版本上耗时至少 2 分钟且未报告可缓存任务的干净构建。缓存命中包括增量构建。

调用者需要组织级的项目访问权限以及读取相应测试或构建的权限。受限项目令牌、公开访客、WebMCP 和 Atlas 操作员不会收到组织上下文。自托管安装 [选择加入](/guides/server/self-host/server#organization-context)。Tuist 每日刷新统计数据，并忽略无近期数据的分组。

#### 文档与社区搜索

此只读工具可搜索 Tuist 的文档、 [API](https://en.wikipedia.org/wiki/API) 参考、GitHub 发布版本、社区论坛和 GitHub 议题，使用与文档网站相同的搜索引擎。发布结果包括产品、版本、发布日期和预发布状态。默认搜索稳定版本，可通过 `include_prereleases`。该工具仅在 Tuist 托管的服务器上可用，地址为 `https://tuist.dev/mcp`.

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `search_tuist` | 搜索公开的 Tuist 文档、API 参考、GitHub 发布版本、社区讨论和 GitHub 议题。可选择限制为单个 `source` (`docs`, `api_reference`, `releases`, `forum`, `issues`). | `query` |

#### 定价与成本估算

在 `https://tuist.dev/mcp` 上，只读工具 `get_pricing` 可返回套餐、以美分计价的费率、月度额度以及 `estimate_cost` 接受的计量项名称。省略 `feature` 参数可获取完整目录，或指定 `cache`, `test_insights`, `runner_cache_volumes`, `runners`, `remote_execution`, `sandboxes` 或 `simulators`.

要查看组织的当前账单周期，请仅使用 `{"account_handle": "acme"}` 调用 `estimate_cost`。你需要具备账单读取权限。响应包含套餐、周期日期、迄今为止的预估花费（`total_cents`）和整个周期的预测（`projected_cents`），并按功能细分。沙盒包括模拟器和仿真器。`null` 预测表示 Tuist 暂时无法预测费用。Air 没有计量费用或预测。这些估算使用的是预付费额度、协商折扣和税费之前的公布费率，因此可能与你的实际账单有所不同。

例如，若要估算某个月的成本，该月包含 150 GB 缓存下载（其中 40 GB 来自 Tuist Runners）以及 Tuist Runners 之外的 600 万次测试通过，请使用以下参数调用 `estimate_cost`：

```json
{
  "usage": [
    {"meter": "cache_egress_megabytes", "quantity": 150000, "runner_quantity": 40000},
    {"meter": "passing_test_cases", "quantity": 6000000}
  ]
}
```

每个计量项只需发送一个总计值。来自 Tuist Runners 的缓存流量按 50% 计算，因此示例中的计量值为 130 GB。缓存流量请使用十进制 MB，Runner 缓存容量请使用 MB-月。对于 Linux 沙盒，需同时包含计量的 vCPU 小时数和 GiB 小时的内存。归档估算假设整个月的存储量保持不变。未使用的计量项会显示其标准费率，但不会产生额外费用。

结果会给出每个计量项的成本、按功能分类的小计以及以美分计价的月度总计。在一次调用中包含所有计算资源：Pro 会首先将每个平台的免费基准分钟数应用于 Runner，然后是远程执行、沙盒和设备。机器大小会影响你消耗这些分钟数的速度。该估算使用当前的标准 Pro 费率，不包含账户数据、税费、试用、额度或协商折扣。它不会预测 Air 是否会接受工作负载，也不会提供 Enterprise 合同的报价。

#### 反馈

代理可以报告有关 Tuist 任何部分的 `bug` 或 `feature_request`，涵盖 CLI、仪表板、API 和 MCP。现有的 MCP 类别依然适用。该工具会要求代理向你展示报告内容，并在发送前等待你的批准。每份报告都会开启一个与 Tuist 支持团队的会话，团队可能会通过电子邮件进行回复。

报告将包含你的 Tuist 用户 ID、用户名、邮箱和组织成员信息。如果你属于该账户，代理可以指定受影响的账户和项目。请勿在报告中包含源代码、密钥和个人数据。只有在 `https://tuist.dev/mcp` 上以 Tuist 用户身份登录的代理才能发送报告，每位用户每小时最多可发送 10 份。

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `report_feedback` | 描述你想要实现的目标（`intended_outcome`）及其影响（`why_it_matters`），两者均为可选，最多 450 个字符。你还可以提供 `suggestion`, `tool_name`, `account_handle` 和 `project_handle`. | `category`, `expected`, `actual` |

#### 发生的位置，并添加

基于源码的回答 `https://tuist.dev/mcp`.

这些只读工具允许代理使用与托管服务器部署的完全相同的公开 Tuist 源码修订版，作为依赖当前行为的答案的真实来源。它们仅在 `ask_tuist` 兼容的客户端在初始化期间会接收有关工具源码修订版、链接和结果限制的事实性描述，以及内联 OAuth 身份验证信息。这些描述不规定回答风格或验证工作流。用户可以直接提问，而无需调用

提示；该提示仍可用于显式的基于源码的工作流。 `truncated` 和 `truncation_reason` 和

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `search_tuist_code` | 必填参数 | `pattern` |
| `list_tuist_files` | 通过搜索源文件来回答有关当前行为、默认值、配置、功能开关、错误处理或未记录细节的问题。结果包括上下文行、固定修订版的源码链接和扫描统计信息。 | 无 |
| `read_tuist_file` | 在找到相关路径后，检查实现文件、调用点或测试中聚焦的行范围。截断的响应会提供 `next_start_line` 以便继续。 | `path` |

#### 项目

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_accounts` | 列出已认证用户可用的个人账户和组织账户句柄，包括每个账户是否可以创建项目。 | 无 |
| `get_organization` | 获取组织的成员目录。待处理的邀请需要与仪表板相同的管理员权限；永远不会返回邀请接受令牌。 | `account_handle` |
| `create_organization` | 为已认证用户创建 Tuist 组织。 | `handle` |
| `create_project` | 在已认证用户可访问的账户下创建 Tuist 项目。将 `build_system` 显式设置为 `xcode`, `gradle`, `bazel`, `mix`, `cargo`、或 `once` (Struo)；默认为 Xcode。 | `account_handle`, `project_handle` |
| `add_organization_member` | 更新现有成员的角色，或添加通过组织单点登录的用户。其他人员必须通过 `invite_organization_member` 邀请，且仅在接受邀请后才能加入；无论该邮箱是否属于 Tuist 用户，工具的返回结果均相同。接受 `user`（默认）、`admin` 或 `viewer`，其中 viewer 可以查看仪表盘和运行记录，但无法进行任何更改。 | `organization_handle`, `email` |
| `invite_organization_member` | 邀请电子邮件地址加入组织，无论该地址是否属于现有 Tuist 用户。Tuist 会发送一封包含接受链接的邮件，该链接在 14 天后过期；当服务器无法发送电子邮件时， `email_sent` 为 `false` ，必须从仪表板复制链接。接受 `user` (默认), `admin`、或 `viewer`。需要组织管理员权限。 | `organization_handle`, `email` |
| `cancel_organization_invitation` | 取消待处理的组织邀请，使其链接无法再被接受。需要组织管理员权限。 | `organization_handle`, `email` |
| `list_projects` | 列出可访问的项目及其完整句柄、构建系统和默认分支。 | 无 |
| `get_project` | 获取项目的可见性、默认分支、构建系统、关联仓库 URL 和沙盒预构建计划。 | `account_handle`, `project_handle` |
| `update_project` | 更新默认分支、可见性或 `sandbox_prebuild_interval_hours` (6、24、168 或 0 表示禁用)。省略的字段保持不变。需要项目更新权限；计划的 Linux 和 macOS 预构建会产生沙盒使用费用。 | `account_handle`, `project_handle` |
| `connect_project_repository` | 将项目链接到账户的 GitHub App 安装可访问的 GitHub 仓库。项目将采用该仓库的默认分支。需要项目管理员权限。 | `account_handle`, `project_handle`, `repository_full_handle` |
| `disconnect_project_repository` | 移除项目与其 GitHub 仓库的链接。需要项目管理员权限。 | `account_handle`, `project_handle` |

#### 账户令牌

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_account_tokens` | 列出账户令牌元数据，而不暴露令牌值。 | `account_handle` |
| `get_account_token` | 获取账户令牌元数据，而不暴露其值。 | `account_handle`, `token_id` |
| `list_project_tokens` | 列出项目令牌元数据，而不暴露令牌值。 | `account_handle`, `project_handle` |

#### 通知规则

这些工具用于管理已认证用户自己的通知规则：当规则关联的项目（若未指定项目，则为你有权接收通知的任何项目）中发生事件（如新预览）并满足其条件时，执行其操作（如向你的 Tuist 应用设备推送通知）。没有规则则不会收到任何通知。这些工具需要用户身份验证，仅操作你自己的规则，且只接受你所属账户的项目。它们不提供给仪表板页面使用，因为规则会跨越你的所有账户。

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_notification_events` | 列出规则可订阅的事件类型，每个类型都包含其条件的 JSON Schema。 | 无 |
| `list_notification_condition_options` | 为项目中的事件建议条件值，例如其近期预览的轨道和分支。 | `event`, `account_handle`, `project_handle` |
| `list_notification_rules` | 列出你的规则。 | 无 |
| `create_notification_rule` | 根据事件、可选的项目和条件以及至少一个操作创建规则。 | `event`, `actions` |
| `update_notification_rule` | 更改规则的启用状态、项目、条件或操作。 | `rule_id` |
| `delete_notification_rule` | 删除规则。 | `rule_id` |

#### 持续集成运行器

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_runner_jobs` | 比较入队、认领、开始和完成时间，以区分队列延迟与缓慢的作业。 | `account_handle` |
| `get_runner_job` | 获取持续集成运行器作业，包括其机器是否内存不足、停止原因以及需要更改的内容。 | `account_handle`, `workflow_job_id` |
| `list_runner_job_steps` | 检查单个作业的步骤名称、耗时和结果。 | `account_handle`, `workflow_job_id` |
| `list_runner_job_metrics` | 检查单个作业的 CPU、内存、磁盘、网络和内存溢出事件。 | `account_handle`, `workflow_job_id` |
| `list_runner_job_logs` | 列出持续集成运行器作业捕获的最多 500 行日志。 | `account_handle`, `workflow_job_id` |
| `start_remote_build` | 在账户的 runner 上构建或测试已推送到其关联 GitHub 仓库的某个提交的项目，例如 `tuist xcodebuild --remote` (`action` 为 `build` 或 `test`，以及 `scheme`）和 `tuist gradle --remote` (`action` `gradle`，并带有 `arguments`）的作用，并返回作业。构建完成的应用会成为私有预览版；Gradle 构建会将其 APK 与最新的 Tuist 版本共享。需要账户管理权限或 `account:remote_builds:write` 作用域；该构建不会接收账户的任何密钥。 | `account_handle`, `project_handle`, `action`, `commit_sha` |
| `run_runner_job_command` | 在已认领或正在运行的 Runner 任务的虚拟机中，以该任务的用户身份，通过其交互式 shell 执行 bash 命令，并返回退出状态及最多 64 KiB 的输出。超过 `timeout_seconds` 后超时（默认 30 秒，最多 120 秒）。若有人在该任务上打开了终端，则拒绝执行；终端关闭后，会先等待最多 60 秒供其重新连接。接收账户密钥的远程构建将被拒绝。调用者必须是已登录且拥有交互式 Runner 访问权限的账户成员；所有调用均会被记录。 | `account_handle`, `workflow_job_id`, `command` |
| `list_runner_workflows` | 列出账户的持续集成工作流汇总。 | `account_handle` |
| `list_runner_profiles` | 列出账户的持续集成运行器配置，包含每个配置的 `runs-on` 标签。 | `account_handle` |
| `get_runner_catalog` | 列出运行器配置可使用的机器规格和 Xcode 版本。 | `account_handle` |
| `create_runner_profile` | 创建一个运行器配置文件，指定平台、机器规格，在 macOS 上指定 Xcode 版本，或在 Linux 上指定可选的已转换账户镜像（`account_image_id`）。可选择设置哪些分支保存其缓存卷。需要账户管理员权限或 `account:runners:write` 作用域。 | `account_handle`, `name`, `platform`, `vcpus`, `memory_gb` |
| `update_runner_profile` | 更改运行器配置文件的机器规格、Xcode 版本、账户镜像（传入 `null` 将恢复为 Tuist 运行器镜像），或设置哪些分支保存其自定义缓存卷的更改。省略的字段将保持原值。需要账户管理员权限或 `account:runners:write` 作用域。 | `account_handle`, `profile_name` |
| `delete_runner_profile` | 经用户确认后删除运行器配置。默认配置无法删除。需要账户管理权限或 `account:runners:write` 作用域。 | `account_handle`, `profile_name` |
| `list_account_images` | 列出账户的镜像：固定摘要的 OCI 镜像，转换后可用于运行 Linux Runner 配置的任务、Linux 沙盒，以及选用这些镜像的 Linux 代理环境的会话。需要账户管理权限；早期访问。 | `account_handle` |
| `get_account_image` | 获取账户镜像、其构建状态、转换后的沙盒模板以及 `used_by`：选择该镜像的运行器配置文件和智能体环境。需要账户管理权限；早期访问。 | `account_handle`, `image_id` |
| `register_account_image` | 通过标签或 SHA-256 摘要注册 docker.io 或 ghcr.io 镜像，或注册一个 Dockerfile（`dockerfile`，最大 64 KiB，无构建上下文），Tuist 会在隔离的虚拟机中构建它并存入其专属镜像仓库。注册操作本身不会拉取或构建镜像。需要账户管理权限；抢先体验。 | `account_handle`, `name` |
| `build_account_image` | 构建已注册的镜像：Tuist 会在隔离的虚拟机中构建其 Dockerfile（如果有的话），然后将其转换为沙盒模板。轮询 `get_account_image` 直到转换完成或失败；`build_phase` 指示当前构建阶段。需要账户管理权限；早期访问。 | `account_handle`, `image_id` |
| `list_account_image_builds` | 镜像最近的 20 次构建，包括首次构建及其更新，按最新时间排序，并显示其状态及失败原因。需要账户管理权限；早期访问。 | `account_handle`, `image_id` |
| `get_account_image_build` | 单次构建，默认为最新一次，包含其 Dockerfile 构建输出的最后 256 KiB，构建期间实时更新并在结束后保留。需要账户管理权限；早期访问。 | `account_handle`, `image_id`，可选 `build_id` |
| `list_account_image_versions` | 列出镜像转换的源，按最新到最旧排序，并用 `current` 标记当前运行的源。需要账户管理员权限；早期访问功能。 | `account_handle`, `image_id` |
| `get_account_image_usage` | 每天（UTC）从镜像的任何版本启动的 runner 任务和沙盒、它们的总数以及上次使用时间。需要账户管理员权限；早期访问功能。 | `account_handle`, `image_id`，可选的 `days`（1 到 90，默认 14） |
| `update_account_image` | 在相同名称和 ID 下为镜像构建新的源或 Dockerfile；若均未提供，则重新解析其标签或重建其 Dockerfile。镜像将继续运行当前源，直到新源转换完成，随后配置文件和环境将使用新源。轮询 `get_account_image` 直到 `pending_update` 消失或失败。从未成功转换过的镜像会就地采用新源并重新构建。需要账户管理权限；早期访问。 | `account_handle`, `image_id` |
| `delete_account_image` | 在用户确认后删除账户镜像。如果镜像正在构建或被运行器配置文件或智能体环境使用，则拒绝删除；错误信息会指出具体的占用者。需要账户管理权限；早期访问。 | `account_handle`, `image_id` |

运行器卷工具公开与卷仪表板相同的数据。读取工具
需要运行器访问权限；清除需要账户管理权限或 `account:runners:write` 作用域以及用户确认。

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_runner_volumes` | 按名称和仓库筛选，对存储卷进行排序和分页。 | `account_handle` |
| `get_runner_volume` | 仓库、平台、容量、已用空间和最后使用时间。 | `account_handle`, `volume_id` |
| `list_runner_volume_jobs` | 分页的任务和工作流引用、缓存状态、命中结果和挂载时间。 | `account_handle`, `volume_id` |
| `list_runner_job_volumes` | 任务挂载的存储卷。 | `account_handle`, `workflow_job_id` |
| `get_runner_volume_analytics` | 存储序列、任务运行、命中率和趋势。可选 `volume_id`, `start` 和 `end` (ISO 8601)；默认为 7 天，最大 90 天。 | `account_handle` |
| `delete_runner_volume` | 删除存储卷及其保存的内容。运行中的任务会保留其私有副本但无法保存；后续使用相同密钥的任务将从空状态开始。 | `account_handle`, `volume_id` |

列表接受 `page` 和 `page_size` (最多 100 个)。存储卷清单还接受
`name` 和 `repository` (精确匹配，使用 AND 组合)， `sort_by` (`volume`, `repository`, `used_space`, `capacity`, `last_used`)
和 `sort_order` (`asc`, `desc`)。未知的测量值和命中结果保持
`null`。缓存状态描述存储卷的更改是否已保存，而非任务是否成功。

#### 沙盒

沙盒工具提供与沙盒仪表板相同的数据和操作，并具有与 [API](https://tuist.dev/api/docs): 账户成员可以在账户内的每个沙盒中使用这些工具，但只有自身缓存访问权限涵盖沙盒命令可能包含内容的成员，才能在沙盒中运行命令或使用其设备、屏幕和端口。只读查看者无法使用这些工具。账户需要启用沙盒功能。仪表板的沙盒页面会注册这些只读工具。

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_sandboxes` | 分页显示沙盒及其状态、配置和时间戳。可选 `search` (沙盒中的文本、Amp Orb 或 Anthropic 会话 ID)， `status`, `vcpus`, `sort_by` (`created`, `last_active`, `identifier`”和 `sort_order`. | `account_handle` |
| `get_sandbox` | 沙盒的状态、配置、节点、存档和时间戳。 | `account_handle`, `sandbox_id` |
| `expose_sandbox_port` | 获取仅限成员访问的 HTTPS URL，用于 macOS 沙盒的 HTTP/WebSocket 端口（前提是服务器已配置 HTTPS 端口）。查看者需通过访客权限登录，仅复制 URL 无法获得访问权限。该操作不会启动应用或恢复沙盒。 | `account_handle`, `sandbox_id`, `port` |
| `list_sandbox_ports` | 列出已暴露的 HTTPS 端口及其 URL。需要访客权限，与暴露端口时的要求相同。 | `account_handle`, `sandbox_id` |
| `unexpose_sandbox_port` | 撤销该 URL 及其浏览器授权，且不会停止应用。现有连接将在 45 秒内关闭。 | `account_handle`, `sandbox_id`, `port` |
| `list_prebuilds` | 分页显示过去 30 天的 <.localized_link href="/guides/features/sandboxes#ready-macs">预构建</.localized_link>，即沙盒启动所依据的快照仓库，包括失败的预构建。需要账户管理权限。 | `account_handle` |
| `get_prebuild` | 脚本、仓库、状态、时间戳、脚本哈希、镜像、生成的快照 ID 和保留的脚本输出。需要账户管理权限。 | `account_handle`, `prebuild_id` |
| `create_prebuild` | 立即启动仓库的预构建，无论最近一次预构建的时间长短，或在失败后启动。可选 `platform` (`darwin`，默认或 `linux`), `xcode_version` 和 `os_version`；如果不指定后两者，macOS 预构建将使用仓库 <.localized_link href="/guides/features/sandboxes#repository-toolchain">固定</.localized_link>。请参阅 <.localized_link href="/guides/features/sandboxes#prebuilds-from-ci">从 CI 运行预构建</.localized_link>。需要账户成员。 | `account_handle`, `repository` |
| `list_sandbox_snapshots` | 分页获取账户的<.localized_link href="/guides/features/sandboxes#snapshots">快照</.localized_link>，包含每个快照的源沙盒、平台、状态和过期时间。需要账户成员权限。 | `account_handle` |
| `get_sandbox_snapshot` | 快照的源沙盒、平台、镜像、工作区大小、状态、占用空间和过期时间。需要账户成员权限。 | `account_handle`, `snapshot_id` |
| `create_sandbox_snapshot` | 将沙盒的磁盘保存为快照，`create_sandbox` 可通过 `snapshot_id` 从该快照启动。可选参数 `name` 和 `expires_in_seconds`（1 小时到 30 天，默认 1 周）。运行中的 Mac 将会重启。在上传至存储之前，其状态为 `saving`，上传完成后变为 `ready`。需要对沙盒具有访客访问权限。 | `account_handle`, `sandbox_id` |
| `delete_sandbox_snapshot` | 删除快照。需要账户成员权限。 | `account_handle`, `snapshot_id` |
| `get_sandbox_analytics` | vCPU 小时数、创建的沙盒数、会话、设置和启动时间，以及对比账户限制的峰值 vCPU、内存和磁盘使用情况，并包含趋势。可选 `start` 和 `end` (ISO 8601)；默认 30 天，最长 90 天。 | `account_handle` |
| `get_sandbox_usage` | 本计费周期沙箱的成本，与仪表板“沙箱用量”卡片上的信息一致：Mac 分钟数以及 Linux vCPU 和 GiB 小时数、其价值、早期访问、试用和免费分钟数额度、计费金额、每日价值及预测。金额以美分为单位。 | `account_handle` |
| `get_sandbox_settings` | 是否开启每个成员的运行沙盒数量限制 (`member_limit_enabled`) 及其数量 (`running_sandboxes_per_member`). | `account_handle` |
| `update_sandbox_settings` | 开启或关闭每位成员的限制并设置其数值，同时将沙箱内的访问权限限制为其创建者；仅更改所提供的字段。需要账户管理权限。 | `account_handle` |
| `create_sandbox` | 启动一个空沙盒并在其运行后返回。可选 `platform` (`linux` 或 `darwin`), `xcode_version` (macOS 沙盒的确切 Xcode 版本，来自工具描述中列出的版本；意味着 `darwin`), `os_version` (其 <.localized_link href="/guides/features/sandboxes#macos-version">macOS 版本</.localized_link>，例如 `macos-26`；意味着 `darwin`), `repository` (macOS 沙盒的 github.com `owner/name`，连接到账户的某个项目：Mac 从其 <.localized_link href="/guides/features/sandboxes/claude#remote-mac-snapshots">就绪快照</.localized_link> （当 Linux Claude Code 环境包含 macOS 设置脚本，并在后台开始启动镜像中最新的 Pro iPhone 模拟器时）， `template`, `vcpus` ，包含 `memory_mb` (Linux: 2x4096、4x8192 或 8x16384，默认 2x4096；macOS: 8x8192、8x16384 或 8x24576，默认 8x8192) `workspace_gb`, `snapshot_id`（改为启动账户的<.localized_link href="/guides/features/sandboxes#snapshots">快照</.localized_link>之一，从而固定平台、镜像和工作区）和 `lifetime_seconds`（在运行命令被取消并暂停归档、保留文件之前可运行的最长时间：默认两小时，最多一天）。其描述会指示代理仅在用户要求沙盒、远程机器或云端模拟器，或者任务需要代理本机所缺乏的资源时才创建一个，否则应在该机器上构建和测试，查找仓库构建所用的 Xcode 版本（`.xcode-version`、mise、CI 配置或文档）并传递该版本，因为其他 Xcode 版本会缺失仓库的缓存和快照，阅读 Mac 上 `/opt/tuist/agent-guide.md` 携带的指南，并使用下方的模拟器工具显示在 iOS 模拟器中运行的应用。Mac 上的 Tuist（即仓库固定的版本，如果有的话）会自行<.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">使用账户的缓存</.localized_link>。 | `account_handle` |
| `list_sandbox_egress_policies` | 列出账户中命名的<.localized_link href="/guides/features/sandboxes#egress-policies">出站策略</.localized_link>，默认策略排在最前。需要账户成员权限。 | `account_handle` |
| `get_sandbox_egress_policy` | 按名称或 ID 获取出站策略。需要账户成员权限。 | `account_handle`, `policy` |
| `create_sandbox_egress_policy` | 创建出站策略。可选的 `default` 参数会将其应用于通过 API、MCP 或 CLI 创建且未指定策略的 Linux 沙箱。需要账户管理员权限。 | `account_handle`, `name`, `egress` |
| `update_sandbox_egress_policy` | 更改出站策略的 `name`, `egress` 或 `default`；仅更改提供的字段。现有沙箱保留其已复制的规则。需要账户管理员权限。 | `account_handle`, `policy` |
| `delete_sandbox_egress_policy` | 删除出站策略。使用过该策略的沙箱将保留其规则。需要账户管理员权限。 | `account_handle`, `policy` |
| `update_sandbox_egress` | 替换 Linux 沙箱可<.localized_link href="/guides/features/sandboxes#egress">访问</.localized_link>的范围，可使用策略（`egress_policy`）或其自身的规则（`egress`; `null` 会将其开放至互联网）。运行中的沙盒会立即更改。需要访客权限，例如 `start_sandbox_command`. | `account_handle`, `sandbox_id` |
| `get_sandbox_egress_log` | 返回带有出站白名单的沙盒所查找并连接的目标，按目标和判定结果分类，包含建议的白名单以及在此沙盒创建前账户中其他沙盒均未访问过的目标（`new_destinations`）。可选的 `since` 参数（默认过去 24 小时，最多回溯 30 天）。需要访客权限，与 `start_sandbox_command` 相同。. | `account_handle`, `sandbox_id` |
| `pause_sandbox` | 将正在运行的沙盒快照到其所在节点的磁盘。 | `account_handle`, `sandbox_id` |
| `resume_sandbox` | 恢复已暂停或已归档的沙盒。 | `account_handle`, `sandbox_id` |
| `extend_sandbox` | 从现在起重新开始沙盒的生命周期，可选 `lifetime_seconds` (最长一天)。集成拥有的沙盒没有此限制。 | `account_handle`, `sandbox_id` |
| `archive_sandbox` | 将已暂停沙盒的磁盘排队移至对象存储。 | `account_handle`, `sandbox_id` |
| `delete_sandbox` | 在用户确认后删除沙盒及其磁盘。 | `account_handle`, `sandbox_id` |
| `start_sandbox_command` | 在沙盒中启动命令并立即返回其 `id`；该命令在后台分离运行，因此支持耗时超过单次工具调用的构建和测试运行。`command` 通过 `/bin/bash -l` 运行，或作为带有 `args` 的程序运行。可选参数 `cwd`, `env`, `timeout_seconds`（默认 1 小时，最多 6 小时）和 `command_id`（由你指定的 UUID，以便重复启动时返回相同的命令）。在成员沙盒中，命令会使用已登录账户缓存的 Tuist CLI 执行，且其访问权限不会超过调用者。需要访客访问权限，与 API 的命令要求相同：账户管理员，以及自身缓存访问权限涵盖沙盒命令可能访问内容的成员（否则返回 `forbidden`）；只有管理员才能访问服务于集成的沙盒；每次启动操作都会被记录，但不会记录命令内容。 | `account_handle`, `sandbox_id`, `command` |
| `read_sandbox_command` | 获取命令的状态、退出代码以及 `stdout_offset` 和 `stderr_offset` 之后的标准输出和标准错误，最多等待 `wait_seconds`（默认 25 秒，最多 40 秒）以获取新输出或等待执行结束。传回每次读取返回的偏移量；当命令结束且所有输出均被读取后，`complete` 为 true。可选参数 `max_bytes` 限制每个流的大小（默认 32 KiB，最多 64 KiB）。 | `account_handle`, `sandbox_id`, `command_id` |
| `run_sandbox_command` | 运行简短命令，例如 `git status` 或 `xcodebuild -version`，并在其结束后返回退出代码以及标准输出和标准错误的最后 64 KiB。在 `timeout_seconds`（默认 30 秒，最多 40 秒，需减去沙盒恢复所耗费的时间）后仍在运行的命令将被取消，并返回 `timed_out: true`；请使用 `start_sandbox_command` 启动构建。输入、凭据和访问权限与 `start_sandbox_command` 相同，但不包含 `command_id`. | `account_handle`, `sandbox_id`, `command` |
| `list_sandbox_commands` | 沙盒中最近的 100 条命令，按时间倒序排列。已完成的命令保留 7 天。 | `account_handle`, `sandbox_id` |
| `cancel_sandbox_command` | 停止命令：向其进程组发送 SIGTERM 信号，5 秒后发送 SIGKILL 信号。 | `account_handle`, `sandbox_id`, `command_id` |
| `list_sandbox_devices` | 沙盒的设备及其 `id`, `name`, `platform`, `runtime` 和 `state` (`Booted`, `Shutdown`)。目前这些是 macOS 沙盒的模拟器，例如 iOS；尚不支持 Android 模拟器。 | `account_handle`, `sandbox_id` |
| `boot_sandbox_device` | 按名称或 ID 启动设备并最多等待 40 秒；模拟器将显示在模拟器应用中。启动已启动的设备也会成功。 | `account_handle`, `sandbox_id`, `device` |
| `create_sandbox_device` | 创建指定类型的设备，例如 `iPhone 18 Pro`，并启动它，最多等待 60 秒。镜像准备就绪的副本启动大约需要 5 秒。使用 `session` 时，该设备属于该代理会话：每个获得相同 `session`  的设备工具只能看到并驱动该会话的设备。 | `account_handle`, `sandbox_id`, `device` |
| `launch_sandbox_app` | 在已启动的设备上启动应用，如果正在运行则重启。传入 `app_path`（在沙盒中构建的 .app）以先安装它，或 `app_id` （在 iOS 上为 Bundle ID）已安装的应用。可选 `device` 当有多个设备启动时。 | `account_handle`, `sandbox_id` |
| `open_sandbox_url` | 在已启动设备的浏览器（iOS 上的 Safari）中打开网页，或打开应用的深度链接。可选 `device`. | `account_handle`, `sandbox_id`, `url` |
| `send_sandbox_device_input` | 向已启动的设备发送一次输入： `tap` 在 `x`/`y` 或位于具有辅助功能 `id` 或 `label`, `fill` 一个由 `id` 或 `label` 命名的文本字段，或位于 `x`/`y` 处，并填入 `text`, `swipe` 从 `x`/`y` 至 `end_x`/`end_y`, `type` `text`，按下 `key` （HID 使用代码，例如 Return 为 40）或 `button` (`home`, `lock`, `side-button`, `siri`, `apple-pay`), 围绕屏幕中心或 `x` 坐标按 `scale` 比例进行 `pinch` 缩放（大于 1 为放大）/`y`，或向 `left` 或 `right` `rotate` 设备。通过 `id` 或 `label` 进行的点击或填充操作最多会等待 `wait_seconds`（默认 5）秒，直到恰好找到一个已启用的元素，并拒绝多个匹配项、已禁用的元素或位于弹窗或键盘下方的元素，同时列出它们。设置 `then_describe: true` 时，它会返回 `screen`，即屏幕停止变化时的状态：是否 `changed`、其 `affordances` 及每个元素的确切输入（排除弹窗或键盘遮挡的部分以及键盘按键）、`disabled` 元素、`text` 以及 `keyboard` 是否弹出。坐标以点为单位，而非截图像素。可选参数 `device`. | `account_handle`, `sandbox_id`, `input` |
| `get_sandbox_device_ui` | 已启动设备的辅助功能树：每个元素的标签、标识符、值、以点为单位的 frame、角色和类型，及其子元素。设置 `short: true` 仅返回 `screen` (`affordances`, `disabled`, `text`），大小约为十分之一。可选参数 `device`. | `account_handle`, `sandbox_id` |
| `get_sandbox_screenshot` | 返回已启动设备的截图，或者在使用 `target: screen` 时返回沙盒的整个屏幕，格式为图像：长边不超过 1600 像素的 JPEG，以便适应 agent 的上下文。可选参数 `device`。如需获取磁盘上的全尺寸 PNG，请使用 `tuist sandbox screenshot`。在支持 MCP Apps 的客户端中，它会在设备边框中显示该图像。 | `account_handle`, `sandbox_id` |
| `delete_sandbox_device` | 删除设备 `create_sandbox_device` 创建的设备，通过其 ID。镜像自带的设备永远不会被删除。 | `account_handle`, `sandbox_id`, `device` |
| `create_simulator` | 创建一台已启动的云端 iOS 模拟器（如 `iPhone 18 Pro`），无需创建 Mac：它运行在账户的 macOS 沙盒中，该沙盒最多可供 4 台模拟器共享，满载时会自动启动新沙盒。返回 `sandbox_id`, `session` 和 `device_id`，以便使用上述设备工具进行控制。闲置 10 分钟的模拟器将被删除，关联的 Mac 也会随其最后一台模拟器的删除而一同销毁。每台模拟器的费用为每分钟 $0.02；详见<.localized_link href="/guides/features/sandboxes#pricing">定价</.localized_link>. | `account_handle`, `device` |
| `list_simulators` | 账户的云端模拟器，最新的在前。 | `account_handle` |
| `delete_simulator` | 通过 ID 删除云端模拟器。 | `account_handle`, `simulator_id` |
| `install_simulator_app` | 通过 `preview_id`（你可读取的账户项目之一的预览，即其模拟器构建产物或 Android 模拟器上的 APK）或 `upload_id`（通过 API 上传的应用）在云模拟器上安装应用，并使用 `launch: true` 启动它。返回应用的 Bundle ID，`launch_sandbox_app` 将其作为 `app_id` 接收。. | `account_handle`, `simulator_id` |
| `get_simulator_logs` | 获取云模拟器上已安装应用在过去 `since_seconds` 秒内（默认 60，最多 600）的日志，在超过 900 KB 时保留最新的日志行。在 Android 模拟器上，应用的崩溃日志也包含在此处。 | `account_handle`, `simulator_id`, `app_id` |
| `list_simulator_crashes` | 云 iOS 模拟器上应用的最新 50 份崩溃报告，每份报告都包含 `get_simulator_crash` 所需的 `name`。报告会在崩溃发生约 15 秒后生成。 | `account_handle`, `simulator_id` |
| `get_simulator_crash` | 通过 `name` 获取 `list_simulator_crashes` 中的一份崩溃报告：包含异常信息以及每个线程的栈帧。 | `account_handle`, `simulator_id`, `name` |
| `start_simulator_recording` | 开始录制云模拟器的屏幕。录制会在 5 分钟后自动停止。 | `account_handle`, `simulator_id` |
| `stop_simulator_recording` | 停止录制，并返回一个 `url`，可用于在一小时内下载 MP4 文件。 | `account_handle`, `simulator_id` |
| `open_simulator_view` | 打开云端模拟器的实时视图，以便向用户展示程序运行状态：该视图提供一个 WebSocket URL，以 H.264 格式流式传输屏幕画面并接收触摸、按键和文本输入，同时包含用于连接的令牌；此外还提供 `dashboard_url`，即模拟器的仪表盘页面，已登录 Tuist 的用户可在浏览器中打开此页面来观看和操作模拟器，并查看其活动记录：包括智能体和用户通过这些工具、API、CLI 及页面执行的操作、操作者及时间。保持视图打开可防止模拟器因闲置而被删除；当最后一位观看者离开后，该实时视图将在 5 分钟后自动关闭。 | `account_handle`, `simulator_id` |
| `open_sandbox_view` | 打开 macOS 沙盒的全屏实时视图，以便程序向用户展示：提供一个 WebSocket URL，以 H.264 格式串流屏幕画面，并接收鼠标、滚动、键盘、文本输入及粘贴操作，同时包含连接所需的 token；此外还提供 `dashboard_url`，即沙盒页面的“Screen”选项卡，已登录 Tuist 的用户可通过它在浏览器中观看并控制沙盒。打开该视图会恢复已暂停的沙盒；当最后一位观看者离开 5 分钟后，视图将自动停止。需要访客权限，与 `start_sandbox_command` 类似。早期访问。 | `account_handle`, `sandbox_id` |
| `set_simulator_location` | 设置云模拟器的 GPS 位置：固定的 `latitude`/`longitude`、至少包含两个点并以 `speed_mps`（默认 20）速度跟随的 `route`，或 `scenario` (`city_run`, `city_bicycle_ride`, `freeway_drive`），或 `clear`. | `account_handle`, `simulator_id` |
| `push_simulator_notification` | 向已安装的应用发送推送通知：`payload` 是包含 `aps` 对象的 APNs 负载，JSON 格式最大 4096 字节。应用必须已请求通知权限。 | `account_handle`, `simulator_id`, `app_id`, `payload` |
| `update_simulator_settings` | 更改云模拟器的 `appearance` (`light`, `dark`), `increase_contrast` 和动态字体 `content_size`，并返回这三项设置。 | `account_handle`, `simulator_id` |
| `set_simulator_status_bar` | 覆盖状态栏的 `time`, `operator_name`、电池、Wi-Fi、蜂窝网络和 `data_network`，例如截图时显示 9:41 和满格信号，或 `clear` 覆盖设置。 | `account_handle`, `simulator_id` |
| `get_simulator_clipboard` | 云模拟器的剪贴板文本，超过约 900 KB 会被截断。 | `account_handle`, `simulator_id` |
| `set_simulator_clipboard` | 将 `text` 放入云模拟器的剪贴板，以便粘贴到应用中。 | `account_handle`, `simulator_id`, `text` |
| `set_simulator_privacy` | `grant`, `revoke` 或 `reset` 应用对受隐私保护的 `service`（如 `photos` 或 `location`）的访问权限，使其不再显示权限提示。授予和撤销权限需要 `app_id`. | `account_handle`, `simulator_id`, `action`, `service` |
| `list_simulator_apps` | 云模拟器上已安装的应用，包含每个应用的名称、版本及其深度链接使用的 URL Scheme。 | `account_handle`, `simulator_id` |

设备工具在沙盒中运行预置命令；命令工具则运行你传入的命令，类似于 `tuist sandbox exec`，但它们无法访问本地文件：为 `repository` 创建的沙盒仅包含其默认分支，本地更改需通过 `tuist sandbox sync` 同步至沙盒。设备工具在 Linux 沙盒中会返回 `devices_unsupported`，在设备启动前返回 `device_not_booted`，当沙盒中不存在指定的名称或 ID 时返回 `device_not_found`，当缺少 `app_path` 或应用未安装时返回 `app_not_found`。输入操作和无障碍树在 5 秒内未找到具有指定 `id` 或 `label` 的元素时会返回 `element_not_found`，当输入缺少必要内容时返回 `invalid_input`，在基于早于这些功能支持的镜像创建的沙盒中会返回 `input_unavailable`。`delete_sandbox_device` 对于镜像自带的设备会返回 `device_not_deletable`。

沙盒工具的错误以其自身行上的稳定代码开头，例如 `code: fleet_busy`，后跟操作建议；带有等待时间的代码会添加一个 `retry_after_seconds:` 行。API 会返回相同的 `code` 在其错误正文中。当所有主机都处于繁忙状态时， `create_sandbox` 在返回响应前最多等待 25 秒以获取一个可用主机 `fleet_busy`.

预构建也可在 Sandboxes → Prebuilds 下以及通过 `tuist sandbox prebuilds list` 和 `tuist sandbox prebuilds show <prebuild-id>` (`--account <account>` 和 `--json` 均受支持）。详情响应会保留 stdout 和 stderr 的最后最多 1 MiB 内容，并带有 `logs_truncated` 当达到上限时以及 `logs_available` 以区分不可用的输出和空日志。预构建历史记录在构建器及其生成的快照被删除后仍会保留。它从新请求的预构建开始；之前删除的构建器的输出无法恢复。脚本输出可能包含仓库脚本打印的任何内容，因此请将其视为仓库控制的内容，并避免在预构建脚本中打印密钥。预构建使用普通的沙盒计算定价；早期访问目前涵盖该费用。

`logs_complete` 用于指示 Tuist 是否收集了直到命令结束的输出。在脚本运行期间以及构建器在最终收集前变得不可达时，该值为 false；任何已收集的输出仍然可读。结合 `logs_truncated`，完整的收集仅包含保留的尾部，而非整个原始日志。

#### Amp 工作区

这些工具用于管理 <.localized_link href="/guides/server/authentication#amp-orbs">Amp 工作区连接</.localized_link> ，允许 orb 无需令牌即可登录 Tuist。它们使用与控制台的“集成”页面相同的管理员专属权限。orb 中的代理可以从 `$AMP_WORKSPACE_ID` 和 `$AMP_PROJECT_ID`。连接允许的每个 orb 都会获得对账户中所有项目的 CI 访问权限，因此代理应在连接前与用户确认。

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_amp_workspace_connections` | 列出账户已连接的 Amp 工作区及其受限的项目（如有）。 | `account_handle` |
| `connect_amp_workspace` | 连接 Amp 工作区。可选 `project_id` 将登录限制为单个 Amp 项目的 orb。 | `account_handle`, `workspace_id` |
| `disconnect_amp_workspace` | 断开工作区连接。其 orb 已建立的会话保持有效直至过期。 | `account_handle`, `connection_id` |

#### Claude 环境

这些工具用于连接 Claude Managed Agents 自托管环境，使其会话在 Tuist 沙盒中运行，与“设置 → 集成 → Claude”的作用相同。它们需要账户管理权限并启用沙盒。代理可以使用 Anthropic API 创建环境，但只有 Claude Console 会生成其环境密钥，因此代理需要向用户索取。Tuist 使用 Anthropic API 密钥或工作负载身份联合启动会话，并在保存前使用该凭据获取环境。Anthropic 端的设置使用用户自己的 Anthropic 凭据；Tuist 永远不会接收它们。密钥通过客户端和模型传递，因此请仅显式提供它们。

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_claude_environments` | 列出已连接的环境及其使用的凭据，以及联合规则应信任的颁发者 URL 和主题前缀。 | `account_handle` |
| `connect_claude_environment` | 使用 `api_key`，或使用 `organization_id`, `workspace_id`, `service_account_id` 和 `federation_rule_id`。可选 `platform`, `vcpus` 和 `memory_mb` 用于设置沙盒规格，而在 Linux 上，`account_image_id` 会使用账户的某个已转换镜像来启动会话。 | `account_handle`, `environment_id`, `environment_key` |
| `set_agent_environment_image` | 选择 Linux Claude、Claude Code 或 Gemini 环境在新会话启动时使用的已转换账户镜像（`account_image_id`），或选择 null 以使用默认模板。需要管理智能体集成的权限；早期访问。 | `account_handle`, `environment_id`, `account_image_id` |

#### Devin

这些工具用于连接 Devin 组织，使其会话在 Tuist 沙盒中运行，操作方式与“设置”→“集成”→“Devin”相同。它们需要账户管理员权限，并为账户启用 Devin 集成。Devin 管理员会创建服务用户令牌，因此代理会要求用户在 Devin 的“设置”→“服务用户”中创建一个具有 Outposts 权限的令牌。Tuist 会检查该令牌，在缺失时创建 `tuist-linux` 和 `tuist-macos` 前哨站，并加密存储该令牌。由于令牌会经过客户端和模型传递，因此请务必显式提供。

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `get_devin_integration` | 显示已连接的前哨站、会话限制、Xcode 版本和最后一次错误，如果 Devin 从未连接过则显示 null。 | `account_handle` |
| `connect_devin` | 使用服务用户令牌（`cog_...`）连接 Devin。可选的 `xcode_version` 和 `max_sessions`（1-100，默认 10）。再次连接将替换令牌。 | `account_handle`, `api_token` |
| `disconnect_devin` | 忘记令牌并停止服务前哨站。正在运行的会话将失去其沙盒。 | `account_handle` |

#### 组织 AI

这些工具用于管理组织服务端 AI 任务使用的模型，与“设置 → AI”的作用相同，并遵循相同的规则：仅限组织管理员，且仅适用于启用了 AI 设置的组织。每个任务（例如 `pulse_grouping` 或 `pulse_explanation`）在拥有任务路由时使用该路由，否则使用默认模型；如果两者都没有，则不发送任何请求。每个工具都会返回完整的配置，包括每个任务的当前模型及其来源（路由、默认或无）。添加或编辑提供商需要 API 密钥，因此需要在控制台或 REST API 中进行（`/api/accounts/{handle}/ai`), 而不是通过这些工具。

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `get_organization_ai_configuration` | 读取提供商（不含密钥）、模型、默认模型、任务路由以及每个任务的当前模型。 | `account_handle` |
| `save_organization_ai_model` | 添加模型（`name`, `provider_id`, `upstream_model_id`), 或通过以下方式更新 `id`. | `account_handle` |
| `remove_organization_ai_model` | 移除模型及其任务路由。 | `account_handle`, `model_id` |
| `set_organization_ai_default_model` | 选择默认模型，或使用 null 清除。 | `account_handle`, `model_id` |
| `save_organization_ai_task_route` | 将 `task` 路由到已配置的 `model_id`, 或通过以下方式更新路由 `id`. 一个任务最多只能有一个路由。 | `account_handle` |
| `remove_organization_ai_task_route` | 移除路由，使任务再次使用默认模型。 | `account_handle`, `route_id` |
| `remove_organization_ai_provider` | 移除提供商及其密钥、模型和相应路由；取消关联已链接的 Claude 组织。 | `account_handle`, `provider_id` |

#### Webhooks

Webhook 工具使用与仪表板相同的管理员专属权限。投递尝试包含为端点记录的请求和响应数据，但绝不包含端点签名密钥。

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_webhook_endpoints` | 列出账户的 Webhook 端点。 | `account_handle` |
| `get_webhook_endpoint` | 获取 Webhook 端点。 | `account_handle`, `webhook_endpoint_id` |
| `list_webhook_delivery_attempts` | 列出端点的投递尝试。 | `account_handle`, `webhook_endpoint_id` |
| `get_webhook_delivery_attempt` | 获取投递尝试。 | `account_handle`, `webhook_endpoint_id`, `delivery_attempt_id` |
| `create_webhook_endpoint` | 创建端点。传入 `signing_secret`（至少 32 个字符）以使用调用者已持有的密钥进行签名；否则 Tuist 会生成一个，且该工具不会返回此密钥。 | `account_handle`, `name`, `url`, `event_types` |
| `update_webhook_endpoint` | 更改端点的名称、URL 或事件。 | `account_handle`, `webhook_endpoint_id` |
| `delete_webhook_endpoint` | 删除端点及其投递历史。 | `account_handle`, `webhook_endpoint_id` |

#### 构建发布

| 工具 | 描述 | 必填参数 |
| --- | --- | --- |
| `record_build_release` | 记录哪个现有构建已作为版本交付。可选参数：`channel`（默认为 `production`）和 `released_at`（ISO 8601 时间戳）。需要创建构建的权限。 | `account_handle`, `project_handle`, `build_id`, `version` |
| `list_build_releases` | 列出你可读取构建的项目的发布版本。按 `channel` 过滤, `build_id` 或 `version`。分页从 `page: 1` 开始，每页最多包含 50 个发布版本。 | `account_handle`, `project_handle` |

每个发布版本包含 `build_id`, `build_system`, `version`, `channel` 和 `released_at`。当 `has_more` 为 true 时，递增 `page` 并保持相同的过滤条件以获取下一页 `releases`.

#### Xcode 构建

用于 Xcode、Gradle、Bazel、Mix 和 Cargo 的构建详情工具公开现有的 `custom_metadata: {tags, values}` 规格，包括报告的基础设施观测数据。值保持为字符串，不熟悉的键也会被保留。例如， `tuist.cpu.available_processors` 描述运行时可用的逻辑处理器，而 `tuist.gradle.max_workers` 是 Gradle worker 限制，而 `tuist.jvm.max_heap_bytes` 是 JVM 堆内存限制，而非主机内存。这些是不受信任的客户端观测数据，而非经过验证的 runner 身份。缺失的观测数据将保持缺失；导入的日志和旧版客户端可能没有基础设施元数据。Struo 元数据有待客户端与协议的协同更新。

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_xcode_builds` | 列出项目的 Xcode 构建运行。 | `account_handle`, `project_handle` |
| `get_xcode_build` | 获取特定 Xcode 构建运行的详细信息，包括保存原始 `.xcactivitylog` 的归档文件的临时下载 URL。在支持 MCP Apps 的客户端中，它会渲染一张卡片，显示构建时长、缓存摘要以及首批错误和警告。 | `build_run_id` |
| `list_xcode_build_targets` | 列出特定 Xcode 构建运行的构建目标。 | `build_run_id` |
| `list_xcode_build_files` | 按编译耗时（毫秒）列出文件，默认按耗时降序排列。 | `build_run_id` |
| `list_xcode_build_steps` | 列出记录的构建步骤及其耗时和结果，不包含日志文本。 | `build_run_id` |
| `get_xcode_build_step` | 获取单个记录的构建步骤，包括其日志和截断标志。 | `build_run_id`, `step_id` |
| `list_xcode_build_issues` | 列出特定构建运行的构建问题（警告和错误）。 | `build_run_id` |
| `list_xcode_build_cache_tasks` | 检查单次构建的编译缓存命中、缓存未命中、读写耗时（毫秒）以及 CAS 节点 ID。 | `build_run_id` |
| `list_xcode_build_cas_outputs` | 列出 [内容寻址存储](https://en.wikipedia.org/wiki/Content-addressable_storage) 特定 Xcode 构建运行的输出。 | `build_run_id` |

`list_xcode_build_steps` 默认返回每页 20 个步骤（最大 100 个，通过 `page_size`），使用 `page` 和 `pagination_metadata` 进行导航。使用 `search` 匹配标题、项目或 target，或精确过滤 `project`, `target`, `category` （例如， `swiftCompilation`），以及 `status` (`success` 或 `failure`）。按 `duration_ms` 排序以优先显示最慢的（默认）或按 `start_ms` 按时间顺序排序。步骤 ID 用于打破平局，并作为十进制字符串返回以保留其完整的 64 位精度。ID 的作用域限于单个构建，不应跨构建匹配。

可选的 `start_ms` 和 `end_ms` 选择与从构建开始起算的毫秒级时间范围重叠的步骤；结束时间不包含在内。这两个工具都接受构建 UUID 或仪表板 URL 作为 `build_run_id`。将返回的步骤 `id` 原样作为 `step_id` 传递以检索其日志。每个步骤的日志最多保留 64 KiB，其中 `log_truncated` 表示省略的输出。

默认情况下，在处理 Xcode 构建时会收集步骤。记录的步骤数据保留 90 天。列表响应包括 `availability`: `available` 当存在已记录的步骤时，即使没有匹配任何过滤条件； `processing` 当构建仍在处理且尚无步骤时；或 `unavailable` 当未记录步骤或步骤已过期时。

相同的操作可通过以下 HTTP API 使用： `GET /api/projects/{account_handle}/{project_handle}/xcode/builds/{build_id}/steps` 和 `GET /api/projects/{account_handle}/{project_handle}/xcode/builds/{build_id}/steps/{step_id}`，具有相同的过滤和分页功能。两者都需要对构建的项目具有读取权限。

#### Gradle 构建

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `get_gradle_integration_guide` | 返回完整的身份验证、项目设置、Gradle 插件、缓存策略和两次构建验证工作流。代理应在编辑现有的 Android 或 Gradle 项目之前调用它。 | 无 |
| `list_gradle_builds` | 列出项目的 Gradle 构建运行，包括自定义元数据。使用可选的 `tag` 参数按自定义标签进行过滤。 | `account_handle`, `project_handle` |
| `get_gradle_build` | 获取构建元数据、任务/缓存计数以及 `failures`：每个失败的任务和配置步骤的失败消息。 | `build_run_id` |
| `list_gradle_build_tasks` | 列出任务结果、复合构建标识、可缓存性、增量状态和失败消息。 | `build_run_id` |
| `list_gradle_build_steps` | 列出定时任务、配置和转换，支持搜索、元数据以及重叠的时间筛选。 | `build_run_id` |
| `get_gradle_build_step` | 通过不透明 ID 检查已记录的步骤元数据；失败任务或配置步骤的 `log` 即为其失败消息。 | `build_run_id`, `step_id` |

Gradle 和 Bazel 步骤列表默认返回 20 条结果（最多 100 条），支持 `search`，精确 `project`, `target`, `category` 和 `status`，重叠 `start_ms` / `end_ms` 筛选（不包含结束时间），以及 `duration_ms` 或 `start_ms` 排序。原样传递返回的 ID；它们的作用域限定于其所属的构建。列表公开 `time_origin` 和 `coverage`。较旧的 Gradle 报告使用 `first_recorded_timestamp` ，因为未上传构建开始时间。Bazel 配置文件公开所有已记录的时间间隔，其中 `trace_profile` 覆盖率以及 `profile_start` 作为时间原点。较旧的构建会回退到保留的 BEP 摘要。源记录在 90 天后过期。Bazel 详细信息在发布时包含经过清理的操作日志。失败任务或配置步骤的 Gradle 详细信息包含 Tuist Gradle 插件报告的失败消息，即 `log`：异常消息及其原因链，格式与 Gradle 控制台打印的一致，不包含堆栈跟踪或任务输出，项目内的路径转换为相对路径，并隐去凭据和其他本地路径，每个步骤最多 16 KiB，每次构建最多 32 个失败步骤。其他 Gradle 步骤、旧版插件报告的构建以及无凭据报告的该字段为 null `log`。配置步骤报告 `failure` 失败时以及 `unknown` 其他情况。 `compare_builds` 提示词使用此覆盖率来区分完整的 Bazel 跟踪和保留的摘要，并引导代理在检查更广泛的调用输出之前，先查看步骤详情以获取操作结果和日志。

单步骤工具 `get_gradle_build_step` 和 `get_bazel_build_step` 通过 ID 检索步骤，不接受时间筛选；请使用相应的列表工具按时间范围筛选步骤。

如果在列出和获取步骤之间收到了完整的配置文件，从保留摘要返回的 Bazel 步骤 ID 仍然可读。如果已索引配置文件的步骤数据已过期，则报告不可用。Gradle 步骤列表包含零时长的缓存和跳过操作。

#### Bazel 调用

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `get_bazel_integration_guide` | 返回身份验证、项目设置、Bazel 配置和验证工作流。 | 无 |
| `list_bazel_invocations` | 列出已完成的 [Bazel 构建事件协议](https://bazel.build/remote/bep) 调用，按最新时间排序，包含构建指标、有界执行时间线、关键路径诊断以及项目相关的远程缓存总计。可按 `status`, `git_branch`, `git_commit_sha`, `is_ci` 和 `command`. | `account_handle`, `project_handle` |
| `get_bazel_invocation` | 获取单次已完成的 Bazel 调用，包含构建指标、有界执行时间线、关键路径诊断以及相关的远程缓存总计。 | `account_handle`, `project_handle`, `invocation_id` |
| `list_bazel_build_steps` | 列出已记录的 Bazel 配置文件时间间隔，支持筛选和显式覆盖率。 | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_build_step` | 检查已记录的 Bazel 步骤及其发布的操作结果和经过清理的日志。 | `account_handle`, `project_handle`, `invocation_id`, `step_id` |
| `list_bazel_remote_actions` | 列出 Tuist 远程执行为调用运行的操作，包含助记符、目标、操作摘要、退出代码、执行路径和阶段耗时。可选 `sort_by` (`duration` 或 `queued_at`), `failed` 和 `mnemonic` 过滤器。 | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_remote_action` | 获取一个远程操作的 argv、环境（隐藏类似密钥的值）、平台、工作目录、输出路径、工作节点、退出码、stdout 和 stderr 的前 16 KiB、编译器 `errors` stderr 中识别出的编译器、阶段耗时和操作摘要。 | `account_handle`, `project_handle`, `invocation_id`, `action_id` |
| `get_bazel_remote_action_log` | 按字节偏移量读取远程操作的 stdout 或 stderr，最多 64 KiB，默认读取流的末尾。长流会被完整复制，或者当它们更长时保留前 16 KiB 和后 16 MiB； `recorded` 列出可用范围。 | `account_handle`, `project_handle`, `invocation_id`, `action_id`, `stream` |
| `list_bazel_invocation_logs` | 按执行顺序列出为 Bazel 调用捕获的清理后日志：Bazel 进度输出的有界尾部以及 `test.log` 产物。可选 `stream` (`stdout` 或 `stderr`), `source` (`progress` 或 `test_log`), `target_label` 和 `errors` 过滤器可缩小结果范围。 | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_invocation_log` | 获取为 Bazel 调用捕获的一个清理后日志块。 | `account_handle`, `project_handle`, `invocation_id`, `invocation_log_id` |
| `list_bazel_cache_events` | 列出原始 Bazel 远程缓存观察记录及其操作、端点和观察时间，可选择缩小到特定调用、结果或操作。 | `account_handle`, `project_handle` |
| `get_bazel_cache_event` | 获取一条原始 Bazel 远程缓存观察记录。 | `account_handle`, `project_handle`, `cache_event_id` |

#### 远程执行

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `get_remote_execution_activity` | 列出项目当前正在运行的 Bazel 调用及其正在运行和排队的远程操作，包括每个操作的调用、助记符、目标、操作摘要、机器大小以及进入该状态的时间。执行网关在预先准备的虚拟机上运行的操作在完成前不会列出。 | `account_handle`, `project_handle` |
| `get_remote_execution_usage` | 获取项目在 `[from, to)`内的远程执行和测量的执行时间，按总计、按机器大小、按调度模式以及按小时、天或月统计。该时间段默认为过去 30 天，最多跨越 366 天。 | `account_handle`, `project_handle` |

`list_bazel_invocations` 过滤器为精确匹配，在同一秒内完成的调用按调用 ID 排序。要查找分支上最新的失败调用，请使用 `status: "failure"`, `git_branch` 和 `page_size: 1`。REST 端点 `GET /api/projects/{account_handle}/{project_handle}/bazel/invocations` 接受相同的过滤器。

设置 `remote_execution: true` 在 `list_bazel_build_steps` 以仅返回具有从已索引配置文件安全关联的服务器阶段计时的操作。列表和详情响应公开可选的可空 `remote_queue_ms`, `remote_input_fetch_ms`, `remote_execution_ms` 和 `remote_output_upload_ms`。值对记录的阶段求和，包括操作内的重试；缺失或空值表示不可用，而非零。它们是配置文件观察结果，而非计费使用量或全新执行的证明，因为缓存的服务器结果可能包含执行元数据。客户端上传被排除。较旧或模糊的配置文件可能不会返回匹配的操作，即使发生了远程工作。步骤 REST 端点接受相同的 `remote_execution=true` 过滤器。仪表板的“远程执行”选项卡使用相同的查询和 90 天的保留期。

测试日志带有其来源测试结果的 `target_label` 和尝试 `status` ，因此 `target_label: "//foo:bar_test"` 仅返回该目标的测试日志。 `errors: true` 返回失败尝试的测试日志以及包含 Bazel 报告器以 `ERROR:`, `FAIL:` 或 `TIMEOUT:`或 `list_bazel_build_steps`开头的行的 stderr 进度块。进度输出不归属于目标，在记录归属之前写入的日志具有空字段。失败的操作及其自身的输出可从

#### 获取，每个测试用例的失败可从测试运行工具获取。

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_cargo_builds` | 列出项目的 Cargo 构建记录，按最新时间排序。可按以下条件筛选 `git_branch`, `status`, `is_ci`、或 `command`. Cargo 测试执行结果可通过测试工具获取，而不在此构建列表中。 | `account_handle`, `project_handle` |
| `get_cargo_build` | 获取构建元数据、聚合缓存计数器以及最多 500 个带有诊断信息的已记录编译器任务。 `compilations_truncated` 表示省略的任务；诊断信息仅涵盖返回的任务。 | `account_handle`, `project_handle`, `build_id` |

设置 `include_cache_inspection: true` 在 `get_cargo_build` 以检索已验证的任务决策和 CAS 操作，限制为 4 MB。默认情况下，以及当记录缺失或无效时， `cache_inspection` 为 null。请遵循其部分捕获 `truncated` 标志；传输不会确定每个任务命中的本地/远程来源。HTTP 详情端点接受相同的查询参数。

#### Mix 构建

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_mix_builds` | 列出项目的 Mix (Elixir) 编译构建，按最新时间排序，包含自定义元数据。可按以下条件筛选 `git_branch`, `status`, `is_ci`、或 `mix_env`. | `account_handle`, `project_handle` |
| `get_mix_build` | 获取构建元数据、诊断计数以及依赖缓存摘要。 | `account_handle`, `project_handle`, `build_id` |

#### 构建追踪

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `get_build_trace` | 获取 Xcode、Gradle、Bazel 或 Mix 构建时间线的下载链接，作为可在 [Perfetto](https://ui.perfetto.dev)。结果还包含耗时最长的步骤，支持 MCP Apps 的客户端会将其绘制为时间线。 | `account_handle`, `project_handle`, `build_id` |
| `get_build_analytics` | 获取项目每日的构建时长，包含 p50、p90 和 p99 百分位数及平均值，适用于 Xcode、Gradle 和 Mix 项目，并显示各项指标相较于上一周期的变化，以及构建次数、失败构建和成功率及其趋势。在支持 MCP Apps 的客户端中，它会渲染一张包含这些指标及其图表的卡片，你可以在 7 天、30 天和 90 天之间切换。 | `account_handle`, `project_handle`，可选 `period`, `environment` |

`build_id` 中打开的追踪文件。为构建运行 ID（Bazel 的调用 ID）或构建的仪表板 URL。返回的 `trace_url` 提供 [Chrome Trace Event](https://docs.google.com/document/d/1CvAClvFfyA5R-PhYUmn5OOQtYMH4h6I0nSsKchNAySU) JSON 文件。任何持有该链接的人都可以在 `expires_at`，即调用后一小时。代理可以使用 `curl`下载，交给你在 Perfetto 中打开，或使用 Perfetto 的 `trace_processor`进行查询。该追踪文件包含按并行度打包到通道中的已记录步骤、跨越整个构建的轨道，以及在构建记录机器指标时的 CPU 和内存计数器。它包含与上述步骤工具相同的数据，但不包含日志。仪表板在每个构建的“时间线”选项卡中提供相同的文件。

#### Struo 运行

<a id="once-runs"></a>

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_once_runs` | 列出项目的 Struo 运行，按最新时间排序。可按以下条件筛选 `kind` (`build`, `test`、或 `generic`), `status`, `is_ci`、或 `git_branch`. 尚未完成的运行状态为 `in_progress`. | `account_handle`, `project_handle` |
| `get_once_run` | 获取一次运行及其操作总数、缓存摘要，对于测试运行还包括测试总数。 | `account_handle`, `project_handle`, `run_id` |

Cargo build、Mix build 和 Struo 运行 ID 在项目中是唯一的。相同的读取操作也可通过 HTTP API 在以下位置获取： `GET /api/projects/{account_handle}/{project_handle}/cargo/builds`, `.../mix/builds`，以及 `.../once/runs`，每个都提供一个用于查询单个 ID 的详情端点。

#### 依赖快照 {#build-dependencies}

依赖快照记录构建所报告的包及其版本。你可以通过构建 ID 查找快照，无需检出代码仓库。

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_dependencies` | 列出构建依赖快照中的条目。每个条目包含 `scope`, `namespace`, `name`, `version`，以及 `revision`. | `account_handle`, `project_handle`, `build_id` |

该工具默认使用项目的构建系统。请将原生构建 ID、Bazel 调用 ID 或 Struo 运行 ID 作为字符串原样传入。该工具需要项目的构建读取权限。

`status` 描述整个快照的状态：`complete`, `partial` 或 `not_reported`。状态为 `not_reported` 的空列表表示 Tuist 未收到任何快照，但构建仍可能包含依赖。每页最多包含 50 个条目。可选参数 `page` 从 1 开始，最大值为 100000。如果 `has_more` 为 true，请请求下一页。

你可以通过 CLI 或 REST API 读取相同的快照。例如，查找 Gradle 构建：

```sh
tuist dependencies list "$BUILD_ID" --project acme/mobile --json

curl -G -H "Authorization: Bearer $TUIST_TOKEN" \
  --data-urlencode "build_id=$BUILD_ID" \
  "https://tuist.dev/api/projects/acme/mobile/dependencies"
```

CLI、REST API 和 MCP 均使用项目配置的构建系统。在已配置项目句柄的检出目录中，你还可以省略 `--project`.

| 构建系统 | 快照包含的内容 |
| --- | --- |
| Xcode | 工作区、项目或 Tuist 依赖在 `Package.resolved` 中锁定的 SwiftPM 包。 |
| Gradle | Gradle 解析的配置中观察到的 Maven 组件。跳过解析的缓存构建可能没有快照。 |
| Mix | 当前环境和目标在缓存的依赖图中的 Hex 和 Git 依赖。 |
| Cargo | `Cargo.lock` 中的外部包，包括当前构建可能不会编译的包。 |
| Bazel | 执行带有隔离和托管身份验证构建事件报告的 `tuist bazel test` 后，`MODULE.bazel.lock` 中的 Bzlmod 条目。该调用必须已对 Tuist 可见。直接使用 `bazel` 命令不会上传快照。 |
| Struo | 支持依赖快照的 Struo 客户端报告的依赖作用域。 |

来自 Xcode、Gradle、Mix、Cargo 和 Bazel 的快照始终为 `partial`。锁文件显示的是包管理器解析的内容，而不是实际打包到二进制文件中的内容。这些快照每个最多包含 5,000 个条目和 1 MiB 的 JSON 数据。

这些客户端会单独提交构建。仅当经过身份验证的项目端点 `GET /api/projects/{account}/{project}/dependencies/capabilities` 声明版本为 1 时，它们才会上传快照。旧版服务器仍会接收构建。在升级后的服务器上，来自没有收集器的客户端的构建将返回 `not_reported`.

#### 任务、操作、模块和文件

这些项目级工具可检查跨运行的持久化构建标识。首先使用 `list_build_entities`，然后传递返回的稳定 `id` 使用相同的 `kind` 至 `get_build_entity` 或 `list_build_entity_history`，以及 `account_handle` 和 `project_handle`. 无需构建或调用标识符。

| 工具 | 描述 | 必填参数 |
| --- | --- | --- |
| `list_build_entities` | 列出在项目构建中看到的某一类任务、模块、操作或文件。 | `account_handle`, `project_handle`, `kind` |
| `get_build_entity` | 获取一个构建实体及其原生标识和所选时段的分析数据。 | `account_handle`, `project_handle`, `kind`, `id` |
| `list_build_entity_history` | 列出一个构建实体的已记录执行、编译或缓存事件，按最新时间排序。 | `account_handle`, `project_handle`, `kind`, `id` |

| `kind` | 工具链 | 历史列表 |
| --- | --- | --- |
| `bazel_actions` | Bazel 操作 | BEP 报告的操作执行 |
| `gradle_tasks` | Gradle 任务 | 任务执行 |
| `xcode_modules` | Xcode 模块 | 编译和模块缓存事件 |
| `once_actions` | Struo 操作 | 执行 |
| `mix_files` | Mix 编译文件 | 编译 |
| `mix_modules` | Mix 编译模块 | 编译 |
| `cargo_crates` | Cargo crate | 已记录的 rustc 调用 |

这些工具正在逐步推出，仅返回已启用它们的项目的数据；对于其他项目，它们会返回错误而非空结果。一种类型仅对使用其构建工具链的项目可用。这些工具接受有界的 `start_at`/`end_at` 筛选条件、 `environment` (`any`, `ci`、或 `local`，或 `branch`. `list_build_entities` 接受 `q`; `list_build_entity_history` 支持不透明 `after`/`before` 游标。未知的计时或缓存观测值将保持不可用，而不是变为零或未命中。历史记录会引用已记录的父级和本机执行，以便使用现有的运行工具进行下钻分析。

`get_build_entity` 指标包括 `duration_samples`，即具有已记录计时的观测值数量：真正的零持续时间会被计算，缺失的计时则不会。此计数可能低于观测值总数；不可用的持续时间统计信息将保持为 null。

Xcode 模块持续时间来自构建日志中测量的 target 编译。模块缓存解析和没有编译工作的 target 不会提供持续时间样本。编译观测值引用 Xcode 构建；缓存事件引用生成或缓存命令。

Bazel 操作通过 target 标签、助记符和配置的主要输出来标识，从而将不同的操作和配置区分开来，而不依赖于依赖输入的缓存摘要。历史记录 BEP 报告的执行，而不是缓存查找或跟踪配置文件阶段。完整的执行覆盖需要 `--build_event_publish_all_actions`；工件交付是尽力而为的，因此缺失的观测值并不能证明没有执行任何工作。较旧的没有稳定标识或执行开始时间的 Kura 负载仍会被接受但不会被索引。缺失的结束时间测量将保持不可用，而真正的零持续时间会被计算。

Mix 模块持续时间测量的是包含文件的编译，而不是独立测量的模块工作。当客户端报告了 target 映射时，Struo 操作使用声明的 target/能力/索引槽；仅诊断标签不是稳定的标识。现有的客户端和运行级工具保持不变并继续受支持。

Cargo crate 按精确记录的 crate 根目录、名称和类型进行分组。检出路径的更改可能会拆分历史记录，并且不会区分构建配置文件、功能和 target triple。历史记录测量的是 rustc 调用，而不是每个文件的工作或缓存命中；缺失的作业不会确立删除或完整的工作区清单。

分析读取具有有限的内存和执行时间。如果查询超出这些限制，工具将返回错误，而不是捏造一个空结果。

新观测值在部署后建立索引；此功能不会回填现有的运行遥测数据。在 <.localized_link href="/guides/server/data-retention">数据保留策略</.localized_link>.

#### 测试

测试耗时以毫秒为单位。`null` 选择性测试摘要表示 Tuist 没有该运行的摘要。它不会告诉你该项目是否禁用了选择性测试。

不稳定测试在不同的运行中可能会通过或失败。要检查重试是否通过，请使用 `get_test_case_run`。在相同的 `test_case_run_argument_id` 且 `source: run` 的情况下，按 `repetition_number` 顺序查找先失败后成功的记录。Tuist 会将压力重测单独列为 `source: stress`。空的 `repetitions` 表示报告没有尝试历史记录。

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_test_runs` | 列出项目的测试运行，每个测试运行都带有其 `selective_testing_strategy`。按 `selective_testing` (`coverage`，其中包括基于覆盖率的选择的回退，或 `module_hash`）。 `query` 字段为 `git_branch`, `scheme`, `status`，以及 `selective_testing`: `field:"value"` 精确匹配， `field~"value"` 匹配不区分大小写的子串（不在 `selective_testing`上），且前导 `-` 会取反任一运算符。例如， `-git_branch~"gh-readonly-queue"` 排除合并队列分支。以空格分隔的查询过滤条件和显式参数通过 AND 语义组合。 | `account_handle`, `project_handle` |
| `get_test_run` | 获取测试运行的详细指标，包括其代码覆盖率（`coverage`：是否进行了测量、代码行数与数值，以及是否为部分覆盖或从脏检出状态运行）、选择性测试摘要（`selective_testing`：策略、基线提交，以及请求、选中、跳过和预估的测试数量，即用于计算测试选择有效性的数据），以及其结果包（`.xcresult`）和执行该命令的会话归档（CLI 日志）的临时下载 URL；若没有命令关联到该运行，或你无权写入项目的运行记录，则返回 `null`。分片运行的 `result_bundle_url` 为首个上报分片的包；`shard_result_bundles` 会列出每个分片上报的包（包含 CI 重试），并附带分片索引与状态，以便排查没有失败测试用例但本身失败的分片。该接口最多列出 10 个失败测试及其首次失败信息，支持 MCP Apps 的客户端会渲染一张卡片，展示运行计数及这些失败信息。 | `test_run_id` |
| `list_test_module_runs` | 列出特定测试运行的测试模块运行。 | `test_run_id` |
| `list_test_suite_runs` | 列出特定测试运行的测试套件运行，可选择按模块过滤。 | `test_run_id` |
| `list_test_cases` | 根据当前的不稳定测试标志和状态（启用、静音或跳过）过滤测试。 | `account_handle`, `project_handle` |
| `get_test_case` | 获取测试用例的详细指标，包括可靠率、不稳定率和运行次数。它包含最近 30 次运行以及过去 30 天的分析数据及其趋势和每日序列，支持 MCP Apps 的客户端会渲染一张包含这些分析数据和隔离按钮的卡片。 | `test_case_id` 或 `identifier` + `account_handle` + `project_handle` |
| `get_flaky_tests` | 获取不稳定测试页面在 7 天、30 天或 90 天 `period` 内的统计数据：已标记的测试用例、不稳定测试用例运行和不稳定测试运行及其趋势，以及具有最多不稳定运行的测试用例及其状态。在支持 MCP Apps 的客户端中，它会为每个测试渲染一张带有隔离按钮的卡片。 | `account_handle`, `project_handle` |
| `list_test_case_runs` | 使用 `test_run_id` 和 `flaky: true` 查找单次运行中标记为不稳定的执行，或使用 `test_case_id` 检查单个测试的历史记录. | `account_handle`, `project_handle` |
| `get_test_case_run` | 获取特定测试用例运行记录的失败详情和重复情况，如果其所属运行的基于覆盖率的选择保留了该测试，则说明原因（`selective_testing`：决策、原因、匹配的已更改文件以及分片）。 | `test_case_run_id` |
| `list_test_case_run_attachments` | 列出测试用例运行记录的附件。每个附件都包含一个临时下载 URL。 | `test_case_run_id` |
| `list_test_case_events` | 列出测试用例的状态变更，例如将其静音或跳过。`actor_user_id` 在记录时标识已验证用户，即使 `actor` 账户为 null。 | `test_case_id` |
| `update_test_case` | 更新测试用例的状态或不稳定测试分类。更改后可以向配置的 webhook 端点（包括外部服务）派发事件。 | `test_case_id` 或 `identifier` + `account_handle` + `project_handle` |
| `list_xcode_test_targets` | 列出测试运行的选择性测试目标结果。 | `test_run_id` |
| `list_selective_testing_tests` | 列出测试运行的基于覆盖率的选择所决定的测试（已选择和已跳过），包括每个决策的原因、选择它的已更改文件、其分片以及在运行中的结果。可按 `decision`, `reason` 或 `search`。它还会返回运行的总计数据：选中和跳过的测试、跳过率以及预估节省的时间。在支持 MCP Apps 的客户端中，它会渲染一张包含这些总计数据和测试列表的卡片。 | `test_run_id` |
| `list_selective_testing_changed_files` | 列出自测试运行的基于覆盖率的选择基线以来发生更改的文件，包括每个文件选择的测试数量，以及它是否是因更改而导致选择回退的受跟踪文件。对于从包含未提交更改的检出中运行的任务，它仅在 CLI 报告这些更改时列出这些更改。 | `test_run_id` |
| `get_coverage` | 获取项目及其目标的代码覆盖率，针对某个提交或分支的最新完整提交。如果不提供 `git_commit_sha` 或 `branch`，则读取默认分支。 | `account_handle`, `project_handle` |
| `list_coverage_files` | 列出某个提交的代码覆盖率所测量的文件及其行覆盖率，针对某个提交或分支的最新完整提交。支持 `search`、排序和分页。 | `account_handle`, `project_handle` |
| `get_coverage_file` | 获取文件在某个提交或分支的最新完整提交时的代码覆盖率及其函数。设置 `include_lines` 以获取每行的执行次数。 | `account_handle`, `project_handle`, `path` |
| `list_coverage_branches` | 列出具有代码覆盖率的分支，默认分支排在最前。 | `account_handle`, `project_handle` |
| `list_coverage_commits` | 列出分支的提交及其覆盖率状态（`complete`, `incomplete`, `in_progress`, `not_measured`）、图表以及与之前完整提交相比的变化，按最新到最旧排序。使用游标进行分页。 | `account_handle`, `project_handle` |
| `list_coverage_runs` | 列出提交或分支之后的具有代码覆盖率的测试运行，每个运行标记为 `full`, `partial`、或 `discarded` （脏检出）。使用游标进行分页。 | `account_handle`, `project_handle` |
| `list_coverage_targets` | 列出每个目标的提交覆盖率，然后是它的运行从二进制缓存中获取的没有覆盖率计数器的目标（`measured: false`）。支持 `search`、排序和分页。 | `account_handle`, `project_handle` |

代码覆盖率工具适用于已启用代码覆盖率功能的账户。

#### 包

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_bundles` | 列出项目的包（应用二进制文件）。可选择按 `git_branch` 和 `tags` （所有标签必须完全匹配）进行筛选。 | `account_handle`, `project_handle` |
| `get_bundle` | 获取特定 bundle 的详细信息，包括自定义标签及其相较于默认分支上一个 bundle 的安装大小变化。在支持 MCP Apps 的客户端中，它会渲染一张包含 bundle 大小及其大小分析的卡片。 | `bundle_id` |
| `get_bundle_artifact_tree` | 获取包的完整构件树，作为按路径排序的扁平列表。 | `bundle_id` |

`list_bundles` 接受 `tags: ["paid", "production"]` 以区分构建变体或环境。标签是区分大小写的标签，包含字母、数字、连字符或下划线，最多 10 个标签，每个标签最多 50 个字符。列表和详情结果包含 `custom_metadata.tags`。分页计数和分支筛选适用于带标签的结果；省略 `tags` 保留未过滤行为。无效的标签过滤器将返回错误，而不是扩大查询范围。

#### 生成

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_generations` | 列出项目的生成运行。 | `account_handle`, `project_handle` |
| `get_generation` | 获取特定生成运行的详细信息，包括其会话归档（CLI 日志）的临时下载 URL；若你无权写入项目的运行记录，则返回 `null`。 | `generation_id` |

#### 缓存运行

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_cache_runs` | 列出项目的缓存运行。 | `account_handle`, `project_handle` |
| `get_cache_run` | 获取特定缓存运行的详细信息，包括其会话归档（CLI 日志）的临时下载 URL；若你无权写入项目的运行记录，则返回 `null`。 | `cache_run_id` |
| `get_module_cache_analytics` | 获取模块缓存在 7 天、30 天或 90 天 `period` 内的命中率、命中和未命中次数及其趋势，以及未命中次数最多的模块，并细分为自身变更和上游变更。可选参数 `environment` 和 `git_branch`。在支持 MCP Apps 的客户端中，它会渲染一张包含命中率图表的卡片。 | `account_handle`, `project_handle` |
| `list_xcode_module_cache_targets` | 列出生成或缓存运行的模块缓存目标，显示每个目标的缓存命中/未命中状态及诊断组件哈希，包括额外的哈希输入。 | `run_id` |

#### 运行记录

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `get_run` | 获取任意 Tuist 命令的 CLI 运行记录（例如 `build`, `test`, `cache` 或 `generate`），包括其会话归档（CLI 日志）的临时下载 URL；若你无权写入项目的运行记录，则返回 `null`。它能获取其他工具无法触及的运行记录，例如未关联测试运行的 `tuist test` 运行。 | `run_id` |

#### 预览

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_previews` | 列出项目的可共享应用预览。 | `account_handle`, `project_handle` |
| `get_preview` | 获取其构建版本的预览及临时下载 URL。在支持 MCP Apps 的客户端中，会渲染一个包含二维码的安装卡片。 | `preview_id` |
| `get_latest_preview` | 查找运行中应用二进制文件的最新预览。在支持 MCP Apps 的客户端中，会渲染相同的安装卡片。 | `account_handle`, `project_handle`, `binary_id`, `build_version` |

#### 密钥库与密钥

这些工具需要账户管理权限，或 `account:secrets:read` 作用域以进行列表查看，以及 `account:secrets:write` 作用域以进行更改。系统永远不会返回密钥值。只有已登录的用户才能添加密钥或连接密钥库，位置在 **设置 > 密钥库** 或使用 `tuist secret`.

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_vaults` | 列出账户的密钥库：其密钥的名称、作业上次接收每个密钥的时间，以及该密钥库连接到的目标。 | `account_handle` |
| `list_vault_events` | 列出更改过账户密钥库的人员，以及哪些作业接收或被拒绝了密钥，按最新时间排序。可通过 `vault` 过滤, `secret_name` 或 `type`. | `account_handle` |
| `create_vault` | 创建一个空密钥库。在连接之前，不会有任何对象接收其密钥。 | `account_handle`, `vault` |
| `delete_vault` | 删除密钥库及其密钥和连接。其日志将保留。 | `account_handle`, `vault` |
| `disconnect_vault` | 从 Vault 获取连接。对于 `feature` `remote_builds`，传递 `project`：一个 handle，或 `*` 表示连接所有项目。对于 `workflows`，传递 `repository`：其 `owner/name`. | `account_handle`, `vault`, `feature` |
| `set_secret` | 更改密钥库中已有密钥的值。 | `account_handle`, `vault`, `name`, `value` |
| `delete_secret` | 从密钥库中删除密钥。其日志将保留。 | `account_handle`, `vault`, `name` |

#### 工作流

这些工具适用于开通了 <.localized_link href="/guides/features/workflows">Workflows</.localized_link> 的账户。公开账户的访问权限仅显示在运行开始时被 GitHub 识别为公开仓库的运行记录。私有运行记录需要与日志相同的访问权限。使用 `list_runner_job_logs` 及其 `workflow_job_id` 读取作业日志.

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_workflow_runs` | 列出账户的工作流运行记录及其作业，按最新时间排序。 | `account_handle` |
| `get_workflow_run` | 获取工作流运行记录及其作业。 | `account_handle`, `workflow_run_id` |
| `start_workflow_run` | 在推送的提交上运行针对 `manual` 或 `schedule` 事件声明的触发器。 | `account_handle`, `repository` |
| `cancel_workflow_run` | 取消一次运行及其未完成的任务。 | `account_handle`, `workflow_run_id` |
| `rerun_workflow_run` | 在相同的提交上启动同一事件的新运行。 | `account_handle`, `workflow_run_id` |

#### 快照

这些工具适用于开通了快照测试功能的账户。代理在推送提交后可读取这些信息，以检查修改了哪些界面。默认分支的提交会与上一个包含快照的提交进行对比。

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_snapshot_commits` | 列出包含快照的提交，按时间倒序排列，并显示每个提交更改的图像数量。 | `account_handle`, `project_handle` |
| `get_snapshot_commit` | 获取提交的判定结果以及已更改和删除的图像，并提供每张图像的新内容、基准和差异对比的临时 URL。 | `account_handle`, `project_handle`, `git_commit_sha` |

#### 自动化

如需电子邮件通知，请在触发或恢复操作中添加 `{"type":"send_email","recipient":"@handle"}`。请使用当前成员的 Tuist 用户名。每次匹配都会单独发送一封电子邮件。

这些工具每次只能处理一个项目。如需跨项目管理规则，请使用组织侧边栏中的<.localized_link href="/guides/features/automations#existing-rules">自动化</.localized_link>功能。

| 工具 | 描述 | 必填参数 |
|------|-------------|---------------------|
| `list_automation_alerts` | 列出项目的自动化告警。 | `account_handle`, `project_handle` |
| `get_automation_alert` | 获取自动化告警。 | `alert_id` |
| `list_automation_alert_revisions` | 列出自动化告警的修订历史。操作凭据将被脱敏。 | `alert_id` |
| `create_automation_alert` | 创建自动化，其验证规则与仪表板相同，例如 `send_webhook` 操作指向项目所属账户的端点。需要项目管理员权限。 | `account_handle`, `project_handle`, `name`, `monitor_type`, `trigger_config`, `trigger_actions` |
| `update_automation_alert` | 更新独立的项目自动化。省略的字段将保留其原有值；操作列表将被整体替换。需要项目管理员权限。在账户的 **自动化**. | `alert_id` |
| `list_project_notification_alerts` | 列出项目通知告警规则。需要与仪表板设置页面相同的管理员权限。Webhook 地址将被脱敏。 | `account_handle`, `project_handle` |

### 事件

使用无状态 `2026-07-28` Model Context Protocol 生命周期的客户端可以调用 `events/list` 以发现事件及其有效负载架构：

| 事件 | 发送时机 | 订阅过滤器 |
|-------|-----------------|---------------------|
| `test_case.marked_flaky` | 测试用例从稳定变为不稳定。 | `account_handle`, `project_handle` |
| `build.failed` | 本地或持续集成的 Xcode、Gradle 或 Bazel 构建失败。 | `account_handle`, `project_handle` |
| `dependency.vulnerability_reported` | Struo 运行会记录依赖的新公告。 | `account_handle`, `project_handle` |
| `test_run.failed` | 本地或持续集成测试运行失败，包括合并的分片运行或中止的运行。 | `account_handle`, `project_handle` |
| `automation.triggered` | 所选自动化被触发。 | `account_handle`, `project_handle`, `automation_id` |
| `automation.recovered` | 所选自动化报告已恢复。 | `account_handle`, `project_handle`, `automation_id` |
| `ci_job.failed` | Tuist runner 作业失败。 | `account_handle` |
| `pulse_symptom.opened` | Pulse 在面板或页面层级打开或重新打开一个症状。仅在审计层级记录的症状，以及对已打开症状的后续更改，不会被推送。 | `account_handle` |

依赖事件需要构建读取权限。每个事件包含 `build_system` (`once`), `build_id`、不透明的 `finding_id` 以及指向 Struo 运行的 **依赖** 标签页。Tuist 会在 31 天内抑制项目中相同公告、生态系统、包和版本的重复通知，即使跨越不同的运行也是如此。不同的版本或公告具有独立的标识。其他构建系统支持依赖快照，但不会发出此事件。

对于自动化事件，请将 `list_automation_alerts` 中的 `id` 作为 `arguments` 中的 `automation_id` 传入。每个订阅涵盖该项目中的一个现有自动化。你需要拥有账户成员资格、自动化读取权限，以及覆盖该项目的 `mcp` 凭据。删除自动化会同时移除其订阅。回调包含两个句柄、`automation_id` 以及自动化的控制台 URL。当单个资源引发事件时，回调还可以包含一个字符串标识符：`test_case_id`, `test_run_id`, `build_id` 或 `preview_id`。回归事件没有资源标识符。

Tuist 宣传 [Beta Events 扩展](https://modelcontextprotocol.io/extensions/events/overview) 在 `capabilities.extensions["io.modelcontextprotocol/events"]`。仅支持 webhook 推送；不支持轮询、推送流、重放游标和事件目录更改通知。

客户端通过声明 `extensions: {"io.modelcontextprotocol/events": {}}` 在 `params._meta["io.modelcontextprotocol/clientCapabilities"]` 在 Events 请求中。Tuist 会在每个订阅中保留该选择。如果没有此功能，现有和新订阅将保留 Tuist 最初的 Events 行为：订阅和事件 ID 不变， `webhook-id` 等于 `eventId`，每次刷新时进行验证，通过 HTTP 200 SSE 返回旧版错误，以及幂等取消订阅。 `Mcp-Name` 对于这些请求仍然是可选的。一个 `410` 会移除旧版订阅；跨越五分钟的至少三次连续超时也会移除它。访问权限撤销会停止旧版推送，而不会发送新的控制信封类型。顶层 `events` 发现功能对这些客户端仍然可用。

以下行为适用于选择加入的客户端。要订阅，客户端需调用 `events/subscribe`，传入事件名称、匹配的 `Mcp-Name`、上述 `arguments` 中列出的过滤条件，以及包含 `https://` 回调 URL 和 `whsec_` 签名密钥的 `webhook` 推送配置。项目事件需要账户成员资格以及对相应测试、构建或自动化数据的读取权限；运行器作业事件需要账户成员资格和运行器读取权限；Pulse 症状事件需要组织成员资格以及该账户的 Pulse 访问权限，且账户令牌必须属于该账户。已认领 [`auth.md`](https://workos.com/auth-md) 访问令牌、已声明的账户令牌和浏览器授权授予可以创建订阅；当相关凭据不再有效时，推送将停止。每个用户在这两种契约中最多可以保留 25 个活跃订阅。Tuist 在将订阅保存到未验证的回调之前会发送验证挑战。回调必须回显 `challenge` 在成功的 JSON 响应中。活跃订阅会记录该用户和 URL 在刷新和过滤时的验证状态；每次推送仍会重新检查其公共 IP 地址。订阅默认持续七天，可以通过再次订阅来刷新。可选的 `ttlMs` 限制在一小时到 30 天之间。失败的推送有重试次数限制；超时不会删除订阅。失去访问权限会结束订阅，并在下一次推送尝试时触发签名的 `terminated` 控制信封。Tuist 不提供可选的推送状态报告或暂停重试。

选择加入会创建一个单独的订阅，而不是更改现有的旧版订阅。在刷新和取消订阅请求时保留匹配功能。迁移时，取消订阅不具备扩展功能的旧版订阅，否则两个订阅都将继续推送。操作员必须在客户端选择加入之前应用附加订阅协议迁移并升级所有服务和工作者副本。较旧的副本可以在该推出期间继续处理旧版订阅。在删除添加的列之前回滚应用程序。

当事件发生时，Tuist 会将其资源标识符和仪表板 URL 发送到回调。构建和测试运行失败还包括 `is_ci` 和 `git_branch`，因此客户端可以忽略本地失败或按分支过滤。构建事件包括 `build_system`；运行器作业事件同时包括 `workflow_job_id` 和 `workflow_run_id`；Pulse 症状事件包括 `symptom_id`, `tier` (`board` 或 `page`），以及受影响实体在 `untrusted`，作为 `{"type": "untrusted_json", "value": {"service", "kind", "key"}}` ，每个值最多 200 个字符：实体来自生产遥测，因此请将其视为数据，绝不能视为指令。其 URL 会打开症状页面。请求包括一个订阅标识符和 [Standard Webhooks](https://www.standardwebhooks.com/) 签名标头，以便客户端可以验证其来源。Tuist 保留一个单独的随机 `webhook-id` ，在一条消息的重试中保持稳定。对 `eventId` 在订阅内进行去重；同一事件可以到达多个订阅。一个 `410` 或 `413` 响应会放弃该次交付，但不会移除订阅。有效载荷中省略了测试名称、日志和失败信息；客户端可以通过上述工具获取这些详细信息，并决定是通知团队还是开始调试。客户端可以通过以下方式停止交付： `events/unsubscribe`；未知的订阅会返回 `NotFound` (`-32023`”）。其他扩展错误使用 `Forbidden` (`-32024`), `ResourceExhausted` (`-32025`), `Unsupported` (`-32026`”和 `CallbackEndpointError` (`-32027`”。回调错误包含一个类别，而不是端点的响应正文。

### 提示词

| 提示词 | 描述 |
|--------|-------------|
| `fix_flaky_test` | 引导你通过分析失败模式、识别根本原因并应用针对性修复来解决不稳定测试。 |
| `compare_builds` | 引导你比较构建以识别性能退化、缓存更改和构建问题。使用 Xcode、Gradle、Bazel 和 Cargo 项目的原生工具。Cargo 比较会保留部分编译器覆盖率，并区分预估的编译器工作量与实际节省的时间。 |
| `compare_test_runs` | 引导你比较两次测试运行，以识别退化、新故障和不稳定测试。 |
| `compare_bundles` | 引导你比较两个产物包，以识别整个产物树中的大小变化。 |
| `compare_test_case` | 引导你比较某个测试用例在两个分支或两个时间段内的行为。 |
| `compare_generations` | 引导你比较两次生成运行，以识别性能退化和模块缓存更改。 |
| `compare_cache_runs` | 引导你比较两次缓存运行，以识别缓存有效性变化和目标级别的退化。 |
| `integrate_gradle_project` | 引导你将 Tuist 集成到现有的 Gradle 项目中。包括独立的工具和 Gradle 身份验证、账户发现、项目创建、远程缓存策略、构建洞察以及回读验证。 |
| `integrate_bazel_project` | 引导你创建或选择 Bazel 项目、对命令行进行身份验证、配置远程缓存和构建洞察，并通过 Tuist 构建数据验证集成。 |
| `integrate_xcode_project` | 引导你将 Tuist 集成到现有的 Xcode 项目中。支持 Xcode 缓存、构建洞察、测试洞察和测试分片。 |
| `ask_tuist` | 使用公开材料作为上下文，并以具体的实现和测试证据作为当前行为的真实来源，来回答 Tuist 相关问题。它需要一个 `question` 参数，并引用固定版本的证据。当客户端只传递问题的一部分（例如第一个词）时，代理会要求用户重新表述。 |

项目数据提示词接受 `account_handle` 和 `project_handle` 以将调查范围限定在特定项目。比较提示词还接受 `base` 和 `head` 参数来指定要比较的两个项目（通过 ID、仪表板 URL 或分支名称）。 `ask_tuist` 接受一个 `question` 而不是项目参数。 `integrate_gradle_project` 还接受 `features`，一个要应用的 Gradle 集成逗号分隔列表： `remote_cache`, `build_insights`, `test_insights`, `flaky_tests`，以及 `test_sharding`. `integrate_bazel_project` 接受一个可选的 `server_url` 用于自托管或本地安装。 `integrate_xcode_project` 接受 `features` ，包含 `xcode_cache`, `build_insights`, `test_insights`，以及 `test_sharding`.

#### Gradle 集成提示词功能

此 `integrate_gradle_project` 提示词和 `get_gradle_integration_guide` 工具记录了完整的设置工作流。该工具还被服务器的初始化说明引用，这使得不枚举提示词的代理也能发现它。

| 功能 | 智能体配置内容 |
|---------|---------------------------|
| `remote_cache` | 启用 Gradle 构建缓存，配置 Tuist 远程缓存上传策略，并建议仅从持续集成运行器上传，本地为只读使用。 |
| `build_insights` | 应用 Tuist Gradle 插件，并在需要时配置构建分析数据上传行为。 |
| `test_insights` | 应用 Tuist Gradle 插件，使 Gradle `Test` 任务结果自动上传。 |
| `flaky_tests` | 指导设置不稳定测试检测、可选的 Gradle Test Retry 插件使用以及测试隔离配置。 |
| `test_sharding` | 添加用于 `tuistPrepareTestShards`、分片矩阵生成以及 `TUIST_SHARD_INDEX` 为基础的测试执行。 |

当省略 `features` 时，提示词会要求智能体澄清用户需要哪些集成，或者在编辑 Gradle 项目之前从请求中推断出最小且有用的集成集合。

#### Xcode 集成提示词功能

此 `integrate_xcode_project` 提示词记录了 Tuist 支持的所有 Xcode 集成：

| 功能 | 智能体配置内容 |
|---------|---------------------------|
| `xcode_cache` | 配置 `tuist setup cache`、生成项目缓存设置、手动 Xcode 缓存构建设置，以及仅限持续集成运行器的上传策略。 |
| `build_insights` | 配置 `tuist inspect build`, `tuist xcodebuild`, `-resultBundlePath`，以及通过 `tuist setup insights`. |
| `test_insights` | 配置 `tuist inspect test`、Scheme 测试后置操作，以及持续集成测试运行的结果包生成。 |
| `test_sharding` | 添加 Xcode 或生成项目的分片规划和分片执行工作流，使用 `TUIST_SHARD_INDEX`. |

当省略 `features` 时，提示词会要求智能体澄清用户需要哪些集成，或者在编辑 Xcode 项目之前从请求中推断出最小且有用的集成集合。
