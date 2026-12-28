---
{
  "title": "自行託管",
  "titleTemplate": ":title | 快取 | 指南 | Tuist",
  "description": "了解如何自行託管 Tuist 快取節點，並與 Tuist 託管的網格進行複製。"
}
---

# 自行託管快取 {#self-host-cache}

Tuist 的快取以 **節點網格** 的形式運作，彼此複製產物。你可以在自己的基礎設施上執行快取節點，讓快取更靠近開發者與 CI，縮短原本會拖累快取效能的網路距離。

自行託管的節點是一個單一容器 (`ghcr.io/tuist/kura`)，將產物儲存在本機磁碟上，並在加入對等網格時，透過內部對等連接埠與網格中的其他節點通訊。Tuist 則作為 **控制平面**: ，負責驗證流量、配置受管快取容量以及計算使用量。它絕不會直接存取你的節點。

> [!NOTE]
> 自行託管快取節點需要 **Enterprise 方案**.
>
> 節點會連線至託管的 Tuist 伺服器 (`https://tuist.dev`) 或自行託管的 Tuist 伺服器。自行託管 Tuist 伺服器本身需要額外的伺服器授權。請參閱 <.localized_link href="/guides/server/self-host/server">伺服器自行託管指南</.localized_link>.

## 兩種拓樸 {#topologies}

執行自行託管節點有兩種方式，具體取決於你的帳戶是否同時也執行 **Tuist 受管** 快取區域。

### 橋接模式：Tuist 託管網格 + 你的節點 {#topology-bridged}

你的帳戶至少執行一個 Tuist 受管快取區域，而你的自行託管節點會 **加入該網格**. 。寫入你節點的資料會持續複製到受管網格中，而節點在加入時會從受管網格的現有快取中預熱。這將低延遲快取放在你的執行器旁邊（執行器負責大部分寫入），同時它們的寫入也會饋入共享快取。請注意，在受管網格其他位置寫入的新產物 **在** 節點加入後，尚未持續複製回該節點；這是計畫中的增強功能。

當你需要本機快取的速度，又不想放棄共享、隨時可用的受管快取時，這是正確的選擇。

### 獨立模式：僅限你的節點 {#topology-standalone}

你的帳戶 **未執行** 任何受管快取區域。你的節點會在你的基礎設施上形成自己獨立的網格。Tuist 仍然知道你的節點存在（因此會計算使用量），但 **不會與任何 Tuist 受管網格交換資料**, ，因為根本沒有這樣的網格。對等成員資格和複製完全在你自己的節點內進行。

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

設定上的主要差異在於， **橋接** 拓樸使用 **註冊**, ，節點在啟動時產生金鑰對，並由 Tuist 發給其網格憑證；而 **獨立** 拓樸則沒有 Tuist 發給的網格憑證。單一個獨立節點可以在停用對等 TLS 的情況下執行；多節點獨立網格則使用你提供的對等 TLS 材料。

## 設定 CLI 端點 {#cli-endpoint}

Tuist 的託管快取使用 `https://<account>.cache.tuist.dev`。使用自架 Tuist 伺服器時，CLI 會從伺服器的 `TUIST_CACHE_ENDPOINTS` 設定中擷取快取 URL。將其設定為主快取伺服器或負載平衡器的 URL。如果包含多個 URL，則使用第一個。

將私人或自訂快取節點連線至 **託管的 Tuist 伺服器時**, ，請在開發者 shell 和 CI 中設定明確的端點：

```sh
export TUIST_CACHE_ENDPOINT=https://cache.example.com
```

此覆寫在兩種伺服器類型上均優先適用，且對於自架 Tuist 伺服器為選用。對於 Xcode 快取背景程式，請在設定後重新執行 `tuist setup cache` ，以便 LaunchAgent 接收更新後的環境。對於多個節點，請使用您的負載平衡器或 DNS 路由名稱。

## 先決條件 {#prerequisites}


- Docker 和 Docker Compose (或任何容器執行環境)
- 執行中的 Tuist 伺服器 (託管或自架)
- 快取所需的磁碟空間。橋接節點會在首次加入時提取帳號的 **完整** 網格，請據此調整資料卷的大小。

