---
{
  "title": "自架快取",
  "titleTemplate": ":title | 快取 | 指南 | Tuist",
  "description": "部署自架快取節點並連接至 Tuist。"
}
---

# 自架快取 {#self-hosted-cache}

自架快取節點可以將建構產物同快取元數據保留喺產生同消耗建構輸出嘅機器附近。當跨 CI、開發者辦公室、遠端工作站或區域運算叢集嘅快取延遲影響效率時，建議使用。

目標係喺每個地方都實現低延遲快取，而唔係僅限於中央快取碰巧喺附近嘅單一環境。每個快取節點從本地磁碟提供讀寫服務，同時網格會喺對等節點之間複製產物同元數據，令其他位置隨時間推移都能受惠於同一個快取。

> [!NOTE]
> Tuist 嘅自架快取節點由 [Kura](https://github.com/tuist/tuist/tree/main/kura)，Tuist 嘅去中心化快取網格。Kura 係快取節點嘅數據平面：佢提供快取讀寫服務、將本地狀態儲存喺磁碟，並將產物同元數據複製到對等節點。

## 自架快取點樣配合 Tuist 使用 {#how-self-hosted-cache-fits-with-tuist}

Tuist 嘅託管快取使用 `https://<account>.cache.tuist.dev`。使用自架 Tuist 伺服器時，CLI 會從伺服器嘅 `TUIST_CACHE_ENDPOINTS` 設定取得快取 URL。將其設定為主快取伺服器或負載均衡器嘅 URL。如果包含多個 URL，則會使用第一個。

對於連接至 **Tuist 託管伺服器**, 嘅私有/自訂快取節點，請喺開發者 shell 同 CI 中設定明確端點：

```sh
export TUIST_CACHE_ENDPOINT=https://cache.example.com
```

此覆蓋設定喺兩種伺服器類型上均優先，並且對於自架 Tuist 伺服器係可選嘅。對於 Xcode 快取守護程式，請喺設定後重新執行 `tuist setup cache` ，令 LaunchAgent 接收更新後嘅環境。

自託管 Tuist 伺服器從靜態設定取得端點。喺 Tuist 託管嘅伺服器上，節點會用憑證驗證身份並自行註冊。決定節點 [驗證請求](#authorize-requests)，然後用之後其中一個章節部署，再睇 [將節點連接至 Tuist](#connect-nodes-to-tuist).

## 驗證請求 {#authorize-requests}

`KURA_AUTH_TUIST_URL` 會話俾節點知要對邊個 Tuist 伺服器驗證 token。下面嘅部署範例都有設定呢個變數，所以公開端口嘅快取請求需要一個屬於你帳戶嘅有效 Tuist token。

> [!WARNING]
> **冇設定 `KURA_AUTH_TUIST_URL` 嘅節點係完全開放嘅。** 任何能夠連接佢端口嘅人都可以讀取你嘅建構輸出並覆寫，等佢哋可以將自己嘅程式碼放入你開發者同 CI 嘅建構入面。喺自託管伺服器上，<.localized_link href="/guides/server/self-host/server#network-trusted-access">網絡信任存取</.localized_link> 都會容許網絡上任何人唔使登入就讀取同覆寫快取，不過節點仍然會拒絕無效嘅 token 同其他帳戶嘅請求。請只喺你信任嘅網絡上使用呢兩種模式。

你需要三個值：

- **Tuist 伺服器 URL：** `https://tuist.dev`，或者你自託管伺服器嘅 URL。
- **客戶端 ID 同 secret**, ，節點用佢嚟同該伺服器驗證 token。喺 Tuist 託管嘅伺服器上， [產生節點憑證](#generate-a-node-credential)。喺自託管伺服器上，<.localized_link href="/guides/cache/self-host#control-plane-client">自行建立配對</.localized_link> 並喺伺服器上設定。
- **你帳戶嘅 [永久租戶識別碼](#match-the-tenant-identifier).** 節點會拒絕任何其他帳戶嘅請求，所以預設值 `default` 喺開啟驗證時唔得。

> [!WARNING]
> **重新命名帳戶可能會令所有人無法存取已開啟驗證嘅節點。** 喺節點學識新名稱之前，佢會拒絕舊名稱同新名稱嘅請求。保持 `KURA_TENANT_ID` 為原本嘅值。如果你 [註冊咗](#enroll-the-node-on-boot) 嘅節點會自動學識新名稱，但註冊需要喺儀表板產生嘅憑證同 Tuist 管理嘅快取區域。如果冇呢啲條件（包括大部分自託管伺服器），請聯絡我哋： [contact@tuist.dev](mailto:contact@tuist.dev) ，喺你重新命名帳戶之前，或者喺你為已經重新命名嘅帳戶開啟驗證之前。

> [!IMPORTANT]
> `KURA_AUTH_TUIST_URL` 只係保護公開端口。對等端口（呢啲範例入面係 7443）永遠唔會驗證 token，任何能夠連接佢嘅人都可以讀取、寫入同刪除快取。只容許你嘅其他節點連接，或者 [用 mTLS 保護佢](#build-a-cache-mesh).

要為已經以 `default` 租戶運行嘅節點開啟驗證，你都要更改佢嘅租戶。構件係按租戶儲存嘅，所以節點唔會再用佢已經有嘅構件。喺網狀架構入面，要更改每個節點：節點會互相複製構件，所以有人寫入開放節點嘅構件可能會傳俾其他節點。

如果你唔信任嘅人喺快取開放時能夠連接，請停止所有節點，清空佢哋所有嘅數據卷，然後先至重新啟動。如果你喺另一個節點仲運行緊嘅時候清空某個節點，佢會將舊嘅構件複製返嚟。如果你註冊咗啲節點，Tuist 管理嘅節點都可能儲存咗嗰啲構件，所以請先聯絡我哋： [contact@tuist.dev](mailto:contact@tuist.dev) 。

如果你嘅網絡已經控制到邊個可以連接節點，或者你係做緊本地測試，你可以保持節點開放：設定 `KURA_AUTH_ENABLED=false` 並留空 `KURA_AUTH_TUIST_URL`。咁樣任何能夠連接節點嘅人都可以讀取、覆寫同清理快取。

使用 Helm chart 時，保持 `auth.enabled` 為預設值，並喺你嘅 values 檔案入面設定變數。淨係設定 `auth.enabled: false` 並唔足夠：

```yaml
extraEnv:
  - name: KURA_AUTH_ENABLED
    value: "false"
```

> [!IMPORTANT]
> **喺每個節點上設定其中一個變數。** 兩個都冇設定嘅節點仍然會提供快取服務，但佢每次啟動都會記錄警告並拒絕 `tuist clean --remote`，因為佢分唔到邊個喺度請求。之後嘅版本如果冇設定其中一個就唔會啟動。

## 喺 Kubernetes 上部署 {#deploy-on-kubernetes}

Kura 透過 GitHub Container Registry 以 Helm chart 形式發佈。佢將 Kura 部署為 `StatefulSet` ，配備持久化儲存卷、用於對等節點發現嘅無頭服務，以及用於 HTTP 同 gRPC 流量嘅一般服務。

將節點嘅憑證儲存喺 Secret 入面，然後安裝開啟咗驗證嘅 chart：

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

一齊設定 `auth.enabled` 同 `auth.tuistUrl`。如果淨係有 URL，chart 會保持驗證關閉。如果淨係有 `auth.enabled`，節點就唔會啟動。

對於同一叢集中嘅自架 Tuist 伺服器，請設定其主快取端點：

```yaml
server:
  cacheEndpointUrl: "http://kura.kura.svc.cluster.local:4000"
```

這會設定 `TUIST_CACHE_ENDPOINTS` 喺伺服器 pod 中嘅值。請使用開發者機器同 CI 可以訪問嘅位址；上述叢集本地服務名稱適用於喺叢集內部運行嘅客戶端。

> [!IMPORTANT]
> 每個 Kura 節點必須擁有自己嘅 `KURA_DATA_DIR`。Kura 會對數據目錄施加應用層級嘅寫入鎖，並期望只有一個進程擁有佢。喺 Kubernetes 中，每個 pod 使用一個持久化儲存卷。喺 Kubernetes 之外，唔好將多個進程指向同一個掛載目錄。

## 喺 Kubernetes 外部署 {#deploy-without-kubernetes}

Kura 亦可以喺 VM 或裸機主機上作為常規容器運行。喺此模式下，你需要負責進程監督、持久化儲存、路由同對等節點發現。

最少情況下，每個節點需要一個持久化數據目錄、一個臨時目錄、一個公共快取端口（一個監聽器同時服務 HTTP 快取 API 同 REAPI gRPC）、一個內部對等節點 URL，以及靜態對等節點列表或發現機制：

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

喺自架 Tuist 伺服器上，設定開發者機器同 CI 可以訪問嘅主快取 URL：

```bash
TUIST_CACHE_ENDPOINTS=https://cache.example.com
```

## 將節點置於負載均衡器之後 {#load-balancers}

客戶端對每個快取端點 URL 同時使用 HTTP 同 gRPC：HTTP 用於健康檢查同 HTTP 快取 API，gRPC 用於模組快取同 Bazel 嘅遠端快取。客戶端同 Kura 之間嘅任何 Ingress、負載均衡器或 CDN 必須喺同一主機名同端口轉發兩者。這適用於客戶端接收嘅每個端點，因為 CLI 會選擇響應最快嘅一個。如果 gRPC 無法到達 Kura，CLI 會警告遠端模組快取唔可用，並僅使用本地模組快取。

將呢啲路徑前綴作為 gRPC over HTTP/2 路由到 Kura，其他所有內容作為 HTTP：

| 路徑前綴 | 使用方 |
| --- | --- |
| `/build.bazel.remote.execution.v2.` | 模組快取、Bazel |
| `/google.bytestream.` | 模組快取、Bazel |
| `/build.bazel.remote.asset.v1.` | Bazel |
| `/google.devtools.build.v1.` | Bazel 建置事件 |

Kura 接受明文 HTTP/2 (h2c) 於 `KURA_PORT`，以及 TLS 加密嘅 HTTP/2 於 `KURA_HTTPS_PORT` 當 `KURA_PUBLIC_TLS_CERT_PATH` 及 `KURA_PUBLIC_TLS_KEY_PATH` 設定好之後。如果你嘅 proxy 好似 ingress-nginx 咁跨請求重用上游連線，請設定 `KURA_GATEWAY_GRPC_PORT` 並改為將 gRPC 流量傳送到該連接埠。佢只服務 gRPC，所以 HTTP/1.1 同 gRPC 請求永遠唔會共用連線。

使用以下方式設定 gRPC 路由：

- 無請求主體大小限制。上傳會喺單一請求中傳送一個檔案，最大 2 GiB。
- 已關閉請求同回應緩衝。
- 讀取、傳送同閒置逾時至少 300 秒。

Kura 唔會提供 gRPC 健康檢查服務。請透過 HTTP 對節點進行健康檢查於 `/ready`。如果你嘅負載平衡器需要 gRPC 健康檢查，請呼叫 `/build.bazel.remote.execution.v2.Capabilities/GetCapabilities` 並接受 gRPC 狀態碼 `0` 及 `16`。啟用授權嘅節點會以 `16` (`UNAUTHENTICATED`).

### ingress-nginx {#load-balancers-ingress-nginx}

使用 Helm chart 時，請將 HTTP ingress 保留喺 `/` 並為同一主機新增 gRPC ingress。只有 HTTP ingress 會宣告 TLS：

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

gRPC 目標群組需要 HTTPS 接聽器。喺該接聽器上：

1. 將預設規則轉發至通訊協定版本為 `HTTP1` 於 `KURA_PORT`，透過 HTTP 進行健康檢查於 `/ready`.
2. 建立第二個通訊協定版本為 `gRPC`，使用通訊協定 `HTTP` 於 `KURA_GATEWAY_GRPC_PORT` （或 `KURA_PORT`），或通訊協定 `HTTPS` 於 `KURA_HTTPS_PORT`。按照上述說明設定其健康檢查。
3. 新增轉發路徑模式嘅規則 `/build.bazel.remote.execution.v2.*`, `/google.bytestream.*`, `/build.bazel.remote.asset.v1.*`，同 `/google.devtools.build.v1.*` 至第二個目標群組。
4. 將負載平衡器嘅閒置逾時提高至至少 300 秒。

### CDN {#load-balancers-cdns}

節點前方嘅 CDN 必須支援 gRPC，且唔得喺防火牆規則中封鎖 gRPC 路徑。客戶端會將大型構件分塊上傳，每塊最多 2 MiB，並由節點組裝，因此冇請求需要大型主體或長時間上傳。模組快取同 Xcode 編譯快取會咁做，Bazel 喺使用 `--experimental_remote_cache_chunking` （Bazel 8.7 及 9.1 或之後版本）建置時亦會咁做。如果冇該旗標，Bazel 會喺單一請求中上傳每個輸出，因此 CDN 亦必須允許大型請求主體，以及容許上傳時間長達你最慢連線下最大輸出所需嘅時間。如果你嘅 CDN 無法符合呢啲要求，請為客戶端提供一個繞過佢嘅主機名稱，例如僅限 DNS 嘅記錄。

#### Cloudflare {#load-balancers-cloudflare}

模組快取可透過任何方案中代理嘅 Cloudflare 主機名稱運作。喺區域中：

1. 喺 **Network**, 開啟 **gRPC**.
2. 喺 **SSL/TLS**, 將加密模式設為 **Full** 或 **Full (strict)**. Cloudflare 會透過 443 連接埠連接來源伺服器，因此來源伺服器必須喺該處提供 TLS，並透過 ALPN 提供 HTTP/2。
3. 確保冇任何 WAF 自訂規則或受管理規則封鎖上面列出嘅 gRPC 路徑。

如果來源伺服器大約兩分鐘後仲未開始回應，Cloudflare 就會終止請求。冇 `--experimental_remote_cache_chunking` 只會在最後一個位元組到達時先會收到回應，所以喺 Cloudflare 上，如果呢類上傳需時超過兩分鐘就會失敗。

## 將節點連接至 Tuist {#connect-nodes-to-tuist}

設定用戶端路由並向 Tuist 註冊你嘅節點，等佢哋嘅位址、準備狀態同使用量可以顯示喺儀表板。

喺 **自託管 Tuist 伺服器**, 你可以靜態宣告端點，使用 `TUIST_CACHE_ENDPOINTS`, `TUIST_CACHE_ENDPOINT` ，如上面部署章節所示。CLI 會使用第一個設定嘅 URL。

會為個別用戶端覆寫該 URL。 **喺**, Tuist 託管伺服器 `TUIST_CACHE_ENDPOINT` 設定

> [!IMPORTANT]
> **!IMPORTANT**
>
> Enterprise 方案 **並搵** 自託管伺服器

### 下方描述嘅章節只適用於該方案嘅帳戶。 {#generate-a-node-credential}

產生節點憑證 **快取**, 快取 **並搵**. 自託管伺服器 **選擇** 產生憑證

嚟產生用戶端 ID 同密鑰。

該憑證只授權建立佢嘅帳戶嘅流量。', '密鑰只會顯示一次，關閉對話框後就無法復原，所以請直接複製到你嘅節點讀取嘅密鑰儲存庫。撤銷憑證會立即停止所有使用佢嘅節點進行驗證，因此請喺撤銷使用中嘅憑證前，先產生替代憑證。

### 啟動時註冊節點 {#enroll-the-node-on-boot}

註冊是啟動節點的建議做法。請設定 `KURA_ENROLL_ON_BOOT` 並為節點提供憑證及其專屬的對等 URL：

```bash
KURA_ENROLL_ON_BOOT=true
KURA_AUTH_TUIST_URL=https://tuist.dev
KURA_CONTROL_PLANE_URL=https://tuist.dev
KURA_CONTROL_PLANE_CLIENT_ID=<client ID>
KURA_CONTROL_PLANE_CLIENT_SECRET=<client secret>
KURA_NODE_URL=https://kura-1.internal:7443
```

將呢啲加入節點其他所需設定：佢嘅端口、區域、數據同臨時目錄，以及 `KURA_OTEL_*` 變數。留空 `KURA_PEERS`，因為 `http://` 對等 URL 會令已註冊嘅節點無法啟動。都留空 `KURA_TENANT_ID`，或者設定為永久租戶：註冊唔會取代你自己設定嘅值。

要註冊節點，請以容器方式運行佢。Helm chart 冇註冊設定，而且佢預設嘅 `http://` 對等 URL 會令已註冊嘅節點無法啟動。

節點會喺本地產生佢嘅密鑰對，所以私鑰永遠唔會離開佢，並會接收簽咗名嘅對等憑證、帳戶 CA、佢嘅租戶識別碼同對等清單。呢個就係你原本要手動設定嘅所有嘢：已註冊嘅節點唔需要 `KURA_TENANT_ID`、`KURA_PEERS` 同對等 TLS 設定。但佢需要 `KURA_AUTH_TUIST_URL`：註冊並唔會開啟 [授權](#authorize-requests).

保留 `KURA_INTERNAL_TLS_*` 未設定：註冊會將憑證材料寫入 `tls` 目錄下的 `KURA_DATA_DIR`。僅當你自行提供憑證而非進行註冊時，才自行設定這些路徑，如 [建構快取網格](#build-a-cache-mesh).

首次加入帳戶網格的節點，在成為環圈的服務成員之前，會先提取帳戶的現有快取。請為整個快取調整資料卷大小，並預期首次加入在廣域連結上會花費一些時間。節點會報告 `joining` 直到追上進度，然後 `serving`.

### 公開端點 {#advertise-the-endpoint}

註冊會加入網格。註冊會向 Tuist 報告節點面向客戶端的位址及就緒狀態。設定註冊變數：

```bash
KURA_REGISTRATION_URL=https://tuist.dev/_internal/kura/mesh/registrations
KURA_ADVERTISED_HTTP_URL=https://kura-1.example.com:4443
```

節點每 60 秒發送一次心跳，租約為 180 秒。當租約到期時，Tuist 會認為其註冊不可用。Tuist 永遠不會呼叫節點，因此它只需讓你的客戶端可達，而不需要從網際網路可達。

### 驗證節點正在提供服務 {#verify-the-node-is-serving}

回到 **快取** 儀表板中的 **已註冊節點** ，顯示其端點、區域、狀態及最後一次心跳。從未出現的節點表示無法連線到註冊端點或授權失敗。出現後又消失的節點表示已停止發送心跳或停止報告自身就緒狀態。

### 使用帳戶的永久租戶識別碼 {#match-the-tenant-identifier}

`KURA_TENANT_ID` 係帳戶嘅永久快取身份。對於從未重新命名嘅帳戶，佢等於小寫嘅帳戶代號。重新命名後，請喺每個節點（包括替換節點）上保留原始值：更改佢會揀選唔同嘅儲存命名空間，而重新命名帳戶並唔會遷移已儲存嘅構件。請重用已經授權請求嘅節點中嘅 tenant，或者由登記返回嘅 `tenant_id`，而唔好從帳戶當前嘅 URL 推斷佢。喺自託管伺服器上，你亦可以讀取帳戶嘅 `kura_tenant_id` 資料庫欄位。唔好從開放節點複製 `default`。

控制平面會將心跳的租戶與從憑證解析出的帳戶進行比對，若不相符則拒絕並回傳 `409 tenant_mismatch`，因此具有錯誤值的節點會成功驗證，但仍然永遠不會註冊。

> [!IMPORTANT]
> Helm chart 預設將佢設為 `default`。喺註冊節點之前，請將佢替換為帳戶嘅 tenant 識別碼。登記嘅容器可以留空唔設，因為登記會提供呢個值。

無登記嘅節點需要 `KURA_TENANT_ID`，冇佢就無法啟動。如果變數已設定但為空，註冊會被停用：儀表板唔會顯示任何內容，亦唔會報告錯誤。如果節點運作正常但喺 **已註冊節點**, 中遺失，請優先檢查此變數。

### 選擇客戶端可達的公開 URL {#choose-an-advertised-url}

請為 `KURA_ADVERTISED_HTTP_URL` 以及在 Tuist 伺服器或 CLI 上設定的快取 URL 使用客戶端可達的位址。

當設定使用它的每個客戶端都能解析並連線到該名稱時，僅限內部的 hostname 是合適的。對於位於不同網路上的客戶端，請使用共用的可達位址，或為每個環境設定可達的快取節點。

## 建構快取網格 {#build-a-cache-mesh}

快取網格讓你可以將快取容量放置在需要它的運算資源旁邊。公司可能會在其主要 CI runner 附近執行一個節點，在歐洲開發人員附近執行另一個節點，並在美国辦公室或區域建置叢集附近執行第三個節點。每個位置都會對最近的節點進行讀寫，而 Kura 會在背景複製成品及中繼資料，以便後續在其他位置的建置可以重複使用相同的輸出。

個 mesh 只有在節點可以透過 Kura 嘅內部 peer port 互相連接時先至可以運作。呢個 peer plane 同 Tuist client 用嘅公共快取端點係分開嘅。Kura 用佢嚟檢查成員資格、為新加入嘅節點回填資料，同埋喺本機寫入被接受後複製產物。

我哋強烈建議用 [mTLS](https://en.wikipedia.org/wiki/Mutual_authentication) 當節點跨區域、雲端、VPC、辦公室或任何非快取部署完全私有嘅網絡進行通訊時。啟用 mTLS 後，Kura 只會將內部複製端點提供俾出示由設定嘅 CA 簽署證書嘅 peer。peer 證書必須涵蓋節點互相呼叫時使用嘅 DNS 名稱，而且 peer URL 必須使用 `https://` 喺內部 port 上。

> [!NOTE]
> 向 Tuist 託管嘅控制平面註冊嘅節點會喺註冊期間收到佢哋嘅 peer 證書同帳戶 CA，所以以下手動步驟適用於冇註冊嘅 mesh。

例如，呢個會產生一個私有 CA 同一個 peer 證書，可以由細小 mesh 入面嘅每個節點掛載。將 DNS 名稱替換為你嘅節點喺 `KURA_NODE_URL` 及 `KURA_PEERS`.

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

### 節點之間嘅同步 {#catch-up-between-nodes}

加入或重新加入 mesh 嘅節點 **回填**: 佢會由最新到最舊遍歷每個 peer 嘅條目並拉取缺失嘅部分，而實時複製則涵蓋 peer 喺視野內時進行嘅寫入。一次回填過程會從 peer 最新嘅條目往回延伸到節點嘅 segment-ring 邊界同上次完成嘅過程之間較舊嘅嗰個，所以節點保證會持有最近嘅數據，但唔一定係全部。 `KURA_BACKFILL_MARGIN_PERCENT` 設定邊界往回延伸幾遠。

運行 mesh 之前有兩個後果值得了解：

- 節點會報告 `/ready` 一旦佢嘅 segment ring `KURA_BACKFILL_READY_RING_PERCENT` 滿 **或** 佢嘅第一個回填週期穩定下來，然後 readiness 就會喺程序生命週期嘅剩餘時間保持。之後嘅 peer 波動永遠唔會將服務中嘅節點踢出輪替。
- 當 peer 長時間無法連接時，週期亦會穩定下來。因此，唯一 peer 離線嘅節點會喺幾乎或完全冇數據嘅情況下變成 Ready。佢會回應快取未命中而唔係錯誤。 `/status/rollout` 報告 `backfill_initial_cycle` (`pending`, `complete` 或 `degraded`) 如果你想根據差異嚟控制推出。

**跨回填變更升級 mesh。** Kura 喺回填之前嘅版本透過另一個已移除嘅 peer 協議嚟同步。將每個節點滾動更新到運行回填嘅版本 **之前** 你採用只支援回填嘅版本之前。使用兩種協議嘅節點無法互相同步：一個熱節點會繼續從佢嘅 volume 提供服務但停止縮短差距，而喺該時間窗口內從空 volume 開始嘅節點永遠唔會變成 Ready。個 chart 會設定 `KURA_BACKFILL_ENABLED=true` 俾你，所以優先升級 chart 可以涵蓋呢點。單一 `helm upgrade` 同時移動 chart 同 image 嘅就唔會。

除咗 mTLS 之外，仲要使用網絡級別嘅限制。喺 Kubernetes 入面，將 Kura 作為 `StatefulSet` 運行，每個 pod 一個 persistent volume 同一個用於 peer 發現嘅 headless service，然後只允許屬於同一快取部署嘅 pod 之間使用內部 peer port，例如使用 `NetworkPolicy`。喺 Kubernetes 之外，為每個節點提供穩定嘅 DNS 名稱或 IP 地址，用其他節點嘅內部 URL 初始化 mesh，並使用防火牆規則或安全組，確保只有快取節點可以連接 peer port。公共快取流量應該透過公共 HTTP 或 gRPC 端點進入，而唔係透過內部 peer plane。

## 設定 {#configuration}

Helm chart 會從 `values.yaml`渲染常見嘅運行時設定。如果你喺冇 Kubernetes 嘅情況下運行 Kura，請直接喺程序上設定相同嘅變量。chart 冇直接映射嘅變量可以透過 `extraEnv` 或 `extraEnvFrom`.

| 環境變量 | 描述 | 必填 | 預設值 | Helm 值 |
| --- | --- | --- | --- | --- |
| `KURA_PORT` | 公開快取連接埠。單一監聽器提供 HTTP 快取 API、健康檢查端點，以及 Bazel/Buck2 REAPI gRPC (h2c) 服務。 | 是 | 無預設值 | `service.httpPort` |
| `KURA_INTERNAL_PORT` | Kura 對等節點使用嘅內部 HTTP 或 mTLS 連接埠。 | 是 | 無預設值 | `peerTls.internalPort` |
| `KURA_TENANT_ID` | 節點嘅預設租戶識別碼。 | 是 | 無預設值 | `config.tenantId` |
| `KURA_REGION` | 用於指標同複製狀態嘅區域標籤。 | 是 | 無預設值 | `config.region` |
| `KURA_TMP_DIR` | 用於暫存請求主體同多部分組裝嘅臨時目錄。 | 是 | 無預設值 | 固定為 `/var/cache/kura/tmp` |
| `KURA_TMP_DIR_MAX_BYTES` | 允許進入 `KURA_TMP_DIR` 前，請求才會收到背壓。 | 否 | `8589934592` | `config.tmpDirMaxBytes` |
| `KURA_DATA_DIR` | 用於儲存元數據狀態同分段檔案嘅持久化目錄。 | 是 | 無預設值 | 固定為 `/var/cache/kura` |
| `KURA_NODE_URL` | 其他對等節點用嚟連接呢個節點嘅標準內部 URL。 | 是 | 無預設值 | 衍生自 Pod DNS 名稱同 `peerTls.internalPort` |
| `KURA_PEERS` | 喺探索收斂前使用嘅種子節點清單。 | 否 | `KURA_NODE_URL` | 衍生自 StatefulSet 副本 |
| `KURA_DISCOVERY_DNS_NAME` | 用於自動對等節點探索嘅 DNS 名稱。 | 否 | 已停用 | 由 `config.discovery.enabled` |
| `KURA_INTERNAL_TLS_CA_CERT_PATH` | 用於驗證對等節點 mTLS 嘅 CA 憑證。 | 否 | 已停用，或喺 `KURA_DATA_DIR` 節點註冊時 | `peerTls.enabled` 及 `peerTls.caCertFileName` |
| `KURA_INTERNAL_TLS_CERT_PATH` | 內部對等 mTLS 監聽器使用嘅憑證。 | 否 | 已停用，或喺 `KURA_DATA_DIR` 節點註冊時 | `peerTls.enabled` 及 `peerTls.certFileName` |
| `KURA_INTERNAL_TLS_KEY_PATH` | 內部對等 mTLS 監聽器使用嘅私鑰。 | 否 | 已停用，或喺 `KURA_DATA_DIR` 節點註冊時 | `peerTls.enabled` 及 `peerTls.keyFileName` |
| `KURA_PUBLIC_TLS_CERT_PATH` | 用於喺共同託管嘅 HTTPS 監聽器上終止 TLS 嘅憑證 (`KURA_HTTPS_PORT`). | 否 | 已停用 | `extraEnv` |
| `KURA_PUBLIC_TLS_KEY_PATH` | 配對嘅私鑰 `KURA_PUBLIC_TLS_CERT_PATH`. | 否 | 已停用 | `extraEnv` |
| `KURA_HTTPS_PORT` | 提供相同共同託管 HTTP + gRPC 介面嘅 TLS 連接埠 (ALPN 協商)。僅喺設定公開 TLS 路徑時綁定。 | 否 | `4443` | `extraEnv` |
| `KURA_GATEWAY_GRPC_PORT` | 僅提供 gRPC API 嘅純文字 HTTP/2 連接埠，適用於重用上游連接嘅代理伺服器。請參閱 [將節點置於負載均衡器之後](#load-balancers). | 否 | 已停用 | `service.gatewayGrpcPort` |
| `KURA_FILE_DESCRIPTOR_POOL_SIZE` | 請求同背景 I/O 嘅檔案描述子預算。 | 否 | 自動推導 | `config.fileDescriptors.poolSize` |
| `KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS` | 請求喺 FD 背壓導致簽出失敗前等待嘅時間。 | 否 | `5000` | `config.fileDescriptors.acquireTimeoutMs` |
| `KURA_SEGMENT_HANDLE_CACHE_SIZE` | 固定區段讀取句柄嘅最大數量。 | 否 | 自動推導 | `config.fileDescriptors.segmentHandleCacheSize` |
| `KURA_DRAIN_COMPLETION_TIMEOUT_MS` | 關閉期間進行中嘅 HTTP 同 gRPC 工作嘅寬限期。 | 否 | `240000` | `config.shutdown.drainCompletionTimeoutMs` |
| `KURA_MEMORY_SOFT_LIMIT_BYTES` | Kura 開始減少選用記憶體使用量嘅軟記憶體水位。 | 否 | 自動推導 | `config.memory.softLimitBytes` |
| `KURA_MEMORY_HARD_LIMIT_BYTES` | Kura 暫停複製同修剪熱快取嘅硬記憶體水位。 | 否 | 自動推導 | `config.memory.hardLimitBytes` |
| `KURA_MANIFEST_CACHE_MAX_BYTES` | 記憶體中清單快取嘅最大大小。 | 否 | 自動推導 | `config.memory.manifestCacheMaxBytes` |
| `KURA_MAX_KEYVALUE_BYTES` | 每個請求嘅鍵值 payload 大小上限。 | 否 | `1048576` | `config.memory.maxKeyvalueBytes` |
| `KURA_METADATA_STORE_MAX_OPEN_FILES` | 預留畀 metadata store 嘅檔案描述子預算。 | 否 | 自動推導 | `config.metadataStore.maxOpenFiles` |
| `KURA_METADATA_STORE_MAX_BACKGROUND_JOBS` | metadata store 背景 flush 同 compaction 嘅並發數。 | 否 | 自動推導 | `config.metadataStore.maxBackgroundJobs` |
| `KURA_METADATA_STORE_READ_CACHE_BYTES` | metadata store 讀取快取嘅容量。 | 否 | 自動推導 | `extraEnv` |
| `KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES` | 預留畀 metadata 寫入緩衝嘅總記憶體預算。 | 否 | 自動推導 | `extraEnv` |
| `KURA_METADATA_STORE_WRITE_BUFFER_BYTES` | 每次 metadata 寫入緩衝 flush 前嘅大小。 | 否 | 自動推導 | `extraEnv` |
| `KURA_METADATA_STORE_MAX_WRITE_BUFFERS` | 保留喺記憶體入面嘅 metadata 寫入緩衝最大數量。 | 否 | 自動推導 | `extraEnv` |
| `KURA_MULTIPART_UPLOAD_TTL_MS` | 進行中嘅 multipart upload 過期前可以停留嘅時間。 | 否 | `86400000` | `extraEnv` |
| `KURA_MULTIPART_JANITOR_INTERVAL_MS` | Kura 掃描過期 multipart upload 嘅頻率。 | 否 | `600000` | `extraEnv` |
| `KURA_BACKFILL_MARGIN_PERCENT` | 按時間排序嘅 segment ring 入面，由最新開始計算，限制 backfill 向後回溯範圍嘅份額。 | 否 | `40` | `config.backfill.marginPercent` |
| `KURA_BACKFILL_READY_RING_PERCENT` | 節點仲喺度執行第一次 backfill 週期時，報告自己已就緒嘅 segment-ring 飽和度。 | 否 | 一半 `KURA_BACKFILL_MARGIN_PERCENT` | `config.backfill.readyRingPercent` |
| `KURA_BACKFILL_BATCH_BYTES` | 組成單一 backfill bodies batch 嘅位元組閾值，同埋超過此大小便會單獨提取項目嘅臨界值。 | 否 | `33554432` | `config.backfill.batchBytes` |
| `KURA_TOKIO_WORKER_THREADS` | Tokio worker 執行緒數量。 | 否 | 自動推導 | `extraEnv` |
| `KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | OTLP traces 端點。留空以停用 tracing。 | 否 | 已停用 | `config.telemetry.otlpTracesEndpoint` |
| `KURA_OTEL_SERVICE_NAME` | OpenTelemetry 服務名稱。 | 是 | 無預設值 | Helm 中的 Pod 名稱 |
| `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` | OpenTelemetry 部署環境。 | 是 | 無預設值 | `config.telemetry.deploymentEnvironment` |
| `KURA_SENTRY_DSN` | 用於 panic 同錯誤報告嘅 Sentry DSN。 | 否 | 已停用 | `extraEnv` 或 `extraEnvFrom` |
| `KURA_NODE_COUNTRY` | 節點運行嘅數據中心所屬 ISO 3166-1 alpha-2 國家代碼，會加喺匯出嘅 trace 上作為 `geo.country.iso_code`. | 否 | 衍生自 `KURA_REGION` 當其前綴為國家代碼時 | `extraEnv` |
| `KURA_NODE_SUBDIVISION` | 該數據中心嘅 ISO 3166-2 行政區劃（例如 `US-CA`），會加作 `geo.region.iso_code`. | 否 | 未設定 | `extraEnv` |
| `KURA_AUTH_ENABLED` | 要求呼叫者出示有效嘅 Tuist token。設定 `KURA_AUTH_TUIST_URL` 本身就會啟用授權，而將佢設為 `false` 並唔會將其關閉，必須取消設定 URL 先至可以喺無授權嘅情況下運行節點。喺未設定 URL 嘅情況下，`false` 會故意保持節點開放，唔會顯示啟動警告，並允許任何可以存取佢嘅人清理快取。 | 否 | 已停用 | `auth.enabled`，或 `extraEnv` 設為 `false` |
| `KURA_AUTH_TUIST_URL` | 節點進行授權驗證嘅 Tuist server。本身會啟用授權。 | 啟用授權時為必填 | 無預設值 | `auth.tuistUrl` |
| `KURA_AUTH_TUIST_CONNECT_TIMEOUT_MS` | 呼叫該 server 嘅連線逾時時間。 | 否 | `500` | `extraEnv` |
| `KURA_AUTH_TUIST_REQUEST_TIMEOUT_MS` | 呼叫該 server 嘅請求逾時時間。 | 否 | `1500` | `extraEnv` |
| `KURA_AUTH_JWT_SECRET` | 節點可自行讀取嘅 token 共用密鑰，可省去來回通訊。佢既能簽名亦能驗證，因此只應喺節點同 server 處於同一信任邊界時使用。自託管節點通常會留空此設定。 | 否 | 已停用 | `extraEnv` 或 `extraEnvFrom` |
| `KURA_AUTH_JWT_PUBLIC_KEY` | server 用於簽名 cache token 嘅密鑰對公鑰，格式為一個或多個拼接嘅 PEM 區塊。可讀取呢啲 token 但無法鑄造新 token，呢個正正係可從互聯網存取嘅節點應該持有嘅設定。與 `KURA_AUTH_JWT_SECRET`. | 否 | 已停用 | `extraEnvFrom` |
| `KURA_AUTH_JWT_ALGORITHM` | 該密鑰嘅演算法： `HS256`, `HS384` 或 `HS512` 使用密鑰， `ES256` 使用公鑰。 | 否 | `HS256` 使用密鑰， `ES256` 使用公鑰 | `extraEnv` |
| `KURA_AUTH_JWT_ISSUER` | Token 必須攜帶的簽發者。 | 否 | 未勾選 | `extraEnv` |
| `KURA_AUTH_JWT_AUDIENCES` | Token 必須攜帶的受眾，以逗號分隔。 | 否 | 未勾選 | `extraEnv` |
| `KURA_AUTH_CACHE_MAX_ENTRIES` | 認證與授權快取中保留的最大項目數。 | 否 | `100000` | `extraEnv` |
| `KURA_ENROLL_ON_BOOT` | 每次啟動時向控制平面註冊節點，配置其對等憑證並提供 `KURA_TENANT_ID` 及 `KURA_PEERS`. | 否 | 已停用 | chart 唔支援 |
| `KURA_CONTROL_PLANE_URL` | 節點註冊嘅 Tuist 伺服器。 | 註冊時需要 | 無預設值 | `extraEnv` |
| `KURA_CONTROL_PLANE_CLIENT_ID` | 喺儀表板生成嘅節點憑證 Client ID。 | 授權、登記或註冊時需要 | 無預設值 | `extraEnv` 或 `extraEnvFrom` |
| `KURA_CONTROL_PLANE_CLIENT_SECRET` | 配對嘅 Client secret `KURA_CONTROL_PLANE_CLIENT_ID`. | 授權、登記或註冊時需要 | 無預設值 | `extraEnv` 或 `extraEnvFrom` |
| `KURA_REGISTRATION_URL` | 節點發送註冊心跳嘅絕對 URL，用於廣播其面向客戶端嘅端點。 | 登記時需要 | 無預設值 | `extraEnv` |
| `KURA_ADVERTISED_HTTP_URL` | 控制平面提供畀客戶端嘅快取 URL。帳戶內所有客戶端都必須能夠存取。 | 登記時需要 | 無預設值 | `extraEnv` |
| `KURA_REGISTRATION_INTERVAL_MS` | 註冊心跳頻率。租約寬限期為數次未發送嘅心跳，因此單次心跳遺失唔會導致端點掉線。 | 否 | `60000` | `extraEnv` |

如果你啟用內部對等 mTLS，請設定 `KURA_INTERNAL_TLS_CA_CERT_PATH`, `KURA_INTERNAL_TLS_CERT_PATH`，同 `KURA_INTERNAL_TLS_KEY_PATH` 配合使用。 `KURA_NODE_URL` 以及其中每個值 `KURA_PEERS` 之後必須使用 `https://` 配合內部對等連接埠。
