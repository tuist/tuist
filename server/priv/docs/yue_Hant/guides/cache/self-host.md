---
{
  "title": "自行託管",
  "titleTemplate": ":title | 快取 | 指南 | Tuist",
  "description": "了解如何自行託管 Tuist 快取節點，並與 Tuist 託管的網格進行同步。"
}
---

# 自行託管快取 {#self-host-cache}

Tuist 快取以 **節點網格** 的形式運作，節點之間會互相複製構建產物。你可以喺自己嘅基礎設施上運行快取節點，令快取貼近開發者同 CI，從而減少網絡延遲，發揮快取應有嘅速度優勢。

自行託管嘅節點係一個獨立容器 (`ghcr.io/tuist/kura`)，將產物儲存喺本機磁碟。當佢加入同儕網格後，會透過內部同儕端口與網格中嘅其他節點通訊。Tuist 則作為 **控制平面**: ，負責驗證流量、配置受管快取容量以及計量使用情況。佢絕對唔會直接存取你嘅節點。

> [!NOTE]
> 自行託管快取節點需要 **Enterprise 計劃**.
>
> 節點會連接至託管嘅 Tuist 伺服器 (`https://tuist.dev`) 或自行託管嘅 Tuist 伺服器。自行託管 Tuist 伺服器本身需要獨立嘅伺服器授權。請參閱 <.localized_link href="/guides/server/self-host/server">伺服器自行託管指南</.localized_link>.

## 兩種拓撲架構 {#topologies}

運行自行託管節點有兩種方式，具體取決於你嘅帳戶是否同時運行 **Tuist 管理** 嘅快取區域。

### 橋接模式：Tuist 託管網格 + 你嘅節點 {#topology-bridged}

你嘅帳戶至少運行一個 Tuist 管理嘅快取區域，而你嘅自行託管節點會 **加入該網格**. 。寫入你節點嘅操作會持續同步到受管網格，而節點加入時會從受管網格嘅現有快取中預熱。呢個架構將低延遲快取放置喺你嘅 runner 旁邊（runner 負責大部分寫入操作），同時佢哋嘅寫入會饋入共享快取。請注意，喺受管網格其他位置寫入嘅新產物 **喺** 節點加入之後，暫時未會持續同步返嚟；呢個係計劃中嘅改進。

如果你想要本地快取嘅速度，同時又唔想放棄共享、時刻在線嘅受管快取，呢個係最適合嘅選擇。

### 獨立模式：僅使用你嘅節點 {#topology-standalone}

你嘅帳戶 **無** 受管快取區域。你嘅節點會喺你嘅基礎設施上組成獨立嘅隔離網格。Tuist 仍然知道你嘅節點存在（因此會計量使用情況），但 **唔會同任何 Tuist 管理嘅網格交換數據**, ，因為根本冇受管網格。同儕成員資格同複製操作完全喺你自己嘅節點內進行。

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

配置嘅主要分別在於 **橋接** 拓撲使用 **註冊**, ，即節點喺啟動時產生密鑰對，並由 Tuist 簽發網格證書；而 **獨立** 拓撲則冇 Tuist 簽發嘅網格證書。單個獨立節點可以喺停用同儕 TLS 嘅情況下運行；多節點獨立網格則使用你提供嘅同儕 TLS 材料。

## 配置 CLI 端點 {#cli-endpoint}

Tuist 嘅託管快取使用 `https://<account>.cache.tuist.dev`。使用自架 Tuist server 時，CLI 會從 server 嘅 `TUIST_CACHE_ENDPOINTS` 設定取得快取 URL。將佢設為你主要快取伺服器或 load balancer 嘅 URL。如果包含多個 URL，會使用第一個。

連接私人/自訂快取節點到 **託管 Tuist server**, 時，請喺開發者 shell 同 CI 設定明確嘅 endpoint：

```sh
export TUIST_CACHE_ENDPOINT=https://cache.example.com
```

呢個覆寫會優先套用於任何 server 類型，對自架 Tuist server 嚟講係選用嘅。對於 Xcode cache daemon，請喺設定後重新執行 `tuist setup cache` ，等 LaunchAgent 收到更新後嘅環境。對於多個節點，請使用你嘅 load balancer 或 DNS routing name。