## 提供控制平面用戶端 {#control-plane-client}

節點使用控制平面用戶端憑證來驗證快取要求 (權杖檢查)、向儀表板回報並傳遞使用量。它 **並非** 用戶端在自架 Tuist 伺服器上路由至您的節點的方式 (請參閱 [客戶端如何連線到您的節點](#routing)).

對於完全自架的部署，請產生 **UUID 用戶端 ID** 和隨機密鑰，然後在 Tuist 伺服器和每個 Kura 節點上設定相同的配對：

```bash
KURA_CONTROL_PLANE_CLIENT_ID="$(uuidgen | tr '[:upper:]' '[:lower:]')"
KURA_CONTROL_PLANE_CLIENT_SECRET="$(openssl rand -base64 32)"
```

將這些值設定為 `KURA_CONTROL_PLANE_CLIENT_ID` 和 `KURA_CONTROL_PLANE_CLIENT_SECRET` 在 Tuist 伺服器環境中，然後在下方的 Kura 設定中使用相同的值。註冊心跳包含 `KURA_TENANT_ID`，即帳號的永久快取身分，因此即使帳號重新命名，伺服器也能將節點附加到正確的帳號。

> [!WARNING]
> 用戶端 ID 必須是不含 `kura_` 前綴的 UUID。非 UUID 的 ID 會導致權杖檢查失敗，並回傳 HTTP `400`，即使兩個服務上的憑證相符也是如此。

如果您連線至託管的 `tuist.dev` 伺服器，或者您想要可以從 UI 輪換的每個帳號憑證，請開啟帳號的 **快取** 頁面，選擇 **產生憑證**, 並複製 `client_id` 加上一次性的 `secret`。在託管伺服器上，產生自架節點憑證需要 Enterprise 方案。

## 選擇永久租戶 {#permanent-tenant}

`KURA_TENANT_ID` 是永久的儲存體和對等身分，最初衍生自帳號的原始 handle。對於從未重新命名的帳號，它與目前的 handle 相符。 **帳號重新命名後保留其原始值**, 包括將取代節點或另一個節點新增至相同網格時。例如，將 `original` 至 `renamed` 會保留 `KURA_TENANT_ID=original` 在每個節點上。變更它會選擇不同的物件金鑰命名空間；重新命名帳號不會遷移已儲存的構件或對等身分。

啟用授權的節點也必須獲知新名稱，否則它會拒絕這兩個名稱的請求。在重新命名帳戶前，請先閱讀<.localized_link href="/guides/features/cache/self-hosting#authorize-requests">授權請求</.localized_link>。

將以下範例中的 `<permanent-kura-tenant>` 替換為永久租戶，而非新名稱。請複用現有正確設定之節點的租戶，或註冊時返回的 `tenant_id`。自架 Tuist 伺服器的管理員可以檢查帳戶的 `kura_tenant_id` 資料庫欄位。請勿從重新命名後帳戶的 URL 推斷此值。

使用有效的部署層級控制平面憑證時，註冊和對等探索會傳回 **409 Conflict** ，並帶有 `error: "tenant_mismatch"` 和 `expected_tenant_id` 如果節點提供與其永久租戶不同的目前或保留識別碼。它們不會註冊該節點，也不會靜默替換為不同的儲存身分。無效的憑證和未知的租戶仍會傳回 **401 Unauthorized** ，且不會揭露租戶。如果節點已經使用不同的租戶寫入資料，請在變更前檢閱其設定和儲存歷史記錄；錯誤回應不會執行儲存遷移。

## 客戶端如何連線到您的節點 {#routing}

設定快取 URL [上方](#cli-endpoint) ，讓開發人員機器和 CI 可以連線至您的節點。若要在儀表板中回報每個節點的位址和就緒狀態，請設定 `KURA_REGISTRATION_URL` 和 `KURA_ADVERTISED_HTTP_URL` 在節點上。

## 橋接設定 {#bridged-setup}

節點在啟動時註冊：它會在本機產生金鑰對（私鑰永遠不會離開您的基礎設施），傳送憑證簽署請求，並接收其簽署的憑證、帳號 CA 以及受管理網格的閘道位址。 **您不需要提供任何 TLS 材料**. 註冊會將其寫入掛載的磁碟區。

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

您需要提供：控制平面用戶端、兩個位址 (`KURA_NODE_URL`, `KURA_ADVERTISED_HTTP_URL`) 在您的網路上，以及兩個可寫入的空磁碟區。其他所有項目（金鑰對、憑證、帳號 CA 和受管理網格的位址）都會在啟動時自動佈建。

## 獨立設定 {#standalone-setup}

在沒有受管理區域的情況下，沒有 Tuist 發行的網格 CA，因此不適用註冊（註冊端點會傳回 `503 ca_unavailable`）。節點使用您的 Tuist 伺服器進行權杖驗證、儀表板註冊心跳和用量回報。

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

對於單一節點，請保持對等 TLS 未設定，並將 `KURA_PEERS` 設定為空字串。當 `KURA_PEERS` 未設定時，Kura 會從 `KURA_NODE_URL` 初始化靜態對等探索，並定期檢查該 URL 的 `/_internal/status` 端點。在停用對等 TLS 的情況下， `KURA_NODE_URL` 必須使用 `http://` 協定，即使節點可透過私有網路名稱存取亦然。

`KURA_CONTROL_PLANE_URL` 在此範例中不需要，因為授權和用量回報器皆使用 `KURA_AUTH_TUIST_URL` 作為 Tuist 基礎 URL。 `KURA_ADVERTISED_HTTP_URL` 識別儀表板中節點的用戶端位址。設定 `TUIST_CACHE_ENDPOINTS=https://kura.acme.internal` 在 Tuist 伺服器上，以便 CLI 使用該位址進行快取請求。

### 使用 Helm 的 Kubernetes {#standalone-helm}

如果你的自託管 Tuist 伺服器運行於 Kubernetes，請使用獨立的 Kura chart 安裝 Kura，並傳遞相同的控制平面設定至 `extraEnv`。Tuist 伺服器 chart 不會將此 Kura chart 作為子 chart 安裝。

首先，使用部署層級的 Kura 憑證設定 Tuist 伺服器 chart：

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

然後在同一個命名空間中使用相同的 Secret 安裝 Kura：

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

如果 Kura 運行在與 Tuist 伺服器不同的命名空間中，請建立或同步 `kura-control-plane` Secret 到這兩個命名空間中。

保持 `extension.enabled` 未設定，當使用映像檔中內建的 Tuist hook 時；該 chart 值用於從 ConfigMap 掛載自訂 hook。該 chart 會渲染 `KURA_NODE_URL`, `KURA_PEERS`、headless service、持久化設定與探針。使用 `replicaCount: 1`時，生成的 peer URL 是 pod 自身的穩定 DNS 名稱，因此它在叢集內保持可達，且不會產生上述的單節點警告。對於多個副本，chart 會從 StatefulSet DNS 生成 peer 清單；啟用 `peerTls` 並提供 TLS Secret，以便在內部 peer 平面上使用 mTLS。

若要運行多個獨立節點，請新增你的 **自己的 peer TLS** 掛載於 `/tls` (每個節點一個 CA 加上葉憑證和金鑰，共用 CA 以便節點相互信任)，切換 `KURA_NODE_URL` 至 `https://...:<KURA_INTERNAL_PORT>`，並新增 `KURA_PEERS`:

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

## 各拓撲的需求 {#requirements-summary}

| 你提供 | 橋接 | 獨立 |
|---|---|---|
| 控制平面用戶端 (`client_id` / `secret`) | 是 | 是 |
| `KURA_NODE_URL` | 是 | 是 |
| `KURA_ADVERTISED_HTTP_URL` | 是 | 用於儀表板註冊；路由是分開的 (請見下方) |
| 路由至 CLI | 自動 (註冊) | 依就緒註冊心跳自動處理 |
| 資料 + 暫存磁碟區 | 是 | 是 |
| `KURA_ENROLL_ON_BOOT` | 是 | 否 (會傳回 `ca_unavailable`) |
| Peer TLS (`/tls` CA + leaf) | 否，enrollment 會寫入 | 僅用於多節點網格 |
| `KURA_PEERS` (對等節點清單) | 否，enrollment 會初始化閘道 | 單一節點時為空；多個節點時填入對等節點 URL |

## 必要設定 {#required-config}

這些變數會設定每個節點，不受拓撲結構影響 (對等節點 TLS 為以下註明的例外情況)：

| 變數 | 說明 |
|---|---|
| `KURA_TENANT_ID` | 您帳號的永久 Kura 租戶。重新命名帳號後請保留其原始值；請參閱 [選擇永久租戶](#permanent-tenant). |
| `KURA_NODE_URL` | 此節點在您的網路上的對等節點 URL。 |
| `KURA_PEERS` | 靜態對等節點探索清單。單一獨立節點請設為空字串；多節點網格請設為可連線的對等節點 URL。 |
| `KURA_REGION` | 自由格式的區域標籤 (例如 `office`, `ci`). |
| `KURA_PORT` / `KURA_INTERNAL_PORT` | 快取連接埠 (HTTP 快取 API 與 REAPI gRPC 共同託管於同一個接聽器) 及網格對等節點連接埠 (`4000` / `7443`). |
| `KURA_DATA_DIR` / `KURA_TMP_DIR` | 磁碟上的構件儲存與暫存目錄。 |
| `KURA_INTERNAL_TLS_CA_CERT_PATH` / `KURA_INTERNAL_TLS_CERT_PATH` / `KURA_INTERNAL_TLS_KEY_PATH` | 對等節點 TLS 檔案。由 enrollment 寫入 (橋接模式) 或由您提供 (多節點獨立模式)。單一節點不需要此檔案；請省略並使用 `http://` `KURA_NODE_URL`. |
| `KURA_OTEL_SERVICE_NAME` / `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` | 遙測的服務名稱與環境標籤。 |

橋接節點需額外設定 `KURA_ENROLL_ON_BOOT`, `KURA_CONTROL_PLANE_URL`，以及控制平面客戶端憑證。 `KURA_REGISTRATION_URL` 和 `KURA_ADVERTISED_HTTP_URL` 註冊節點，使其顯示在 **快取** 頁面，並讓啟用 Kura 的 CLI 客戶端可以路由至該節點 (請參閱 [客戶端如何連線到您的節點](#routing)).

## 儲存與淘汰 {#storage}

節點會將構件儲存於 `KURA_DATA_DIR` 最多可達 CAS 儲存預算，您可以使用選填變數進行設定：

| 變數 | 說明 |
|---|---|
| `KURA_CAS_CAPACITY_BYTES` | 節點的 CAS 儲存預算 (以位元組為單位)。必須為正整數。若未設定，預算為儲存 `KURA_DATA_DIR`. |

無論是否設定，預算上限均為儲存 `KURA_DATA_DIR` 的檔案系統的 80%，確保輪替 (在淘汰最舊區段前寫入新區段) 不會填滿磁碟。預算會四捨五入至完整的 512 MiB 區段，最小為 2.5 GiB。節點會在啟動時記錄解析後的預算 (`resolved CAS segment ring limits`).

淘汰為自動執行。構件儲存於區段環中，一旦達到預算上限，最舊的區段即被淘汰。從較舊區段讀取的構件會被提升到目前的區段，因此經常使用的構件會被保留，淘汰行為接近最近最少使用 (LRU) 策略。

將 `KURA_DATA_DIR`  置於專用磁碟區。預設預算與上限均為檔案系統總容量的百分比，而非可用空間，因此同一檔案系統上的其他資料可能會佔用比預算假設更多的空間。

## 快取請求驗證 {#cache-auth}

預設情況下，節點會將其 HTTP 快取 API 開放給網路中任何能存取它的對象。若要要求呼叫者提供有效的 Tuist 權杖，確保只有經過驗證的組織成員才能進行讀寫，請將節點指向你的 Tuist 伺服器。上述的獨立部署方式即採用此設定。若未設定以下任何一個變數，節點會拒絕執行 `tuist clean --remote`，因為它無法識別請求者身分，且後續版本將無法啟動。如果你的網路已經控制了誰能存取該節點，且你希望保持開放，請設定 `KURA_AUTH_ENABLED=false` 並保持 `KURA_AUTH_TUIST_URL` 未設定。這樣任何能存取該節點的人都可以清理快取。

| 變數 | 值 |
|---|---|
| `KURA_AUTH_ENABLED` | `1` |
| `KURA_AUTH_TUIST_URL` | 你的 Tuist 伺服器 URL |

授權會重複使用你已設定的控制平面用戶端 (`KURA_CONTROL_PLANE_CLIENT_ID` / `KURA_CONTROL_PLANE_CLIENT_SECRET`) 來內省權杖，因此不需要額外的憑證。自行託管的節點會執行 **僅內省**: 它永遠不會保存對稱的 Guardian JWT 驗證器密鑰，該密鑰可以為任何租戶簽發權杖且從不共用，因此每個請求都會針對你的伺服器進行授權。無法連線到它的節點會拒絕請求而非提供服務，且沒有任何設定可以改變此行為。Tuist 託管的節點執行相同的授權；唯一的差別在於它們還保存驗證金鑰，這讓它們能僅憑權杖處理大多數請求。

## 網路連線 {#networking}

節點會建立 **出站** 連線，具體取決於你啟用的整合項目：

- 你的 Tuist 伺服器，用於權杖內省 (`KURA_AUTH_TUIST_URL`)、註冊心跳 (`KURA_REGISTRATION_URL`)、使用量 (`KURA_CONTROL_PLANE_URL` 或 `KURA_AUTH_TUIST_URL`)，以及橋接拓撲中的註冊，以及
- 在橋接拓撲中，還包括託管網狀網路的對等閘道，用於複製。

你的開發人員和 CI 會連線到節點的 `KURA_ADVERTISED_HTTP_URL` (對於多節點網狀網路，節點之間會透過對等連接埠互相連線)。這些位址只需要 **在你的網路內可達**. 不需要公開至網際網路。

## 運作方式 {#behavior}

- **橋接模式。** 啟動時，節點會進行註冊，拉取託管網狀網路的完整快取，並轉換為環狀架構中的服務成員。初始拉取僅發生一次，在廣域網路上可能需要一些時間，具體取決於你的快取大小。此後，節點上的寫入會持續傳播到託管網狀網路。在節點加入後，寫入託管網狀網路其他位置的新產物尚未持續傳播到該節點 (這是計畫中的增強功能)，因此請將加入時的拉取視為快照，而非即時鏡像。
- **獨立模式。** 節點在你的基礎架構上作為獨立的網狀網路執行。如果有的話，複製僅發生在你自己的節點之間。設定後，Tuist 的角色僅限於控制平面：儀表板可見性、快取端點廣播、使用量計量和權杖內省。它永遠不會佈建、升級、與你的節點建立對等連線，或深入存取你的節點。

## 驗證 {#verify}

```bash
curl --fail-with-body http://localhost:4000/ready   # 200 once the node has joined and is serving
curl --fail-with-body http://localhost:4000/up      # liveness + mesh membership
```

橋接節點會回報 `state: joining` 在拉取網狀網路時，並在 `state: serving` 完成同步後。你的節點也會出現在 **已註冊節點** 的帳戶 **快取** 頁面，一旦開始傳送註冊心跳。

若要驗證遠端快取，請執行 `tuist cache` 搭配未快取且可快取的目標，並在 Kura 日誌中確認上傳成功。僅憑零結束狀態並不能確認產物已儲存。

## 升級 {#upgrading}

```bash
docker compose pull
docker compose up -d
```

節點的設計支援跨一個版本差異並行執行，因此在多個節點上進行滾動升級是安全的。
