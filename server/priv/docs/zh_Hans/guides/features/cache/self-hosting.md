---
{
  "title": "自托管缓存",
  "titleTemplate": ":title | 缓存 | 指南 | Tuist",
  "description": "部署自托管缓存节点并将其连接到 Tuist。"
}
---

# 自托管缓存 {#self-hosted-cache}

自托管缓存节点让你能够将构建产物和缓存元数据保留在生成和使用构建输出的机器附近。当跨 CI、开发者办公室、远程工作站或区域计算集群的缓存延迟至关重要时，请使用它们。

目标是在任何地方都实现低延迟缓存，而不仅仅是在中心缓存碰巧在附近的单一环境中。每个缓存节点从本地磁盘提供读写服务，同时网格在对等节点之间复制产物和元数据，以便其他位置能够随着时间的推移受益于相同的缓存。

> [!NOTE]
> Tuist 的自托管缓存节点由 [Kura](https://github.com/tuist/tuist/tree/main/kura)（Tuist 的去中心化缓存网格）提供支持。Kura 是缓存节点的数据平面：它提供缓存读写服务，将本地状态存储在磁盘上，并将产物和元数据复制到其他对等节点。

## 自托管缓存如何与 Tuist 集成 {#how-self-hosted-cache-fits-with-tuist}

Tuist 的托管缓存使用 `https://<account>.cache.tuist.dev`。对于自托管 Tuist 服务器，CLI 从服务器的 `TUIST_CACHE_ENDPOINTS` 设置中获取缓存 URL。将其设置为主缓存服务器或负载均衡器的 URL。如果包含多个 URL，则使用第一个。

对于连接到 **托管 Tuist 服务器**, 的私有/自定义缓存节点，请在开发者 shell 和 CI 中设置显式端点：

```sh
export TUIST_CACHE_ENDPOINT=https://cache.example.com
```

此覆盖在两种服务器类型上均优先生效，对于自托管 Tuist 服务器是可选的。对于 Xcode 缓存守护进程，请在设置后重新运行 `tuist setup cache` ，以便 LaunchAgent 接收更新后的环境。

自托管的 Tuist 服务器从静态配置中获取端点。在 Tuist 托管的服务器上，节点使用凭据进行身份验证并自行注册。决定节点 [授权请求](#authorize-requests)，然后使用之后的两个部分之一进行部署，接着参阅 [将节点连接到 Tuist](#connect-nodes-to-tuist).

## 授权请求 {#authorize-requests}

`KURA_AUTH_TUIST_URL` 告诉节点要针对哪个 Tuist 服务器检查令牌。下面的部署示例设置了该变量，因此公共端口上的缓存请求需要你的账户的有效 Tuist 令牌。

> [!WARNING]
> **未设置 `KURA_AUTH_TUIST_URL` 的节点是开放的。** 任何能够访问其端口的人都可以读取你的构建产物并覆盖它们，这使他们能够将自己的代码放入你的开发人员和 CI 的构建中。在自托管服务器上，<.localized_link href="/guides/server/self-host/server#network-trusted-access">网络信任访问</.localized_link>还允许网络上的任何人无需登录即可读取和覆盖缓存，但节点仍会拒绝无效令牌和其他账户的请求。请仅在受信任的网络上使用这两种方式。

你需要三个值：

- **Tuist 服务器 URL：** `https://tuist.dev`，或你的自托管服务器的 URL。
- **客户端 ID 和密钥**, 节点使用该客户端 ID 和密钥与该服务器检查令牌。在 Tuist 托管的服务器上， [生成节点凭据](#generate-a-node-credential)。在自托管服务器上，<.localized_link href="/guides/cache/self-host#control-plane-client">自行创建该对</.localized_link>并在服务器上进行设置。
- **你的账户的 [永久租户标识符](#match-the-tenant-identifier).** 节点会拒绝任何其他账户的请求，因此默认值 `default` 在启用授权时不起作用。

> [!WARNING]
> **重命名账户可能会将所有人锁定在已启用授权的节点之外。** 在节点学习新名称之前，它会拒绝使用旧名称和新名称的请求。将 `KURA_TENANT_ID` 保持为原始值。你 [注册](#enroll-the-node-on-boot) 的节点会自行学习新名称，但注册需要在仪表板中生成的凭据和 Tuist 托管的缓存区域。如果没有这些（包括大多数自托管服务器），请联系我们： [contact@tuist.dev](mailto:contact@tuist.dev) ，在重命名账户之前，或者在为已重命名的账户启用授权之前。

> [!IMPORTANT]
> `KURA_AUTH_TUIST_URL` 仅保护公共端口。对等端口（在这些示例中为 7443）从不检查令牌，任何能够访问它的人都可以读取、写入和删除缓存。仅允许你的其他节点访问它，或者 [使用 mTLS 保护它](#build-a-cache-mesh).

要为已使用租户 `default` 运行的节点启用授权，你还必须更改其租户。产物按租户存储，因此节点不再使用它已有的产物。在网格中，更改每个节点：节点相互复制产物，因此有人写入开放节点的产物可能会到达其他节点。

如果你不信任的人能够在缓存开放时访问它，请停止所有节点，清空它们的所有数据卷，然后再重新启动它们。如果在另一个节点仍在运行时清空某个节点，它会将旧产物复制回来。如果你注册了这些节点，Tuist 托管的节点也可能保存这些产物，因此请联系我们： [contact@tuist.dev](mailto:contact@tuist.dev) 。

如果你的网络已经控制谁可以访问该节点，或者你正在运行本地试用，你可以保持节点开放：设置 `KURA_AUTH_ENABLED=false` 并取消设置 `KURA_AUTH_TUIST_URL`。这样，任何能够访问该节点的人都可以读取、覆盖和清理缓存。

使用 Helm chart 时，将 `auth.enabled` 保留为默认值，并在你的 values 文件中设置该变量。仅设置 `auth.enabled: false` 并不能设置它：

```yaml
extraEnv:
  - name: KURA_AUTH_ENABLED
    value: "false"
```

> [!IMPORTANT]
> **在每个节点上设置这两个变量之一。** 两者都未设置的节点仍会提供缓存服务，但它会在每次启动时记录警告并拒绝 `tuist clean --remote`，因为它无法判断是谁在请求。以后的版本在没有其中之一时将无法启动。

## 在 Kubernetes 上部署 {#deploy-on-kubernetes}

Kura 作为 Helm chart 通过 GitHub Container Registry 分发。它将 Kura 部署为 `StatefulSet` ，配备持久卷、用于对等发现的无头服务以及用于 HTTP 和 gRPC 流量的常规服务。

将节点的凭据存储在 Secret 中，然后安装启用授权的 chart：

```bash
kubectl create namespace kura
kubectl --namespace kura create secret generic kura-credentials \
  --from-literal=KURA_CONTROL_PLANE_CLIENT_ID=<client ID> \
  --from-literal=KURA_CONTROL_PLANE_CLIENT_SECRET=<client secret>

helm upgrade --install kura oci://ghcr.io/tuist/charts/kura \
  --namespace kura \
  --version <version> \
  --set image.tag=<tag> \
  --set config.region=local \
  --set config.tenantId=<permanent-kura-tenant> \
  --set auth.enabled=true \
  --set auth.tuistUrl=https://tuist.dev \
  --set 'extraEnvFrom[0].secretRef.name=kura-credentials'
```

同时设置 `auth.enabled` 和 `auth.tuistUrl`。如果只设置 URL，chart 会关闭授权。如果只设置 `auth.enabled`，节点将无法启动。

对于同一集群中的自托管 Tuist 服务器，请配置其主缓存端点：

```yaml
server:
  cacheEndpointUrl: "http://kura.kura.svc.cluster.local:4000"
```

这将设置 `TUIST_CACHE_ENDPOINTS` 在服务器 pod 中。使用开发者机器和 CI 可以访问的地址；上述集群本地服务名称适用于在集群内运行的客户端。

> [!IMPORTANT]
> 每个 Kura 节点必须拥有自己的 `KURA_DATA_DIR`。Kura 在数据目录上获取应用程序级别的写锁，并期望只有一个进程拥有它。在 Kubernetes 中，每个 pod 使用一个持久卷。在 Kubernetes 之外，不要将多个进程指向同一个挂载目录。

## 不使用 Kubernetes 部署 {#deploy-without-kubernetes}

Kura 也可以作为常规容器在虚拟机或裸机主机上运行。在此模式下，你需要负责进程监控、持久存储、路由和对等发现。

至少，每个节点需要一个持久数据目录、一个临时目录、一个公共缓存端口（一个监听器同时提供 HTTP 缓存 API 和 REAPI gRPC）、一个内部对等 URL，以及静态对等列表或发现机制：

```bash
docker run -d --name kura \
  -p 4000:4000 \
  -p 7443:7443 \
  -v /var/lib/kura:/var/cache/kura \
  -e KURA_PORT=4000 \
  -e KURA_INTERNAL_PORT=7443 \
  -e KURA_TENANT_ID=<permanent-kura-tenant> \
  -e KURA_REGION=local \
  -e KURA_TMP_DIR=/var/cache/kura/tmp \
  -e KURA_DATA_DIR=/var/cache/kura \
  -e KURA_NODE_URL=http://kura-1.internal:7443 \
  -e KURA_PEERS=http://kura-1.internal:7443,http://kura-2.internal:7443 \
  -e KURA_OTEL_SERVICE_NAME=kura-1 \
  -e KURA_OTEL_DEPLOYMENT_ENVIRONMENT=production \
  -e KURA_AUTH_TUIST_URL=https://tuist.dev \
  -e KURA_CONTROL_PLANE_CLIENT_ID=<client ID> \
  -e KURA_CONTROL_PLANE_CLIENT_SECRET=<client secret> \
  ghcr.io/tuist/kura:<tag>
```

在自托管 Tuist 服务器上，配置开发者机器和 CI 可以访问的主缓存 URL：

```bash
TUIST_CACHE_ENDPOINTS=https://cache.example.com
```

## 将节点置于负载均衡器之后 {#load-balancers}

客户端对每个缓存端点 URL 同时使用 HTTP 和 gRPC：HTTP 用于健康检查和 HTTP 缓存 API，gRPC 用于模块缓存和 Bazel 的远程缓存。客户端和 Kura 之间的任何 Ingress、负载均衡器或 CDN 必须在同一主机名和端口上转发两者。这适用于客户端接收到的每个端点，因为 CLI 会选择响应最快的端点。如果 gRPC 无法到达 Kura，CLI 会警告远程模块缓存不可用，并仅使用本地模块缓存。

将这些路径前缀路由到 Kura 作为基于 HTTP/2 的 gRPC，其他所有内容作为 HTTP：

| 路径前缀 | 使用方 |
| --- | --- |
| `/build.bazel.remote.execution.v2.` | 模块缓存，Bazel |
| `/google.bytestream.` | 模块缓存，Bazel |
| `/build.bazel.remote.asset.v1.` | Bazel |
| `/google.devtools.build.v1.` | Bazel 构建事件 |

Kura 接受明文 HTTP/2 (h2c) 的端口为 `KURA_PORT`，并在以下端口接受基于 TLS 的 HTTP/2 `KURA_HTTPS_PORT` 当 `KURA_PUBLIC_TLS_CERT_PATH` 和 `KURA_PUBLIC_TLS_KEY_PATH` 已设置时。如果你的代理（如 ingress-nginx）在多个请求之间重用上游连接，请设置 `KURA_GATEWAY_GRPC_PORT` 并将 gRPC 流量改为发送到该端口。它仅提供 gRPC 服务，因此 HTTP/1.1 和 gRPC 请求永远不会共享连接。

使用以下配置 gRPC 路由：

- 无请求体大小限制。上传操作在单个请求中发送一个文件，最大 2 GiB。
- 关闭请求和响应缓冲。
- 读取、发送和空闲超时时间至少为 300 秒。

Kura 不提供 gRPC 健康检查服务。请通过 HTTP 对节点进行健康检查，地址为 `/ready`。如果你的负载均衡器需要 gRPC 健康检查，请调用 `/build.bazel.remote.execution.v2.Capabilities/GetCapabilities` 并接受 gRPC 状态码 `0` 和 `16`。启用授权的节点对不带令牌的请求会返回 `16` (`UNAUTHENTICATED`).

### ingress-nginx {#load-balancers-ingress-nginx}

使用 Helm chart 时，保留 HTTP ingress 在 `/` ，并为同一主机添加 gRPC ingress。只有 HTTP ingress 声明 TLS：

```yaml
service:
  gatewayGrpcPort: 4001

ingress:
  enabled: true
  className: nginx
  annotations:
    nginx.ingress.kubernetes.io/proxy-body-size: "0"
    nginx.ingress.kubernetes.io/proxy-request-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-read-timeout: "3600"
    nginx.ingress.kubernetes.io/proxy-send-timeout: "3600"
  hosts:
    - host: kura.example.com
      paths:
        - path: /
          pathType: Prefix
  tls:
    - hosts:
        - kura.example.com
      secretName: kura-tls

grpcIngress:
  enabled: true
  className: nginx
  annotations:
    nginx.ingress.kubernetes.io/backend-protocol: "GRPC"
    nginx.ingress.kubernetes.io/use-regex: "true"
    nginx.ingress.kubernetes.io/proxy-body-size: "0"
    nginx.ingress.kubernetes.io/proxy-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-request-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-read-timeout: "3600"
    nginx.ingress.kubernetes.io/proxy-send-timeout: "3600"
  hosts:
    - host: kura.example.com
      paths:
        - path: /build\.bazel\.remote\.execution\.v2\.
          pathType: ImplementationSpecific
        - path: /google\.bytestream\.
          pathType: ImplementationSpecific
        - path: /build\.bazel\.remote\.asset\.v1\.
          pathType: ImplementationSpecific
        - path: /google\.devtools\.build\.v1\.
          pathType: ImplementationSpecific
```

### AWS Application Load Balancer {#load-balancers-aws-alb}

gRPC 目标组需要 HTTPS 监听器。在该监听器上：

1. 将默认规则转发到协议版本为 `HTTP1` 在端口 `KURA_PORT`，通过 HTTP 进行健康检查的地址为 `/ready`.
2. 创建第二个协议版本为 `gRPC`的目标组，使用协议 `HTTP` 在端口 `KURA_GATEWAY_GRPC_PORT` （或 `KURA_PORT`），或协议 `HTTPS` 在端口 `KURA_HTTPS_PORT`。按上述说明配置其健康检查。
3. 添加一条规则，将路径模式 `/build.bazel.remote.execution.v2.*`, `/google.bytestream.*`, `/build.bazel.remote.asset.v1.*`，以及 `/google.devtools.build.v1.*` 转发到第二个目标组。
4. 将负载均衡器的空闲超时时间提高到至少 300 秒。

### CDN {#load-balancers-cdns}

节点前的 CDN 必须支持 gRPC，且不得在其防火墙规则中阻止 gRPC 路径。客户端将大型构件分块上传，每块最大 2 MiB，并由节点进行组装，因此没有请求需要大型请求体或长时间上传。模块缓存和 Xcode 编译缓存会执行此操作，Bazel 在使用 `--experimental_remote_cache_chunking` （Bazel 8.7 及 9.1 或更高版本）构建时也会执行此操作。如果没有该标志，Bazel 会在单个请求中上传每个输出，因此 CDN 还必须允许大型请求体，并允许上传时间长达最慢网络下上传最大输出所需的时间。如果你的 CDN 无法满足这些要求，请为客户端提供一个绕过它的域名，例如仅 DNS 记录。

#### Cloudflare {#load-balancers-cloudflare}

模块缓存可通过任何套餐中代理的 Cloudflare 域名工作。在区域中：

1. 在 **Network**, 开启 **gRPC**.
2. 在 **SSL/TLS**, 将加密模式设置为 **Full** 或 **Full (strict)**. Cloudflare 通过 443 端口连接到源站，因此源站必须在该端口提供 TLS 服务，并通过 ALPN 提供 HTTP/2 支持。
3. 确保没有 WAF 自定义规则或托管规则阻止上述 gRPC 路径。

当源站在约两分钟后仍未开始响应时，Cloudflare 会终止请求。未使用 `--experimental_remote_cache_chunking` 的 Bazel 上传仅在其最后一个字节到达时才会收到响应，因此在 Cloudflare 上，此类上传若耗时超过该时间便会失败。

## 将节点连接到 Tuist {#connect-nodes-to-tuist}

配置客户端路由并向 Tuist 注册节点，以便在仪表板中显示它们的地址、就绪状态和使用情况。

在 **自托管 Tuist 服务器**, 上，你可以使用 `TUIST_CACHE_ENDPOINTS`，如上述部署部分所示。CLI 使用第一个配置的 URL。 `TUIST_CACHE_ENDPOINT` 可为单个客户端覆盖该 URL。

在 **Tuist 托管服务器**, 上，设置 `TUIST_CACHE_ENDPOINT` 以将缓存请求路由到你的节点。每个节点使用你生成的凭据进行身份验证，然后注册其地址并向仪表板报告其就绪状态。本节介绍节点注册。

> [!IMPORTANT]
> **Enterprise 计划**
>
> 自托管缓存节点仅在 Enterprise 计划中提供。 **自托管服务器** 部分仅在该计划的账户中显示。

### 生成节点凭据 {#generate-a-node-credential}

在 Tuist 仪表板中，打开你的账户，转到 **缓存**, 并找到 **自托管服务器**. 选择 **生成凭据** 以生成客户端 ID 和密钥。

该凭据仅授权创建它的账户的流量。

密钥仅显示一次，关闭对话框后无法恢复，因此请直接将其复制到节点读取的密钥存储中。撤销凭据会立即停止所有使用该凭据的节点进行身份验证，因此在撤销正在使用的凭据之前，请先生成替代凭据。

### 在启动时注册节点 {#enroll-the-node-on-boot}

注册是启动节点的推荐方式。设置 `KURA_ENROLL_ON_BOOT` 并为节点提供凭据及其专属的对等 URL：

```bash
KURA_ENROLL_ON_BOOT=true
KURA_AUTH_TUIST_URL=https://tuist.dev
KURA_CONTROL_PLANE_URL=https://tuist.dev
KURA_CONTROL_PLANE_CLIENT_ID=<client ID>
KURA_CONTROL_PLANE_CLIENT_SECRET=<client secret>
KURA_NODE_URL=https://kura-1.internal:7443
```

将这些添加到节点的其他必需设置中：端口、区域、数据和临时目录，以及 `KURA_OTEL_*` 变量。取消设置 `KURA_PEERS`，因为 `http://` 对等 URL 会阻止已注册的节点启动。也取消设置 `KURA_TENANT_ID`，或将其设置为永久租户：注册不会替换你设置的值。

要注册节点，请将其作为容器运行。Helm chart 没有用于注册的设置，其默认的 `http://` 对等 URL 会阻止已注册的节点启动。

节点在本地生成其密钥对，因此私钥永远不会离开它，并接收签名的对等证书、账户 CA、其租户标识符和对等列表。这就是你原本需要手动配置的所有内容：已注册的节点不需要 `KURA_TENANT_ID`、`KURA_PEERS`，也不需要设置对等 TLS。它确实需要 `KURA_AUTH_TUIST_URL`：注册不会开启 [授权](#authorize-requests).

保持 `KURA_INTERNAL_TLS_*` 未设置：注册会将证书材料写入 `tls` 目录，位于 `KURA_DATA_DIR`。仅当你自行提供证书而非进行注册时，才需手动设置这些路径，具体如 [构建缓存网格](#build-a-cache-mesh).

首次加入账户网格的节点在成为环的服务成员之前，会拉取该账户现有的缓存。请为整个缓存分配足够的数据卷空间，并预期首次加入在广域网链路上会耗时较长。节点会报告 `joining` 直到同步完成，然后 `serving`.

### 公布端点 {#advertise-the-endpoint}

注册用于加入网格。注册过程会向 Tuist 报告节点的客户端访问地址及就绪状态。请设置注册变量：

```bash
KURA_REGISTRATION_URL=https://tuist.dev/_internal/kura/mesh/registrations
KURA_ADVERTISED_HTTP_URL=https://kura-1.example.com:4443
```

节点每 60 秒发送一次心跳，租期为 180 秒。租期届满后，Tuist 会认为其注册已失效。Tuist 不会主动调用节点，因此节点只需对客户端可达，无需从公网访问。

### 验证节点是否正在提供服务 {#verify-the-node-is-serving}

返回 **缓存** 仪表板中，节点将显示在 **已注册节点** ，并显示其端点、区域、状态和最后一次心跳时间。如果节点始终未出现，说明其未能连接到注册端点或授权失败。如果节点出现后又消失，说明其已停止发送心跳或停止上报就绪状态。

### 使用账户的永久租户标识符 {#match-the-tenant-identifier}

`KURA_TENANT_ID` 是账户的永久缓存标识。对于从未重命名过的账户，它等于小写形式的账户句柄。重命名后，请在每个节点（包括替换节点）上保留原始值：更改它会选择其他存储命名空间，且重命名账户不会迁移已存储的产物。请复用已授权请求的节点中的租户标识，或注册时返回的 `tenant_id`，而不是从账户当前的 URL 推断。在自托管服务器上，你还可以读取账户的 `kura_tenant_id` 数据库字段。请勿从开放节点复制 `default`。

控制平面会将心跳中的租户标识符与凭据解析出的账户进行比对，若不匹配则拒绝，并返回 `409 tenant_mismatch`，因此即使租户值错误，节点也能成功通过身份验证，但永远不会完成注册。

> [!IMPORTANT]
> Helm chart 默认将其设置为 `default`。在注册节点前，请将其替换为账户的租户标识。执行注册的容器可以保持未设置状态，因为注册过程会提供该值。

未进行注册的节点需要 `KURA_TENANT_ID`，缺少此变量将无法启动。如果该变量已设置但为空，则注册功能将被禁用：仪表板中不会显示任何内容，也不会报告错误。如果节点状态正常但未出现在 **已注册节点**, 中，请首先检查此变量。

### 选择客户端可访问的对外 URL {#choose-an-advertised-url}

请使用客户端可访问的地址作为 `KURA_ADVERTISED_HTTP_URL` 以及在 Tuist 服务端或 CLI 中配置的缓存 URL。

如果所有配置使用该地址的客户端都能解析并访问该主机名，则可以使用仅限内部使用的主机名。对于分布在不同网络的客户端，请使用共享的可访问地址，或为每个环境分别配置可访问的缓存节点。

## 构建缓存网格 {#build-a-cache-mesh}

缓存网格允许你将缓存能力部署在靠近计算资源的位置。例如，公司可以在主力 CI 运行器附近部署一个节点，在欧洲开发者附近部署另一个节点，并在美国办公室或区域构建集群附近部署第三个节点。每个节点就近读写，同时 Kura 会在后台同步制品和元数据，确保其他位置的后续构建能够复用相同的产出。

只有当节点能够通过 Kura 的内部对等端口相互访问时，网格才能正常工作。该对等平面与 Tuist 客户端使用的公共缓存端点是分离的。Kura 使用它来检查成员资格、回填新加入的节点，并在接受本地写入后复制产物。

我们强烈建议使用 [mTLS](https://en.wikipedia.org/wiki/Mutual_authentication) 在节点跨区域、跨云、跨 VPC、跨办公室或任何不完全专属于缓存部署的网络进行通信时。启用 mTLS 后，Kura 仅向出示由配置的 CA 签发的证书的对等节点提供内部复制端点。对等证书必须涵盖节点相互调用时使用的 DNS 名称，并且对等 URL 必须使用 `https://` 在内部端口上。

> [!NOTE]
> 针对 Tuist 托管控制平面注册的节点会在注册期间接收其对等证书和账户 CA，因此以下手动步骤适用于未注册的网格。

例如，这会生成一个私有 CA 和一个对等证书，小型网格中的每个节点都可以挂载该证书。将 DNS 名称替换为节点在 `KURA_NODE_URL` 和 `KURA_PEERS`.

```bash
mkdir -p kura-peer-tls
cd kura-peer-tls

openssl ecparam -genkey -name prime256v1 -noout -out ca.key
openssl req -x509 -new -key ca.key -sha256 -days 3650 \
  -subj "/CN=kura-peer-ca" \
  -out ca.pem

openssl ecparam -genkey -name prime256v1 -noout -out tls.key
openssl req -new -key tls.key \
  -subj "/CN=kura-peer" \
  -out peer.csr

cat > peer.ext <<'EOF'
subjectAltName = DNS:kura-0.kura-headless.kura.svc.cluster.local,DNS:kura-1.kura-headless.kura.svc.cluster.local,DNS:kura-2.kura-headless.kura.svc.cluster.local,DNS:kura-1.internal,DNS:kura-2.internal
extendedKeyUsage = serverAuth,clientAuth
keyUsage = digitalSignature,keyEncipherment
EOF

openssl x509 -req -in peer.csr \
  -CA ca.pem \
  -CAkey ca.key \
  -CAcreateserial \
  -out tls.crt \
  -days 730 \
  -sha256 \
  -extfile peer.ext
```

### 节点间的数据追赶 {#catch-up-between-nodes}

加入或重新加入网格的节点 **会进行回填**: 它会按最新优先的顺序遍历每个对等节点的条目并拉取缺失的内容，而实时复制则涵盖对等节点在视图内时进行的写入。回填过程会从对等节点的最新条目一直回溯到节点的段环边界与其上次完成的回填过程中较早的一个，因此可以保证节点持有近期数据，但不一定是全部数据。 `KURA_BACKFILL_MARGIN_PERCENT` 设置边界的回溯深度。

运行网格前，有两点影响值得了解：

- 节点会报告 `/ready` 一旦其段环 `KURA_BACKFILL_READY_RING_PERCENT` 已满 **或** 其首次回填周期稳定，此后就绪状态将在进程的整个生命周期内保持。后续的对等节点波动绝不会使正在提供服务的节点退出轮转。
- 当对等节点长时间不可达时，周期也会稳定。因此，如果唯一对等节点宕机，节点会在持有极少或没有数据的情况下变为就绪状态。它会返回缓存未命中而不是错误。 `/status/rollout` 报告 `backfill_initial_cycle` (`pending`, `complete` 或 `degraded`) 如果你想根据差异来控制发布。

**在回填机制变更期间升级网格。** 引入回填机制前的 Kura 版本通过一种不同的、现已移除的对等协议进行追赶。将每个节点滚动更新到支持回填的 **之前** 你采用仅支持回填的版本。使用这两种协议的节点无法相互追赶：热节点会继续从其卷提供服务，但会停止缩小差距，而在该时间窗口内从空卷启动的节点永远不会变为就绪状态。Helm 图表会为你设置 `KURA_BACKFILL_ENABLED=true` ，因此优先升级 Helm 图表可以涵盖这一点。单个 `helm upgrade` 同时更新 Helm 图表和镜像的操作则不会。

除了 mTLS，还需使用网络级限制。在 Kubernetes 中，将 Kura 作为 `StatefulSet` 运行，每个 Pod 配备一个持久卷，并使用无头服务进行对等发现，然后仅允许属于同一缓存部署的 Pod 之间使用内部对等端口，例如使用 `NetworkPolicy`。在 Kubernetes 之外，为每个节点提供稳定的 DNS 名称或 IP 地址，使用其他节点的内部 URL 初始化网格，并使用防火墙规则或安全组，确保只有缓存节点才能访问对等端口。公共缓存流量应通过公共 HTTP 或 gRPC 端点进入，而不是通过内部对等平面。

## 配置 {#configuration}

Helm 图表会渲染来自 `values.yaml`的通用运行时设置。如果在没有 Kubernetes 的情况下运行 Kura，请直接在进程上设置相同的变量。图表未直接映射的变量可以通过 `extraEnv` 或 `extraEnvFrom`.

| 环境变量 | 描述 | 必填 | 默认 | Helm 值 |
| --- | --- | --- | --- | --- |
| `KURA_PORT` | 公共缓存端口。一个监听器提供 HTTP 缓存 API、健康检查端点以及 Bazel/Buck2 REAPI gRPC (h2c) 服务。 | 是 | 无默认值 | `service.httpPort` |
| `KURA_INTERNAL_PORT` | Kura 对等节点使用的内部 HTTP 或 mTLS 端口。 | 是 | 无默认值 | `peerTls.internalPort` |
| `KURA_TENANT_ID` | 节点的默认租户标识符。 | 是 | 无默认值 | `config.tenantId` |
| `KURA_REGION` | 用于指标和复制状态的区域标签。 | 是 | 无默认值 | `config.region` |
| `KURA_TMP_DIR` | 用于暂存请求体和组装多部分数据的临时目录。 | 是 | 无默认值 | 固定为 `/var/cache/kura/tmp` |
| `KURA_TMP_DIR_MAX_BYTES` | 允许进入暂存区的最大字节数 `KURA_TMP_DIR` 在请求受到反压之前。 | 否 | `8589934592` | `config.tmpDirMaxBytes` |
| `KURA_DATA_DIR` | 用于元数据状态和段文件的持久化目录。 | 是 | 无默认值 | 固定为 `/var/cache/kura` |
| `KURA_NODE_URL` | 其他对等节点用于访问此节点的标准内部 URL。 | 是 | 无默认值 | 派生自 Pod DNS 名称和 `peerTls.internalPort` |
| `KURA_PEERS` | 在发现收敛前使用的种子对等节点列表。 | 否 | `KURA_NODE_URL` | 派生自 StatefulSet 副本 |
| `KURA_DISCOVERY_DNS_NAME` | 用于自动对等发现的 DNS 名称。 | 否 | 已禁用 | 由...启用 `config.discovery.enabled` |
| `KURA_INTERNAL_TLS_CA_CERT_PATH` | 用于验证对等节点 mTLS 的 CA 证书。 | 否 | 已禁用，或派生于 `KURA_DATA_DIR` 节点注册时 | `peerTls.enabled` 和 `peerTls.caCertFileName` |
| `KURA_INTERNAL_TLS_CERT_PATH` | 内部对等 mTLS 监听器使用的证书。 | 否 | 已禁用，或派生于 `KURA_DATA_DIR` 节点注册时 | `peerTls.enabled` 和 `peerTls.certFileName` |
| `KURA_INTERNAL_TLS_KEY_PATH` | 内部对等 mTLS 监听器使用的私钥。 | 否 | 已禁用，或派生于 `KURA_DATA_DIR` 节点注册时 | `peerTls.enabled` 和 `peerTls.keyFileName` |
| `KURA_PUBLIC_TLS_CERT_PATH` | 用于在协同托管的 HTTPS 监听器上终止 TLS 的证书（`KURA_HTTPS_PORT`). | 否 | 已禁用 | `extraEnv` |
| `KURA_PUBLIC_TLS_KEY_PATH` | 配对的私钥 `KURA_PUBLIC_TLS_CERT_PATH`. | 否 | 已禁用 | `extraEnv` |
| `KURA_HTTPS_PORT` | 提供相同协同托管的 HTTP + gRPC 服务面的 TLS 端口（通过 ALPN 协商）。仅在设置公共 TLS 路径时绑定。 | 否 | `4443` | `extraEnv` |
| `KURA_GATEWAY_GRPC_PORT` | 仅服务于 gRPC API 的明文 HTTP/2 端口，适用于重用上游连接的代理。请参阅 [将节点置于负载均衡器之后](#load-balancers). | 否 | 已禁用 | `service.gatewayGrpcPort` |
| `KURA_FILE_DESCRIPTOR_POOL_SIZE` | 用于请求和后台 I/O 的文件描述符配额。 | 否 | 自动推导 | `config.fileDescriptors.poolSize` |
| `KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS` | 在文件描述符背压导致签出失败前，请求等待的时长。 | 否 | `5000` | `config.fileDescriptors.acquireTimeoutMs` |
| `KURA_SEGMENT_HANDLE_CACHE_SIZE` | 锁定段读取句柄的最大数量。 | 否 | 自动推导 | `config.fileDescriptors.segmentHandleCacheSize` |
| `KURA_DRAIN_COMPLETION_TIMEOUT_MS` | 关闭期间处理进行中的 HTTP 和 gRPC 任务的宽限期。 | 否 | `240000` | `config.shutdown.drainCompletionTimeoutMs` |
| `KURA_MEMORY_SOFT_LIMIT_BYTES` | 软内存水位线，Kura 在此水位线开始减少可选内存使用。 | 否 | 自动推导 | `config.memory.softLimitBytes` |
| `KURA_MEMORY_HARD_LIMIT_BYTES` | 硬内存水位线，Kura 在此水位线暂停复制并修剪热缓存。 | 否 | 自动推导 | `config.memory.hardLimitBytes` |
| `KURA_MANIFEST_CACHE_MAX_BYTES` | 内存中清单缓存的最大大小。 | 否 | 自动推导 | `config.memory.manifestCacheMaxBytes` |
| `KURA_MAX_KEYVALUE_BYTES` | 单个请求的键值对有效载荷最大大小。 | 否 | `1048576` | `config.memory.maxKeyvalueBytes` |
| `KURA_METADATA_STORE_MAX_OPEN_FILES` | 为元数据存储保留的文件描述符配额。 | 否 | 自动推导 | `config.metadataStore.maxOpenFiles` |
| `KURA_METADATA_STORE_MAX_BACKGROUND_JOBS` | 元数据存储的后台刷写与压缩并发数。 | 否 | 自动推导 | `config.metadataStore.maxBackgroundJobs` |
| `KURA_METADATA_STORE_READ_CACHE_BYTES` | 元数据存储读缓存的容量。 | 否 | 自动推导 | `extraEnv` |
| `KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES` | 为元数据写入缓冲保留的总内存配额。 | 否 | 自动推导 | `extraEnv` |
| `KURA_METADATA_STORE_WRITE_BUFFER_BYTES` | 刷写前每个元数据写入缓冲区的大小。 | 否 | 自动推导 | `extraEnv` |
| `KURA_METADATA_STORE_MAX_WRITE_BUFFERS` | 保留在内存中的元数据写入缓冲区最大数量。 | 否 | 自动推导 | `extraEnv` |
| `KURA_MULTIPART_UPLOAD_TTL_MS` | 进行中的分片上传在过期前可保留的最长时间。 | 否 | `86400000` | `extraEnv` |
| `KURA_MULTIPART_JANITOR_INTERVAL_MS` | Kura 扫描过期分片上传的频率。 | 否 | `600000` | `extraEnv` |
| `KURA_BACKFILL_MARGIN_PERCENT` | 按时间排序的分段环中从最新端算起的比例，用于限制单次回填操作的回溯深度。 | 否 | `40` | `config.backfill.marginPercent` |
| `KURA_BACKFILL_READY_RING_PERCENT` | 节点在仍处于首次回填周期时报告就绪的分段环填充度。 | 否 | 一半 `KURA_BACKFILL_MARGIN_PERCENT` | `config.backfill.readyRingPercent` |
| `KURA_BACKFILL_BATCH_BYTES` | 用于组装单次回填数据批次的字节阈值，以及触发条目单独获取的大小阈值。 | 否 | `33554432` | `config.backfill.batchBytes` |
| `KURA_TOKIO_WORKER_THREADS` | Tokio 工作线程数。 | 否 | 自动推导 | `extraEnv` |
| `KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | OTLP 追踪端点。留空以禁用追踪。 | 否 | 已禁用 | `config.telemetry.otlpTracesEndpoint` |
| `KURA_OTEL_SERVICE_NAME` | OpenTelemetry 服务名称。 | 是 | 无默认值 | Helm 中的 Pod 名称 |
| `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` | OpenTelemetry 部署环境。 | 是 | 无默认值 | `config.telemetry.deploymentEnvironment` |
| `KURA_SENTRY_DSN` | 用于 panic 和错误报告的 Sentry DSN。 | 否 | 已禁用 | `extraEnv` 或 `extraEnvFrom` |
| `KURA_NODE_COUNTRY` | 节点运行所在数据中心的 ISO 3166-1 alpha-2 国家代码，在导出的 trace 中标记为 `geo.country.iso_code`. | 否 | 派生自 `KURA_REGION` 当其前缀为国家代码时 | `extraEnv` |
| `KURA_NODE_SUBDIVISION` | 该数据中心的 ISO 3166-2 行政区划（例如 `US-CA`），标记为 `geo.region.iso_code`. | 否 | 未设置 | `extraEnv` |
| `KURA_AUTH_ENABLED` | 要求调用方提供有效的 Tuist token。设置 `KURA_AUTH_TUIST_URL` 即可启用授权，将其设置为 `false` 并不能关闭授权，请取消设置 URL 以在无授权模式下运行节点。在未设置 URL 的情况下，`false` 会有意保持节点开放，不显示启动警告，并允许任何能够访问该节点的人清理缓存。 | 否 | 已禁用 | `auth.enabled`，或用于设置 `false` 的 `extraEnv` |
| `KURA_AUTH_TUIST_URL` | 节点进行授权的 Tuist server。可独立启用授权。 | 启用授权时为必填 | 无默认值 | `auth.tuistUrl` |
| `KURA_AUTH_TUIST_CONNECT_TIMEOUT_MS` | 调用该服务器的连接超时时间。 | 否 | `500` | `extraEnv` |
| `KURA_AUTH_TUIST_REQUEST_TIMEOUT_MS` | 调用该服务器的请求超时时间。 | 否 | `1500` | `extraEnv` |
| `KURA_AUTH_JWT_SECRET` | 节点可自行读取的 token 共享密钥，可跳过往返请求。它既能签名也能验证，因此仅应在节点和服务器处于同一信任边界时使用。自托管节点通常保持此选项未设置。 | 否 | 已禁用 | `extraEnv` 或 `extraEnvFrom` |
| `KURA_AUTH_JWT_PUBLIC_KEY` | 服务器用于签名缓存 token 的密钥对公钥，格式为一个或多个拼接的 PEM 块。可读取这些 token 但无法生成新 token，这是可从公网访问的节点应持有的配置。与 `KURA_AUTH_JWT_SECRET`. | 否 | 已禁用 | `extraEnvFrom` |
| `KURA_AUTH_JWT_ALGORITHM` | 该密钥的算法： `HS256`, `HS384` 或 `HS512` 使用密钥， `ES256` 使用公钥。 | 否 | `HS256` 使用密钥， `ES256` 使用公钥 | `extraEnv` |
| `KURA_AUTH_JWT_ISSUER` | 令牌必须包含的颁发者。 | 否 | 未选中 | `extraEnv` |
| `KURA_AUTH_JWT_AUDIENCES` | 令牌必须包含的受众，以逗号分隔。 | 否 | 未选中 | `extraEnv` |
| `KURA_AUTH_CACHE_MAX_ENTRIES` | 身份验证和授权缓存中各自保留的最大条目数。 | 否 | `100000` | `extraEnv` |
| `KURA_ENROLL_ON_BOOT` | 每次启动时向控制平面注册节点，配置其对等证书并提供 `KURA_TENANT_ID` 和 `KURA_PEERS`. | 否 | 已禁用 | Chart 不支持 |
| `KURA_CONTROL_PLANE_URL` | 节点注册的 Tuist 服务器。 | 注册时必填 | 无默认值 | `extraEnv` |
| `KURA_CONTROL_PLANE_CLIENT_ID` | 在仪表板中生成的节点凭据的客户端 ID。 | 授权、加入或注册时必需 | 无默认值 | `extraEnv` 或 `extraEnvFrom` |
| `KURA_CONTROL_PLANE_CLIENT_SECRET` | 配对的客户端密钥 `KURA_CONTROL_PLANE_CLIENT_ID`. | 授权、加入或注册时必需 | 无默认值 | `extraEnv` 或 `extraEnvFrom` |
| `KURA_REGISTRATION_URL` | 节点发送注册心跳的绝对 URL，用于宣告其面向客户端的端点。 | 登记时必填 | 无默认值 | `extraEnv` |
| `KURA_ADVERTISED_HTTP_URL` | 控制平面分配给客户端的缓存 URL。账户内的所有客户端都必须能够访问此 URL。 | 登记时必填 | 无默认值 | `extraEnv` |
| `KURA_REGISTRATION_INTERVAL_MS` | 注册心跳频率。租约宽度为错过数次心跳，因此单次心跳丢失不会导致端点失效。 | 否 | `60000` | `extraEnv` |

如果启用内部对等 mTLS，请设置 `KURA_INTERNAL_TLS_CA_CERT_PATH`, `KURA_INTERNAL_TLS_CERT_PATH`，以及 `KURA_INTERNAL_TLS_KEY_PATH` 一起。 `KURA_NODE_URL` 且其中的每个值 `KURA_PEERS` 随后必须使用 `https://` 与内部对等端口一起。
