---
{
  "title": "셀프 호스팅",
  "titleTemplate": ":title | 캐시 | 가이드 | Tuist",
  "description": "Tuist 캐시 노드를 셀프 호스팅하고 Tuist 호스팅 메시와 복제하는 방법을 알아보세요."
}
---

# 캐시 셀프 호스팅 {#self-host-cache}

Tuist의 캐시는  **노드 메시** 로 구성되어 서로 아티팩트를 복제합니다. 자체 인프라에 캐시 노드를 실행하여 개발자 및 CI 환경 바로 옆에 캐시를 위치시킬 수 있으며, 이를 통해 캐싱이 제공하고자 하는 속도를 저해할 수 있는 네트워크 거리를 단축할 수 있습니다.

셀프 호스팅 노드는 단일 컨테이너(`ghcr.io/tuist/kura`)로, 로컬 디스크에 아티팩트를 저장하며 피어 메시에 참여하면 내부 피어 포트를 통해 해당 메시의 나머지 부분과 통신합니다. Tuist는  **컨트롤 플레인**: 으로 작동하여 트래픽을 인증하고, 관리되는 캐시 용량을 프로비저닝하며, 사용량을 측정합니다. Tuist는 절대 노드 내부로 접근하지 않습니다.

> [!NOTE]
> 캐시 노드 셀프 호스팅에는  **Enterprise 플랜이 필요합니다.**.
>
> 노드는 호스팅된 Tuist 서버(`https://tuist.dev`) 또는 셀프 호스팅된 Tuist 서버에 연결됩니다. Tuist 서버 자체를 셀프 호스팅하려면 별도의 서버 라이선스가 필요합니다.  <.localized_link href="/guides/server/self-host/server">서버 셀프 호스팅 가이드를 참조하세요.</.localized_link>.

## 두 가지 토폴로지 {#topologies}

셀프 호스팅 노드를 실행하는 방법에는 두 가지가 있으며, 어떤 방식을 사용하느냐는 전적으로 계정에  **Tuist 관리** 캐시 리전이 실행 중인지에 따라 결정됩니다.

### 브리지드: Tuist 호스팅 메시 + 자체 노드 {#topology-bridged}

계정에 하나 이상의 Tuist 관리 캐시 리전이 실행 중이며, 셀프 호스팅 노드가  **해당 메시에 참여합니다.**. 노드에 대한 쓰기는 관리되는 메시로 지속적으로 전파되며, 노드는 참여할 때 관리되는 메시의 기존 캐시로부터 웜업됩니다. 이를 통해 대부분의 쓰기를 수행하는 러너 바로 옆에 저지연 캐시를 배치하는 동시에, 해당 쓰기가 공유 캐시로 전달됩니다. 관리되는 메시의 다른 곳에서 작성된 새 아티팩트 중  **이후** 이후에 작성된 항목은 아직 해당 노드로 지속적으로 전파되지 않습니다. 이는 계획된 개선 사항입니다.

공유되고 항상 켜져 있는 관리형 캐시를 포기하지 않으면서 온프레미스 캐시의 속도를 원할 때 적합한 선택입니다.

### 스탠드얼론: 자체 노드만 {#topology-standalone}

계정에는  **아니요** 관리형 캐시 리전이 없습니다. 자체 노드는 인프라에 자체 격리된 메시를 형성합니다. Tuist는 여전히 노드의 존재를 인지하므로(사용량이 측정됨),  **어떤 Tuist 관리 메시와도 데이터가 교환되지 않습니다.**, 이는 해당 메시가 존재하지 않기 때문입니다. 피어 멤버십 및 복제는 전적으로 자체 노드 내에서만 발생합니다.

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

구성의 주요 차이점은  **브리지드** 토폴로지는  **등록을**, 사용하며, 여기서 노드는 부팅 시 키 쌍을 생성하고 Tuist가 메시 인증서를 발급합니다. 반면  **스탠드얼론** 토폴로지는 Tuist가 발급한 메시 인증서가 없습니다. 단일 스탠드얼론 노드는 피어 TLS를 비활성화한 상태로 실행할 수 있으며, 다중 노드 스탠드얼론 메시는 사용자가 제공하는 피어 TLS 자료를 사용합니다.

## CLI 엔드포인트 구성 {#cli-endpoint}

