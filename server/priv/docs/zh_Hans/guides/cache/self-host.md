---
{
  "title": "自托管",
  "titleTemplate": ":title | 缓存 | 指南 | Tuist",
  "description": "了解如何自托管 Tuist 缓存节点并与 Tuist 托管的网格进行复制同步。"
}
---

# 自托管缓存 {#self-host-cache}

Tuist 的缓存以 **节点网格** 的形式运行，节点之间相互复制构建产物。你可以在自己的基础设施上运行缓存节点，让缓存靠近开发者和 CI，从而减少网络延迟，充分发挥缓存的速度优势。

自托管节点是一个单独的容器（`ghcr.io/tuist/kura`），将构建产物存储在本地磁盘上，并在加入对等网格时通过内部对等端口与网格中的其他节点通信。Tuist 充当 **控制平面**: ，负责验证流量、分配托管缓存容量并计量使用情况。它不会直接访问你的节点。

> [!NOTE]
> 自托管缓存节点需要 **Enterprise 套餐**.
>
> 节点可连接到托管的 Tuist 服务器（`https://tuist.dev`）或自托管的 Tuist 服务器。自托管 Tuist 服务器本身需要单独的服务器许可证。请参阅 <.localized_link href="/guides/server/self-host/server">服务器自托管指南</.localized_link>.

## 两种拓扑结构 {#topologies}

运行自托管节点有两种方式，具体采用哪种完全取决于你的账户是否还运行了 **Tuist 托管的** 缓存区域。

### 桥接模式：Tuist 托管网格 + 你的节点 {#topology-bridged}

你的账户至少运行一个 Tuist 托管的缓存区域，你的自托管节点 **加入该网格**. 。对你的节点的写入操作会持续传播到托管网格中，节点加入时会从托管网格的现有缓存中预热。这会在你的 Runner 旁边放置一个低延迟缓存（Runner 负责大部分写入操作），同时它们的写入也会反馈到共享缓存中。请注意，在托管网格的其他位置写入的新构建产物 **在** 节点加入后，尚未持续传播回该节点；这是计划中的增强功能。

如果你想要本地缓存的速度，同时又不想放弃共享的、始终在线的托管缓存，这是正确的选择。

### 独立模式：仅你的节点 {#topology-standalone}

你的账户运行 **无** 托管缓存区域。你的节点在你的基础设施上形成自己独立的网格。Tuist 仍然知道你的节点存在（因此会计量使用情况），但 **不会与任何 Tuist 托管的网格交换数据**, ，因为根本不存在这样的网格。对等成员资格和复制完全在你自己的节点内进行。

```mermaid
graph LR
  subgraph Bridged
    direction LR
    M[Tuist-managed mesh] <-->|replicate| N1[Your node]
  end
  subgraph Standalone
    direction LR
    N2[Your node] <-->|replicate| N3[Your node]
  end
```

配置的关键区别在于， **桥接** 拓扑使用 **注册**, ，节点在启动时生成密钥对，Tuist 颁发其网格证书；而 **独立** 拓扑没有 Tuist 颁发的网格证书。单个独立节点可以在禁用对等 TLS 的情况下运行；多节点独立网格使用你提供的对等 TLS 材料。

## 配置 CLI 端点 {#cli-endpoint}

Tuist 的托管缓存使用 `https://<account>.cache.tuist.dev`. 对于自托管 Tuist 服务器，CLI 从服务器的 `TUIST_CACHE_ENDPOINTS` 设置中获取缓存 URL。将其设置为主缓存服务器或负载均衡器的 URL。如果包含多个 URL，则使用第一个。

将私有或自定义缓存节点连接到 **托管 Tuist 服务器**, 时，请在开发者 shell 和 CI 中配置显式端点：

```sh
export TUIST_CACHE_ENDPOINT=https://cache.example.com
```

此覆盖在两种服务器类型上均优先生效，对于自托管 Tuist 服务器则是可选的。对于 Xcode 缓存守护进程，请重新运行 `tuist setup cache` ，以便 LaunchAgent 接收更新后的环境。对于多个节点，请使用负载均衡器或 DNS 路由名称。

## 前提条件 {#prerequisites}


- Docker 和 Docker Compose（或任何容器运行时）
- 正在运行的 Tuist 服务器（托管或自托管）
- 用于缓存的磁盘。桥接节点会在首次加入时拉取账户的 **整个** 网格，因此请相应地调整数据卷大小。

