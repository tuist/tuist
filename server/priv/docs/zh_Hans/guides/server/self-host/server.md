---
{
  "title": "服务器",
  "titleTemplate": ":title | 自托管 | 服务器 | 指南 | Tuist",
  "description": "了解如何在你的基础设施上部署 Tuist 服务器。"
}
---
# 服务器 {#server}

我们为需要更好控制基础设施的组织提供 Tuist 服务器的自托管版本。该版本允许你将 Tuist 托管在自己的基础设施上，确保数据安全与私密。

> [!WARNING]
> **需要许可证**
>
> 自托管 Tuist 需要合法有效的付费许可证。Tuist 的本地部署版本仅面向 Enterprise 计划的组织提供。如果你对该版本感兴趣，请联系 [contact@tuist.dev](mailto:contact@tuist.dev).

## 发布节奏 {#release-cadence}

Tuist 服务器和 Kura 缓存服务器通过三个 GHCR 镜像渠道发布： **canary** （对 `main` 的每次提交）), **候选版本** （每周一发布，观察一周），以及 **stable** (在随后的周一晋升)。只有稳定版本会更新 `:latest` 标签并作为默认解析目标；金丝雀版本和发布候选版是 GitHub 预发布版本，你需要通过固定其标签来主动选择使用。Server 和 Kura 遵循相同的每周发布节奏，与 <.localized_link href="/cli/release/channels">Tuist CLI 的发布计划</.localized_link> 保持同步.