Tuist의 관리형 캐시는 `https://<account>.cache.tuist.dev`. 자체 호스팅 Tuist 서버를 사용하면 CLI가 서버의 `TUIST_CACHE_ENDPOINTS` 설정에서 캐시 URL을 가져옵니다. 기본 캐시 서버나 로드 밸런서의 URL로 설정하세요. 여러 URL이 포함된 경우 첫 번째 URL이 사용됩니다.

개인 또는 사용자 지정 캐시 노드를 **호스팅된 Tuist 서버에**, 연결할 때는 개발자 셸과 CI에 명시적 엔드포인트를 구성하세요:

```sh
export TUIST_CACHE_ENDPOINT=https://cache.example.com
```

이 재정의는 두 서버 유형 모두에서 우선 적용되며, 자체 호스팅 Tuist 서버에서는 선택 사항입니다. Xcode 캐시 데몬의 경우 설정 후 `tuist setup cache` 다시 실행하여 LaunchAgent가 업데이트된 환경을 수신하도록 하세요. 여러 노드의 경우 로드 밸런서나 DNS 라우팅 이름을 사용하세요.

## 필수 조건 {#prerequisites}


- Docker 및 Docker Compose(또는 다른 컨테이너 런타임)
- 실행 중인 Tuist 서버(호스팅 또는 자체 호스팅)
- 캐시를 위한 디스크. 브리지 노드는 계정의 **전체** 메시를 처음 참여 시 가져오므로, 이에 맞게 데이터 볼륨 크기를 조정하세요.

## 컨트롤 플레인 클라이언트 제공 {#control-plane-client}