## 提供控制平面客户端 {#control-plane-client}

节点使用控制平面客户端凭据对缓存请求进行身份验证（令牌内省）、向仪表板报告并交付使用情况。它 **不是** 自托管 Tuist 服务器中客户端路由到节点的方式（请参阅 [客户端如何访问您的节点](#routing)).

对于完全自托管的部署，请生成一个 **UUID 客户端 ID** 和一个随机密钥，然后在 Tuist 服务器和每个 Kura 节点上配置相同的对：

```bash
KURA_CONTROL_PLANE_CLIENT_ID="$(uuidgen | tr '[:upper:]' '[:lower:]')"
KURA_CONTROL_PLANE_CLIENT_SECRET="$(openssl rand -base64 32)"
```

将这些值设置为 `KURA_CONTROL_PLANE_CLIENT_ID` 和 `KURA_CONTROL_PLANE_CLIENT_SECRET` 在 Tuist 服务器环境中，然后在下面的 Kura 配置中使用相同的值。注册心跳包含 `KURA_TENANT_ID`，即账户的永久缓存身份，因此即使账户重命名，服务器也能将节点附加到正确的账户。

> [!WARNING]
> 客户端 ID 必须是不带 `kura_` 前缀的 UUID。非 UUID ID 会导致令牌内省失败并返回 HTTP `400`，即使两个服务上的凭据匹配也是如此。

如果你连接到托管 `tuist.dev` 服务器，或者如果你想要可以从 UI 轮换的每账户凭据，请打开账户的 **缓存** 页面，选择 **生成凭据**, 并复制 `client_id` 以及一次性的 `secret`。在托管服务器上，生成自托管节点凭据需要 Enterprise 计划。

## 选择永久租户 {#permanent-tenant}

`KURA_TENANT_ID` 是永久存储和对等身份，最初派生自账户的原始标识。对于从未重命名的账户，它与当前标识匹配。 **在账户重命名后保持其原始值**, 包括向同一网格添加替换节点或其他节点时。例如，将 `original` 切换为 `renamed` 会保留 `KURA_TENANT_ID=original` 每个节点上的值。更改它会选择不同的对象键命名空间；重命名账户不会迁移已存储的产物或对等身份。

启用了授权的节点也必须获知新名称，否则它将拒绝这两个名称下的请求。在重命名账户之前，请先阅读<.localized_link href="/guides/features/cache/self-hosting#authorize-requests">授权请求</.localized_link>。

将以下示例中的 `<permanent-kura-tenant>` 替换为固定的租户，而非新名称。请复用现有已正确配置节点中的租户，或使用注册时返回的 `tenant_id`。自托管 Tuist 服务器的管理员可以查看该账户的 `kura_tenant_id` 数据库字段。请勿从重命名后的账户 URL 中推断该值。

使用有效的部署级控制平面凭据时，注册和对等发现会返回 **409 Conflict** ，并带有 `error: "tenant_mismatch"` 和 `expected_tenant_id` 如果节点提供的当前或保留的句柄与其永久租户不同。它们不会注册该节点，也不会静默替换为其他存储身份。无效凭据和未知租户仍会返回 **401 Unauthorized** ，且不会泄露租户信息。如果节点已使用其他租户写入数据，请在更改前检查其配置和存储历史；错误响应不会执行存储迁移。

## 客户端如何访问您的节点 {#routing}

配置缓存 URL [上方](#cli-endpoint) ，以便开发者机器和 CI 能够访问你的节点。要在仪表板中报告每个节点的地址和就绪状态，请设置 `KURA_REGISTRATION_URL` 和 `KURA_ADVERTISED_HTTP_URL` 在节点上。

## 桥接设置 {#bridged-setup}

节点在启动时注册：它在本地生成密钥对（私钥永远不会离开你的基础设施），发送证书签名请求，并接收其签名证书、账户 CA 以及托管网格的网关地址。 **你无需提供任何 TLS 材料**. 注册会将其写入已挂载的卷中。

```yaml
# docker-compose.yml
services:
  kura:
    image: ghcr.io/tuist/kura:<version>
    restart: unless-stopped
    ports:
      - "4000:4000"   # HTTP cache: your developers and CI point here
      - "7443:7443"   # mesh peer port
    environment:
      # Enroll and join the managed mesh
      KURA_ENROLL_ON_BOOT: "1"
      KURA_CONTROL_PLANE_URL: "https://tuist.dev"
      KURA_CONTROL_PLANE_CLIENT_ID: "<client_id>"
      KURA_CONTROL_PLANE_CLIENT_SECRET: "<secret>"
      KURA_TENANT_ID: "<permanent-kura-tenant>"

      # Report the node’s address and readiness to the dashboard
      KURA_REGISTRATION_URL: "https://tuist.dev/_internal/kura/mesh/registrations"
      KURA_ADVERTISED_HTTP_URL: "https://kura.acme.internal"   # where your CLI/CI reach the cache
      KURA_NODE_URL: "https://kura.acme.internal:7443"         # this node's peer identity on your network
      KURA_REGION: "office"

      # Ports and storage. KURA_PORT serves both the HTTP cache API and REAPI
      # gRPC (h2c) on one listener. Enrollment writes the TLS files into
      # KURA_INTERNAL_TLS_* on first boot.
      KURA_PORT: "4000"
      KURA_INTERNAL_PORT: "7443"
      KURA_INTERNAL_TLS_CA_CERT_PATH: "/tls/ca.pem"
      KURA_INTERNAL_TLS_CERT_PATH: "/tls/tls.crt"
      KURA_INTERNAL_TLS_KEY_PATH: "/tls/tls.key"
      KURA_DATA_DIR: "/var/cache/kura"
      KURA_TMP_DIR: "/var/cache/kura/tmp"
      KURA_OTEL_SERVICE_NAME: "kura-acme"
      KURA_OTEL_DEPLOYMENT_ENVIRONMENT: "onprem"

      # Authenticate the HTTP cache API. The Tuist hook ships in the image at
      # this path; it introspects each token against the control plane using the
      # control-plane client above, so only valid Tuist tokens for this account
      # can read or write. No JWT verifier secret is involved.
      KURA_AUTH_ENABLED: "1"
      KURA_AUTH_TUIST_URL: "https://tuist.dev"
    volumes:
      - kura-tls:/tls            # empty; enrollment populates it
      - kura-data:/var/cache/kura
volumes:
  kura-tls: {}
  kura-data: {}
```

你需要提供：控制平面客户端、两个地址（`KURA_NODE_URL`, `KURA_ADVERTISED_HTTP_URL`）在你的网络上，以及两个空的可写卷。其他所有内容（密钥对、证书、账户 CA 和托管网格的地址）都会在启动时自动配置。

## 独立设置 {#standalone-setup}

没有托管区域时，就没有 Tuist 签发的网格 CA，因此注册不适用（注册端点返回 `503 ca_unavailable`）。节点使用你的 Tuist 服务器进行令牌身份验证、仪表板注册心跳和用量报告。

```yaml
# docker-compose.yml for a single node connected to a self-hosted Tuist server
services:
  kura:
    image: ghcr.io/tuist/kura:<version>
    restart: unless-stopped
    ports:
      - "4000:4000"
      - "7443:7443"
    environment:
      KURA_TENANT_ID: "<permanent-kura-tenant>"
      KURA_NODE_URL: "http://kura-1.acme.internal:7443"
      KURA_PEERS: ""   # single node: disable static peer discovery
      KURA_REGION: "office"

      # Authenticate cache requests against the self-hosted Tuist server.
      # Use the same values configured on the Tuist server, or a per-account
      # credential from the Cache page.
      KURA_CONTROL_PLANE_CLIENT_ID: "<client_id>"
      KURA_CONTROL_PLANE_CLIENT_SECRET: "<secret>"
      KURA_AUTH_ENABLED: "1"
      KURA_AUTH_TUIST_URL: "https://tuist.acme.internal"

      # Register the client-facing cache URL with the Tuist server.
      KURA_REGISTRATION_URL: "https://tuist.acme.internal/_internal/kura/mesh/registrations"
      KURA_ADVERTISED_HTTP_URL: "https://kura.acme.internal"

      KURA_PORT: "4000"
      KURA_INTERNAL_PORT: "7443"
      KURA_DATA_DIR: "/var/cache/kura"
      KURA_TMP_DIR: "/var/cache/kura/tmp"
      KURA_OTEL_SERVICE_NAME: "kura-acme"
      KURA_OTEL_DEPLOYMENT_ENVIRONMENT: "onprem"
    volumes:
      - kura-data:/var/cache/kura
volumes:
  kura-data: {}
```

对于单节点，保持对等 TLS 未设置，并将 `KURA_PEERS` 设置为空字符串。当 `KURA_PEERS` 未设置时，Kura 会从 `KURA_NODE_URL` 播种静态对等发现，并定期检查该 URL 的 `/_internal/status` 端点。在对等 TLS 禁用的情况下， `KURA_NODE_URL` 必须使用 `http://` 方案，即使该节点可通过私有网络名称访问。

`KURA_CONTROL_PLANE_URL` 在此示例中不需要，因为授权和用量报告器都使用 `KURA_AUTH_TUIST_URL` 作为 Tuist 基础 URL。 `KURA_ADVERTISED_HTTP_URL` 在仪表板中标识节点的客户端访问地址。设置 `TUIST_CACHE_ENDPOINTS=https://kura.acme.internal` 在 Tuist 服务器上，使 CLI 能够使用该地址发起缓存请求。

### Kubernetes 与 Helm {#standalone-helm}

如果你的自托管 Tuist 服务器运行在 Kubernetes 上，请使用独立的 Kura Chart 安装 Kura，并传递相同的控制平面设置 `extraEnv`。Tuist server Chart 不会将此 Kura Chart 作为子 Chart 安装。

首先，使用部署级别的 Kura 凭据配置 Tuist server Chart：

```yaml
# tuist-values.yaml
server:
  extraEnv:
    - name: KURA_CONTROL_PLANE_CLIENT_ID
      valueFrom:
        secretKeyRef:
          name: kura-control-plane
          key: client-id
    - name: KURA_CONTROL_PLANE_CLIENT_SECRET
      valueFrom:
        secretKeyRef:
          name: kura-control-plane
          key: client-secret
```

然后在同一命名空间中使用相同的 Secret 安装 Kura：

```yaml
# kura-values.yaml
replicaCount: 1

config:
  tenantId: "<permanent-kura-tenant>"
  region: "office"

ingress:
  enabled: true
  className: nginx
  hosts:
    - host: kura.acme.internal
      paths:
        - path: /
          pathType: Prefix
  tls:
    - hosts:
        - kura.acme.internal
      secretName: kura-tls

extraEnv:
  - name: KURA_CONTROL_PLANE_CLIENT_ID
    valueFrom:
      secretKeyRef:
        name: kura-control-plane
        key: client-id
  - name: KURA_CONTROL_PLANE_CLIENT_SECRET
    valueFrom:
      secretKeyRef:
        name: kura-control-plane
        key: client-secret
  - name: KURA_AUTH_ENABLED
    value: "1"
  - name: KURA_AUTH_TUIST_URL
    value: "https://tuist.acme.internal"
  - name: KURA_REGISTRATION_URL
    value: "https://tuist.acme.internal/_internal/kura/mesh/registrations"
  - name: KURA_ADVERTISED_HTTP_URL
    value: "https://kura.acme.internal"
```

```bash
kubectl create namespace tuist
kubectl -n tuist create secret generic kura-control-plane \
  --from-literal=client-id="<client_id>" \
  --from-literal=client-secret="<secret>"

helm upgrade --install kura oci://ghcr.io/tuist/charts/kura \
  --namespace tuist \
  -f kura-values.yaml
```

如果 Kura 运行在与 Tuist 服务器不同的命名空间中，请创建或同步 `kura-control-plane` Secret 到这两个命名空间中。

保持 `extension.enabled` 未设置状态，当使用镜像中内置的 Tuist hook 时；该 Chart 值用于从 ConfigMap 挂载自定义 hook。该 Chart 会渲染 `KURA_NODE_URL`, `KURA_PEERS`、无头服务、持久化和探针。使用 `replicaCount: 1`时，生成的 peer URL 是 Pod 自身的稳定 DNS 名称，因此它在集群内保持可达，且不会产生上述单节点警告。对于多副本，Chart 会从 StatefulSet DNS 生成 peer 列表；启用 `peerTls` 并提供 TLS Secret，以便在内部 peer 平面上启用 mTLS。

要运行多个独立节点，请添加你自己的 **peer TLS** 挂载在 `/tls` （每个节点一个 CA 加上叶子证书和密钥，共享一个 CA 以便节点之间相互信任），将 `KURA_NODE_URL` 切换为 `https://...:<KURA_INTERNAL_PORT>`，并添加 `KURA_PEERS`:

```yaml
environment:
  KURA_NODE_URL: "https://kura-1.acme.internal:7443"
  KURA_PEERS: "https://kura-2.acme.internal:7443,https://kura-3.acme.internal:7443"
  KURA_INTERNAL_TLS_CA_CERT_PATH: "/tls/ca.pem"
  KURA_INTERNAL_TLS_CERT_PATH: "/tls/tls.crt"
  KURA_INTERNAL_TLS_KEY_PATH: "/tls/tls.key"
volumes:
  - ./tls:/tls:ro
```

## 每种拓扑结构的要求 {#requirements-summary}

| 你提供 | 桥接 | 独立 |
|---|---|---|
| 控制平面客户端（`client_id` / `secret`) | 是 | 是 |
| `KURA_NODE_URL` | 是 | 是 |
| `KURA_ADVERTISED_HTTP_URL` | 是 | 用于仪表板注册；路由是独立的（见下文） |
| 路由到 CLI | 自动（注册） | 通过就绪注册心跳自动完成 |
| 数据 + 临时卷 | 是 | 是 |
| `KURA_ENROLL_ON_BOOT` | 是 | 否（将返回 `ca_unavailable`) |
| Peer TLS（`/tls` CA + 叶子证书) | 否，注册时会写入 | 仅适用于多节点网格 |
| `KURA_PEERS` (对等节点列表) | 否，注册时会初始化网关 | 单节点时为空；多节点时为对等节点 URL |