## 先決條件 {#prerequisites}


- Docker 同 Docker Compose（或任何 container runtime）
- 運行中嘅 Tuist server（託管或自架）
- 快取磁碟。bridged node 會拉取帳戶嘅 **整個** mesh 於首次加入時，所以請相應調整 data volume 嘅大小。

## 提供 control-plane client {#control-plane-client}

節點使用 control-plane client 憑證嚟驗證快取請求（token introspection）、向 dashboard 報告並傳遞使用量。呢個並 **唔係** 自架 Tuist server 上 client 路由到你節點嘅方式（請參閱 [客戶端如何連接你嘅節點](#routing)).

對於完全自架嘅部署，請產生一個 **UUID client ID** 同一個隨機 secret，然後喺 Tuist server 同每個 Kura node 設定相同嘅配對：

```bash
KURA_CONTROL_PLANE_CLIENT_ID="$(uuidgen | tr '[:upper:]' '[:lower:]')"
KURA_CONTROL_PLANE_CLIENT_SECRET="$(openssl rand -base64 32)"
```

將呢啲值設為 `KURA_CONTROL_PLANE_CLIENT_ID` 同 `KURA_CONTROL_PLANE_CLIENT_SECRET` 喺 Tuist server 環境中，然後喺下面嘅 Kura 設定使用相同嘅值。註冊 heartbeat 包括 `KURA_TENANT_ID`，即帳戶嘅永久快取身份，等 server 即使喺帳戶重新命名後都可以將節點附加到正確嘅帳戶。

> [!WARNING]
> client ID 必須係冇 `kura_` 前綴嘅 UUID。非 UUID ID 會導致 token introspection 失敗並返回 HTTP `400`，即使兩個服務嘅憑證匹配。

如果你連接緊託管 `tuist.dev` server，或者你想要可以喺 UI 輪換嘅每帳戶憑證，請開啟帳戶嘅 **快取** 頁面，選擇 **Generate credential**, 並複製 `client_id` 加上一次性嘅 `secret`。喺託管 server 上，產生自架節點憑證需要 Enterprise plan。

## 選擇永久 tenant {#permanent-tenant}

`KURA_TENANT_ID` 係永久儲存同 peer 身份，最初源自帳戶嘅原始 handle。對於從未重新命名嘅帳戶，佢會匹配當前 handle。 **帳戶重新命名後保留其原始值**, 包括將替代節點或另一個節點加入同一個 mesh 時。例如，將 `original` 至 `renamed` 會保留 `KURA_TENANT_ID=original` 每個節點上的值。更改此值會選用不同的物件金鑰命名空間；重新命名帳戶並不會遷移已儲存的構件或對等節點身分。

啟用咗授權嘅節點都要知道新名稱，否則佢會拒絕舊同新兩個名稱嘅請求。喺重新命名帳戶之前，請先閱讀<.localized_link href="/guides/features/cache/self-hosting#authorize-requests">授權請求</.localized_link>。

請將以下範例中嘅 `<permanent-kura-tenant>` 替換為永久租戶，而唔係新名稱。你可以重用現有已正確設定節點嘅租戶，或者註冊時返回嘅 `tenant_id`。自架 Tuist 伺服器嘅營運者可以檢查帳戶嘅 `kura_tenant_id` 資料庫欄位。唔好從重新命名帳戶嘅 URL 推斷呢個值。

使用有效的部署層級控制平面憑證時，註冊和對等節點探索會傳回 **409 Conflict** ，並附帶 `error: "tenant_mismatch"` 同 `expected_tenant_id` 如果節點提供與永久 tenant 不同的現有或保留控制代碼，系統不會註冊該節點，也不會靜默替換為不同的儲存身分。無效的憑證和未知的 tenant 仍會傳回 **401 Unauthorized** 而不會公開 tenant。如果節點已使用不同的 tenant 寫入資料，請在更改前檢閱其設定和儲存歷史記錄；錯誤回應不會執行儲存遷移。

## 客戶端如何連接你嘅節點 {#routing}

設定快取 URL [上方](#cli-endpoint) ，讓開發者機器和 CI 可以連線到你的節點。若要在儀表板中回報每個節點的位址和就緒狀態，請設定 `KURA_REGISTRATION_URL` 同 `KURA_ADVERTISED_HTTP_URL` 在節點上。

## 橋接設定 {#bridged-setup}

節點在啟動時註冊：它在本地產生金鑰對（私鑰永遠不會離開你的基礎架構），傳送憑證簽名請求，並接收其簽名憑證、帳戶 CA 以及受管理 mesh 的閘道位址。 **你無需提供任何 TLS 材料**. 註冊會將其寫入掛載的磁碟區。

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

你需要提供：控制平面用戶端、兩個位址（`KURA_NODE_URL`, `KURA_ADVERTISED_HTTP_URL`）在你的網路上，以及兩個空的可寫入磁碟區。其他所有內容（金鑰對、憑證、帳戶 CA 和受管理 mesh 的位址）都會在啟動時自動佈建。

## 獨立設定 {#standalone-setup}

如果沒有受管理區域，就沒有 Tuist 發行的 mesh CA，因此註冊不適用（註冊端點會傳回 `503 ca_unavailable`）。節點使用你的 Tuist 伺服器進行權杖驗證、儀表板註冊心跳和使用情況回報。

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

對於單一節點，保持對等節點 TLS 未設定，並將 `KURA_PEERS` 設定為空字串。當 `KURA_PEERS` 未設定時，Kura 會從 `KURA_NODE_URL` 初始化靜態對等節點探索，並定期檢查該 URL 的 `/_internal/status` 端點。在停用對等節點 TLS 的情況下， `KURA_NODE_URL` 必須使用 `http://` 配置，即使節點可透過私人網路名稱存取也一樣。

`KURA_CONTROL_PLANE_URL` 在此範例中不需要 ，因為授權和使用情況回報器都使用 `KURA_AUTH_TUIST_URL` 作為 Tuist 基礎 URL。 `KURA_ADVERTISED_HTTP_URL` 喺 dashboard 識別節點面向客戶端嘅地址。設定 `TUIST_CACHE_ENDPOINTS=https://kura.acme.internal` 喺 Tuist server 上，等 CLI 使用該地址進行快取請求。

### 使用 Helm 嘅 Kubernetes {#standalone-helm}

如果你嘅 self-hosted Tuist server 運行喺 Kubernetes 上，請使用獨立嘅 Kura chart 安裝 Kura，並傳遞相同嘅 control-plane 設定 `extraEnv`。Tuist server chart 唔會將呢個 Kura chart 安裝為 subchart。

首先，使用 deployment-level 嘅 Kura 憑證設定 Tuist server chart：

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

然後喺同一個 namespace 入面使用同一個 Secret 安裝 Kura：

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

如果 Kura 運行喺與 Tuist server 唔同嘅 namespace，請建立或同步 `kura-control-plane` Secret 到兩個 namespace 入面。

留空 `extension.enabled` 為未設定狀態，當使用 image 內置嘅 Tuist hook 時；該 chart 值係用於從 ConfigMap 掛載自訂 hook。chart 會渲染 `KURA_NODE_URL`, `KURA_PEERS`、headless service、persistence 同 probes。使用 `replicaCount: 1`時，生成嘅 peer URL 係 pod 自己嘅穩定 DNS 名稱，因此佢喺 cluster 內部仍然可以訪問，並且唔會產生上述嘅單節點警告。對於多個 replica，chart 會從 StatefulSet DNS 生成 peer 列表；啟用 `peerTls` 並喺你需要內部 peer plane 使用 mTLS 時提供 TLS Secret。

要運行多於一個獨立節點，請加入你 **自己嘅 peer TLS** 掛載喺 `/tls` （一個 CA 加上每個節點嘅 leaf certificate 同 key，共用一個 CA 令節點互相信任），切換 `KURA_NODE_URL` 至 `https://...:<KURA_INTERNAL_PORT>`，並加入 `KURA_PEERS`:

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

## 每種 topology 嘅要求 {#requirements-summary}

| 你提供 | Bridged | Standalone |
|---|---|---|
| Control-plane client（`client_id` / `secret`) | 是 | 是 |
| `KURA_NODE_URL` | 是 | 是 |
| `KURA_ADVERTISED_HTTP_URL` | 是 | 用於 dashboard 註冊；routing 係獨立嘅（見下文） |
| 路由到 CLI | 自動（註冊） | 從 ready 註冊 heartbeat 自動 |
| Data + temp volume | 是 | 是 |
| `KURA_ENROLL_ON_BOOT` | 是 | 否（會返回 `ca_unavailable`) |
| Peer TLS（`/tls` CA + leaf) | 唔係，enrollment 會寫入 | 只適用於多節點網格 |
| `KURA_PEERS` (peer 清單) | 唔係，enrollment 會初始化 gateway | 單一節點時留空；多於一個節點時填寫 peer URL |