노드는 컨트롤 플레인 클라이언트 자격 증명을 사용하여 캐시 요청을 인증(토큰 인트로스펙션)하고, 대시보드에 보고하며, 사용량을 전달합니다. 이 자격 증명은 **아니며,** 클라이언트가 자체 호스팅 Tuist 서버의 노드로 라우팅되는 방식이 아닙니다(자세한 내용은 [클라이언트가 노드에 도달하는 방법](#routing)).

완전히 자체 호스팅된 배포의 경우 **UUID 클라이언트 ID와** 임의의 시크릿을 생성한 다음, Tuist 서버와 각 Kura 노드에 동일한 쌍을 구성하세요.

```bash
KURA_CONTROL_PLANE_CLIENT_ID="$(uuidgen | tr '[:upper:]' '[:lower:]')"
KURA_CONTROL_PLANE_CLIENT_SECRET="$(openssl rand -base64 32)"
```

해당 값을 `KURA_CONTROL_PLANE_CLIENT_ID` 및 `KURA_CONTROL_PLANE_CLIENT_SECRET` 으로 Tuist 서버 환경에 설정한 다음, 아래 Kura 구성에 동일한 값을 사용하세요. 등록 하트비트에는 `KURA_TENANT_ID`인 계정의 영구 캐시 ID가 포함되므로, 계정 이름이 변경된 후에도 서버가 노드를 올바른 계정에 연결할 수 있습니다.

> [!WARNING]
> 클라이언트 ID는 `kura_` 접두사 없는 UUID여야 합니다. UUID가 아닌 ID는 토큰 인트로스펙션을 실패하게 하여 HTTP `400`오류가 발생하며, 두 서비스에서 자격 증명이 일치하더라도 마찬가지입니다.

호스팅된 `tuist.dev` 서버에 연결 중이거나 UI에서 회전할 수 있는 계정별 자격 증명을 원하는 경우, 계정의 **계정의** 페이지를 열고 **자격 증명 생성**, 을 선택한 후 `client_id` 과 일회성 `secret`을 복사하세요. 호스팅 서버에서 자체 호스팅 노드 자격 증명을 생성하려면 Enterprise 플랜이 필요합니다.

## 영구 테넌트 선택 {#permanent-tenant}

`KURA_TENANT_ID` 은 초기에 계정의 원래 핸들에서 파생된 영구 스토리지 및 피어 ID입니다. 이름이 변경된 적이 없는 계정의 경우 현재 핸들과 일치합니다. **계정 이름 변경 후에도 원래 값 유지**, 교체 노드나 다른 노드를 동일한 메시에 추가할 때도 포함됩니다. 예를 들어, 계정 이름을 `original` 다음으로 전환하고 `renamed` 모든 노드의 `KURA_TENANT_ID=original` tenant 값은 그대로 유지됩니다. 이를 변경하면 다른 객체 키 네임스페이스가 선택되며, 계정 이름을 변경한다고 해서 저장된 아티팩트나 피어 ID가 마이그레이션되지는 않습니다.

인증이 설정된 노드는 새 이름도 인식해야 하며, 그렇지 않으면 두 이름 모두에 대한 요청을 거부합니다. 계정 이름을 변경하기 전에 <.localized_link href="/guides/features/cache/self-hosting#authorize-requests">요청 인증</.localized_link> 문서를 확인하세요.

아래 예제의 `<permanent-kura-tenant>`를 새 이름이 아닌 영구 테넌트로 교체하세요. 이미 올바르게 구성된 기존 노드의 테넌트를 재사용하거나, 등록 시 반환된 `tenant_id`를 사용하세요. 자체 호스팅 Tuist 서버 운영자는 계정의 `kura_tenant_id` 데이터베이스 필드를 확인할 수 있습니다. 이름이 변경된 계정의 URL에서 값을 유추하지 마세요.

유효한 배포 수준 컨트롤 플레인 자격 증명을 사용하면, 등록 및 피어 검색 시 **409 Conflict** 응답과 함께 `error: "tenant_mismatch"` 및 `expected_tenant_id` 메시지가 반환됩니다. 이는 노드가 영구 tenant와 다른 현재 또는 유지된 핸들을 제공하는 경우에 해당합니다. 노드를 등록하거나 다른 스토리지 ID를 자동으로 대체하지 않습니다. 잘못된 자격 증명과 알 수 없는 tenant는 여전히 **401 Unauthorized** 응답을 반환하며 tenant를 공개하지 않습니다. 노드가 이미 다른 tenant로 데이터를 기록한 경우, 변경하기 전에 구성과 스토리지 이력을 검토하세요. 오류 응답은 스토리지 마이그레이션을 수행하지 않습니다.

## 클라이언트가 노드에 도달하는 방법 {#routing}

캐시 URL [을 위의](#cli-endpoint) 값으로 구성하여 개발자 머신과 CI가 노드에 접근할 수 있도록 합니다. 대시보드에 각 노드의 주소와 준비 상태를 보고하려면 `KURA_REGISTRATION_URL` 및 `KURA_ADVERTISED_HTTP_URL` 을 노드에 설정하세요.

## 브리지 설정 {#bridged-setup}

노드는 부팅 시 등록됩니다. 로컬에서 키 쌍을 생성하고(개인 키는 인프라 외부로 나가지 않음), 인증서 서명 요청을 보낸 후 서명된 인증서, 계정 CA, 관리되는 메시의 게이트웨이 주소를 수신합니다. **TLS 자료를 직접 제공할 필요가 없습니다**. 등록 과정에서 마운트된 볼륨에 기록됩니다.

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

제공해야 하는 항목: 컨트롤 플레인 클라이언트, 네트워크의 두 주소(`KURA_NODE_URL`, `KURA_ADVERTISED_HTTP_URL`)와 두 개의 비어 있는 쓰기 가능 볼륨. 나머지 모든 항목(키 쌍, 인증서, 계정 CA 및 관리되는 메시의 주소)은 부팅 시 자동으로 프로비저닝됩니다.

## 독립 실행형 설정 {#standalone-setup}

관리되는 리전이 없으면 Tuist에서 발급한 메시 CA가 없으므로 등록이 적용되지 않습니다(등록 엔드포인트는 `503 ca_unavailable`를 반환). 노드는 Tuist 서버를 사용하여 토큰 인증, 대시보드 등록 하트비트 및 사용량 보고를 수행합니다.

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

단일 노드의 경우 피어 TLS를 설정하지 않고 `KURA_PEERS` 을 빈 문자열로 설정합니다. `KURA_PEERS` 가 설정되지 않으면 Kura는 `KURA_NODE_URL` 에서 정적 피어 검색을 시드하고 해당 URL의 `/_internal/status` 엔드포인트를 주기적으로 확인합니다. 피어 TLS가 비활성화된 경우 `KURA_NODE_URL` 은 반드시 `http://` 스킴을 사용해야 합니다. 노드가 비공개 네트워크 이름을 통해 접근 가능한 경우에도 마찬가지입니다.

`KURA_CONTROL_PLANE_URL` 은 이 예시에서 필요하지 않습니다. 인증과 사용량 보고자 모두 `KURA_AUTH_TUIST_URL` 를 Tuist 기본 URL로 사용하기 때문입니다. `KURA_ADVERTISED_HTTP_URL` 대시보드에서 노드의 클라이언트 대상 주소를 식별합니다. 설정 `TUIST_CACHE_ENDPOINTS=https://kura.acme.internal` 하여 CLI가 해당 주소를 캐시 요청에 사용하도록 합니다.

### Helm을 사용한 Kubernetes {#standalone-helm}

자체 호스팅 Tuist 서버가 Kubernetes에서 실행되는 경우, 독립 실행형 Kura 차트로 Kura를 설치하고 동일한 제어 평면 설정을 `extraEnv`을 통해 전달합니다. Tuist 서버 차트는 이 Kura 차트를 서브차트로 설치하지 않습니다.

먼저, 배포 수준 Kura 자격 증명으로 Tuist 서버 차트를 구성합니다.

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

그런 다음 동일한 Secret을 사용하여 같은 네임스페이스에 Kura를 설치합니다.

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

Kura가 Tuist 서버와 다른 네임스페이스에서 실행되는 경우, `kura-control-plane` Secret을 두 네임스페이스에 생성하거나 동기화합니다.

다음 값을 `extension.enabled` 이미지의 번들 Tuist 훅을 사용할 때는 설정하지 마십시오. 이 차트 값은 ConfigMap에서 사용자 정의 훅을 마운트하기 위한 것입니다. 차트는 다음을 렌더링합니다. `KURA_NODE_URL`, `KURA_PEERS`, 헤드리스 서비스, 영속성 및 프로브를 제공합니다. 다음을 사용하면 `replicaCount: 1`, 생성된 피어 URL은 파드 자체의 안정적인 DNS 이름이므로 클러스터 내부에서 도달할 수 있으며 위에서 설명한 단일 노드 경고가 발생하지 않습니다. 여러 개의 복제본의 경우, 차트는 StatefulSet DNS에서 피어 목록을 생성합니다. 다음을 활성화하고 `peerTls` 내부 피어 플레인에서 mTLS를 사용하려면 TLS Secret을 제공합니다.

두 개 이상의 독립 실행형 노드를 실행하려면, **자체 피어 TLS를** 다음 경로에 마운트하고 `/tls` (노드당 CA 및 리프 인증서와 키를 포함하며, 노드 간 상호 신뢰를 위해 CA를 공유), `KURA_NODE_URL` 다음으로 전환하고 `https://...:<KURA_INTERNAL_PORT>`, 다음을 추가합니다. `KURA_PEERS`:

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

## 각 토폴로지에 필요한 사항 {#requirements-summary}

| 제공 사항 | 브리지 | 독립 실행형 |
|---|---|---|
| 제어 평면 클라이언트(`client_id` / `secret`) | 예 | 예 |
| `KURA_NODE_URL` | 예 | 예 |
| `KURA_ADVERTISED_HTTP_URL` | 예 | 대시보드 등록용. 라우팅은 별도입니다(아래 참조). |
| CLI로의 라우팅 | 자동(등록) | 준비된 등록 하트비트를 통한 자동 |
| 데이터 + 임시 볼륨 | 예 | 예 |
| `KURA_ENROLL_ON_BOOT` | 예 | 아니요(다음 반환: `ca_unavailable`) |
| 피어 TLS(`/tls` CA + 리프) | 아니요, 인롤먼트가 작성합니다 | 멀티 노드 메시에서만 |
| `KURA_PEERS` (피어 목록) | 아니요, 인롤먼트가 게이트웨이를 시딩합니다 | 노드가 하나면 비워 둡니다. 노드가 둘 이상이면 피어 URL을 입력합니다. |

## 필수 구성 {#required-config}

이 변수는 토폴로지와 관계없이 모든 노드를 구성합니다(피어 TLS는 아래에 언급된 예외입니다).

| 변수 | 설명 |
|---|---|
| `KURA_TENANT_ID` | 계정의 영구 Kura 테넌트입니다. 계정 이름을 변경한 후에도 원래 값을 유지하세요. 자세한 내용은 [영구 테넌트 선택](#permanent-tenant). |
| `KURA_NODE_URL` | 네트워크에서 이 노드의 피어 URL입니다. |
| `KURA_PEERS` | 정적 피어 검색 목록입니다. 단일 독립 노드의 경우 빈 문자열로 설정하고, 멀티 노드 메시의 경우 연결 가능한 피어 URL을 설정합니다. |
| `KURA_REGION` | 자유 형식 리전 레이블(예:  `office`, `ci`). |
| `KURA_PORT` / `KURA_INTERNAL_PORT` | 캐시 포트(HTTP 캐시 API 및 REAPI gRPC가 하나의 리스너에서 공동 호스팅됨) 및 메시 피어 포트(`4000` / `7443`). |
| `KURA_DATA_DIR` / `KURA_TMP_DIR` | 디스크 아티팩트 스토리지 및 스크래치 디렉터리입니다. |
| `KURA_INTERNAL_TLS_CA_CERT_PATH` / `KURA_INTERNAL_TLS_CERT_PATH` / `KURA_INTERNAL_TLS_KEY_PATH` | 피어 TLS 파일입니다. 인롤먼트에 의해 작성되거나(브리지) 사용자가 제공합니다(멀티 노드 독립). 단일 노드에는 필요하지 않으므로 생략하고 `http://` `KURA_NODE_URL`. |
| `KURA_OTEL_SERVICE_NAME` / `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` | 텔레메트리용 서비스 이름 및 환경 레이블입니다. |

브리지 노드는 추가로 `KURA_ENROLL_ON_BOOT`, `KURA_CONTROL_PLANE_URL`, 및 컨트롤 플레인 클라이언트 자격 증명입니다. `KURA_REGISTRATION_URL` 및 `KURA_ADVERTISED_HTTP_URL` 노드를 등록하여 **계정의** 페이지에 나타나게 하고 Kura 지원 CLI 클라이언트가 라우팅되도록 합니다(자세한 내용은 [클라이언트가 노드에 도달하는 방법](#routing)).

## 스토리지 및 제거 {#storage}

노드는 아티팩트를 다음 위치에 저장합니다. `KURA_DATA_DIR` CAS 스토리지 예산까지 저장하며, 이는 선택적 변수로 설정할 수 있습니다.

| 변수 | 설명 |
|---|---|
| `KURA_CAS_CAPACITY_BYTES` | 노드의 CAS 스토리지 예산(바이트). 양의 정수여야 합니다. 설정하지 않으면 예산은 다음을 포함하는 파일 시스템 크기의 50%입니다. `KURA_DATA_DIR`. |

설정 여부와 관계없이 예산은 다음을 포함하는 파일 시스템의 80%로 제한됩니다. `KURA_DATA_DIR`, 따라서 가장 오래된 세그먼트를 제거하기 전에 새 세그먼트를 작성하는 로테이션이 디스크를 가득 채우지 않습니다. 예산은 최소 2.5 GiB로 전체 512 MiB 세그먼트 단위로 반올림됩니다. 노드는 시작 시 확인된 예산을 로그로 기록합니다(`resolved CAS segment ring limits`).

제거는 자동입니다. 아티팩트는 세그먼트 링에 저장되며, 예산에 도달하면 가장 오래된 세그먼트가 제거됩니다. 오래된 세그먼트에서 읽은 아티팩트는 현재 세그먼트로 승격되므로 자주 사용되는 아티팩트는 유지되고 제거는 LRU와 유사하게 동작합니다.

전용 볼륨에 `KURA_DATA_DIR` 전용 볼륨에 배치하세요. 기본 예산과 상한선 모두 파일 시스템의 여유 공간이 아닌 전체 크기의 비율이므로, 동일한 파일 시스템의 다른 데이터로 인해 예산이 가정하는 것보다 공간이 부족할 수 있습니다.

## 캐시 요청 인증 {#cache-auth}

기본적으로 노드는 네트워크에서 접근 가능한 모든 대상에게 HTTP 캐시 API를 제공합니다. 조직의 인증된 구성원만 읽고 쓸 수 있도록 호출자에게 유효한 Tuist 토큰을 요구하려면 노드를 Tuist 서버로 지정하세요. 위의 독립 실행형 설정이 이렇게 구성합니다. 아래 두 변수가 모두 설정되지 않은 노드는 요청자를 확인할 수 없어 `tuist clean --remote`를 거부하며, 이후 버전에서는 아예 시작되지 않습니다. 네트워크에서 이미 노드 접근을 제어하고 있고 개방형으로 사용하려면 `KURA_AUTH_ENABLED=false`로 설정하고 `KURA_AUTH_TUIST_URL`은 설정하지 않은 상태로 두세요. 그러면 노드에 접근할 수 있는 모든 사용자가 캐시를 정리할 수 있습니다.

| 변수 | 값 |
|---|---|
| `KURA_AUTH_ENABLED` | `1` |
| `KURA_AUTH_TUIST_URL` | Tuist 서버 URL |

인증은 이미 설정한 컨트롤 플레인 클라이언트(`KURA_CONTROL_PLANE_CLIENT_ID` / `KURA_CONTROL_PLANE_CLIENT_SECRET`)를 재사용해 토큰을 인트로스펙션하므로 추가 자격 증명이 필요 없습니다. 자체 호스팅 노드는 **인트로스펙션만**: 실행하며, 모든 테넌트에 대해 토큰을 발급할 수 있고 절대 공유되지 않는 대칭 Guardian JWT 검증기 시크릿을 보유하지 않으므로 모든 요청은 여러분의 서버에 대해 인증됩니다. 여기에 도달할 수 없는 노드는 응답하지 않고 요청을 거부하며, 이를 변경하는 설정은 없습니다. Tuist 관리 노드도 동일한 인증을 실행합니다. 유일한 차이점은 검증 키도 함께 보유하여 토큰만으로도 대부분의 요청을 처리할 수 있다는 점입니다.

## 네트워킹 {#networking}

노드는 **아웃바운드** 연결을 맺으며, 이는 활성화하는 통합 기능에 따라 다릅니다:

- 토큰 인트로스펙션을 위한 Tuist 서버(`KURA_AUTH_TUIST_URL`), 등록 하트비트(`KURA_REGISTRATION_URL`), 사용량(`KURA_CONTROL_PLANE_URL` 또는 `KURA_AUTH_TUIST_URL`), 브리지 토폴로지 등록을 포함합니다. 또한
- 브리지 토폴로지에서는 복제를 위해 관리되는 메시의 피어 게이트웨이와도 연결합니다.

개발자와 CI는 노드의 `KURA_ADVERTISED_HTTP_URL` (그리고 멀티 노드 메시의 경우 노드 간에 피어 포트로 연결됩니다)에 접근할 수 있어야 합니다. 이 주소는 **네트워크 내에서만 접근 가능하면**. 됩니다. 공개 인터넷에 노출될 필요는 없습니다.

## 동작 방식 {#behavior}

- **브리지.** 부팅 시 노드가 등록되고, 관리되는 메시의 전체 캐시를 가져온 후 링의 서비스 멤버로 전환됩니다. 초기 가져오기는 한 번만 발생하며 WAN 환경에서는 캐시 크기에 따라 시간이 걸릴 수 있습니다. 그 이후에는 노드의 쓰기 작업이 관리되는 메시로 지속적으로 전파됩니다. 노드 참여 후 관리되는 메시의 다른 곳에 기록된 새로운 아티팩트는 아직 노드로 지속적으로 전파되지 않으므로(계획된 개선 사항), 참여 시점의 가져오기를 실시간 미러가 아닌 스냅샷으로 취급하세요.
- **독립형.** 노드는 인프라에서 격리된 메시로 실행됩니다. 복제가 이루어진다면 자체 노드 간에만 발생합니다. 구성 시 Tuist의 역할은 컨트롤 플레인으로 제한됩니다. 대시보드 가시성, 캐시 엔드포인트 광고, 사용량 측정 및 토큰 인트로스펙션만 제공하며, 노드를 프로비저닝하거나 업그레이드하거나 피어링하거나 노드 내부에 접근하지 않습니다.

## 확인 {#verify}

```bash
curl --fail-with-body http://localhost:4000/ready   # 200 once the node has joined and is serving
curl --fail-with-body http://localhost:4000/up      # liveness + mesh membership
```

브리지 노드는 `state: joining` 메시를 가져오는 동안 `state: serving` 상태를 보고하고, 동기화가 완료되면 **여러분의 노드는 또한** 등록된 노드 **계정의** 캐시

페이지에 등록 하트비트가 시작되면 표시됩니다. `tuist cache` 원격 캐싱을 확인하려면

## 캐시되지 않은 캐시 가능한 대상과 함께 실행하고 Kura 로그에서 업로드 성공을 확인하세요. 종료 상태가 0인 것만으로는 아티팩트가 저장되었는지 확인할 수 없습니다. {#upgrading}

```bash
docker compose pull
docker compose up -d
```

업그레이드", "노드는 한 버전 차이까지 나란히 실행되도록 설계되었으므로, 여러 노드에 대한 롤링 업그레이드가 안전합니다.