## 必需配置 {#required-config}

这些变量用于配置每个节点，无论拓扑结构如何（对等节点 TLS 除外，见下文）：

| 变量 | 描述 |
|---|---|
| `KURA_TENANT_ID` | 您账户的永久 Kura 租户。重命名账户后请保留其原始值；请参阅 [选择永久租户](#permanent-tenant). |
| `KURA_NODE_URL` | 此节点在您的网络上的对等节点 URL。 |
| `KURA_PEERS` | 静态对等节点发现列表。对于单个独立节点，将其设置为空字符串；对于多节点网格，设置可达的对等节点 URL。 |
| `KURA_REGION` | 自由格式的区域标签（例如 `office`, `ci`). |
| `KURA_PORT` / `KURA_INTERNAL_PORT` | 缓存端口（HTTP 缓存 API 和 REAPI gRPC 共存于一个监听器）和网格对等节点端口（`4000` / `7443`). |
| `KURA_DATA_DIR` / `KURA_TMP_DIR` | 磁盘上的产物存储和临时目录。 |
| `KURA_INTERNAL_TLS_CA_CERT_PATH` / `KURA_INTERNAL_TLS_CERT_PATH` / `KURA_INTERNAL_TLS_KEY_PATH` | 对等节点 TLS 文件。由注册写入（桥接模式）或由您提供（多节点独立模式）。单节点不需要；请省略它们并使用 `http://` `KURA_NODE_URL`. |
| `KURA_OTEL_SERVICE_NAME` / `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` | 用于遥测的服务名称和环境标签。 |