## 必填設定 {#required-config}

呢啲變數會設定每個節點，無論拓樸結構為何 (peer TLS 例外，如下所述)：

| 變數 | 說明 |
|---|---|
| `KURA_TENANT_ID` | 你帳戶嘅永久 Kura tenant。重新命名帳戶後請保留其原始值；請參閱 [選擇永久 tenant](#permanent-tenant). |
| `KURA_NODE_URL` | 此節點喺你網絡上嘅 peer URL。 |
| `KURA_PEERS` | 靜態 peer 探索清單。單一獨立節點請設為空字串；多節點網格請設為可達嘅 peer URL。 |
| `KURA_REGION` | 自訂 region 標籤 (例如 `office`, `ci`). |
| `KURA_PORT` / `KURA_INTERNAL_PORT` | 快取連接埠 (HTTP 快取 API 同 REAPI gRPC 共用一個 listener) 同 mesh peer 連接埠 (`4000` / `7443`). |
| `KURA_DATA_DIR` / `KURA_TMP_DIR` | 磁碟上嘅 artifact 儲存同暫存目錄。 |
| `KURA_INTERNAL_TLS_CA_CERT_PATH` / `KURA_INTERNAL_TLS_CERT_PATH` / `KURA_INTERNAL_TLS_KEY_PATH` | Peer TLS 檔案。由 enrollment 寫入 (bridged) 或由你提供 (多節點獨立)。單一節點不需要；請省略並使用 `http://` `KURA_NODE_URL`. |
| `KURA_OTEL_SERVICE_NAME` / `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` | telemetry 嘅服務名稱同環境標籤。 |

Bridged 節點仲需要設定 `KURA_ENROLL_ON_BOOT`, `KURA_CONTROL_PLANE_URL`, 同 control-plane 客戶端憑證。 `KURA_REGISTRATION_URL` 同 `KURA_ADVERTISED_HTTP_URL` 註冊節點，令佢顯示喺 **快取** 頁面，並讓 Kura-enabled CLI 客戶端可以路由到佢 (請參閱 [客戶端如何連接你嘅節點](#routing)).

## 儲存同淘汰 {#storage}

節點會將 artifact 儲存喺 `KURA_DATA_DIR` 最多可達 CAS 儲存預算，你可以用可選變數設定：

| 變數 | 說明 |
|---|---|
| `KURA_CAS_CAPACITY_BYTES` | 節點嘅 CAS 儲存預算 (以 byte 為單位)。必須係正整數。未設定時，預算為儲存 `KURA_DATA_DIR`. |

無論你有冇設定，預算上限為儲存 `KURA_DATA_DIR`嘅檔案系統嘅 80%，令 rotation (喺淘汰最舊 segment 前寫入新 segment) 唔會塞滿磁碟。預算會四捨五入至完整嘅 512 MiB segment，最少 2.5 GiB。節點會喺啟動時記錄解析後嘅預算 (`resolved CAS segment ring limits`).

淘汰係自動嘅。Artifact 儲存喺 segment 環入面，一旦達到預算就會淘汰最舊嘅 segment。從較舊 segment 讀取嘅 artifact 會提升到當前 segment，因此常用嘅 artifact 會被保留，淘汰行為接近最少使用 (LRU)。

將 `KURA_DATA_DIR` 放喺專用 volume 上。預設預算同上限都係檔案系統總容量嘅百分比，而唔係可用空間，因此同一檔案系統上嘅其他數據可能會令實際可用空間少於預算假設。

## 快取請求驗證 {#cache-auth}

預設情況下，節點會將 HTTP 快取 API 提供給網絡上任何可以連接佢嘅對象。如果要求呼叫者提供有效嘅 Tuist token，確保只有組織內已驗證嘅成員可以讀寫，請將節點指向你嘅 Tuist 伺服器。上面嘅獨立設定就係咁做嘅。如果節點冇設定以下任何變數，佢會拒絕 `tuist clean --remote`，因為佢無法識別請求者身份，而且後續版本將無法啟動。如果你嘅網絡已經控制咗邊個可以連接節點，並且你希望保持開放，請設定 `KURA_AUTH_ENABLED=false` 並保持 `KURA_AUTH_TUIST_URL` 未設定。咁樣任何可以連接節點嘅人都可以清理快取。

| 變數 | 值 |
|---|---|
| `KURA_AUTH_ENABLED` | `1` |
| `KURA_AUTH_TUIST_URL` | 你嘅 Tuist 伺服器 URL |

授權會重用你已經設定嘅控制平面客戶端 (`KURA_CONTROL_PLANE_CLIENT_ID` / `KURA_CONTROL_PLANE_CLIENT_SECRET`) 來內省 token，因此唔需要額外憑證。自託管節點會執行 **僅作內省**: 佢永遠唔會持有對稱嘅 Guardian JWT 驗證密鑰，因為呢個密鑰可以為任何租戶簽發 token 並且永遠唔會共享，所以每個請求都會根據你嘅伺服器進行授權。無法連接佢嘅節點會拒絕請求而唔會提供服務，而且冇任何設定可以改變呢一點。Tuist 管理嘅節點運行相同嘅授權；唯一嘅區別係佢哋仲持有驗證密鑰，令佢哋可以僅憑 token 處理大部分請求。

## 網絡 {#networking}

節點會建立 **出站** 連接，具體取決於你啟用咗邊啲整合：

- 你嘅 Tuist 伺服器以進行 token 內省 (`KURA_AUTH_TUIST_URL`)、註冊心跳 (`KURA_REGISTRATION_URL`)、使用量 (`KURA_CONTROL_PLANE_URL` 或 `KURA_AUTH_TUIST_URL`)，以及加入橋接拓撲，並且
- 喺橋接拓撲中，受管理 mesh 嘅 peer gateway 用於複製。

你嘅開發者同 CI 可以連接節點嘅 `KURA_ADVERTISED_HTTP_URL` （而對於多節點 mesh，節點之間會透過 peer port 互相連接）。呢啲地址只需要係 **你嘅網絡內可達**. 佢哋唔需要暴露喺公共互聯網上。

## 運作方式 {#behavior}

- **橋接模式。** 啟動時，節點會註冊、拉取受管理 mesh 嘅完整快取，並過渡為 ring 嘅服務成員。初始拉取只會發生一次，喺 WAN 上可能需要一段時間，具體取決於你嘅快取大小。從那時起，節點上嘅寫入會持續傳播到受管理 mesh。節點加入後，喺受管理 mesh 其他地方寫入嘅新 artifact 暫時仲未會持續傳播到佢（計劃中嘅增強功能），因此請將加入時嘅拉取視為快照而唔係實時鏡像。
- **獨立模式。** 節點喺你嘅基礎設施上作為隔離嘅 mesh 運行。如果有複製，亦只會發生喺你自己嘅節點之間。設定後，Tuist 嘅角色僅限於控制平面：儀表板可見性、快取端點廣播、使用量計量同 token 內省。佢永遠唔會配置、升級、與你嘅節點建立 peer 連接或深入你嘅節點。

## 驗證 {#verify}

```bash
curl --fail-with-body http://localhost:4000/ready   # 200 once the node has joined and is serving
curl --fail-with-body http://localhost:4000/up      # liveness + mesh membership
```

橋接節點會報告 `state: joining` 喺佢拉取 mesh 時，並喺 `state: serving` 佢追趕完成後報告。你嘅節點亦會顯示喺 **已註冊節點** 帳戶嘅 **快取** 頁面，當註冊心跳開始時。

要驗證遠端快取，請執行 `tuist cache` 使用未快取、可快取嘅 target，並確認 Kura 日誌中上傳成功。僅係零退出狀態並唔能確認 artifact 已經儲存。

## 升級 {#upgrading}

```bash
docker compose pull
docker compose up -d
```

節點設計為可以跨一個版本差異並行運行，因此跨多個節點進行滾動升級係安全嘅。
