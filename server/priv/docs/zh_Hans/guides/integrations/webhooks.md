---
{
  "title": "Webhook",
  "titleTemplate": ":title | 集成 | 指南 | Tuist",
  "description": "为 Tuist 事件订阅 HTTPS 端点，使用签名负载验证投递，并在控制台中检查每次投递尝试。"
}
---
# Webhook {#webhooks}

Webhook 让你的系统能够在 Tuist 内部发生变化时立即做出响应。每当发生相关事件（例如观察到新的测试用例、预览完成上传、不稳定测试得到修复）时，Tuist 都会向你订阅了该事件类型的每个端点发送 HTTP POST 请求。请求体是一个 JSON 信封，每次投递都会携带一个签名标头，你可以使用端点的签名密钥对其进行验证。

你只需注册目标 URL 并选择需要的事件，Tuist 会负责签名、重试以及生成投递审计日志。

## 接收 Webhook 的步骤 {#steps}

你可以通过以下步骤开始在应用中接收事件通知：

1. [确定事件](#event-types) 你的应用需要接收的事件。
2. [创建 Webhook 端点](#create-an-endpoint) 作为本地服务器上的 HTTP 端点（URL）。
3. 通过以下方式处理来自 Tuist 的请求： [解析负载](#payload) 并返回 [2xx 状态码](#responding) 以便 Tuist 将投递标记为成功。
4. [验证签名](#verify-signature) 对每个请求进行验证，以证明其来自 Tuist。
5. 使用 [事件日志](#inspect-deliveries) 在 Tuist 控制台的事件日志中进行调试。

## 事件类型 {#event-types}

Tuist 根据事件描述的资源对事件进行分组。信封中的 `type` 字段使用点分表示法（`{resource}.{action}`），与你在控制台中订阅的值相同。

{{webhook_events_table}}

后续将提供更多事件类型。如果你需要我们尚未发出的事件类型，请告诉我们，我们会将其添加到目录中。

## 创建端点 {#create-an-endpoint}

端点按账户进行配置。打开 **Webhook** 在账户设置中，点击 **添加端点**, 并提供以下信息：

- **名称**  - 端点在列表中的显示名称。
- **端点 URL**  - 必须使用 `https://`.
- **要监听的事件**  - 选择特定事件，或使用 **全选** 在组级别。只有当订阅的事件之一触发时，Tuist 才会向该端点发送 POST 请求。

![包含两个 Webhook 端点的端点列表，每个端点各订阅了两个事件](/images/guides/integrations/webhooks/endpoints.png)

保存时，Tuist 会生成一个新的签名密钥并仅显示一次。请立即将其复制到应用的配置中，因为你无法再次从控制台获取它。如果丢失，请使用 **轮换密钥** 在端点的操作菜单中点击以生成新密钥。

<img src="/images/guides/integrations/webhooks/create-endpoint.png" alt="The Webhook endpoint creation modal with name, URL, and grouped event-type checkboxes" style="max-width: 500px;" />

## 负载 {#payload}

每次推送都是一个单独的 JSON 对象。信封将特定于事件的资源快照包装在元数据中，你可以使用这些元数据对推送进行去重、路由和审计：

| 字段     | 描述                                                              |
| --------- | ------------------------------------------------------------------------ |
| `id`      | 此次推送的唯一 UUID。在触发重试时，可使用它进行去重。 |
| `type`    | 点分事件类型，例如 `test_case.updated`.                         |
| `created` | Tuist 将推送加入队列的 Unix 时间戳（秒）。           |
| `object`  | 资源快照。具体结构取决于事件类型。              |

每种事件类型的精确负载架构记录在 [Tuist API 参考文档](https://tuist.dev/api/docs#section/Webhook-events) 下的 **Webhook 事件** ——每个事件都有一个匹配的 `WebhookXxxEvent` 架构位于 `components.schemas` 下，你可以从代码生成器中通过 `$ref` 引用它。

`test_case.updated` 负载还包含一个 `events` 数组，用于列出导致写入的状态变更（`marked_flaky`, `muted`, `unskipped`, …). `actor_user_id` 标识执行手动编辑的用户，即使其旧版账户 ID（`actor_id`）为 null。旧版服务器可能会省略 `actor_user_id`. `alert_id` 标识触发变更的自动化告警。

测试用例快照包含 `account_handle`, `project_handle`，以及指向仪表板中测试用例的 `url`。

### 项目事件 {#project-events}

直接订阅这些事件即可接收账户中所有项目的通知，无需创建自动化规则。每个 `object` 都包含 `project_id`.

- `build.failed` 包含 `build_system`, `build_id`（Bazel 的调用 ID）、`is_ci` 和 `git_branch`.
- `test_run.failed` 包含 `test_run_id`, `is_ci` 和 `git_branch`.
- `preview.published` 包含 `preview_id`。与 Tuist 创建预览记录时触发的 `preview.created` 不同，此事件会等待上传完成。来自远程构建的私有上传不会触发此事件。

通过网络信任且未提供凭据报告的构建和测试失败不会发送 Webhook。未知分支显示为空字符串。

### 自动化事件 {#automation-events}

要接收特定规则的事件，请订阅 `automation.triggered` 或 `automation.recovered`。在<.localized_link href="/guides/features/automations">自动化</.localized_link>中，勾选 **位置** 并添加 **发送 Webhook** 下的 **内容** 或 **恢复**, 。此时只会显示账户中订阅了匹配事件的端点。一次性事件（例如 **预览已发布** ）没有恢复操作。

`automation` 字段包含自动化的 `id`, `name` 和 `monitor_type`。`object` 包含测试用例快照、上述项目事件字段，或被监控指标的 `project_id`, `category`, `current`, `previous`, `deviation` 和条件设置。<.localized_link href="/guides/integrations/amp">Amp</.localized_link> 使用这些事件在测试变为不稳定测试时唤醒线程。

对于 **支出**, 选择 `automation.triggered`。该规则覆盖整个组织，且没有项目或恢复操作。其 `object` 包含 `account_name`, `product`, `measure` (`actual` 或 `projected`), `amount_cents`, `threshold_cents`, `currency` (USD)、`period_start` 和 `period_end`.

### 快照事件 {#snapshot-events}

当项目默认分支上的提交更改或移除了<.localized_link href="/guides/features/snapshots">快照</.localized_link>（与上一个包含这些快照的默认分支提交相比）时，无论是否经过拉取请求审查，都会发送 `snapshot.changed`。仅新增快照不会触发此事件，且该事件绝不会导致 CI 失败。一个事件涵盖该提交的所有集合、分片和重新运行：Tuist 会在你的 CI 运行 `tuist coverage complete` 后发送此事件，若未运行，则在最后一个结果产生五分钟后发送。数小时后重新运行 CI 可能会再次发送该事件，因此请使用 `git_commit_sha` 来识别已处理过的提交。

`object` 包含 `account_handle` 和 `project_handle`、用于比较的 `git_commit_sha` 和 `previous_commit_sha`、指向仪表板中该提交的 `url`，以及前 100 个已更改的 `images`。当提交信息包含 `Amp-Thread-ID` 尾部信息且项目已连接到其 GitHub 仓库时，`amp_thread_id` 和 `amp_thread_url` 会指明执行此更改的 Amp 线程，以便你的接收器将事件转发至该线程。

### 请求标头 {#request-headers}

每个请求还包含以下 HTTP 标头：

| 标头              | 描述                                                                                   |
| ------------------- | --------------------------------------------------------------------------------------------- |
| `Content-Type`      | 始终为 `application/json`.                                                                    |
| `User-Agent`        | `Tuist-Webhooks/1.0`.                                                                         |
| `Tuist-Event-Id`    | 与正文中的 `id` 相同的 UUID——如果你在解析负载之前记录标头，这会非常方便。     |
| `Tuist-Event-Type`  | 与正文中的 `type` 相同的字符串。                                                            |
| `Tuist-Signature`   | HMAC-SHA256 签名，格式为 `t={timestamp},v1={hex_digest}`——详见下文。          |
| `Idempotency-Key`   | 与 `id` 相同的 UUID。对请求进行排队的接收方可以使用它来识别重试。             |

## 响应 Webhook {#responding}

要确认收到推送，你的端点应返回任何 `2xx` 状态码。任何 `2xx` 范围之外的响应——以及连接失败和超时——都会被视为推送失败并进行重试。Tuist 不会跟随 `3xx` 响应，因此请直接在规范 URL 处进行响应，而不是重定向。

保持处理程序 **快速**: Tuist 最多等待 **10 秒** 以返回响应。如果你需要执行耗时操作（如调用其他 API、更新数据库、发送通知），请先接受请求并异步处理。尽早返回还能让你免受下游服务短暂延迟的影响。

## 验证签名 {#verify-signature}

任何知道你的端点 URL 的人都可以向其发送 POST 请求。签名密钥可让你的服务器拒绝所有非 Tuist 发出的请求。

对于每个请求，Tuist 会计算：

```
signed_payload = "{timestamp}.{raw_request_body}"
signature      = HMAC-SHA256(signing_secret, signed_payload)
header         = "t={timestamp},v1={hex(signature)}"
```

在你的服务端进行验证：

1. 读取 `Tuist-Signature` 标头，并将其拆分为 `t=`（时间戳）和 `v1=`（十六进制摘要）两部分。
2. 如果时间戳与服务器当前时间相差超过 **5 分钟** ，则拒绝该请求。这 *限制了* 重放窗口，但并未完全消除风险——请结合下方的幂等性措施一起使用。
3. 重新计算 `HMAC-SHA256(signing_secret, "{timestamp}.{raw_body}")`，并在 **恒定时间内进行比较**.
4. 根据 payload 中的 `id`（也作为 `Tuist-Event-Id` 标头提供）对投递进行去重。该 ID 在重试时保持稳定，因此持久化已处理的 ID 可以防止捕获的请求在容差窗口内被重放，并避免重试时重复处理。

> [!IMPORTANT] 使用原始 BODY
> 签名是基于 Tuist 发送的字节计算的。如果你的 Web 框架在验证前重新解析并序列化了 JSON，摘要将无法匹配。请捕获原始 body（例如 Rack 中的 `request.body.read`，Express 中的原始 `Buffer`），并将其传递给验证器。

Node.js 中的参考验证器——将相同的四个步骤（解析标头、检查时间戳偏差、重新计算 HMAC、在恒定时间内比较）转换为你接收器所使用的任何语言：

```javascript
import crypto from "node:crypto";

function verifyTuistSignature(rawBody, header, secret, toleranceSeconds = 300) {
  const parts = Object.fromEntries(
    header.split(",").map((kv) => kv.split("=", 2))
  );
  const timestamp = Number(parts.t);
  const signature = parts.v1;
  if (!timestamp || !signature) return false;

  const drift = Math.abs(Math.floor(Date.now() / 1000) - timestamp);
  if (drift > toleranceSeconds) return false;

  const expected = crypto
    .createHmac("sha256", secret)
    .update(`${timestamp}.${rawBody}`)
    .digest("hex");

  const a = Buffer.from(expected, "hex");
  const b = Buffer.from(signature, "hex");
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}
```

## 重试 {#retries}

对于返回非 `2xx` 状态码、超时或连接失败的投递，Tuist 会进行重试。重试计划是固定的：

| 尝试次数 | 发送前等待时间 |
| ------- | ------------------- |
| 1       | （立即）         |
| 2       | 1 分钟            |
| 3       | 5 分钟           |
| 4       | 30 分钟          |
| 5       | 2 小时             |
| 6       | 8 小时             |
| 7       | 24 小时            |

当你的端点返回 `429 Too Many Requests` 并附带以秒为单位的 `Retry-After` 标头时，Tuist 会等待相应时间（最长 10 分钟，若无该标头则等待 1 分钟）后再次尝试，且该等待时间不计入七次尝试中。在 30 次此类等待后，`429` 响应将遵循上述计划。

第七次尝试失败后，该投递将被永久标记为失败。由于每次尝试都使用发送时的时间戳进行签名，你的重放保护窗口在重试时仍然适用——无需扩大该窗口。

## 检查投递 {#inspect-deliveries}

从 **Webhook** 页面以查看其投递历史。详情页会显示：

- 一个 **摘要卡片** 包含目标 URL、掩码后的签名密钥、订阅的事件以及创建日期。
- 一个 **投递图表** 显示累计总数和失败次数，范围限定在所选时间窗口内。
- 一个 **事件表格** 你可以按状态、事件类型或事件 ID 进行筛选。

![显示摘要卡片和事件投递图表的 Webhook 端点详情页](/images/guides/integrations/webhooks/endpoint-detail.png)

点击某个事件可查看该次尝试的完整请求和响应——Tuist 发送的确切有效载荷、请求头、上游状态码以及响应体。这与你的服务器看到的数据相同，因此这是调试签名验证不匹配或上游 5xx 错误的最快方法。

![显示摘要、请求头和请求体以及上游响应的 Webhook 事件详情页](/images/guides/integrations/webhooks/event-detail.png)

投递记录会无限期保留，以便你在调试集成时进行回溯。如果你的下游系统需要持久化副本（例如为了合规），请在投递到达时将其捕获到你自己的基础设施中。

## 轮换或删除端点 {#rotate-or-delete}

这两个操作位于端点行的三点菜单和端点详情页中：

- **轮换密钥** ——生成新的签名密钥并仅显示一次。现有使用者在更新前会验证失败，因此请将轮换与部署同步规划。
- **删除端点** ——移除端点并停止投递。已记录的投递尝试将保留至标准保留窗口过期。

## 安全说明 {#security}

- 端点 URL 必须是 HTTPS。Tuist 拒绝向明文目标进行投递。
- Tuist 在每次投递前解析目标主机名，并拒绝环回、RFC1918、链路本地、ULA 和云元数据地址（`169.254.169.254`, `fd00::/8` 等）。这可防止配置错误的 Webhook 被用于扫描或攻击运行 Tuist 服务器的主机。
- 端点 URL 和签名密钥在静态存储时已加密。它们作为不记名凭据被排除在 GDPR/CCPA 数据导出之外。
- 签名密钥仅显示一次。请像对待密码一样对待它：将其存储在密钥管理器中，而不是代码仓库中。