桥接节点还需设置 `KURA_ENROLL_ON_BOOT`, `KURA_CONTROL_PLANE_URL`，以及控制平面客户端凭据。 `KURA_REGISTRATION_URL` 和 `KURA_ADVERTISED_HTTP_URL` 注册一个节点，使其显示在 **缓存** 页面上，并允许启用 Kura 的 CLI 客户端路由到该节点（请参阅 [客户端如何访问您的节点](#routing)).

## 存储与淘汰 {#storage}

节点将产物存储在 `KURA_DATA_DIR` 下，最多可达 CAS 存储预算，您可以通过一个可选变量进行设置：

| 变量 | 描述 |
|---|---|
| `KURA_CAS_CAPACITY_BYTES` | 节点的 CAS 存储预算（以字节为单位）。必须是正整数。未设置时，预算为承载 `KURA_DATA_DIR`. |

无论是否设置，预算上限均为承载 `KURA_DATA_DIR`的文件系统大小的 80%，这样在淘汰最旧段之前写入新段的轮转操作不会填满磁盘。预算会舍入为完整的 512 MiB 段，最小为 2.5 GiB。节点会在启动时记录解析后的预算（`resolved CAS segment ring limits`).

淘汰是自动进行的。产物存储在环形段中，一旦达到预算，最旧的段就会被淘汰。从较旧段读取的产物会被提升到当前段，因此频繁使用的产物会被保留，淘汰行为接近最近最少使用策略。