我们遵循 [语义化版本控制](https://semver.org/) 以确保版本和兼容性的可预测性。主版本号用于标记 Tuist 服务器中的破坏性变更，这些变更需要与自托管用户进行协调；你不必担心我们会频繁使用它，如果确实需要，请放心，我们会与你合作确保过渡顺利。

请参阅<.localized_link href="/guides/server/self-host/release/channels">发布渠道</.localized_link>页面，了解每个渠道的发布方式、如何在部署中固定特定版本，以及建议的策略：让生产环境保持在更新缓慢的稳定线上，同时让预发布环境观察即将到来的版本。

## 浏览器会话升级 {#browser-session-upgrade}

如果七天内没有经过身份验证的页面请求或 LiveView 交互，浏览器会话将过期，且最迟在身份验证后 30 天过期。“记住我”会恢复相同的服务器端会话，无法延长这两个期限。活动状态每分钟检查点记录一次，因此空闲会话可能会提前最多 59 秒过期。WebSocket 心跳、自动重连和后台更新不会刷新活动状态。这些期限不会改变机器凭据或 API 令牌的有效期。

在启动升级后的应用进程之前，运行增量 `users_tokens` 迁移。现有行不会回填：其创建时间限制了不活跃时间和绝对过期时间，在访问强制 SSO 的组织之前，它们必须重新进行身份验证。回调的提供者、颁发者或已验证的 Workspace 以及自定义 SSO 连接存储在服务器端，并与组织的当前设置进行比较。关联的账户不能作为会话身份验证的证明。

在将策略视为强制执行之前，升级所有提供服务的 Web 副本。旧版二进制文件仍然可以接受其之前的 60 天会话，并且不会强制执行新的 LiveView 边界；混合版本在架构上兼容，但在策略上不等效。预期用户需要重新登录。回滚到旧版二进制文件会削弱这些控制；如果必须进行架构回滚，请在删除新字段之前停止所有读取这些字段的二进制文件。切勿延长旧会话或推断来源以避免重新身份验证。

## 验证器应用 MFA {#authenticator-app-mfa}

服务器内置了原生验证器应用（TOTP）双因素认证。打开头像菜单并选择 **个人设置 → 安全 → 启用 2FA**. 该功能无需启用标志、托管服务依赖或身份提供商凭据：仅需 PostgreSQL、下方的迁移、TOTP 验证器，以及所有服务副本共享的稳定加密密钥（`TUIST_SECRET_KEY_ENCRYPTION`，回退至 `TUIST_SECRET_KEY_BASE`）。请保持服务器与验证器的时钟同步。MFA 验证及其每 5 分钟 5 次错误验证码的共享配额均通过 PostgreSQL 行锁实现，而非 Redis。

设置需要在过去五分钟内登录过，将设置密钥输入 TOTP 身份验证器应用，并确认应用生成的验证码。系统会一次性显示 10 个单次使用的恢复码；请妥善保存。禁用该验证因素同样需要近期登录，以及一个未使用的身份验证器验证码或恢复码。更改验证因素会使其他浏览器会话失效。重置密码不会移除 MFA，但有一个例外：当用户首次验证由 SCIM 配置创建或重命名的账户邮箱时，Tuist 会移除在此之前绑定的身份验证器应用，因为该应用可能是由组织代为绑定的。如果账户所有者已认领该账户、通过已关联的登录方式返回、其邮箱属于组织的可信登录域，或包含在 `TUIST_OPERATOR_EMAIL_DOMAIN` 中，则保留该应用。否则，该实现不提供仅凭邮箱或管理员权限绕过丢失验证因素的机制。

注册后，每次新的浏览器登录（包括联合登录）在获取会话或完成基于浏览器的 CLI/设备授权之前，都需要原生第二因素。直接密码和 Apple API 登录会拒绝已注册的用户，并指示他们使用浏览器登录。已注册用户的新电子邮件代理声明需要 MFA 验证的浏览器会话；仅邮箱的旧版声明会被拒绝。现有的 API 令牌、机器凭据、工作负载身份及其续订规则保持不变。这是可选的按用户支持，不是全组织的 MFA 强制要求，也不是对身份提供商自身 MFA 策略的验证。组织 SSO 除了原生因素外，仍然需要正确配置的提供者/颁发者。

注册、登录、使用恢复代码或禁用 MFA 不需要电子邮件。因素更改通知是尽力而为的；传递失败不会撤销已完成的更改。

运行独立的增量 `user_mfa`/`users_tokens.mfa_verified_at` 迁移，然后再运行新二进制文件。TOTP 密钥使用现有的 Vault 加密密钥；请保留该密钥及其备份。完成以下升级： **在允许 MFA 注册之前，升级所有提供身份验证服务的副本**. 旧版二进制文件可以绕过原生 MFA，因此在注册后它们不是策略兼容的回滚目标。删除 MFA 架构会破坏注册和恢复状态；请先停止读取器并保留加密备份。混合版本的架构兼容性并不能证明 MFA 或浏览器会话控制已强制执行。

## OAuth 升级与回滚边界 {#oauth-upgrade-and-rollback-boundary}

移除 OAuth 实体缓存需要现有安装进行分阶段升级。在部署停止 OAuth 缓存失效的版本之前，请先部署来自 [#14040](https://github.com/tuist/tuist/pull/14040) 至 **所有 OAuth 读写器**. 此兼容阶段首次出现于 **1.355** 版本线：`ghcr.io/tuist/tuist:1.355.0-rc.1` 包含此更新；生产环境在版本稳定后应使用稳定的 `1.355.x` 版本。1.354 及更早版本的安装必须在升级到包含移除功能的后续版本之前完成此阶段。保持 1.355 版本线仅用于兼容：不要将移除失效功能向后移植到该版本中。

原始兼容性提交也可通过 `ghcr.io/tuist/tuist:sha-c8e54471a425` 获取。另一个镜像只有在保留权威读取 **且旧版使用者仍然存在的情况下，才适合作为兼容阶段。在提供服务流量之前，请运行该阶段的常规数据库迁移，包括刷新令牌查找索引。** 检查每个环境中的所有 Web 副本、后台工作进程、定时任务以及单独固定的处理器镜像。等待兼容版本部署完成，并确认不再存在读取缓存的二进制文件后，再移除失效机制。在自动升级期间，切勿让浮动镜像标签跳过此阶段。没有旧版使用者的全新安装无需进行中间部署。

!WARNING

> [!WARNING]
> **移除失效机制后，常规滚动回滚必须针对 #14040 或其他支持权威读取的版本。即使所有不执行失效操作的进程都已停止，保留的 OAuth 缓存条目也可能已过期，且重新启动的缓存读取副本可能会从对等节点导入这些过期条目。**
>
> 进一步回滚需要停止并排空
>
> 所有 **不执行失效操作的 OAuth 使用者，然后清除或替换** 每个 **保留的 Boruta 缓存参与者，然后再启动任何缓存读取使用者。防止保留的参与者重新加入。仅排空入口流量或仅重启 Web 副本是不够的；请与你的 Tuist 支持联系人协调此恢复操作，切勿自动清除缓存或回滚数据库迁移。** 多副本集群

## 多副本集群 {#multi-replica-clustering}

受支持的多副本 Web 部署需要 Erlang 集群来实现跨副本的 Phoenix PubSub 和 Oban PG 通知，而不是将其用作身份验证的权威。当 `server.cluster.enabled` 为 false 时，该 Chart 会拒绝多个副本，包括能够扩展到多个副本的自动扩缩容器。以前接受的非集群部署必须规划此次升级，而不是绕过此保护机制。在更改成员身份之前，请完成 <.localized_link href="/guides/server/self-host/server#oauth-upgrade-and-rollback-boundary">OAuth 升级流程</.localized_link>，包括清除失效记录。

使用你的密钥管理器在 release 命名空间中创建一个私有的 cookie Secret，然后配置其名称和键：

```yaml
server:
  replicaCount: 2
  cluster:
    enabled: true
    distributionPort: 9100
    cookieExistingSecret: tuist-server-cluster
    cookieExistingSecretKey: release-cookie
```

该 cookie 必须具有高熵值，并由所有参与的 Web 副本共享。切勿使用发布镜像中嵌入的 cookie：拥有分发 cookie 即可在其节点上执行远程代码。分布式版本启动现在会拒绝缺失的私有 `RELEASE_COOKIE` 或无效的端口，包括在没有 DNS 发现的情况下显式配置的 `RELEASE_DISTRIBUTION=name` 或 `sname`。非 Chart 部署还必须配置 `TUIST_CLUSTER_DNS_SERVICE`, 以及 `TUIST_CLUSTER_APP_NAME` 和 Pod IP/节点名称保持一致。发现机制目前使用 IPv4 A 记录。

在使用常规连接服务器的 `helm upgrade` 时，将 `cookieExistingSecret` 留空会创建一个 cookie Secret，并在后续升级中重用其当前值。离线的 `helm template`、Argo CD 以及其他没有实时 Secret 查询功能的 GitOps 渲染器无法保留该生成的值；它们必须使用由单独管理的稳定 Secret 支持的 `cookieExistingSecret`。不要通过更改 cookie 键来隐式轮转活跃集群。Cookie 轮转需要协调所有参与者的迁移或重启；仅更新 Secret 不会更新现有进程。

从镜像内置 cookie 进行的首次部署会形成相互隔离的新旧成员岛，直到所有 Web 副本都使用私有 Secret。请为实时更新规划一个迁移窗口。后续的滚动部署会形成混合版本集群，因此需要在实际的新旧版本之间验证 PubSub、Oban 通知和对等节点替换。这些通知不提供持久交付保证。保留一个具有权威读取能力的回滚镜像，并在回滚到兼容版本时保留相同的私有 cookie。

仅允许受信任的服务器对等节点之间使用 EPMD (TCP 4369) 和配置的分发端口，绝不向租户工作负载或公共网络开放。请在你的环境中验证实际的入口/出口隔离；渲染 NetworkPolicy 并不能证明强制执行或后端可达性。在持续负载下的双副本金丝雀版本在晋升前，必须通过加入、滚动替换以及故障/恢复测试。DNS 用于发现对等节点，而不是在瞬态失败或部分响应时断开健康节点的连接；真实的节点丢失和 OTP 分区预防机制仍然适用。libcluster 可能仍会记录保留回调的成功 "disconnected" 操作，而不会关闭连接；请根据节点上线/下线事件或 `Node.list()` 来确定实际成员身份，而不仅仅依赖该日志行。

## 持续部署 {#continuous-deployment}

我们建议将生产环境固定到稳定的小版本线（例如 `ghcr.io/tuist/tuist:1.351`），这样日常升级只会包含向后移植的修复。稳定版本线在发布候选通道经过一周的浸泡测试后，会在每周一 06:00 UTC 晋升；在金丝雀通道或当前发布候选标签上运行预发布环境，可以在回归问题影响到用户之前将其捕获。请参阅 <.localized_link href="/guides/server/self-host/release/channels">发布通道</.localized_link> 了解推荐的固定策略。

如果你希望在不修改清单的情况下自动获取已稳定的新功能，请固定使用 `:latest` 标签。该标签每周一早晨更新一次，请据此安排你的部署窗口。以下是一个 GitHub Actions 工作流示例，它会按此节奏检查并部署最新的稳定镜像：

```yaml
name: Update Tuist Server
on:
  schedule:
    - cron: '0 8 * * 1' # Mondays 08:00 UTC, after the weekly stable promote
  workflow_dispatch: # Allow manual runs

jobs:
  update:
    runs-on: ubuntu-latest
    steps:
      - name: Check and deploy latest version
        run: |
          # Your deployment commands here
          # Example: docker pull ghcr.io/tuist/tuist:latest
          # Deploy to your infrastructure
```

<span id="network-trusted-report-publishing"></span>
<span id="network-trusted-cache-access"></span>

## 网络受信访问 {#network-trusted-access}

自托管安装可以允许受信网络上的开发者在不登录的情况下提交洞察数据、使用缓存，或两者兼用。仪表板和管理功能仍然需要身份验证。

仅启用你需要的功能：

| 服务器环境变量 | 免登录允许 |
| --- | --- |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` | 提交构建和测试洞察数据 |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS=true` | 读写缓存的构建产物 |

这两个设置默认 **处于关闭状态**, ，且相互独立，并作为实例级设置应用于所有账户和项目，包括私有项目。它们在托管版 Tuist 中不可用，也不能替代自托管许可证。

当未设置 `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS` 时，旧名称 `TUIST_NETWORK_TRUSTED_REPORT_PUBLISHING` 仍可作为兼容性回退选项。

> [!WARNING]
> 仅在强制的办公网络或 VPN 边界后启用这些设置。任何能够访问已启用端点的人都可以提交报告，或者在启用缓存访问的情况下读取和覆盖缓存产物。这会导致遥测数据伪造、缓存污染和资源耗尽。报告响应还可能泄露私有项目句柄和构建系统。Tuist 不会验证 VPN 成员身份，也不会将转发的 IP 标头视为成员身份的证明。

### 配置实例 {#network-trusted-instance-configuration}

1. 使用防火墙或私有入口将 Tuist 服务器、所有 Kura HTTP/gRPC 监听器以及任何 Bazel BES 入口限制在你的受信网络内。
2. 在升级客户端之前，请先升级所有服务器和 Kura 副本。保持 Kura 身份验证处于启用状态，配置 `KURA_AUTH_TUIST_URL` 及其控制平面凭据；禁用它会绕过这些限制。请使用 <.localized_link href="/guides/features/cache/self-hosting">自托管缓存指南</.localized_link> 配置你的缓存端点.
3. 在每个相关的 Tuist 服务器副本上设置上述所需变量，然后重启或重新部署它们。只有精确值 `true` 才能启用设置。仪表板中没有切换开关，也没有单独的 Kura 标志。

### 配置客户端 {#network-trusted-client-configuration}

在每个兼容的客户端上配置最终的自托管服务器 URL 和项目。当缺少凭据时，客户端会自动发现启用了哪些功能；无需客户端主动选择加入。发现过程不会跟随重定向。现有凭据将继续使用，无效或刷新失败的凭据会导致错误，而不会回退到匿名模式。请重新登录或显式注销以恢复。

在启用 Insights 访问之前，请将所有共享凭据的工具升级到能够保留损坏或被拒绝的凭据、拒绝不可读的凭据目录，并从未签名报告中省略 Git 来源的版本。旧版工具可能会删除凭据并意外允许匿名回退；仅升级服务器无法修复此问题。如果服务器缺少发现支持或回退到旧版本，客户端必须进行身份验证。以前的 `TUIST_NETWORK_TRUSTED_PUBLISHING` 客户端设置不再适用。

- **Insights：** 仅提交已完成的 Xcode、Gradle、Elixir/Mix 和 Bazel 报告，不提供归档、附件、覆盖率、分片规划或现有报告的访问权限。操作者声明未经核实；未签名的遥测数据不能驱动受信任的测试证据或自动化。请参阅 <.localized_link href="/guides/features/build-insights/xcode#network-trusted-publishing">Xcode</.localized_link>, <.localized_link href="/guides/features/build-insights/gradle#network-trusted-publishing">Gradle</.localized_link> 和 <.localized_link href="/guides/features/build-insights/elixir#network-trusted-publishing">Elixir</.localized_link> 指南，了解客户端设置和隐私详情。
- **缓存：** 支持 CLI 编译/模块缓存、Bazel 缓存和 Gradle 任务缓存。缓存清除和远程资源下载仍需要凭据。不支持的客户端必须继续进行身份验证。
- **Bazel：** 报告需要显式设置 `TUIST_BAZEL_BES_BACKEND` 和兼容的 Kura。缓存和报告选项独立启用。更改凭据或任一设置后，请重新运行 `tuist bazel setup`；更改编译缓存配置时，请重新运行 `tuist cache config`。

报告请求限制为每个项目 8 MB、每分钟 60 个请求和每天 10,000 个请求。报告还限制了其包含的项目数量（例如 20,000 个任务或测试用例）以及整体 JSON 结构。大型仓库可以使用 `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES`（最高可达服务器的 50 MB 请求限制）和 `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER`（将每个项目和结构限制相乘）来提高这些限制。超过限制的报告将返回 HTTP 413。提高限制允许受信任网络上的任何人发送按比例更大的请求，因此请保持入口请求体限制一致。配置共享 Valkey 以在多个副本之间实现全局部署配额；否则限制按进程计算。如果配置的共享配额后端不可用，未签名的报告将被拒绝。还需添加入口连接、请求体和速率限制。

### 禁用网络信任访问 {#disable-network-trusted-publishing}

将相关变量设置为 `false`，然后重启 **每个相关服务器副本**. 旧副本在替换前可以继续接受无凭据请求。在最后一个副本切换后的 60 秒内，新请求的缓存访问将停止；进行中的传输不会被取消。如果需要立即撤销，请首先在入口处拦截流量。现有报告保留其通常的可见性和保留策略，已身份验证的客户端继续正常工作。

## 运行时要求 {#runtime-requirements}

本节概述了在您的基础设施上托管 Tuist 服务器的要求。

### 兼容性矩阵 {#compatibility-matrix}

Tuist 服务器已经过测试，并与以下最低版本兼容：

| 组件 | 最低版本 | 备注 |
| --- | --- | --- |
| PostgreSQL | 15 | |
| ClickHouse | {{minimum_supported_clickhouse_version}} | 分析功能所需 |

### 运行 Docker 虚拟化镜像 {#running-dockervirtualized-images}

我们以 [Docker](https://www.docker.com/) 镜像的形式通过 [GitHub Container Registry 分发服务器](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry).

要运行它，您的基础设施必须支持运行 Docker 镜像。请注意，大多数基础设施提供商都支持它，因为它已成为在生产环境中分发和运行软件的标准容器。

### Postgres 数据库 {#postgres-database}

除了运行 Docker 镜像，您还需要一个 [Postgres 数据库](https://www.postgresql.org/) 来存储关系型数据。大多数基础设施提供商在其服务中包含 Postgres 数据库（例如， [AWS](https://aws.amazon.com/rds/postgresql/) & [Google Cloud](https://cloud.google.com/sql/docs/postgres)).

> [!NOTE]
> **迁移**
>
> Docker 镜像的入口点会在启动服务之前自动运行任何挂起的架构迁移。


### ClickHouse 数据库 {#clickhouse-database}

Tuist 使用 [ClickHouse](https://clickhouse.com/) 来存储和查询大量分析数据。ClickHouse 是 **必需的** 构建洞察等功能所必需的。你可以选择自托管 ClickHouse 或使用其托管服务。

> [!NOTE]
> **迁移**
>
> Docker 镜像的入口点会在启动服务前自动运行所有待处理的 ClickHouse 架构迁移。

捆绑的 Docker Compose 和 Helm 嵌入式 ClickHouse 配置会将 ClickHouse 文本日志级别从镜像默认的 `trace` 降低到 `information`，这也是 `system.text_log` 数据量的主要来源。两者还可以限制 ClickHouse 自身的 `system.*` 操作日志表，这些表默认是无限制的，但该功能默认关闭，详见下文。外部 ClickHouse 部署应直接在其 ClickHouse 服务中配置这些操作日志。

#### ClickHouse 复制拓扑 {#clickhouse-replication-topology}

Tuist 后端的 ClickHouse 多副本部署仅受 ClickHouse Cloud 支持。自管理的 ClickHouse 为单副本。

摄取迁移会生成普通的 `MergeTree` 引擎。在 Cloud 上，它会透明地变为 `SharedMergeTree`，因此写入会落入共享对象存储，且任何副本数均可。在自管理的 ClickHouse 中，`MergeTree` 仅写入单个副本的本地磁盘；多副本设置要么会静默地将摄取拆分到各个副本，要么拒绝创建并报错 `UNKNOWN_STORAGE: Only tables with a Replicated engine or tables which do not store data on disk are allowed in a Replicated database.`，具体取决于连接用户的 `database_replicated_allow_only_replicated_engine` 设置。

在自管理的 ClickHouse 上运行一个包含单副本的分片，并定期备份 ClickHouse 数据目录。如果节点丢失，没有第二个副本可以回退。

#### 限制操作日志保留期 {#capping-operational-log-retention}

保留期可应用于 `system.text_log`, `system.query_log`, `system.query_thread_log`, `system.query_views_log`, `system.trace_log`, `system.metric_log`, `system.asynchronous_metric_log` 和 `system.part_log`.

在已有数据的实例上启用此功能是一个一次性且不可逆的操作，这就是为什么两个捆绑包都不会替你执行此操作。任何保留窗口都会导致这些表定义不再匹配其配置，因此 ClickHouse 会将每个表重命名并搁置，然后启动一个新表，如下文所述 [被取代的日志表](#superseded-log-tables)。留下的旧表包含迄今为止积累的所有数据，且自身没有保留策略，因此除非你在同一步骤中回收它，否则它将永久留在磁盘上，而新窗口仅限制从那时起写入的行。请同时启用这两项：

```yaml
clickhouse:
  embedded:
    systemLogs:
      ttlDays: 14
      supersededTables: delete
```

该单一的 `helm upgrade` 是自包含的，因为将 `ttlDays` 从空白设置为具体值会添加即插即用挂载并滚动 ClickHouse Pod：它会重启、取代旧表，然后升级后的 Job 会删除这些旧表。部署时使用 `helm upgrade --wait`，以便在 Job 运行前滚动 Pod；否则，旧表会在 Job 检查后才出现，而下一次 `helm upgrade` 才会回收它们。

使用 Docker Compose 时，取消注释 `docker-compose.yml` 中 `clickhouse` 服务的 `clickhouse-log-ttl.xml` 卷，并在 `.env` 中设置这两个变量:

```bash
CLICKHOUSE_SYSTEM_LOG_TTL_DAYS=14
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

回收空间后，你可以将 `supersededTables`/`CLICKHOUSE_SUPERSEDED_LOG_TABLES` 恢复为 `ignore`，这样后续的 ClickHouse 升级就不会自行丢弃历史记录。

#### 被取代的日志表 {#superseded-log-tables}

ClickHouse 在启动时会检查每个系统日志表是否仍匹配其配置。如果不匹配，它会将现有表重命名为 `system.<name>_0`，然后是 `_1`, `_2`，依此类推，并启动一个新表。这会在你更改保留窗口时发生，也会在任何更改系统日志架构的 ClickHouse 升级时发生。

重命名表不会复制其数据，因此不会消耗额外的磁盘空间。被取代的表后续的命运取决于其来源表，因为它会保留被取代时活跃表所拥有的任何保留策略。首次启用保留策略时，被取代的表没有任何保留策略，因此它会保留迄今为止积累的所有历史记录并无限期保存。后续更改窗口会取代已带有 TTL 的表，因此这些记录会自行过期并留下一个空表。ClickHouse 永远不会删除表本身，因此在长期运行的实例上，它们无论如何都会不断积累。

默认保留被取代的表，这样升级就永远不会自行丢弃操作历史记录。将策略设置为 `delete` 以删除它们，这会在 `docker compose up` 和每次 `helm upgrade` 时发生:

```bash
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

使用 Helm chart 时，将相同的策略配置为值：

```yaml
clickhouse:
  embedded:
    systemLogs:
      supersededTables: delete
```

删除被取代的表会回收其磁盘空间。活跃表永远不会被触及，自其被取代后写入的行也不会被触及。

若要在不更改策略的情况下一次性回收空间，请手动删除表：

```sql
SELECT name FROM system.tables WHERE database = 'system' AND match(name, '_log_[0-9]+$');
DROP TABLE IF EXISTS system.text_log_0 SYNC;
```

`system` 数据库使用 `Atomic` 引擎，它会将普通的 `DROP TABLE` 延迟 `database_atomic_delay_before_drop_table_sec`（默认八分钟）。`SYNC` 会立即删除数据，这正是你在因磁盘已满而删除这些表时所需要的。


### 存储 {#storage}

你还需要一个存储文件的解决方案（例如框架和库二进制文件）。Tuist 服务器支持 S3 兼容存储和 Azure Blob Storage 来存储服务器拥有的制品。

> [!TIP]
> **优化缓存**
>
> 如果你的主要目标是减少缓存延迟，则可能不需要自托管整个服务器。你可以在靠近 CI 或开发者网络的地方部署自托管的 Kura 节点，并将它们连接到托管的 Tuist 服务器或你的自托管服务器。
>
> 请参阅<.localized_link href="/guides/cache/self-host">自托管缓存指南</.localized_link>.


### 自托管 Kura 节点 {#self-hosted-cache-nodes}

要在自托管 Tuist 服务器中使用自托管 Kura 节点：

1. 在 Tuist 服务器上配置 `KURA_CONTROL_PLANE_CLIENT_ID` 和 `KURA_CONTROL_PLANE_CLIENT_SECRET`。客户端 ID **必须为 UUID**. 使用<.localized_link href="/guides/cache/self-host#control-plane-client">自托管缓存指南</.localized_link>中的命令生成 UUID 和随机密钥，并将其存储在部署密钥中。
2. 按照<.localized_link href="/guides/cache/self-host">自托管缓存指南</.localized_link>部署 Kura 节点，并使用相同的控制平面凭据。
3. 为每个 Kura 节点配置 `KURA_REGISTRATION_URL` 和 `KURA_ADVERTISED_HTTP_URL`。注册心跳会告知服务器哪些已就绪且面向客户端的 Kura 端点可以通告给 CLI。

## 配置 {#configuration}

服务的配置在运行时通过环境变量完成。鉴于这些变量的敏感性，我们建议对其进行加密并存储在安全的密码管理解决方案中。请放心，Tuist 会极其谨慎地处理这些变量，确保它们永远不会显示在日志中。

> [!NOTE]
> **启动检查**
>
> 启动时会验证必需的变量。如果缺少任何变量，启动将失败，错误消息会详细说明缺失的变量。


### 组织分析 {#organization-context}

自托管服务器默认禁用组织分析。设置 `TUIST_ORGANIZATION_CONTEXT_ENABLED=1` 并重启服务器和 worker，即可在本地计算每日统计。授权代理可以通过 [`get_organization_context` MCP 工具](/guides/features/agentic-coding/mcp).

每天 UTC 04:17，一个后台作业会从 ClickHouse 读取过去七天的 CI 测试和 Xcode 构建活动，并更新 PostgreSQL 中的快照。首次刷新完成后，上下文数据即可使用。Tuist 会忽略超过 48 小时的快照。

### 许可证配置 {#license-configuration}

作为本地部署用户，你将收到一个许可证，需要将其作为环境变量公开。该许可证用于验证部署，并确保服务在协议条款下运行。

| 环境变量 | 描述 | 必填 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_LICENSE` | 签署服务协议后提供的许可证。接受标准许可证密钥或在服务器无法联系外部服务的隔离环境中使用的 base64 编码证书。 | 是 | | `******` |

> [!WARNING]
> **过期日期**
>
> 许可证设有过期日期。如果许可证将在 30 天内过期，用户在使用与服务器交互的 Tuist 命令时会收到警告。如果你希望续订许可证，请联系 [contact@tuist.dev](mailto:contact@tuist.dev).


### 基础环境配置 {#base-environment-configuration}

| 环境变量 | 描述 | 必填 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_APP_URL` | 从互联网访问实例的基础 URL | 是 | | <https://tuist.dev> |
| `TUIST_SECRET_KEY_BASE` | 用于加密信息的密钥（例如 cookie 中的会话） | 是 | | `c5786d9f869239cbddeca645575349a570ffebb332b64400c37256e1c9cb7ec831345d03dc0188edd129d09580d8cbf3ceaf17768e2048c037d9c31da5dcacfa` |
| `TUIST_SECRET_KEY_PASSWORD` | 用于生成哈希密码的 Pepper | 否 | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS` | 用于生成随机令牌的密钥 | 否 | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS` | 之前的 `TUIST_SECRET_KEY_TOKENS`，仍可验证轮换前签发的令牌。在它们过期（30 天）后将其移除 | 否 | | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS_ACCESS_UNTIL` | 当旧密钥停止验证除刷新令牌外的任何内容时。如果旧密钥泄露，请将其设置为最后一台使用旧配置的服务器停止运行后的 24 小时。 | 否 | | `2026-12-31T12:00:00Z` |
| `TUIST_SECRET_KEY_ENCRYPTION` | 用于敏感数据 AES-GCM 加密的密钥。超过 32 字节的值将被截断为前 32 字节；建议优先使用 `TUIST_SECRET_KEY_ENCRYPTION_KEYS` | 否 | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_ENCRYPTION_KEYS` | 以逗号分隔的 `id:base64` 加密密钥，每个 32 字节（`openssl rand -base64 32`）。第一个用于加密新数据；其余密钥及 `TUIST_SECRET_KEY_ENCRYPTION`（id 为 `V1`）仍可用于解密现有数据。使用 `bin/tuist eval 'Tuist.Release.reencrypt_vault("<id>")'` 将现有数据迁移至当前密钥 | 否 | | `k2:3q2+7w...` |
| `TUIST_SECRET_KEY_ENCRYPTION_CURRENT_KEY` | 当加密新数据的密钥不应为 `TUIST_SECRET_KEY_ENCRYPTION_KEYS` 中的第一个时，指定该密钥的 ID | 否 | | `V1` |
| `TUIST_SSO_CLIENT_ASSERTION_PRIVATE_KEYS` | 一个或多个 RSA 私钥（2048 位或更长），以 PEM 格式拼接，允许组织使用 `private_key_jwt` 而非客户端密钥向 OAuth2 SSO 提供商验证 Tuist 的身份。第一个密钥用于签名；所有密钥均发布在 `/.well-known/sso-client-jwks.json`，每个密钥的证书发布在 `/.well-known/sso-client-certificates/<kid>.pem`。轮换时，追加新密钥，让组织注册，然后将其移至首位。若不配置，组织只能使用客户端密钥。 | 否 | | |
| `TUIST_USE_IPV6` | 设置为 `1` 时，配置应用使用 IPv6 地址 | 否 | `0` | `1`|
| `TUIST_LOG_LEVEL` | 应用使用的日志级别 | 否 | `info` | [日志级别](https://hexdocs.pm/logger/1.12.3/Logger.html#module-levels) |
| `TUIST_GITHUB_APP_NAME` | GitHub 应用的 slug，取自 `https://github.com/apps/<slug>`。安装该应用必需。请参阅 <.localized_link href="/guides/server/self-host/server#platform-github">GitHub</.localized_link> | 否 | | `my-app` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | 用于 GitHub 应用的 base64 编码私钥，可解锁发布自动 PR 评论等额外功能 | 否 | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` | |
| `TUIST_GITHUB_APP_PRIVATE_KEY` | 用于 GitHub 应用的私钥，可解锁发布自动 PR 评论等额外功能。 **建议改用 base64 编码版本，以避免特殊字符引发问题** | 否 | `-----BEGIN RSA...` | |
| `TUIST_OPERATOR_EMAIL_DOMAIN` | 邮箱地址以 `@<this-domain>` 结尾且已验证控制权的用户，可以访问运维 URL（`/ops/*`）。未设置时，任何人都无法访问。请参阅 [运维](#operations) | 否 | | `example.com` |
| `TUIST_SERVER_VERSION_IDENTIFIER` | 在控制台导航栏中作为徽章显示的标签，用于标识服务器实例（例如版本号或分支名称） | 否 | 开发环境中的 Git 分支 | `v1.2.3` |
| `TUIST_WEB` | 启用 Web 服务器端点 | 否 | `1` | `1` 或 `0` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS` | 允许在未登录的情况下提交构建和测试洞察。请参阅 [网络受信访问](#network-trusted-access) 了解设置和安全要求。 | 否 | `false` | `true` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES` | 未登录提交的报告的最大主体大小（压缩或解压后）。服务器的 50 MB 请求限制仍然适用。请参阅 [网络受信访问](#network-trusted-access). | 否 | `8000000` | `20000000` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER` | 将未登录提交的报告的项目和结构限制乘以该倍数。请参阅 [网络受信访问](#network-trusted-access). | 否 | `1` | `3` |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS` | 允许在未登录的情况下进行缓存读写。请参阅 [网络受信访问](#network-trusted-access) 了解设置和安全要求。 | 否 | `false` | `true` |
| `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` | 用于发送追踪数据的 OpenTelemetry Collector gRPC 端点 | 否 | | `http://localhost:4317` |
| `TUIST_LOKI_URL` | 用于推送日志的 Loki 兼容端点的基础 URL（例如 Grafana Alloy 或 Loki） | 否 | | `http://localhost:3100` |

> [!WARNING]
> **通过 HTTPS 提供应用服务**
>
> 会话 Cookie 被标记为 `Secure`，因此浏览器会在纯 `http://` 连接中丢弃它们，导致用户无法登录。请在服务器前终止 TLS（使用带有内部 CA 证书的反向代理即可），并将 `TUIST_APP_URL` 设置为 `https://` URL，即使是内部或仅限 VPN 的部署也是如此。

#### 反向代理后的客户端地址 {#client-addresses-behind-a-reverse-proxy}

服务器根据客户端地址对登录和 API 速率限制进行键控，并记录请求日志。在反向代理后，它从 `X-Forwarded-For` 读取该地址，并且只信任私有网络（RFC 1918、运营商级 NAT、环回、链路本地或 IPv6 唯一本地地址）上的代理写入的内容：它获取标头中最右侧的公共地址，因此客户端无法通过发送该标头来选择自己的地址。带有端口的条目（如 `203.0.113.7:51234`）也会被读取。

如果代理从公共地址连接到服务器，服务器将忽略该标头，每个请求都被视为来自代理，因此所有客户端共享一个速率限制配额。请通过私有网络将代理连接到服务器，以保持每个客户端的独立限制。早期版本会获取任何连接中最左侧的 `X-Forwarded-For` 条目。

如果任何不受信任的内容可以通过该私有网络访问服务器（例如 Kubernetes 集群中的其他工作负载），它就可以自己发送这些标头并选择其地址。将 `TUIST_TRUSTED_PROXIES` 设置为代理，格式为逗号分隔的地址、CIDR 范围和 DNS 名称列表，服务器将只信任来自它们的转发标头。DNS 名称每五秒解析一次，因此选择你的 Ingress 控制器 Pod 的无头 Service 会在 Pod 被替换时保持列表最新，例如 `TUIST_TRUSTED_PROXIES=ingress-nginx-controller-peers.ingress-nginx.svc.cluster.local`。来自任何其他对等方的请求都被视为来自该对等方。

设置 `TUIST_TRUSTED_PROXIES` 后，解析不到任何地址的名称将不信任任何代理。它不会回退到信任所有私有对等方，因此通过代理的每个请求都被视为来自代理，所有客户端共享一个速率限制配额。在此期间，服务器每分钟会记录一次错误。如果无法访问 DNS 服务器，服务器会将名称的上次地址保留最多五分钟；如果 DNS 服务器回复该名称不存在，服务器会立即丢弃这些地址。在启动时，服务器最多等待三秒让名称解析，然后在不信任它们的情况下启动并继续重试。请在设置该变量之前创建 Service。

### 数据库配置 {#database-configuration}

以下环境变量用于配置数据库连接：

| 环境变量 | 描述 | 必填 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `DATABASE_URL` | 访问 Postgres 数据库的 URL。请注意，URL 应包含身份验证信息 | 是 | | `postgres://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_SCHEMA` | Tuist 应用表使用的 PostgreSQL 架构。当你的数据库策略不允许使用 `public` 架构时，请设置此项。架构名称必须是未加引号的 PostgreSQL 标识符。 | 否 | `public` | `tuist` |
| `TUIST_MIGRATION_DATABASE_URL` | 可选的 Postgres URL，仅供 `Tuist.Release.migrate` 使用。当 `DATABASE_URL` 指向权限更窄的运行时角色时，请将其设置为所有者角色 URL。 | 否 | `DATABASE_URL` | `postgres://owner:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_RUNTIME_ROLE` | 迁移完成后应向其授予应用表权限的运行时 Postgres 角色。当 Web 服务器不应作为架构所有者连接时，请将其与 `TUIST_MIGRATION_DATABASE_URL` 结合使用。 | 否 | | `tuist_web` |
| `TUIST_CLICKHOUSE_URL` | 访问 ClickHouse 数据库的 URL。请注意，URL 应包含身份验证信息 | 否 | | `http://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_USE_SSL_FOR_DATABASE` | 当为 true 时，它使用 [SSL](https://en.wikipedia.org/wiki/Transport_Layer_Security) 连接到数据库。除非启用 `TUIST_DATABASE_SSL_VERIFY`，否则不会验证服务器证书 | 否 | `1` | `1` |
| `TUIST_DATABASE_SSL_VERIFY` | 当为 true 时，数据库服务器证书必须链接到受信任的 CA 并与 `DATABASE_URL` 主机匹配。需要 `TUIST_USE_SSL_FOR_DATABASE`。建议启用此选项 | 否 | `0` | `1` |
| `TUIST_DATABASE_SSL_CA_CERT_FILE` | 包含用于验证数据库服务器的 CA 证书的 PEM 文件路径。如果未设置，则使用操作系统的信任存储 | 否 | | `/etc/tuist/rds-global-bundle.pem` |
| `TUIST_DATABASE_POOL_SIZE` | 连接池中保持打开的连接数 | 否 | `10` | `10` |
| `TUIST_DATABASE_QUEUE_TARGET` | 检查从池中检出的所有连接是否超过队列间隔的时间间隔（毫秒） [（更多信息）](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | 否 | `300` | `300` |
| `TUIST_DATABASE_QUEUE_INTERVAL` | 池中用于确定是否应开始丢弃新连接的队列阈值时间（毫秒） [（更多信息）](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | 否 | `1000` | `1000` |
| `TUIST_CLICKHOUSE_FLUSH_INTERVAL_MS` | ClickHouse 缓冲区刷新之间的时间间隔（毫秒） | 否 | `5000` | `5000` |
| `TUIST_CLICKHOUSE_MAX_BUFFER_SIZE` | 强制刷新前 ClickHouse 缓冲区的最大大小（字节） | 否 | `1000000` | `1000000` |
| `TUIST_CLICKHOUSE_BUFFER_POOL_SIZE` | 要运行的 ClickHouse 缓冲区进程数 | 否 | `5` | `5` |

默认情况下，Tuist 会加密数据库连接，但不验证服务器证书，因此网络路径上的攻击者可以冒充数据库。设置 `TUIST_DATABASE_SSL_VERIFY=1` 以进行验证。如果你的提供商使用自己的 CA 签发证书（如 Amazon RDS 和 Google Cloud SQL），请下载其 CA 捆绑包，将其挂载到容器中，并将 `TUIST_DATABASE_SSL_CA_CERT_FILE` 指向该文件。`DATABASE_URL` 中的主机必须与证书中的名称或 IP 地址匹配。启用验证后，未通过这些检查的证书会导致所有数据库连接失败，因此请在启用后检查服务器日志中是否出现 `Bad Certificate` 或 `Unknown CA`。

当 `TUIST_DATABASE_SCHEMA` 不是 `public` 时，发布迁移会在运行 Ecto 迁移链之前创建该模式（如果尚不存在）。如果迁移角色无法创建模式，请预先创建该模式并使迁移角色成为其所有者。

Tuist 通过设置会话 `search_path` 将连接指向自定义模式。某些池化或代理的 Postgres 设置（例如 PgBouncer，或限制启动参数的托管数据库）不会应用此设置，会话会回退到 `public`，这在迁移期间会表现为 `permission denied for schema public`。通过此类设置连接时，请将模式固定在角色本身上，以便每个会话都从该模式开始，而不受代理的影响：

```sql
CREATE SCHEMA IF NOT EXISTS tuist AUTHORIZATION <migration_role>;
ALTER ROLE <migration_role> IN DATABASE <database> SET search_path = tuist;
-- If the web server connects as a separate runtime role (TUIST_DATABASE_RUNTIME_ROLE):
ALTER ROLE <runtime_role> IN DATABASE <database> SET search_path = tuist;
```

### 身份验证环境配置 {#authentication-environment-configuration}

我们通过 [身份提供商 (IdP)](https://en.wikipedia.org/wiki/Identity_provider)。要使用此功能，请确保服务器环境中存在所选提供商的所有必要环境变量。 **缺少变量** 将导致 Tuist 绕过该提供商。

#### 电子邮件和密码 {#email-and-password}

电子邮件和密码登录以及自助注册是内置的，默认处于启用状态。在需要强制使用身份提供商的实例上（例如，强制实施 SSO 时），你可以完全关闭它们。这将从登录体验中移除电子邮件/密码表单、注册链接和密码重置流程，并关闭所有匹配的服务器端端点，包括 CLI 使用的电子邮件/密码端点（`tuist auth`).

| 环境变量 | 描述 | 必填 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_EMAIL_AUTH_ENABLED` | 是否可以使用电子邮件和密码进行登录和注册。设置为 `0` 可从登录页面移除电子邮件/密码表单、注册链接和密码重置流程，并关闭匹配的服务器端端点 | 否 | `1` | `0` |

#### 禁用已配置的身份提供商 {#disabling-a-configured-identity-provider}

默认情况下，只要配置了提供商，它就会作为登录选项出现。要在保持提供商配置（其凭据保持设置状态）的同时将其从登录和注册页面中移除，请将相应的控制项设置为 `0`。对于 GitHub、Google 和 Apple，这也会关闭登录回调，因此该方法将完全不可用。

| 环境变量 | 描述 | 必填 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_AUTH_ENABLED` | 是否可以使用 GitHub 登录（请参阅 [GitHub](#github) 部分，了解为何该应用会与登录共享其凭据） | 否 | `1` | `0` |
| `TUIST_GOOGLE_AUTH_ENABLED` | 是否可以使用 Google 登录 | 否 | `1` | `0` |
| `TUIST_OKTA_AUTH_ENABLED` | 已配置的 Okta 提供商是否显示为登录选项 | 否 | `1` | `0` |
| `TUIST_APPLE_AUTH_ENABLED` | 是否可以使用 Apple 登录 | 否 | `1` | `0` |

#### GitHub {#github}

我们建议使用 [GitHub App](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) 进行身份验证，但也可以使用 [OAuth App](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/creating-an-oauth-app)。请确保在服务器环境中包含 GitHub 指定的所有必要环境变量。缺少这些变量会导致 Tuist 忽略 GitHub 身份验证。要正确设置 GitHub 应用：
- 在 GitHub 应用的常规设置中：
    - 复制 `Client ID` 并将其设置为 `TUIST_GITHUB_APP_CLIENT_ID`
    - 创建并复制新的 `client secret`，并将其设置为 `TUIST_GITHUB_APP_CLIENT_SECRET`
    - 将 `Callback URL` 设置为 `http://YOUR_APP_URL/users/auth/github/callback`. `YOUR_APP_URL` 也可以是服务器的 IP 地址。
- 需要以下权限：
  - Repositories：
    - Pull requests：读写
  - Accounts：
    - Email addresses：只读

在 `Permissions and events` 的 `Account permissions` 部分，将 `Email addresses` 权限设置为 `Read-only`.

然后，你需要在 Tuist 服务器运行的环境中配置以下环境变量：

| 环境变量 | 描述 | 必填 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_CLIENT_ID` | GitHub 应用的客户端 ID | 是 | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | 应用的客户端密钥 | 是 | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_AUTH_ENABLED` | 是否可以使用 GitHub 登录。你为平台集成（PR 评论等）配置的 GitHub 应用会将其客户端凭据与登录共享，因此它会作为登录选项出现。设置为 `0` 可保留该应用，同时从登录页面移除 GitHub | 否 | `1` | `0` |

#### Google {#google}

你可以使用 [OAuth 2](https://developers.google.com/identity/protocols/oauth2) 来设置 Google 身份验证。为此，你需要创建一个 OAuth 客户端 ID 类型的新凭据。创建凭据时，选择“Web 应用”作为应用类型，将其命名为 `Tuist`，并将重定向 URI 设置为 `{base_url}/users/auth/google/callback`，其中 `base_url` 是你的托管服务运行的 URL。创建应用后，复制客户端 ID 和密钥，并分别将它们设置为环境变量 `GOOGLE_CLIENT_ID` 和 `GOOGLE_CLIENT_SECRET`。

> [!NOTE]
> **同意屏幕作用域**
>
> 你可能需要创建一个同意屏幕。创建时，请务必添加 `userinfo.email` 和 `openid` 作用域，并将应用标记为内部应用。


#### Okta {#okta}

你可以通过  [OAuth 2.0](https://oauth.net/2/)  协议启用 Okta 身份验证。你需要 [创建应用](https://developer.okta.com/docs/en/guides/implement-oauth-for-okta/main/#create-an-oauth-2-0-app-in-okta) ，在 Okta 上按照<.localized_link href="/guides/integrations/authentication/sso#okta">这些说明</.localized_link>进行配置.

在 Okta 应用设置过程中获取客户端 ID 和密钥后，你需要设置以下环境变量：

| 环境变量 | 描述 | 必填 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_OKTA_1_CLIENT_ID` | 用于对 Okta 进行身份验证的客户端 ID。该编号应为你的组织 ID | 是 | | |
| `TUIST_OKTA_1_CLIENT_SECRET` | 用于对 Okta 进行身份验证的客户端密钥 | 是 | | |

需要将编号 `1` 替换为你的组织 ID。该值通常为 1，但请在你的数据库中确认。

### 存储环境配置 {#storage-environment-configuration}

 Tuist 需要存储来存放通过 API 上传的制品。 **务必配置支持的存储方案之一** ，Tuist 才能有效运行。

设置 `TUIST_OBJECT_STORAGE_PROVIDER` 以选择服务器制品后端：

| 环境变量 | 描述 | 必填 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_OBJECT_STORAGE_PROVIDER` | 服务器制品存储后端。使用 `s3` 表示兼容 S3 的存储，或使用 `azure_blob` 表示 Azure Blob 存储 | 否 | `s3` | `azure_blob` |

#### 兼容 S3 的存储 {#s3compliant-storages}

你可以使用任何兼容 S3 的存储提供商来存储制品。以下环境变量是验证和配置与存储提供商集成所必需的：

| 环境变量 | 描述 | 必填 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_S3_ACCESS_KEY_ID` 或 `AWS_ACCESS_KEY_ID` | 用于向存储提供商进行身份验证的访问密钥 ID | 是 | | `AKIAIOSFOD` |
| `TUIST_S3_SECRET_ACCESS_KEY` 或 `AWS_SECRET_ACCESS_KEY` | 用于向存储提供商进行身份验证的秘密访问密钥 | 是 | | `wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY` |
| `TUIST_S3_REGION` 或 `AWS_REGION` | 存储桶所在的区域 | 否 | `auto` | `us-west-2` |
| `TUIST_S3_ENDPOINT` 或 `AWS_ENDPOINT` | 存储提供商的端点 | 是 | | `https://s3.us-west-2.amazonaws.com` |
| `TUIST_S3_BUCKET_NAME` | 用于存储构建产物的存储桶名称 | 是 | | `tuist-artifacts` |
| `TUIST_S3_CA_CERT_PEM` | 用于验证 S3 HTTPS 连接的 PEM 编码 CA 证书。适用于使用自签名证书或内部证书颁发机构的隔离网络环境。 | 否 | 系统 CA 证书包 | `-----BEGIN CERTIFICATE-----\n...\n-----END CERTIFICATE-----` |
| `TUIST_S3_CONNECT_TIMEOUT` | 与存储提供商建立连接的超时时间（毫秒） | 否 | `3000` | `3000` |
| `TUIST_S3_RECEIVE_TIMEOUT` | 从存储提供商接收数据的超时时间（毫秒） | 否 | `5000` | `5000` |
| `TUIST_S3_POOL_TIMEOUT` | 存储提供商连接池的超时时间（毫秒）。使用 `infinity` 表示无超时 | 否 | `5000` | `5000` |
| `TUIST_S3_POOL_MAX_IDLE_TIME` | 连接池中连接的最大空闲时间（毫秒）。使用 `infinity` 可无限期保持连接活跃 | 否 | `infinity` | `60000` |
| `TUIST_S3_POOL_SIZE` | 每个连接池的最大连接数 | 否 | `500` | `500` |
| `TUIST_S3_POOL_COUNT` | 要使用的连接池数量 | 否 | 系统调度器数量 | `4` |
| `TUIST_S3_PROTOCOL` | 连接存储提供商时使用的协议（`http1` 或 `http2`) | 否 | `http1` | `http1` |
| `TUIST_S3_VIRTUAL_HOST` | 是否应将存储桶名称作为子域名（虚拟主机）来构造 URL | 否 | `false` | `1` |

> [!NOTE]
> **通过环境变量进行 AWS Web 身份验证**
>
> 如果你的存储提供商是 AWS，并且希望使用 Web 身份令牌进行身份验证，可以将环境变量 `TUIST_S3_AUTHENTICATION_METHOD` 设置为 `aws_web_identity_token_from_env_vars`，Tuist 将使用该方法并通过常规的 AWS 环境变量进行身份验证。


#### Google Cloud Storage {#google-cloud-storage}
对于 Google Cloud Storage，请按照 [这些文档](https://cloud.google.com/storage/docs/authentication/managing-hmackeys) 获取 `AWS_ACCESS_KEY_ID` 和 `AWS_SECRET_ACCESS_KEY` 密钥对。`AWS_ENDPOINT` 应设置为 `https://storage.googleapis.com`。其他环境变量与任何其他兼容 S3 的存储相同。

#### Azure Blob Storage {#azure-blob-storage}

对于 Azure Blob Storage，请设置 `TUIST_OBJECT_STORAGE_PROVIDER=azure_blob` 并配置 Azure 存储帐户凭据：

| 环境变量 | 描述 | 必填 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_AZURE_STORAGE_ACCOUNT_NAME` | Azure 存储帐户名称 | 是 | | `tuiststorage` |
| `TUIST_AZURE_STORAGE_ACCOUNT_KEY` | 用于签名 Azure Blob REST 请求和 SAS URL 的存储帐户访问密钥 | 是 | | `******` |
| `TUIST_AZURE_BLOB_CONTAINER_NAME` | 存储服务器工件的容器 | 是 | | `tuist-artifacts` |
| `TUIST_AZURE_BLOB_ENDPOINT` | Blob 服务端点。省略以使用 `https://<account>.blob.core.windows.net` | 否 | 派生自帐户名称 | `https://tuiststorage.blob.core.windows.net` |
| `TUIST_AZURE_BLOB_SERVICE_VERSION` | 用于签名请求和 SAS URL 的 Azure Blob REST API 版本 | 否 | `2020-12-06` | `2020-12-06` |

使用 Helm chart 时，请设置 `server.storage.provider=azure_blob` 并填写 `server.azureBlob.*`。chart 的顶层 `objectStorage` 设置保持 S3 兼容，因为可选的缓存和 registry-mirror 工作负载仍需要 S3 兼容的存储。如果禁用这些工作负载且服务器使用 Azure Blob，请设置 `objectStorage.mode=external` 并将外部对象存储端点和凭据留空，以避免部署内嵌的 MinIO 服务。

#### 工件保留 {#artifact-retention}

自托管实例默认禁用工件清理。每种受支持的工件类型都有其专属的环境变量。将变量设置为正整数天数即可启用该工件类型的清理。将变量留空或不设置仅会禁用该工件类型的清理。

```bash
TUIST_CACHE_ARTIFACT_RETENTION_DAYS=30
TUIST_APP_PREVIEW_RETENTION_DAYS=30
TUIST_BUILD_ARCHIVE_RETENTION_DAYS=60
TUIST_RUN_ARTIFACT_RETENTION_DAYS=30
TUIST_TEST_ATTACHMENT_RETENTION_DAYS=30
TUIST_SHARD_BUNDLE_RETENTION_DAYS=14
```

使用 Helm chart 时，将相同的时间窗口配置为 map：

```yaml
server:
  artifactRetentionDays:
    cacheArtifacts: 30
    appPreviews: 30
    buildArchives: 60
    runArtifacts: 30
    testAttachments: 30
    shardBundles: 14
```

所有六个键均为可选。此示例为每种受支持的工件类型启用独立的保留时间窗口。省略某个键或将其值留空可保持该工件类型的清理处于禁用状态。自托管保留时间窗口没有 30 天的上限。配置的值如果不是正整数，会导致服务器在启动时失败。

更改保留变量后请重启服务器。每个排队的自托管清理批次在删除文件前都会检查当前配置，因此在重启后，取消设置或清空变量，或者增加其时间窗口，也可以保护文件免受待处理作业的影响。

| 环境变量 | 从对象存储中移除的工件文件 |
| --- | --- |
| `TUIST_CACHE_ARTIFACT_RETENTION_DAYS` | Xcode 缓存、旧版内容寻址存储缓存、模块缓存和 Gradle 缓存文件 |
| `TUIST_APP_PREVIEW_RETENTION_DAYS` | App 预览构建和图标 |
| `TUIST_BUILD_ARCHIVE_RETENTION_DAYS` | 当前和旧版构建归档 |
| `TUIST_RUN_ARTIFACT_RETENTION_DAYS` | 存储在过期运行的工件前缀下的所有对象，包括结果包、调用记录和会话归档 |
| `TUIST_TEST_ATTACHMENT_RETENTION_DAYS` | 测试运行附件 |
| `TUIST_SHARD_BUNDLE_RETENTION_DAYS` | 测试分片包 |

定时清理仅移除工件 blob。它会保留相应的 PostgreSQL 和 ClickHouse 行，因此在下载过期后，构建、测试、运行、预览和分片元数据仍可在仪表板中可见。此配置不会更改 ClickHouse 表的保留规则。

### 电子邮件配置 {#email-configuration}

Tuist 需要电子邮件功能来进行用户身份验证和事务性通知（例如密码重置、帐户通知）。目前， **仅支持 Mailgun** 作为电子邮件提供商。

| 环境变量 | 描述 | 必填 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_MAILGUN_API_KEY` | 用于 Mailgun 身份验证的 API 密钥 | 是* | | `key-1234567890abcdef` |
| `TUIST_MAILING_DOMAIN` | 发送邮件的域名 | 是* | | `mg.tuist.io` |
| `TUIST_MAILING_FROM_ADDRESS` | 将显示在“发件人”字段中的电子邮件地址 | 是* | | `noreply@tuist.io` |
| `TUIST_MAILING_REPLY_TO_ADDRESS` | 用户回复的可选回复地址 | 否 | | `support@tuist.dev` |
| `TUIST_SKIP_EMAIL_CONFIRMATION` | 跳过新用户的电子邮件确认。启用后，用户将自动完成确认，并可在注册后立即登录 | 否 | 如果未配置电子邮件则为 `true`，如果已配置则为 `false` | `true`, `false`, `1`, `0` |

\* 仅当你需要发送电子邮件时才需要配置电子邮件变量。如果未配置，将自动跳过电子邮件确认

> [!NOTE]
> **SMTP 支持**
>
> 目前暂不支持通用 SMTP。如果你的本地部署需要 SMTP 支持，请联系 [contact@tuist.dev](mailto:contact@tuist.dev) 讨论你的需求。


> [!NOTE]
> **隔离网络部署**
>
> 对于无法访问互联网或未配置电子邮件提供商的本地安装，默认会自动跳过电子邮件确认。用户可在注册后立即登录。如果已配置电子邮件但仍想跳过确认，请设置 `TUIST_SKIP_EMAIL_CONFIRMATION=true`。要在配置电子邮件后要求电子邮件确认，请设置 `TUIST_SKIP_EMAIL_CONFIRMATION=false`.

> [!NOTE]
> **电子邮件配额与密码重置链接**
>
> 配置电子邮件后，邀请电子邮件（创建、批量发送或重新发送）限制为每五分钟每个收件人一封，并且每个组织和每个邀请人突发上限为 50 封，每小时补充 50 封。取消邀请不会恢复配额，如果配额耗尽，邀请 API 将返回 `429` 和 `Retry-After`。在多个副本的情况下，请配置共享 Valkey 以实现全局配额；如果已配置但不可用，则会拒绝发送邀请电子邮件。密码重置链接在 15 分钟后过期。


### Git 平台配置 {#git-platform-configuration}

Tuist 可以<.localized_link href="/guides/server/authentication">与 Git 平台集成</.localized_link>，提供额外功能，例如在你的拉取请求中自动发布评论。

#### GitHub {#platform-github}

自托管 Tuist 服务器无法安装在 `https://tuist.dev` 上运行的 GitHub App。GitHub App 绑定到注册它们的服务器，因此你的部署需要在 github.com 上拥有自己的 App。

##### 注册应用 {#platform-github-registering-the-app}

[创建 GitHub App](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) 由你的 GitHub 组织拥有。你可以重用为身份验证创建的 App，除非你创建的是 OAuth App。使用以下配置进行设置，将 `YOUR_APP_URL` 替换为 `TUIST_APP_URL` 的值:

| 设置 | 值 |
| --- | --- |
| 回调 URL | `YOUR_APP_URL/users/auth/github/callback`, `YOUR_APP_URL/integrations/github/authorize` 和 `YOUR_APP_URL/integrations/github/connect/callback` |
| 设置 URL | `YOUR_APP_URL/integrations/github/setup` |
| 更新时重定向 | 已启用 |
| Webhook URL | `YOUR_APP_URL/webhooks/github` |
| Webhook 密钥 | 任意随机字符串。你需要将其设置为 `TUIST_GITHUB_APP_WEBHOOK_SECRET` |

授予以下仓库权限：

| 权限 | 访问权限 |
| --- | --- |
| 内容 | 只读 |
| 元数据 | 只读 |
| 议题 | 读写 |
| 拉取请求 | 读写 |
| Checks | 读写 |

授予 **成员：只读** 组织权限。在 github.com 设置期间，Tuist 会检查连接组织安装的人员是否为活跃的 GitHub 组织所有者，而不仅仅是拥有其某个仓库访问权限的人。

将应用订阅到 `Check run`, `Pull request` 和 `Issue comment` 事件。

保持 **在安装期间请求用户授权 (OAuth)** 为禁用状态，以便 GitHub 将安装器发送到 Setup URL。Tuist 使用额外的 `/integrations/github/authorize` 回调启动单独的授权步骤，以验证安装所有权。从 Luft 连接 GitHub 账户时，会使用 `/integrations/github/connect/callback` 回调来了解已登录的 Tuist 用户对应哪个 GitHub 用户；Tuist 仅保留 GitHub 用户 ID 和登录名，绝不保留令牌。当在 GitHub 上开始安装时，安装者随后会选择一个 Tuist 组织。在 GitHub 组织上的安装始终会显示此选项；在 Tuist 中开始的安装则保留其组织。

##### 配置服务器 {#platform-github-configuring-the-server}

设置以下环境变量，然后重启服务器：

| 环境变量 | 描述 | 必填 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_NAME` | 应用的 slug，即其公开页面 URL `https://github.com/apps/<slug>` 的最后一个路径组件 | 是 | | `my-company-tuist` |
| `TUIST_GITHUB_APP_ID` | 数字 App ID，用于验证安装所有权 | 是 | | `123456` |
| `TUIST_GITHUB_APP_CLIENT_ID` | GitHub 应用的客户端 ID | 是 | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | 应用的客户端密钥 | 是 | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | GitHub 应用的 Base64 编码私钥。优先使用此配置而非 `TUIST_GITHUB_APP_PRIVATE_KEY`，因为后者对平台处理换行符的方式很敏感 | 是 | | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` |
| `TUIST_GITHUB_APP_WEBHOOK_SECRET` | 在 GitHub 应用上配置的 Webhook 密钥 | 否 | | `a4c1e0f2b8d6...` |

> [!IMPORTANT]
> **配置所有必需的应用凭证**
>
> “ **安装 GitHub 应用** ”按钮在 `TUIST_GITHUB_APP_NAME`, `TUIST_GITHUB_APP_CLIENT_ID`, 、`TUIST_GITHUB_APP_CLIENT_SECRET` 以及私钥全部设置完毕之前会保持禁用状态。此外，还需要数字类型的 `TUIST_GITHUB_APP_ID` 来验证安装所有权。安装 URL 中嵌入了应用 slug，因此如果缺少 `TUIST_GITHUB_APP_NAME`，生成的链接会返回 GitHub 404 错误。

服务器重启后，组织管理员需安装该应用，并按照 <.localized_link href="/guides/integrations/gitforge/github">GitHub 集成指南</.localized_link> 将仓库连接到项目.

##### 轮换 App 凭据 {#platform-github-rotating-credentials}

服务器在每次使用时都会从这些环境变量中读取 App 凭据，因此当所有服务器和处理器副本都使用新值重启后，轮换即可生效。

- **私钥：** 在 GitHub 的 App 设置中生成新的私钥。GitHub App 可以同时拥有多个有效密钥，因此旧密钥仍能继续使用。更新 `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64`（或 `TUIST_GITHUB_APP_PRIVATE_KEY`）并重启所有副本。在滚动重启期间，使用旧密钥运行的副本可继续正常工作；且一旦副本切换到新密钥运行，旧密钥签发的安装令牌将不再被复用。所有副本重启完成后，请在 GitHub 上删除旧密钥。
- **Webhook 密钥：** GitHub 每次仅使用一个密钥对推送事件进行签名。请同时更新 GitHub 上的密钥和 `TUIST_GITHUB_APP_WEBHOOK_SECRET`，然后重启服务。在此期间被拒绝的推送事件会在 App 的 **高级** 设置中显示为失败，你可以在那里重新投递。
- **客户端密钥：** 在 GitHub 上生成第二个客户端密钥，更新 `TUIST_GITHUB_APP_CLIENT_SECRET`，重启所有副本，然后在 GitHub 上删除旧客户端密钥。在两个密钥共存期间，GitHub 会同时接受它们。

通过清单流程注册的 GitHub Enterprise Server App 需改为在集成页面进行凭据轮换；详情请参阅 <.localized_link href="/guides/integrations/gitforge/github#rotating-credentials">GitHub 集成指南</.localized_link>.

##### OIDC 身份验证依赖于此配置 {#platform-github-oidc}

<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 身份验证</.localized_link> 会将 CI 令牌中的仓库声明与连接到项目的仓库进行比对，且连接只能通过已安装的 GitHub 应用创建。在 CI 工作流使用 OIDC 进行身份验证之前，请完成上述设置。

你的 Tuist 服务器还需要出站访问 CI 提供商的 OIDC 颁发者，以获取其签名密钥：

| CI 提供商 | 主机 |
| --- | --- |
| GitHub Actions | `token.actions.githubusercontent.com` |
| CircleCI | `oidc.circleci.com` |
| Bitrise ([信任策略](/guides/server/authentication#bitrise)) | `token.builds.bitrise.io` |

##### GitHub Enterprise Server {#platform-github-enterprise-server}

上述环境变量仅用于配置 Tuist 的 github.com 应用。若要改为将 Tuist 与 GitHub Enterprise Server (GHES) 实例集成，组织管理员需切换到 **企业服务器** 集成页面上的标签页，并输入 GHES 基础 URL - Tuist 会引导他们完成 GitHub 的 [应用清单流程](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest) ，在其 GHES 实例上注册一个全新的 Tuist 应用。新应用的凭证会按安装进行加密存储，无需额外的 `TUIST_GITHUB_APP_*` 环境变量。

#### Origin {#platform-origin}

自托管的 Tuist 服务器需要自己的 Origin 应用，并使用你的部署 URL 和签名密钥进行配置。为每个 Tuist 环境注册单独的应用，以确保安装和凭证保持独立。

##### 注册应用 {#platform-origin-registering-the-app}

1. 使用支持 Ed25519 的 OpenSSL 生成 Ed25519 签名密钥对：

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out origin-app-private.pem
   openssl pkey -in origin-app-private.pem -pubout -out origin-app-public.pem
   ```

2. 在 [Origin 应用设置](https://cursor.com/codebase/settings/apps)。将 `origin-app-public.pem` 的内容注册为其公钥签名密钥。妥善保管 `origin-app-private.pem`；你需要将其提供给 Tuist 服务器，而不是上传到 Cursor。
3. 配置以下设置，将 `YOUR_APP_URL` 替换为你的 Tuist 部署的 HTTPS 基础 URL：

   | 设置 | 值 |
   | --- | --- |
   | 主页 URL | `YOUR_APP_URL` |
   | 重定向 URI | `YOUR_APP_URL/integrations/origin/setup` |
   | Webhook URL | `YOUR_APP_URL/webhooks/origin` |

4. 复制以 `app_` 开头的已注册 App ID.

Tuist 在安装期间请求以下权限：

| 范围 | 用途 |
| --- | --- |
| `repository:pull_requests:read` | 查找拉取请求及其当前的头提交。 |
| `repository:pull_requests:reviews:write` | 读取、发布和更新报告评论。Origin 包含相应的评审读取权限。 |
| `repository:metadata:read` | 发现仓库并读取其默认分支。由 Origin 自动授予。 |

保持可选的仓库 webhook 事件未选中。安装生命周期通知已足够；不需要源代码访问、合并权限和 check-run 权限。

##### 配置服务器 {#platform-origin-configuring-the-server}

设置以下环境变量，然后重启服务器：

| 环境变量 | 描述 | 必填 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_ORIGIN_APP_ID` | 从 Origin 应用设置中复制的 App ID。 | 是 | | `app_...` |
| `TUIST_ORIGIN_APP_PRIVATE_KEY` | `origin-app-private.pem` 的完整内容，包括 `BEGIN PRIVATE KEY` 和 `END PRIVATE KEY` 行以及所有换行符。 | 是 | | `-----BEGIN PRIVATE KEY-----...` |

将私钥存储在部署的密钥管理器中。保留其多行 PEM 格式；此设置不接受 base64 编码的替换。切勿将密钥提交到源代码控制或在日志中暴露。这两个变量必须属于同一个已注册应用。

你的 Tuist 服务器需要对 `api.cursor.com` 的出站 HTTPS 访问权限。Cursor 必须能够将请求发送到 webhook URL，并且管理员必须能够在浏览器中返回到重定向 URI。两个已注册的 URL 必须与部署的 HTTPS 基础 URL 匹配。

##### 安装应用 {#platform-origin-installing-the-app}

服务器重启后，管理员打开 **设置 → 集成**, ，选择 **连接** 在 Origin 下，并批准该应用访问相应的 Origin 账户和仓库。整个流程中会保留 Tuist 组织。如果是直接从 Origin 发起的安装，则会提示管理员登录并选择要连接的 Tuist 组织。然后他们选择 **添加新项目连接** 以将 Tuist 项目链接到原生仓库。

请遵循 <.localized_link href="/guides/integrations/gitforge/origin">Origin 集成指南</.localized_link> 了解项目连接和结果上传要求。安装应用不会启动构建或测试工作流；这些工作流会继续将结果报告给你的 Tuist 服务器。

#### Entire {#platform-entire}

自托管的 Tuist 服务器需要自己的 Entire 插件，并使用部署的 URL 和签名密钥进行配置。Entire 插件需要合作伙伴注册，因此在开始前请联系 Entire。为每个 Tuist 环境注册单独的插件，或至少注册单独的签名密钥，以确保安装和凭据保持独立。

##### 注册插件 {#platform-entire-registering-the-plugin}

1. 使用支持 Ed25519 的 OpenSSL 生成 Ed25519 签名密钥对：

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out entire-plugin-private.pem
   openssl pkey -in entire-plugin-private.pem -pubout -out entire-plugin-public.pem
   ```

2. 按照 Entire 的 [插件注册指南](https://docs.entire.com/guides/api/plugins/register)。将 `entire-plugin-public.pem` 的内容或发布它的 JWKS URL 作为插件的签名密钥共享。保持 `entire-plugin-private.pem` 机密；你需要将其提供给 Tuist 服务器，而不是 Entire。
3. 配置以下 URL，将 `YOUR_APP_URL` 替换为你的 Tuist 部署的 HTTPS 基础 URL：

   | 设置 | 值 |
   | --- | --- |
   | 安装后 URL | `YOUR_APP_URL/integrations/entire/callback` |
   | Webhook URL | `YOUR_APP_URL/webhooks/entire` |

4. 记下 Entire 确认的插件 slug 及其提供的 Webhook 签名密钥 URL。

请求以下权限：

| 权限 | 用途 |
| --- | --- |
| `contents:read` | 接收 Trail 事件并查找处于 open 和 draft 状态的 Trail 及其 head 提交。 |
| `checks:write` | 发布 Tuist 门禁。 |
| `findings:write` | 发布并处理失败和不稳定测试的发现。 |
| `discussions:write` | 发布并更新摘要评论。未授予此权限的安装仍会接收门禁和发现。 |

不需要仓库写入权限。如果向现有注册添加权限，请要求 Entire 进行更新，并确认安装已授予新权限。请参阅 Entire 的 [Checks](https://docs.entire.com/guides/api/plugins/report-checks), [Findings](https://docs.entire.com/guides/api/plugins/trail-findings)，以及 [Trail 评论](https://docs.entire.com/guides/api/plugins/trail-comments.md) 契约。

##### 配置服务器 {#platform-entire-configuring-the-server}

设置以下环境变量，然后重启服务器：

| 环境变量 | 描述 | 必填 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_ENTIRE_PLUGIN_SLUG` | Entire 确认的插件 slug。 | 是 | | `tuist` |
| `TUIST_ENTIRE_PLUGIN_PRIVATE_KEY` | `entire-plugin-private.pem` 的完整内容，包括 `BEGIN PRIVATE KEY` 和 `END PRIVATE KEY` 行以及所有换行符。 | 是 | | `-----BEGIN PRIVATE KEY-----...` |
| `TUIST_ENTIRE_DELIVERY_JWKS_URL` | 注册时 Entire 提供的 Webhook 签名密钥 URL。 | 是 | | |
| `TUIST_ENTIRE_PLUGIN_KEY_ID` | 通过 JWKS 注册签名密钥时的密钥 ID。 | 否 | | |
| `TUIST_ENTIRE_CORE_URL` | 用于安装请求的 Entire Core URL。 | 否 | `https://eu.auth.entire.io` | |

将私钥存储在部署的密钥管理器中，并保留其多行 PEM 格式。切勿将密钥提交到源代码控制或在日志中暴露。使用 Tuist Helm chart 时，你可以改为将 PEM 存储在 1Password 库中，命名为 `ENTIRE_PLUGIN/private_key`，并同时启用 `server.config.entirePluginKey.enabled` 和 `server.config.managedSecrets`；项目和字段名称可通过 `server.config.entirePluginKey.item` 和 `.field` 进行配置。此映射不会设置 slug 或 Webhook 签名密钥 URL。

你的 Tuist 服务器需要对 Entire Core 以及为你的仓库提供服务的区域 Entire API 主机进行出站 HTTPS 访问，这些主机均位于 `entire.io` 或 `entire.com` 下。Tuist 会验证安装收据和 Webhook 签名，生成短期有效的仓库级令牌，且绝不会在报告链接中嵌入令牌。

##### 启用集成 {#platform-entire-enabling-the-integration}

在推出应用前应用服务器迁移，然后全局启用 `entire_trails` 功能标志以向所有账户或选定账户提供该集成。启用该标志不会改变谁可以在 Entire 中安装该插件；若要将其提供给插件所属 Entire 项目之外的用户，请联系你的 Entire 对接人进行授权。该集成独立于 Tuist 的 CI 执行配置。

如果回滚应用，请保留 `entire_trail_reports` 表，以便后续升级可以恢复进行中的发布。

然后，管理员按照<.localized_link href="/guides/integrations/gitforge/entire">Entire 集成指南</.localized_link>安装插件并将仓库连接到项目。安装插件不会启动构建或测试工作流；这些工作流会继续向你的 Tuist 服务器报告结果。

## 本地测试 {#testing-locally}

我们提供了一套全面的 Docker Compose 配置，包含了在本地机器上测试 Tuist server 并将其部署到你的基础设施之前所需的所有依赖项：

- PostgreSQL 15
- 用于分析的 ClickHouse 26.5
- 用于协调的 ClickHouse Keeper
- 兼容 S3 存储的 MinIO
- 用于本地自托管缓存测试的 Kura
- 用于数据库管理的 pgweb

> [!CAUTION]
> **需要许可证**
>
> 运行 Tuist server（包括本地开发实例）在法律上需要有效的 `TUIST_LICENSE` 环境变量。如果你需要许可证，请联系 [contact@tuist.dev](mailto:contact@tuist.dev).


**快速入门：**

1. 下载配置文件：
   ```bash
   curl -O https://tuist.dev/server/self-host/docker-compose.yml
   curl -O https://tuist.dev/server/self-host/clickhouse-config.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-log-level.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-log-ttl.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-keeper-config.xml
   curl -O https://tuist.dev/server/self-host/.env.example
   ```

2. 配置环境变量：
   ```bash
   cp .env.example .env
   # Edit .env and add your TUIST_LICENSE, TUIST_SECRET_KEY_BASE, and authentication credentials
   ```

   捆绑的 ClickHouse 服务接受以下可选的运行日志控制：

   | 环境变量 | 描述 | 默认值 | 示例 |
   | --- | --- | --- | --- |
   | `CLICKHOUSE_SYSTEM_LOG_TTL_DAYS` | ClickHouse `system.*` 日志表（如 `text_log`, `query_log`, `trace_log`, 、`metric_log` 和 `part_log`）的保留窗口（以天为单位） | `14` | `7` |
   | `CLICKHOUSE_TEXT_LOG_LEVEL` | ClickHouse 服务器日志记录器和 `system.text_log` 级别 | `information` | `warning` |
   | `CLICKHOUSE_SUPERSEDED_LOG_TABLES` | 当 ClickHouse 替换系统日志表时，如何处理其遗留的 `<name>_N` 表。`ignore` 会保留它们，`delete` 会删除它们 | `ignore` | `delete` |

3. 启动所有服务：
   ```bash
   docker compose up -d
   # or with podman:
   podman compose up -d
   ```

   在 Apple Silicon 上，Docker Desktop 会自动拉取 Tuist 和依赖镜像的 `linux/arm64` 变体。要强制使用 amd64 模拟进行调试，请使用 `DOCKER_DEFAULT_PLATFORM=linux/amd64` 运行 Compose.

   捆绑的 compose 文件使用命名 Docker 卷来存储持久化数据。如果将它们替换为主机绑定挂载，
   请先创建主机目录并使其对容器用户可写，尤其是 ClickHouse 和
   ClickHouse Keeper 数据目录。

4. 通过 <http://localhost:8080> 访问服务器

**服务端点：**
- Tuist Server: <http://localhost:8080>
- Kura 缓存（HTTP + REAPI gRPC 在同一端口）：<http://localhost:4000>
- MinIO 控制台：<http://localhost:9003>（凭据：`tuist` / `tuist_dev_password`)
- MinIO API：<http://localhost:9002>
- pgweb (PostgreSQL UI)：<http://localhost:8081>
- Prometheus 指标：<http://localhost:9091/metrics>
- ClickHouse HTTP：<http://localhost:8124>

**常用命令：**

检查服务状态：
```bash
docker compose ps
# or: podman compose ps
```

查看日志：
```bash
docker compose logs -f tuist
```

停止服务：
```bash
docker compose down
```

重置所有内容（删除所有数据）：
```bash
docker compose down -v
```

**配置文件：**
- [docker-compose.yml](/server/self-host/docker-compose.yml) - 完整的 Docker Compose 配置
- [clickhouse-config.xml](/server/self-host/clickhouse-config.xml) - ClickHouse 配置
- [clickhouse-keeper-config.xml](/server/self-host/clickhouse-keeper-config.xml) - ClickHouse Keeper 配置
- [.env.example](/server/self-host/.env.example) - 环境变量示例文件

## 在 Kubernetes 上使用 Helm {#kubernetes-with-helm}

Tuist 提供了一个用于在 Kubernetes 上部署的官方 Helm chart。该 chart 将 Tuist 服务端与内置的基础设施依赖打包在一起，你可以根据需要将其替换为外部服务提供商。对于缓存，请使用其专属 chart 部署 Kura 节点，并通过 `server.cacheEndpointUrl` 将服务端指向这些节点，具体如<.localized_link href="/guides/features/cache/self-hosting">自托管缓存指南</.localized_link>所述。该 chart 不再部署旧版缓存服务；在升级时，请从 values 中移除所有 `cache:` 代码块。

### 安装 chart {#installing-the-chart}

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY"
```

要锁定特定的 chart 版本：

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY" \
  --version 0.1.0
```

### 许可证 {#helm-license}

`server.license.key` 值接受标准许可证密钥，对于离线安装，也接受 Base64 编码的许可证证书；服务端会自动检测其类型。

使用 `--set` 传递许可证适用于快速安装。如果你将 values 保存在版本控制中，请将许可证存储在 Helm 之外管理的 Kubernetes Secret 中，例如使用 Vault、Sealed Secrets 或 SOPS，并将 chart 指向该 Secret：

```yaml
# values.yaml
server:
  license:
    existingSecret: tuist-license
    existingSecretKeys:
      key: TUIST_LICENSE
      certificateBase64: ""
```

`existingSecretKeys.key` 下的条目用于命名 Secret 中保存许可证值的字段，该值可以是许可证密钥，对于离线安装，也可以是 Base64 编码的许可证证书。`existingSecretKeys` 下的每个条目默认使用 chart 自身的键名，因此请将你的 Secret 中不包含的条目设置为空字符串，如上方的 `certificateBase64` 所示。否则，Pod 会引用不存在的键从而导致启动失败。在安装或升级 chart 之前，请在 release 命名空间中创建该 Secret。

仅通过单一来源配置许可证：`server.license.key` 或 `server.license.existingSecret`。如果未设置任何来源或混合使用多种来源，chart 将无法渲染。通过 `server.extraEnv` 传递的许可证不计入有效来源，因此请改用 `existingSecret`。

### 基础设施依赖 {#helm-infrastructure-dependencies}

该 chart 管理三个基础设施依赖：`postgresql`, `clickhouse` 和 `objectStorage`。每个依赖默认采用 **内置** 模式，即 chart 会将它们部署在集群内部。如果要指向你自己的外部实例，请将依赖的 `mode` 设置为 `external`，并在 `values.yaml` 中填写连接详情。例如，要使用外部 PostgreSQL 数据库：

```yaml
# values.yaml
postgresql:
  mode: external
  external:
    host: your-db-host
    port: 5432
    database: tuist
    username: tuist
    password: your-password
```

如果你在 Helm 之外管理 PostgreSQL 凭据，请将 chart 指向
现有的 Kubernetes Secret：

```yaml
# values.yaml
postgresql:
  mode: external
  external:
    port: 5432
    database: tuist
    existingSecret: tuist-postgresql
    existingSecretKeys:
      host: host
      username: username
      password: password
```

chart 会从 Secret 中读取主机、用户名和密码，并通过
Kubernetes 环境变量替换来组合 `DATABASE_URL`，因此密码不会
被渲染到 Helm manifest 中。Secret 的密码值应当是 URL 安全的，
因为它会被插入到数据库 URL 中。

同样的模式也适用于 `clickhouse` 和 `objectStorage`。有关完整的可配置字段，请参阅 chart 的 `values.yaml` 中各部分下的 `external` 代码块。

### 共享调度与标签 {#helm-shared-scheduling-and-labels}

该 chart 在 `global` 下公开了一小组共享的 Pod 设置，以便运维人员能够根据集群情况调整部署，而无需为每个工作负载重复配置相同的值：

```yaml
global:
  podLabels:
    environment: production
  imagePullSecrets:
    - name: ghcr-pull-secret
  nodeSelector:
    nodepool: apps
  tolerations:
    - key: dedicated
      operator: Equal
      value: apps
      effect: NoSchedule
```

在以下情况下使用这些设置：

- 为每个 Pod 添加集群特定的标签
- 从私有仓库拉取镜像副本
- 定向到专用节点池
- 允许 Pod 调度到为 Tuist 工作负载保留的污点节点上

### 工作负载身份与服务账户 {#helm-workload-identity}

该 Chart 按应用工作负载划分服务账户的作用域，以便仅在需要的地方授予身份：

- `server.serviceAccount` 适用于 Tuist 服务器部署和迁移任务

例如，当服务器在 EKS 上使用外部 S3 存储桶时，你可以为服务器工作负载启用 IRSA，而无需将相同的 IAM 角色附加到嵌入式数据库：

```yaml
server:
  serviceAccount:
    create: true
    annotations:
      eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/tuist-server
```

### 兼容性覆盖 {#helm-compatibility-overrides}

该 Chart 将存储和网格特定的调整设为可选，以保持默认值的可移植性：

```yaml
clickhouse:
  embedded:
    service:
      nativePort: 9100
    systemLogs:
      ttlDays: 7
      supersededTables: delete
      level: warning
```

仅在集群需要时使用这些覆盖：

- `clickhouse.embedded.service.nativePort` 默认为 ClickHouse 的标准 `9000` 原生服务端口，当服务网格或平台保留端口与该端口冲突时，可以更改此端口。
- `clickhouse.embedded.systemLogs.ttlDays` 默认为空，保留 ClickHouse 对 `system.text_log` 等嵌入式内部日志表的无限期保留策略, `system.query_log`, `system.trace_log`, `system.metric_log` 和 `system.part_log`。设置该值会一次性覆盖这些表，因此请将其与 `supersededTables: delete` 结合使用 - 请参阅<.localized_link href="/guides/server/self-host/server#capping-operational-log-retention">限制运行日志保留时间</.localized_link>.
- `clickhouse.embedded.systemLogs.level` 对于嵌入式 ClickHouse 服务器记录器和 `system.text_log` 默认为 `information`。与 `ttlDays` 不同，它不是任何表定义的一部分，因此更改它永远不会覆盖表。
- `clickhouse.embedded.systemLogs.supersededTables` 默认为 `ignore`，并决定 ClickHouse 在覆盖系统日志表时留下的 `<name>_N` 表的命运。将其设置为 `delete` 可在每次 `helm upgrade` 时删除它们.
- 对 `ttlDays` 和 `level` 的修改将在 ClickHouse Pod 下次重启时生效，因为两者都是 `subPath` 挂载，且当 ConfigMap 更改时，该 Chart 不会滚动更新 StatefulSet。

### 可观测性 {#helm-observability}

该 Chart 包含一个可选的可观测性技术栈（OpenTelemetry Collector、Prometheus、Grafana、Loki 和 Tempo）。它 **默认处于禁用状态**. 要在 `values.yaml` 中启用它:

```yaml
# values.yaml
observability:
  enabled: true
```

启用后，Grafana 将提供预配置的日志、追踪和指标下钻功能。对于外部可观测性，请保持禁用状态，并通过 `server.extraEnv` 配置端点:

```yaml
# values.yaml
server:
  extraEnv:
    - name: TUIST_OTEL_EXPORTER_OTLP_ENDPOINT
      value: "http://your-otel-collector:4317"
    - name: TUIST_LOKI_URL
      value: "http://your-loki:3100"
```

### 配置值参考 {#helm-values-reference}

有关可配置值的完整列表，请参阅该 Chart 的 [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml).

## 部署 {#deployment}

官方 Tuist Docker 镜像可在以下位置获取：
```
ghcr.io/tuist/tuist
```

发布的镜像包含用于 `.xcactivitylog` 归档的嵌入式 Linux 构建处理，因此自托管部署无需运行任何额外服务即可处理构建 - `ProcessBuildWorker` Oban 任务在每个服务器 Pod 的进程内运行。如果你想将构建处理卸载到专用的副本集（例如，独立于 Web 层扩展解析吞吐量），请在 Helm Chart 中设置 `processor.enabled: true`：该 Chart 会将同一镜像部署为仅消费队列的消费者（`TUIST_PROCESSOR_MODE=true`）。请参阅 [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml) 了解完整的配置选项。

> [!NOTE]
> `.xcresult` 解析依赖于 Xcode 中的 `xcresulttool`，因此它只能在 macOS 上运行。对于自托管部署，CLI 会透明地处理此问题：`tuist test` 默认采用 **本地** 处理模式来针对任何非 `tuist.dev` 服务器，在开发者机器（构建本身已需要 Xcode）上解析 xcresult 并上传结构化结果。测试结果无需任何额外基础设施即可被摄取。

### 拉取 Docker 镜像 {#pulling-the-docker-image}

你可以通过执行以下命令来获取镜像：

```bash
docker pull ghcr.io/tuist/tuist:latest
```

该镜像同时发布了 `linux/amd64` 和 `linux/arm64` 版本，因此 Docker 会自动为主机选择原生的 Linux 架构。

或者拉取特定版本：
```bash
docker pull ghcr.io/tuist/tuist:0.1.0
```

### 部署 Docker 镜像 {#deploying-the-docker-image}

Docker 镜像的部署过程会因你选择的云提供商和组织的持续部署方式而异。由于大多数云解决方案和工具（如 [Kubernetes](https://kubernetes.io/)）都将 Docker 镜像作为基本单元，因此本节中的示例应该能很好地与你的现有设置对齐。

> [!WARNING]
> 如果你的部署管道需要验证服务器是否已启动并运行，你可以向 `/ready` 发送 `GET` HTTP 请求，并断言响应中的状态码为 `200`。


#### Fly {#fly}

要将应用部署到 [Fly](https://fly.io/)，你需要一个 `fly.toml` 配置文件。建议在持续部署 (CD) 管道中动态生成它。以下是一个供你参考的示例：

```toml
app = "tuist"
primary_region = "fra"
kill_signal = "SIGINT"
kill_timeout = "5s"

[experimental]
  auto_rollback = true

[env]
  # Your environment configuration goes here
  # Or exposed through Fly secrets

[processes]
  app = "/usr/local/bin/hivemind /app/Procfile"

[[services]]
  protocol = "tcp"
  internal_port = 8080
  auto_stop_machines = false
  auto_start_machines = false
  processes = ["app"]
  http_options = { h2_backend = true }

  [[services.ports]]
    port = 80
    handlers = ["http"]
    force_https = true

  [[services.ports]]
    port = 443
    handlers = ["tls", "http"]
  [services.concurrency]
    type = "connections"
    hard_limit = 100
    soft_limit = 80

  [[services.http_checks]]
    interval = 10000
    grace_period = "10s"
    method = "get"
    path = "/ready"
    protocol = "http"
    timeout = 2000
    tls_skip_verify = false
    [services.http_checks.headers]

[[statics]]
  guest_path = "/app/public"
  url_prefix = "/"
```

然后你可以运行 `fly launch --local-only --no-deploy` 来启动应用。在后续部署时，不要运行 `fly launch --local-only`，而是需要运行 `fly deploy --local-only`。Fly.io 不允许拉取私有 Docker 镜像，因此我们需要使用 `--local-only` 标志。


## Prometheus 指标 {#prometheus-metrics}

Tuist 在 `/metrics` 端点暴露 Prometheus 指标，以帮助你监控自托管实例。这些指标包括：

### Finch HTTP 客户端指标 {#finch-metrics}

Tuist 使用 [Finch](https://github.com/sneako/finch) 作为其 HTTP 客户端，并暴露有关 HTTP 请求的详细指标：

#### 请求指标
- `tuist_prom_ex_finch_request_count_total` - Finch 请求总数（计数器）
  - 标签：`finch_name`, `method`, `scheme`, `host`, `port`, `status`
- `tuist_prom_ex_finch_request_duration_milliseconds` - HTTP 请求耗时（直方图）
  - 标签：`finch_name`, `method`, `scheme`, `host`, `port`, `status`
  - 分桶：10ms, 50ms, 100ms, 250ms, 500ms, 1s, 2.5s, 5s, 10s
- `tuist_prom_ex_finch_request_exception_count_total` - Finch 请求异常总数（计数器）
  - 标签：`finch_name`, `method`, `scheme`, `host`, `port`, `kind`, `reason`

#### 连接池队列指标
- `tuist_prom_ex_finch_queue_duration_milliseconds` - 在连接池队列中的等待时间（直方图）
  - 标签：`finch_name`, `scheme`, `host`, `port`, `pool`
  - 分桶：1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms, 1s
- `tuist_prom_ex_finch_queue_idle_time_milliseconds` - 连接被使用前处于空闲状态的时间（直方图）
  - 标签：`finch_name`, `scheme`, `host`, `port`, `pool`
  - 分桶：10ms, 50ms, 100ms, 250ms, 500ms, 1s, 5s, 10s
- `tuist_prom_ex_finch_queue_exception_count_total` - Finch 队列异常总数（计数器）
  - 标签：`finch_name`, `scheme`, `host`, `port`, `kind`, `reason`

#### 连接指标
- `tuist_prom_ex_finch_connect_duration_milliseconds` - 建立连接所花费的时间（直方图）
  - 标签：`finch_name`, `scheme`, `host`, `port`, `error`
  - 分桶：10ms, 50ms, 100ms, 250ms, 500ms, 1s, 2.5s, 5s
- `tuist_prom_ex_finch_connect_count_total` - 连接尝试总数（计数器）
  - 标签：`finch_name`, `scheme`, `host`, `port`

#### 发送指标
- `tuist_prom_ex_finch_send_duration_milliseconds` - 发送请求所花费的时间（直方图）
  - 标签：`finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - 分桶：1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms, 1s
- `tuist_prom_ex_finch_send_idle_time_milliseconds` - 发送前连接处于空闲状态的时间（直方图）
  - 标签：`finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - 分桶：1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms

所有直方图指标均提供 `_bucket`, `_sum` 和 `_count` 变体，用于详细分析。

### 其他指标

除了 Finch 指标外，Tuist 还提供以下指标：
- BEAM 虚拟机性能
- 自定义业务逻辑指标（存储、账户、项目等）
- 数据库性能（使用 Tuist 托管基础设施时）

## 运维 {#operations}

Tuist 在 `/ops/` 下提供了一组实用工具，可用于管理你的实例。

> [!WARNING]
> **授权**
>
> 只有邮箱域名与 `TUIST_OPERATOR_EMAIL_DOMAIN` 匹配的用户才能访问 `/ops/` 端点。如果未设置该变量，则任何人都无法访问。请将其设置为你控制的邮箱域名。
>
> 用户还必须证明其对自己邮箱地址的控制权：可以通过点击确认或密码重置邮件中的链接、使用 Google、GitHub 或 Apple 登录，或者输入一次性代码或出示代理登录的已验证邮箱来实现。在没有邮件提供商的情况下默认自动确认的账户，在完成上述操作前不符合条件。账户创建后，只有当邮箱地址在 `TUIST_OPERATOR_EMAIL_DOMAIN` 中时才会记录证明，因此在设置或更改该变量后，尚未在该域名下证明其邮箱地址的运营人员需要重新进行证明。通过上述提供商之一登录或通过代理登录创建的账户，从创建起即带有证明。如果没有邮件提供商，使用密码注册的账户无法关联这些提供商，因此请通过使用 Google、GitHub 或 Apple 登录来创建运营账户，或者配置邮件提供商。
>
> 在此检查机制存在之前创建的账户尚未记录该证明，因此现有的运营人员在重置密码或使用上述提供商之一登录一次后即可恢复访问权限。
>
> 当运营域名下没有该证明的账户首次通过这种方式证明其邮箱地址时，Tuist 会移除其密码、通行密钥以及与组织单点登录提供商的关联，并将其从浏览器和 CLI 中登出，因为注册该地址的人可能并不拥有它。对此类账户进行密码重置也会执行相同的操作，只是会设置新密码。账户上设置的身份验证器应用会保留；如果它不属于所有者，请为其移除。运营域名之外已确认的账户保留其凭据。所有者继续使用提供商登录，或通过重置设置新密码。
>
> 通过 SCIM 配置创建或重命名的账户在其所有者提供证明之前没有任何证明。


- **错误（`/ops/errors`):** 你可以查看应用中发生的意外错误。这有助于调试和了解问题所在，如果你遇到问题，我们可能会要求你与我们分享这些信息。
- **仪表板（`/ops/dashboard`):** 你可以查看一个仪表板，它提供了有关应用性能和健康状况的深入信息（例如内存消耗、运行进程数、请求数）。这个仪表板非常有用，可以帮助你了解当前使用的硬件是否足以处理负载。
