---
{
  "title": "自託管快取",
  "titleTemplate": ":title | 快取 | 指南 | Tuist",
  "description": "部署自託管快取節點並將其連線至 Tuist。"
}
---

# 自託管快取 {#self-hosted-cache}

自託管快取節點可讓你將建置產物與快取中繼資料保留在產生與消耗建置輸出的機器附近。當跨 CI、開發者辦公室、遠端工作站或區域運算叢集的快取延遲至關重要時，請使用它們。

目標是在各處實現低延遲快取，而不僅僅是在中央快取碰巧在附近的單一環境中。每個快取節點從本機磁碟提供讀寫服務，同時網格會在對等節點之間複製產物與中繼資料，以便其他位置能隨著時間推移受益於相同的快取。

> [!NOTE]
> Tuist 的自託管快取節點由 [Kura](https://github.com/tuist/tuist/tree/main/kura) 驅動，這是 Tuist 的分散式快取網格。Kura 是快取節點的資料平面：它提供快取讀寫服務、將本機狀態儲存在磁碟上，並將產物與中繼資料複製到對等節點。

## 自託管快取如何與 Tuist 整合 {#how-self-hosted-cache-fits-with-tuist}

Tuist 的託管快取使用 `https://<account>.cache.tuist.dev`。對於自託管 Tuist 伺服器，CLI 會從伺服器的 `TUIST_CACHE_ENDPOINTS` 設定擷取快取 URL。將其設定為主快取伺服器或負載平衡器的 URL。如果包含多個 URL，則會使用第一個。

對於連線至 **託管 Tuist 伺服器**, 的私人/自訂快取節點，請在開發者 shell 和 CI 中設定明確的端點：

```sh
export TUIST_CACHE_ENDPOINT=https://cache.example.com
```

此覆寫在兩種伺服器類型上均優先適用，且對自託管 Tuist 伺服器為選用。對於 Xcode 快駐程式，請在設定後重新執行 `tuist setup cache` ，以便 LaunchAgent 接收更新後的環境。

自行託管的 Tuist 伺服器從靜態設定取得端點。在 Tuist 託管的伺服器上，節點使用憑證進行驗證並註冊自身。決定節點 [授權請求](#authorize-requests)，並使用後續兩個章節之一進行部署，然後參閱 [將節點連線至 Tuist](#connect-nodes-to-tuist).

## 授權請求 {#authorize-requests}

`KURA_AUTH_TUIST_URL` 會告訴節點要針對哪個 Tuist 伺服器檢查權杖。下方的部署範例會設定此變數，因此公開連接埠上的快取請求需要您帳戶的有效 Tuist 權杖。

> [!WARNING]
> **未設定 `KURA_AUTH_TUIST_URL` 的節點是開放的。** 任何能夠存取其連接埠的人都可以讀取您的建置輸出並覆寫它們，這使他們能將自己的程式碼放入您的開發人員和 CI 的建置中。在自行託管的伺服器上，<.localized_link href="/guides/server/self-host/server#network-trusted-access">網路信任存取</.localized_link> 也允許網路上的任何人無需登入即可讀取和覆寫快取，但節點仍會拒絕無效的權杖和其他帳戶的請求。請僅在您信任的網路上使用這兩種方式。

您需要三個值：

- **Tuist 伺服器 URL：** `https://tuist.dev`，或您的自行託管伺服器的 URL。
- **客戶端 ID 與密鑰**, ，節點使用它來向該伺服器檢查權杖。在 Tuist 託管的伺服器上， [產生節點憑證](#generate-a-node-credential)。在自行託管的伺服器上，<.localized_link href="/guides/cache/self-host#control-plane-client">自行建立配對</.localized_link> 並同樣在伺服器上進行設定。
- **您帳戶的 [永久租用戶識別碼](#match-the-tenant-identifier).** 節點會拒絕任何其他帳戶的請求，因此在開啟授權的情況下，預設值 `default` 無法使用。

> [!WARNING]
> **重新命名帳戶可能會將所有人鎖定在已啟用授權的節點之外。** 在節點得知新名稱之前，它會拒絕使用舊名稱和新名稱的請求。請將 `KURA_TENANT_ID` 保持為原始值。您所 [註冊](#enroll-the-node-on-boot) 的節點會自行得知新名稱，但註冊需要儀表板中產生的憑證和 Tuist 管理的快取區域。如果沒有這些（這包括大多數自行託管的伺服器），請透過以下電子郵件與我們聯繫： [contact@tuist.dev](mailto:contact@tuist.dev) ，請在重新命名帳戶之前，或在為已重新命名的帳戶開啟授權之前優先與我們聯繫。

> [!IMPORTANT]
> `KURA_AUTH_TUIST_URL` 僅保護公開連接埠。對等連接埠（在這些範例中為 7443）從不檢查權杖，任何能夠存取它的人都可以讀取、寫入和刪除快取。僅允許您的其他節點存取它，或 [使用 mTLS 保護其安全](#build-a-cache-mesh).

若要為已使用租用戶 `default` 執行的節點開啟授權，您還必須變更其租用戶。產物會依租用戶儲存，因此節點將不再使用其已有的產物。在網格中，請變更每個節點：節點會互相複製產物，因此有人寫入開放節點的產物可能會到達其他節點。

如果您不信任的人能在快取開放時存取它，請停止所有節點，清空它們的所有資料磁碟區，然後再重新啟動它們。如果您在另一個節點仍在執行時清空某個節點，它會將舊的產物複製回來。如果您已註冊這些節點，Tuist 管理的節點也可能保留這些產物，因此請透過以下電子郵件與我們聯繫： [contact@tuist.dev](mailto:contact@tuist.dev) 優先。

如果您的網路已經控制誰可以存取節點，或者您正在執行本機試用，您可以保持節點開放：設定 `KURA_AUTH_ENABLED=false` 並保持 `KURA_AUTH_TUIST_URL` 未設定。任何能夠存取節點的人都可以讀取、覆寫和清理快取。

使用 Helm chart 時，請將 `auth.enabled` 保持為預設值，並在您的 values 檔案中設定該變數。僅設定 `auth.enabled: false` 並不會設定它：

```yaml
extraEnv:
  - name: KURA_AUTH_ENABLED
    value: "false"
```

> [!IMPORTANT]
> **在每個節點上設定這兩個變數之一。** 兩者皆未設定的節點仍會提供快取服務，但它會在每次啟動時記錄警告，並拒絕 `tuist clean --remote`，因為它無法分辨是誰在請求。後續版本在沒有其中一個變數的情況下將無法啟動。

## 在 Kubernetes 上部署 {#deploy-on-kubernetes}

Kura 透過 GitHub Container Registry 以 Helm chart 形式發佈。它將 Kura 部署為 `StatefulSet` ，包含持久性磁碟區、用於對等節點探索的無頭服務，以及用於 HTTP 和 gRPC 流量的常規服務。

將節點的憑證儲存在 Secret 中，然後在開啟授權的情況下安裝 chart：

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

同時設定 `auth.enabled` 和 `auth.tuistUrl`。如果只設定 URL，chart 會保持授權關閉。如果只設定 `auth.enabled`，節點將無法啟動。

對於同一叢集中的自託管 Tuist 伺服器，請設定其主快取端點：

```yaml
server:
  cacheEndpointUrl: "http://kura.kura.svc.cluster.local:4000"
```

這會設定 `TUIST_CACHE_ENDPOINTS` 在伺服器 Pod 中。請使用開發者機器和 CI 可存取的位址；上述的叢集本機服務名稱適用於在叢集內部執行的用戶端。

> [!IMPORTANT]
> 每個 Kura 節點必須擁有自己的 `KURA_DATA_DIR`。Kura 會在資料目錄上取得應用程式層級的寫入鎖定，並預期只有一個處理程序擁有它。在 Kubernetes 中，請為每個 Pod 使用一個持久性磁碟區。在 Kubernetes 外部，請勿將多個處理程序指向同一個掛載的目錄。

## 不使用 Kubernetes 部署 {#deploy-without-kubernetes}

Kura 也可以作為常規容器在 VM 或裸機主機上執行。在此模式下，你需要負責處理程序監督、持久性儲存、路由和對等節點探索。

至少，每個節點需要一個持久性資料目錄、一個暫存目錄、一個公開快取通訊埠（一個接聽器同時提供 HTTP 快取 API 和 REAPI gRPC）、一個內部對等節點 URL，以及靜態對等節點清單或探索機制：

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

在自託管 Tuist 伺服器上，設定開發者機器和 CI 可存取的主快取 URL：

```bash
TUIST_CACHE_ENDPOINTS=https://cache.example.com
```

## 將節點置於負載平衡器後方 {#load-balancers}

用戶端對每個快取端點 URL 同時使用 HTTP 和 gRPC：HTTP 用於健康檢查和 HTTP 快取 API，gRPC 用於模組快取和 Bazel 的遠端快取。用戶端與 Kura 之間的任何 Ingress、負載平衡器或 CDN 都必須在同一個主機名稱和通訊埠上轉發兩者。這適用於用戶端接收的每個端點，因為 CLI 會選擇回應最快的那一個。如果 gRPC 無法到達 Kura，CLI 會警告遠端模組快取無法使用，並僅使用本機模組快取。

將這些路徑前綴路由至 Kura，作為 HTTP/2 上的 gRPC，其他所有內容則作為 HTTP：

| 路徑前綴 | 使用方 |
| --- | --- |
| `/build.bazel.remote.execution.v2.` | 模組快取、Bazel |
| `/google.bytestream.` | 模組快取、Bazel |
| `/build.bazel.remote.asset.v1.` | Bazel |
| `/google.devtools.build.v1.` | Bazel 建置事件 |

Kura 接受純文字 HTTP/2 (h2c) 於 `KURA_PORT`，以及透過 TLS 的 HTTP/2 於 `KURA_HTTPS_PORT` 當 `KURA_PUBLIC_TLS_CERT_PATH` 與 `KURA_PUBLIC_TLS_KEY_PATH` 已設定。如果你的 Proxy 會跨請求重複使用上游連線（如 ingress-nginx 所做），請設定 `KURA_GATEWAY_GRPC_PORT` 並改為將 gRPC 流量傳送到該連接埠。它僅提供 gRPC 服務，因此 HTTP/1.1 和 gRPC 請求絕不會共用連線。

使用以下方式設定 gRPC 路由：

- 無請求主體大小限制。上傳會在單一請求中傳送一個檔案，最大可達 2 GiB。
- 關閉請求與回應緩衝。
- 讀取、傳送和閒置逾時至少為 300 秒。

Kura 不提供 gRPC 健康檢查服務。請透過 HTTP 在 `/ready`。如果你的負載平衡器需要 gRPC 健康檢查，請呼叫 `/build.bazel.remote.execution.v2.Capabilities/GetCapabilities` 並接受 gRPC 狀態碼 `0` 與 `16`。啟用授權的節點會以 `16` (`UNAUTHENTICATED`).

### ingress-nginx {#load-balancers-ingress-nginx}

使用 Helm chart 時，請將 HTTP ingress 保留在 `/` ，並為相同的主機新增 gRPC ingress。僅有 HTTP ingress 會宣告 TLS：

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

gRPC 目標群組需要 HTTPS 接聽器。在該接聽器上：

1. 將預設規則轉送至通訊協定版本為 `HTTP1` 於 `KURA_PORT`，並透過 HTTP 在 `/ready`.
2. 建立第二個通訊協定版本為 `gRPC`，使用通訊協定 `HTTP` 於 `KURA_GATEWAY_GRPC_PORT` （或 `KURA_PORT`），或通訊協定 `HTTPS` 於 `KURA_HTTPS_PORT`。請按照上述說明設定其健康檢查。
3. 新增轉送路徑模式 `/build.bazel.remote.execution.v2.*`, `/google.bytestream.*`, `/build.bazel.remote.asset.v1.*`，以及 `/google.devtools.build.v1.*` 至第二個目標群組的規則。
4. 將負載平衡器的閒置逾時提高至至少 300 秒。

### CDN {#load-balancers-cdns}

位於節點前方的 CDN 必須支援 gRPC，且不得在其防火牆規則中封鎖 gRPC 路徑。客戶端會將大型產物分割為最多 2 MiB 的區塊進行上傳，並由節點組裝，因此沒有請求需要大型主體或長時間上傳。模組快取和 Xcode 編譯快取會執行此操作，Bazel 在使用 `--experimental_remote_cache_chunking` （Bazel 8.7 及 9.1 或更新版本）建置時也會執行此操作。若沒有該旗標，Bazel 會在單一請求中上傳每個輸出，因此 CDN 也必須允許大型請求主體，以及上傳時間長達最慢連線上最大輸出所需的時間。如果你的 CDN 無法符合這些要求，請為客戶端提供一個繞過它的網域名稱，例如僅限 DNS 的記錄。

#### Cloudflare {#load-balancers-cloudflare}

模組快取可透過任何方案中的 Proxy Cloudflare 網域名稱運作。在區域中：

1. 在 **網路**, 開啟 **gRPC**.
2. 在 **SSL/TLS**, 將加密模式設定為 **Full** 或 **Full (strict)**. Cloudflare 會透過 443 連接埠連線至來源伺服器，因此來源伺服器必須在該處提供 TLS 服務，並透過 ALPN 提供 HTTP/2。
3. 請確保沒有 WAF 自訂規則或受管理規則封鎖上述列出的 gRPC 路徑。

如果來源伺服器在大約兩分鐘後仍未開始回應，Cloudflare 就會終止請求。若 Bazel 上傳未 `--experimental_remote_cache_chunking` 僅在其最後一個位元組到達時才會回應，因此在 Cloudflare 上，若此類上傳耗時超過該限制就會失敗。

## 將節點連線至 Tuist {#connect-nodes-to-tuist}

設定客戶端路由並向 Tuist 註冊節點，使其位址、就緒狀態和使用情況顯示在儀表板中。

在 **自行託管的 Tuist 伺服器**, 您可以使用 `TUIST_CACHE_ENDPOINTS`，如上方部署章節所示。CLI 會使用第一個設定的 URL。 `TUIST_CACHE_ENDPOINT` 可為個別客戶端覆寫該 URL。

在 **Tuist 託管的伺服器**, 設定 `TUIST_CACHE_ENDPOINT` 於開發者 shell 和 CI 中，將快取請求路由至您的節點。每個節點會使用您產生的憑證進行驗證，然後註冊其位址並向儀表板回報其就緒狀態。本節涵蓋節點註冊。

> [!IMPORTANT]
> **Enterprise 方案**
>
> 自行託管的快取節點僅提供於 Enterprise 方案。以下 **自行託管的伺服器** 章節僅在該方案的帳戶中顯示。

### 產生節點憑證 {#generate-a-node-credential}

在 Tuist 儀表板中，開啟您的帳戶，前往 **快取**, 並尋找 **自行託管的伺服器**. 選擇 **產生憑證** 以產生客戶端 ID 和密碼。

此憑證僅授權建立它的帳戶的流量。

密碼僅顯示一次，關閉對話框後即無法復原，因此請直接將其複製到節點讀取的密碼儲存區中。撤銷憑證會立即停止所有使用該憑證的節點進行驗證，因此請在撤銷服務中的憑證前先產生替代憑證。

### 在啟動時註冊節點 {#enroll-the-node-on-boot}

註冊是啟動節點的建議方式。設定 `KURA_ENROLL_ON_BOOT` 並為節點提供憑證及其專屬的對等 URL：

```bash
KURA_ENROLL_ON_BOOT=true
KURA_AUTH_TUIST_URL=https://tuist.dev
KURA_CONTROL_PLANE_URL=https://tuist.dev
KURA_CONTROL_PLANE_CLIENT_ID=<client ID>
KURA_CONTROL_PLANE_CLIENT_SECRET=<client secret>
KURA_NODE_URL=https://kura-1.internal:7443
```

將這些新增至節點的其他必要設定：其連接埠、區域、資料和暫存目錄，以及 `KURA_OTEL_*` 變數。保持 `KURA_PEERS` 未設定，因為 `http://` 對等 URL 會阻止已註冊的節點啟動。同樣保持 `KURA_TENANT_ID` 未設定，或將其設定為永久租用戶：註冊不會取代您設定的值。

若要註冊節點，請將其作為容器執行。Helm chart 沒有註冊的設定，且其預設的 `http://` 對等 URL 會阻止已註冊的節點啟動。

節點在本機產生其金鑰對，因此私鑰永遠不會離開節點，並接收已簽名的對等憑證、帳戶 CA、其租用戶識別碼和對等清單。這就是您否則需要手動設定的所有內容：已註冊的節點不需要 `KURA_TENANT_ID`、`KURA_PEERS`，也不需要對等 TLS 設定。它確實需要 `KURA_AUTH_TUIST_URL`：註冊不會開啟 [授權](#authorize-requests).

保持 `KURA_INTERNAL_TLS_*` 未設定：註冊會將憑證材料寫入 `tls` 目錄，位於 `KURA_DATA_DIR`。僅在您自行提供憑證而非進行註冊時，才自行設定這些路徑，如 [建置快取網格](#build-a-cache-mesh).

首次加入帳戶網格的節點，在成為環圈的服務成員之前，會先提取帳戶的現有快取。請為整個快取配置適當的資料磁碟區大小，並預期首次加入在廣域網路上會花費一些時間。節點會回報 `joining` 直到追上進度，然後 `serving`.

### 公開端點 {#advertise-the-endpoint}

註冊會加入網格。註冊程序會向 Tuist 回報節點面向用戶端的位址及就緒狀態。設定註冊變數：

```bash
KURA_REGISTRATION_URL=https://tuist.dev/_internal/kura/mesh/registrations
KURA_ADVERTISED_HTTP_URL=https://kura-1.example.com:4443
```

節點每 60 秒發送一次心跳，租期為 180 秒。當租期到期時，Tuist 會視為其註冊不可用。Tuist 永遠不會主動呼叫節點，因此它只需要讓您的用戶端可以連線，而不需要從網際網路可達。

### 驗證節點正在提供服務 {#verify-the-node-is-serving}

回到 **快取** 儀表板中，節點會顯示在 **已註冊節點** ，包含其端點、區域、狀態及最後一次心跳。從未顯示的節點表示無法連線至註冊端點或授權失敗。顯示後又消失的節點表示已停止發送心跳或停止回報自身為就緒狀態。

### 使用帳戶的永久租用戶識別碼 {#match-the-tenant-identifier}

`KURA_TENANT_ID` 是帳號的永久快取身分。對於從未重新命名的帳號，它等於小寫的帳號名稱。重新命名後，請在每個節點（包含替換節點）上保留原始值：更改它會選擇不同的儲存命名空間，而重新命名帳號不會遷移已儲存的建置產物。請重複使用已授權請求之節點的 tenant，或 enrollment 傳回的 `tenant_id`，而不是從帳號目前的 URL 推斷。在自架伺服器上，你也可以讀取帳號的 `kura_tenant_id` 資料庫欄位。請勿從開放節點複製 `default`。

控制平面會將心跳中的租用戶與從憑證解析出的帳戶進行比對，若不相符則以 `409 tenant_mismatch`, 因此具有錯誤值的節點會成功驗證，但仍然永遠不會註冊。

> [!IMPORTANT]
> Helm chart 預設將其設為 `default`。在註冊節點前，請將其替換為帳號的 tenant 識別碼。執行 enrollment 的容器可以將其留空，因為 enrollment 會提供該值。

未執行 enrollment 的節點需要 `KURA_TENANT_ID`，缺少它將無法啟動。如果變數已設定但為空，則會停用註冊：儀表板中不會顯示任何內容，也不會回報錯誤。如果節點運作正常但未出現在 **已註冊節點**, ，請先檢查此變數。

### 選擇您的用戶端可存取的公開 URL {#choose-an-advertised-url}

為 `KURA_ADVERTISED_HTTP_URL` 以及在 Tuist 伺服器或 CLI 上設定的快取 URL 使用用戶端可存取的位址。

當所有設定使用該名稱的用戶端都能解析並存取該主機名稱時，使用僅限內部的主機名稱是合適的。對於位於不同網路的用戶端，請使用共用的可存取位址，或為每個環境設定一個可存取的快取節點。

## 建置快取網格 {#build-a-cache-mesh}

快取網格讓您可以將快取容量部署在需要它的運算資源附近。公司可能會在其主要 CI 執行器附近運行一個節點、在歐洲開發人員附近運行另一個節點，以及在美國辦公室或區域建置叢集附近運行第三個節點。每個位置都會向最接近的節點進行讀寫，而 Kura 會在背景同步構件與中繼資料，讓其他位置後續的建置能夠重複使用相同的輸出。

網格只有在節點能夠透過 Kura 的內部對等連接埠互相連線時才能運作。該對等通訊層與 Tuist 用戶端使用的公開快取端點是分開的。Kura 使用它來檢查成員資格、回填新加入的節點，並在本地寫入被接受後複製產物。

我們強烈建議使用 [mTLS](https://en.wikipedia.org/wiki/Mutual_authentication) 當節點跨區域、雲端、VPC、辦公室或任何不完全屬於快取部署私有的網路進行通訊時。啟用 mTLS 後，Kura 只會將內部複製端點提供給出示由設定之 CA 簽署憑證的對等節點。對等憑證必須涵蓋節點用來互相呼叫的 DNS 名稱，且對等 URL 必須使用 `https://` 在內部連接埠上。

> [!NOTE]
> 向 Tuist 託管控制平面註冊的節點會在註冊期間接收其對等憑證和帳戶 CA，因此以下手動步驟適用於未註冊的網格。

例如，這會產生一個私有 CA 和一個對等憑證，可由小型網格中的每個節點掛接。將 DNS 名稱替換為節點在 `KURA_NODE_URL` 與 `KURA_PEERS`.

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

### 節點間的同步 {#catch-up-between-nodes}

加入或重新加入網格的節點 **會回填**: 它會以最新到最舊的順序遍歷每個對等節點的項目並拉取缺少的部分，而即時複製則涵蓋對等節點在視野內時所做的寫入。回填作業會從對等節點的最新項目往回追溯，直到節點的區段環邊界與上次完成的作業中較舊者為止，因此可以保證節點持有最近的資料，但不一定是全部資料。 `KURA_BACKFILL_MARGIN_PERCENT` 設定邊界向後延伸的距離。

在執行網格之前，有兩個後果值得了解：

- 節點會回報 `/ready` 一旦其區段環 `KURA_BACKFILL_READY_RING_PERCENT` 已滿 **或** 其首次回填週期穩定後，就緒狀態便會在程序生命週期的剩餘時間內保持。後續的對等節點震盪永遠不會將提供服務的節點移出輪替。
- 當對等節點長時間無法連線時，週期也會穩定。因此，唯一對等節點離線的節點會在幾乎或根本沒有資料的情況下變成就緒狀態。它會回應未命中而非錯誤。 `/status/rollout` 回報 `backfill_initial_cycle` (`pending`, `complete` 或 `degraded`) 如果你想根據差異來控制發佈。

**跨回填變更升級網格。** 回填功能推出前的 Kura 版本透過不同且現已移除的對等通訊協定進行同步。請將每個節點滾動更新至執行回填的版本 **在** 你採用僅支援回填的版本之前。使用這兩種通訊協定的節點無法互相同步：熱節點會繼續從其磁碟區提供服務，但會停止縮小差距，而在該期間從空白磁碟區啟動的節點永遠不會變成就緒狀態。Chart 會設定 `KURA_BACKFILL_ENABLED=true` 為你處理，因此優先升級 Chart 可以涵蓋此情況。單一的 `helm upgrade` 同時移動 Chart 和映像檔的操作則無法做到。

除了 mTLS 之外，請使用網路層級的限制。在 Kubernetes 中，將 Kura 作為 `StatefulSet` 執行，每個 Pod 配備一個持久磁碟區和一個用於對等節點探索的無頭服務，然後僅允許屬於相同快取部署的 Pod 之間使用內部對等連接埠，例如使用 `NetworkPolicy`。在 Kubernetes 之外，為每個節點提供穩定的 DNS 名稱或 IP 位址，使用其他節點的內部 URL 播種網格，並使用防火牆規則或安全群組，以便僅快取節點可以存取對等連接埠。公開快取流量應透過公開的 HTTP 或 gRPC 端點進入，而不是透過內部對等通訊層。

## 設定 {#configuration}

Helm Chart 會從 `values.yaml`轉譯常見的執行階段設定。如果你在沒有 Kubernetes 的情況下執行 Kura，請直接在程序上設定相同的變數。Chart 未直接對應的變數可以透過 `extraEnv` 或 `extraEnvFrom`.

| 環境變數 | 說明 | 必填 | 預設值 | Helm 值 |
| --- | --- | --- | --- | --- |
| `KURA_PORT` | 公開快取連接埠。單一監聽器提供 HTTP 快取 API、健康檢查端點，以及 Bazel/Buck2 REAPI gRPC (h2c) 服務。 | 是 | 無預設值 | `service.httpPort` |
| `KURA_INTERNAL_PORT` | Kura 對等節點使用的內部 HTTP 或 mTLS 連接埠。 | 是 | 無預設值 | `peerTls.internalPort` |
| `KURA_TENANT_ID` | 節點的預設租用戶識別碼。 | 是 | 無預設值 | `config.tenantId` |
| `KURA_REGION` | 用於指標和複製狀態的區域標籤。 | 是 | 無預設值 | `config.region` |
| `KURA_TMP_DIR` | 用於暫存請求主體和多部分組裝的暫存目錄。 | 是 | 無預設值 | 固定為 `/var/cache/kura/tmp` |
| `KURA_TMP_DIR_MAX_BYTES` | 允許進入 `KURA_TMP_DIR` 在請求收到背壓之前。 | 否 | `8589934592` | `config.tmpDirMaxBytes` |
| `KURA_DATA_DIR` | 用於中繼資料狀態和區段檔案的持久化目錄。 | 是 | 無預設值 | 固定為 `/var/cache/kura` |
| `KURA_NODE_URL` | 其他對等節點用來連線到此節點的標準內部 URL。 | 是 | 無預設值 | 衍生自 Pod DNS 名稱與 `peerTls.internalPort` |
| `KURA_PEERS` | 在探索收斂前使用的種子對等節點清單。 | 否 | `KURA_NODE_URL` | 衍生自 StatefulSet 副本 |
| `KURA_DISCOVERY_DNS_NAME` | 用於自動對等節點探索的 DNS 名稱。 | 否 | 已停用 | 透過 `config.discovery.enabled` |
| `KURA_INTERNAL_TLS_CA_CERT_PATH` | 用於驗證對等節點 mTLS 的 CA 憑證。 | 否 | 停用，或於 `KURA_DATA_DIR` 節點註冊時 | `peerTls.enabled` 與 `peerTls.caCertFileName` |
| `KURA_INTERNAL_TLS_CERT_PATH` | 內部對等 mTLS 監聽器使用的憑證。 | 否 | 停用，或於 `KURA_DATA_DIR` 節點註冊時 | `peerTls.enabled` 與 `peerTls.certFileName` |
| `KURA_INTERNAL_TLS_KEY_PATH` | 內部對等 mTLS 監聽器使用的私鑰。 | 否 | 停用，或於 `KURA_DATA_DIR` 節點註冊時 | `peerTls.enabled` 與 `peerTls.keyFileName` |
| `KURA_PUBLIC_TLS_CERT_PATH` | 用於在共同託管的 HTTPS 監聽器上終止 TLS 的憑證 (`KURA_HTTPS_PORT`). | 否 | 已停用 | `extraEnv` |
| `KURA_PUBLIC_TLS_KEY_PATH` | 配對的私鑰 `KURA_PUBLIC_TLS_CERT_PATH`. | 否 | 已停用 | `extraEnv` |
| `KURA_HTTPS_PORT` | 提供相同共同託管 HTTP + gRPC 介面的 TLS 連接埠 (ALPN 協商)。僅在設定公開 TLS 路徑時繫結。 | 否 | `4443` | `extraEnv` |
| `KURA_GATEWAY_GRPC_PORT` | 僅提供 gRPC API 的純文字 HTTP/2 連接埠，適用於重複使用上游連線的代理伺服器。請參閱 [將節點置於負載平衡器後方](#load-balancers). | 否 | 已停用 | `service.gatewayGrpcPort` |
| `KURA_FILE_DESCRIPTOR_POOL_SIZE` | 請求與背景 I/O 的檔案描述子配額。 | 否 | 自動推導 | `config.fileDescriptors.poolSize` |
| `KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS` | 請求在 FD 背壓導致簽出失敗前可等待的時間。 | 否 | `5000` | `config.fileDescriptors.acquireTimeoutMs` |
| `KURA_SEGMENT_HANDLE_CACHE_SIZE` | 固定區段讀取控制代碼的最大數量。 | 否 | 自動推導 | `config.fileDescriptors.segmentHandleCacheSize` |
| `KURA_DRAIN_COMPLETION_TIMEOUT_MS` | 關閉期間，處理中 HTTP 和 gRPC 工作的寬限期。 | 否 | `240000` | `config.shutdown.drainCompletionTimeoutMs` |
| `KURA_MEMORY_SOFT_LIMIT_BYTES` | Kura 開始減少選擇性記憶體使用的軟性記憶體水位。 | 否 | 自動推導 | `config.memory.softLimitBytes` |
| `KURA_MEMORY_HARD_LIMIT_BYTES` | Kura 暫停複製並修剪熱快取的硬性記憶體水位。 | 否 | 自動推導 | `config.memory.hardLimitBytes` |
| `KURA_MANIFEST_CACHE_MAX_BYTES` | 記憶體中資訊清單快取的最大大小。 | 否 | 自動推導 | `config.memory.manifestCacheMaxBytes` |
| `KURA_MAX_KEYVALUE_BYTES` | 每個請求的鍵值負載最大大小 | 否 | `1048576` | `config.memory.maxKeyvalueBytes` |
| `KURA_METADATA_STORE_MAX_OPEN_FILES` | 保留給中繼資料儲存區的檔案描述子配額 | 否 | 自動推導 | `config.metadataStore.maxOpenFiles` |
| `KURA_METADATA_STORE_MAX_BACKGROUND_JOBS` | 中繼資料儲存區的背景刷新與壓縮並行度 | 否 | 自動推導 | `config.metadataStore.maxBackgroundJobs` |
| `KURA_METADATA_STORE_READ_CACHE_BYTES` | 中繼資料儲存區讀取快取的容量 | 否 | 自動推導 | `extraEnv` |
| `KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES` | 保留給中繼資料寫入緩衝的總記憶體配額 | 否 | 自動推導 | `extraEnv` |
| `KURA_METADATA_STORE_WRITE_BUFFER_BYTES` | 刷新前每個中繼資料寫入緩衝區的大小 | 否 | 自動推導 | `extraEnv` |
| `KURA_METADATA_STORE_MAX_WRITE_BUFFERS` | 保留在記憶體中的中繼資料寫入緩衝區最大數量 | 否 | 自動推導 | `extraEnv` |
| `KURA_MULTIPART_UPLOAD_TTL_MS` | 進行中的分段上傳在過期前可停留的最長時間 | 否 | `86400000` | `extraEnv` |
| `KURA_MULTIPART_JANITOR_INTERVAL_MS` | Kura 掃描過期分段上傳的頻率 | 否 | `600000` | `extraEnv` |
| `KURA_BACKFILL_MARGIN_PERCENT` | 按時間排序的區段環中從最新開始計算的比例，用於限制回填作業向後回溯的範圍 | 否 | `40` | `config.backfill.marginPercent` |
| `KURA_BACKFILL_READY_RING_PERCENT` | 仍在執行首次回填週期的節點報告就緒時的區段環滿載率 | 否 | 一半 `KURA_BACKFILL_MARGIN_PERCENT` | `config.backfill.readyRingPercent` |
| `KURA_BACKFILL_BATCH_BYTES` | 單個回填主體批次的組合位元組閾值，以及超過此大小時將單獨獲取項目的大小 | 否 | `33554432` | `config.backfill.batchBytes` |
| `KURA_TOKIO_WORKER_THREADS` | Tokio 工作執行緒數量 | 否 | 自動推導 | `extraEnv` |
| `KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | OTLP 追蹤端點。留空以停用追蹤 | 否 | 已停用 | `config.telemetry.otlpTracesEndpoint` |
| `KURA_OTEL_SERVICE_NAME` | OpenTelemetry 服務名稱 | 是 | 無預設值 | Helm 中的 Pod 名稱 |
| `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` | OpenTelemetry 部署環境。 | 是 | 無預設值 | `config.telemetry.deploymentEnvironment` |
| `KURA_SENTRY_DSN` | 用於 panic 和錯誤回報的 Sentry DSN。 | 否 | 已停用 | `extraEnv` 或 `extraEnvFrom` |
| `KURA_NODE_COUNTRY` | 節點所在資料中心的 ISO 3166-1 alpha-2 國家代碼，會標記在匯出的追蹤記錄中，格式為 `geo.country.iso_code`. | 否 | 衍生自 `KURA_REGION` 當其前綴為國家代碼時 | `extraEnv` |
| `KURA_NODE_SUBDIVISION` | 該資料中心的 ISO 3166-2 行政區劃（例如： `US-CA`），標記為 `geo.region.iso_code`. | 否 | 未設定 | `extraEnv` |
| `KURA_AUTH_ENABLED` | 要求呼叫者提供有效的 Tuist token。設定 `KURA_AUTH_TUIST_URL` 即可啟用授權，將其設為 `false` 並不會關閉授權 - 請取消設定 URL 以在無授權的情況下執行節點。在未設定 URL 的情況下，`false` 會刻意讓節點保持開放，不會顯示啟動警告，並允許任何能存取它的人清理快取。 | 否 | 已停用 | `auth.enabled`，或 `false` 的 `extraEnv` |
| `KURA_AUTH_TUIST_URL` | 節點進行授權驗證的 Tuist 伺服器。可單獨啟用授權。 | 啟用授權時為必填 | 無預設值 | `auth.tuistUrl` |
| `KURA_AUTH_TUIST_CONNECT_TIMEOUT_MS` | 呼叫該伺服器的連線逾時時間。 | 否 | `500` | `extraEnv` |
| `KURA_AUTH_TUIST_REQUEST_TIMEOUT_MS` | 呼叫該伺服器的請求逾時時間。 | 否 | `1500` | `extraEnv` |
| `KURA_AUTH_JWT_SECRET` | 節點可自行讀取 token 的共用密鑰，可省略往返請求。它同時具備簽章與驗證功能，因此請僅在節點與伺服器屬於相同信任邊界時使用。自行託管的節點通常會保持未設定。 | 否 | 已停用 | `extraEnv` 或 `extraEnvFrom` |
| `KURA_AUTH_JWT_PUBLIC_KEY` | 伺服器用於簽章快取 token 的金鑰對公鑰，格式為一個或多個串接的 PEM 區塊。可讀取這些 token 但無法簽發，這正是可從網際網路存取的節點應持有的內容。與以下選項互斥： `KURA_AUTH_JWT_SECRET`. | 否 | 已停用 | `extraEnvFrom` |
| `KURA_AUTH_JWT_ALGORITHM` | 該金鑰的演算法： `HS256`, `HS384` 或 `HS512` 使用密鑰， `ES256` 使用公鑰。 | 否 | `HS256` 使用密鑰， `ES256` 使用公鑰 | `extraEnv` |
| `KURA_AUTH_JWT_ISSUER` | 權杖必須包含的發行者。 | 否 | 未勾選 | `extraEnv` |
| `KURA_AUTH_JWT_AUDIENCES` | 權杖必須包含的受眾，以逗號分隔。 | 否 | 未勾選 | `extraEnv` |
| `KURA_AUTH_CACHE_MAX_ENTRIES` | 驗證與授權快取中各自保留的最大項目數。 | 否 | `100000` | `extraEnv` |
| `KURA_ENROLL_ON_BOOT` | 每次啟動時向控制平面註冊節點，佈建其對等憑證並提供 `KURA_TENANT_ID` 與 `KURA_PEERS`. | 否 | 已停用 | chart 不支援 |
| `KURA_CONTROL_PLANE_URL` | 節點註冊的 Tuist 伺服器。 | 註冊時必填 | 無預設值 | `extraEnv` |
| `KURA_CONTROL_PLANE_CLIENT_ID` | 在儀表板中產生的節點憑證之客戶端 ID。 | 授權、enrollment 或註冊時為必填 | 無預設值 | `extraEnv` 或 `extraEnvFrom` |
| `KURA_CONTROL_PLANE_CLIENT_SECRET` | 配對的客戶端密鑰，搭配 `KURA_CONTROL_PLANE_CLIENT_ID`. | 授權、enrollment 或註冊時為必填 | 無預設值 | `extraEnv` 或 `extraEnvFrom` |
| `KURA_REGISTRATION_URL` | 節點發布註冊心跳的絕對 URL，用於宣告其面向客戶端的端點。 | 登記時必填 | 無預設值 | `extraEnv` |
| `KURA_ADVERTISED_HTTP_URL` | 控制平面提供給客戶端的快取 URL。帳戶下的所有客戶端都必須能夠存取。 | 登記時必填 | 無預設值 | `extraEnv` |
| `KURA_REGISTRATION_INTERVAL_MS` | 註冊心跳頻率。租約寬限期涵蓋數次錯過的心跳，因此單次遺漏心跳不會導致端點被移除。 | 否 | `60000` | `extraEnv` |

若啟用內部對等 mTLS，請設定 `KURA_INTERNAL_TLS_CA_CERT_PATH`, `KURA_INTERNAL_TLS_CERT_PATH`，以及 `KURA_INTERNAL_TLS_KEY_PATH` 一起。 `KURA_NODE_URL` 且其中的每個值 `KURA_PEERS` 則必須使用 `https://` 搭配內部對等連接埠。