将 `KURA_DATA_DIR` 放在专用卷上。默认预算和上限均为文件系统总大小的百分比，而非可用空间的百分比，因此同一文件系统上的其他数据可能会导致实际可用空间少于预算所假设的空间。

## 缓存请求的身份验证 {#cache-auth}

默认情况下，节点会向网络中任何能够访问它的对象提供其 HTTP 缓存 API。若要要求调用方提供有效的 Tuist 令牌，从而确保只有经过身份验证的组织成员才能进行读写操作，请将节点指向你的 Tuist 服务器。上述独立部署即采用此方式。如果未设置以下任何变量，节点将拒绝 `tuist clean --remote`，因为它无法识别请求者身份，且后续版本将无法启动。如果你的网络已经控制了谁能访问该节点，并且你希望保持开放访问，请设置 `KURA_AUTH_ENABLED=false` 并保持 `KURA_AUTH_TUIST_URL` 未设置。这样，任何能访问该节点的人都可以清理缓存。

| 变量 | 值 |
|---|---|
| `KURA_AUTH_ENABLED` | `1` |
| `KURA_AUTH_TUIST_URL` | 你的 Tuist 服务器 URL |

授权会复用你已配置的控制面客户端（`KURA_CONTROL_PLANE_CLIENT_ID` / `KURA_CONTROL_PLANE_CLIENT_SECRET`）来内省令牌，因此无需额外凭据。自托管节点运行 **仅内省**: 模式，它从不持有对称的 Guardian JWT 验证器密钥，该密钥可以为任何租户签发令牌且从不共享，因此每个请求都针对你的服务器进行授权。无法访问该服务器的节点会拒绝请求而不是提供服务，且没有任何设置可以改变这一点。Tuist 托管的节点运行相同的授权逻辑；唯一的区别是它们还持有验证密钥，这使得它们能够仅凭令牌处理大多数请求。

## 网络 {#networking}

节点会建立 **出站** 连接，具体取决于你启用的集成：

- 连接到你的 Tuist 服务器进行令牌内省（`KURA_AUTH_TUIST_URL`）、注册心跳（`KURA_REGISTRATION_URL`）、用量（`KURA_CONTROL_PLANE_URL` 或 `KURA_AUTH_TUIST_URL`），以及在桥接拓扑中的注册，并
- 在桥接拓扑中，连接到托管网格的对等网关以进行复制。

你的开发者和 CI 访问节点的 `KURA_ADVERTISED_HTTP_URL` （对于多节点网格，节点之间通过对等端口互相访问）。这些地址只需要 **在你的网络内**. 可访问。它们无需暴露给公共互联网。

## 运行方式 {#behavior}

- **桥接模式。** 节点启动时会进行注册，拉取托管网格的完整缓存，并过渡为环中的服务成员。初始拉取只发生一次，在广域网环境下可能需要一些时间，具体取决于你的缓存大小。此后，节点上的写入会持续传播到托管网格。节点加入后在托管网格其他地方写入的新产物目前还不会持续传播到该节点（这是一项计划中的增强功能），因此请将加入时的拉取视为快照而非实时镜像。
- **独立模式。** 节点在你的基础设施上作为独立网格运行。如果存在复制，也仅在你自己的节点之间进行。配置后，Tuist 的作用仅限于控制面：仪表盘可见性、缓存端点广播、用量计量和令牌内省。它绝不会预置、升级、与你的节点建立对等连接或深入干预你的节点。

## 验证 {#verify}

```bash
curl --fail-with-body http://localhost:4000/ready   # 200 once the node has joined and is serving
curl --fail-with-body http://localhost:4000/up      # liveness + mesh membership
```

桥接节点报告 `state: joining` 拉取网格时的状态，并在 `state: serving` 同步完成后。你的节点还会出现在 **已注册节点** 账户的 **缓存** 页面中，一旦开始发送注册心跳。

要验证远程缓存，请运行 `tuist cache` ，使用未缓存且可缓存的目标，并在 Kura 日志中确认上传成功。仅返回零退出状态并不能确认产物已存储。

## 升级 {#upgrading}

```bash
docker compose pull
docker compose up -d
```

节点设计支持跨一个版本差异并行运行，因此对多个节点进行滚动升级是安全的。
