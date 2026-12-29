---
{
  "title": "자체 호스팅 캐시",
  "titleTemplate": ":title | 캐시 | 가이드 | Tuist",
  "description": "자체 호스팅 캐시 노드를 배포하고 Tuist에 연결합니다."
}
---

# 자체 호스팅 캐시 {#self-hosted-cache}

자체 호스팅 캐시 노드를 사용하면 빌드 아티팩트와 캐시 메타데이터를 빌드 출력을 생성하고 소비하는 머신과 가깝게 유지할 수 있습니다. CI, 개발자 사무실, 원격 워크스테이션 또는 지역 컴퓨팅 클러스터 전반에 걸쳐 캐시 지연 시간이 중요한 경우에 사용하세요.

목표는 중앙 캐시가 우연히 가까이 있는 하나의 환경뿐만 아니라 모든 곳에서 낮은 지연 시간의 캐싱을 제공하는 것입니다. 각 캐시 노드는 로컬 디스크에서 읽기 및 쓰기를 처리하며, 메시는 아티팩트와 메타데이터를 피어 간에 복제하여 시간이 지남에 따라 다른 위치에서도 동일한 캐시의 이점을 누릴 수 있도록 합니다.

> [!NOTE]
> Tuist의 자체 호스팅 캐시 노드는 [Kura](https://github.com/tuist/tuist/tree/main/kura), Tuist의 분산형 캐시 메시를 기반으로 구축되었습니다. Kura는 캐시 노드의 데이터 플레인으로, 캐시 읽기 및 쓰기를 처리하고 로컬 상태를 디스크에 저장하며 아티팩트와 메타데이터를 피어 노드로 복제합니다.

## Tuist와 자체 호스팅 캐시 {#how-self-hosted-cache-fits-with-tuist}

Tuist의 관리형 캐시는 `https://<account>.cache.tuist.dev`을(를) 사용합니다. 자체 호스팅 Tuist 서버를 사용하는 경우 CLI는 서버의 `TUIST_CACHE_ENDPOINTS` 설정에서 캐시 URL을 가져옵니다. 이 값을 기본 캐시 서버 또는 로드 밸런서의 URL로 설정하세요. 여러 URL이 포함된 경우 첫 번째 URL이 사용됩니다.

다음에 연결된 비공개/사용자 정의 캐시 노드는 **호스팅된 Tuist 서버**, 에 대해 개발자 셸 및 CI에서 명시적 엔드포인트를 설정하세요:

```sh
export TUIST_CACHE_ENDPOINT=https://cache.example.com
```

이 재정의는 두 서버 유형 모두에서 우선 적용되며, 자체 호스팅 Tuist 서버에서는 선택 사항입니다. Xcode 캐시 데몬의 경우 설정 후 `tuist setup cache` 을(를) 다시 실행하여 LaunchAgent가 업데이트된 환경을 수신하도록 하세요.

자체 호스팅 Tuist 서버는 정적 구성에서 엔드포인트를 가져옵니다. Tuist 호스팅 서버의 노드는 자격 증명으로 인증하고 자체 등록합니다. 노드가 [요청을 인증할지](#authorize-requests)결정한 후, 아래 두 섹션 중 하나로 배포한 다음 [노드를 Tuist에 연결](#connect-nodes-to-tuist).

## 요청 인증 {#authorize-requests}

`KURA_AUTH_TUIST_URL`은 노드에 토큰을 확인할 Tuist 서버를 알려줍니다. 아래 배포 예시에서는 이를 설정하므로, 공용 포트의 캐시 요청에는 계정에 대한 유효한 Tuist 토큰이 필요합니다.

> [!WARNING]
> **`KURA_AUTH_TUIST_URL`이 없는 노드는 개방 상태입니다.** 포트에 접근할 수 있는 모든 사람이 빌드 결과물을 읽고 덮어쓸 수 있으며, 이를 통해 개발자와 CI 빌드에 자신의 코드를 삽입할 수 있습니다. 자체 호스팅 서버에서는 <.localized_link href="/guides/server/self-host/server#network-trusted-access">네트워크 신뢰 기반 접근</.localized_link>을 통해 네트워크의 모든 사람이 로그인 없이 캐시를 읽고 덮어쓸 수도 있지만, 노드는 여전히 유효하지 않은 토큰과 다른 계정의 요청은 거부합니다. 두 방식 모두 신뢰하는 네트워크에서만 사용하세요.

다음 세 가지 값이 필요합니다.

- **Tuist 서버 URL:** `https://tuist.dev` 또는 자체 호스팅 서버의 URL입니다.
- **클라이언트 ID 및 시크릿**, 은 노드가 해당 서버에서 토큰을 확인할 때 사용합니다. Tuist 호스팅 서버에서는 [노드 자격 증명을 생성합니다](#generate-a-node-credential). 자체 호스팅 서버에서는 <.localized_link href="/guides/cache/self-host#control-plane-client">쌍을 직접 생성</.localized_link>하여 서버에도 설정합니다.
- **계정의 [영구 테넌트 식별자](#match-the-tenant-identifier).** 노드는 다른 계정의 요청을 거부하므로, 인증이 켜져 있을 때는 기본값인 `default`가 작동하지 않습니다.

> [!WARNING]
> **계정 이름을 변경하면 인증이 사용 중인 노드에서 모든 사용자의 접근이 차단될 수 있습니다.** 노드가 새 이름을 학습할 때까지 이전 이름과 새 이름 모두에 대한 요청을 거부합니다. `KURA_TENANT_ID`는 원래 값으로 유지하세요. [등록한](#enroll-the-node-on-boot) 노드는 자체적으로 새 이름을 학습하지만, 등록하려면 대시보드에서 생성한 자격 증명과 Tuist 관리 캐시 리전이 필요합니다. 대다수 자체 호스팅 서버를 포함해 이러한 조건이 충족되지 않는 경우, [contact@tuist.dev](mailto:contact@tuist.dev) 로 계정을 변경하기 전에, 또는 이미 변경된 계정에 대해 인증을 켜기 전에 문의해 주세요.

> [!중요]
> `KURA_AUTH_TUIST_URL`은 공용 포트만 보호합니다. 피어 포트(이 예시에서는 7443)는 토큰을 확인하지 않으며, 여기에 접근할 수 있는 모든 사람이 캐시를 읽고, 쓰고, 삭제할 수 있습니다. 다른 노드만 접근하도록 허용하거나, [mTLS로 보호하세요](#build-a-cache-mesh).

이미 `default` 테넌트로 실행 중인 노드의 인증을 켜려면 테넌트도 변경해야 합니다. 아티팩트는 테넌트별로 저장되므로 노드는 기존 아티팩트를 더 이상 사용하지 않습니다. 메시 환경에서는 모든 노드를 변경해야 합니다. 노드는 서로 아티팩트를 복사하므로, 개방된 노드에 누군가 기록한 아티팩트가 다른 노드로 전달될 수 있습니다.

신뢰할 수 없는 사람이 캐시가 개방된 동안 접근할 수 있었다면, 모든 노드를 중지하고 데이터 볼륨을 모두 비운 다음 다시 시작해야 합니다. 다른 노드가 실행 중인 상태에서 비우면 오래된 아티팩트가 다시 복사됩니다. 노드를 등록했다면 Tuist 관리 노드에도 해당 아티팩트가 남아 있을 수 있으므로, [contact@tuist.dev](mailto:contact@tuist.dev) 로 먼저 문의해 주세요.

네트워크에서 이미 노드 접근을 제어하고 있거나 로컬 테스트를 실행 중인 경우, 노드를 개방 상태로 유지할 수 있습니다. `KURA_AUTH_ENABLED=false`로 설정하고 `KURA_AUTH_TUIST_URL`은 설정하지 마세요. 노드에 접근할 수 있는 모든 사람이 캐시를 읽고, 덮어쓰고, 정리할 수 있습니다.

Helm 차트에서는 `auth.enabled`를 기본값으로 두고 values 파일에서 변수를 설정하세요. `auth.enabled: false`만으로는 설정되지 않습니다.

```yaml
extraEnv:
  - name: KURA_AUTH_ENABLED
    value: "false"
```

> [!중요]
> **모든 노드에 두 변수 중 하나를 설정하세요.** 둘 다 설정하지 않은 노드도 캐시를 제공하지만, 누가 요청하는지 확인할 수 없어 시작할 때마다 경고를 기록하고 `tuist clean --remote`를 거부합니다. 이후 버전에서는 둘 중 하나 없이는 시작되지 않습니다.

## Kubernetes에 배포 {#deploy-on-kubernetes}

Kura는 GitHub Container Registry를 통해 Helm 차트로 배포됩니다. Kura를 `StatefulSet`  영구 볼륨, 피어 검색을 위한 헤드리스 서비스, HTTP 및 gRPC 트래픽을 위한 일반 서비스와 함께 배포합니다.

노드의 자격 증명을 Secret에 저장한 다음, 인증을 켜고 차트를 설치하세요.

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

`auth.enabled`와 `auth.tuistUrl`을 함께 설정하세요. URL만 설정하면 차트가 인증을 끄고, `auth.enabled`만 설정하면 노드가 시작되지 않습니다.

동일한 클러스터 내의 자체 호스팅 Tuist 서버에 대해 기본 캐시 엔드포인트를 구성하세요:

```yaml
server:
  cacheEndpointUrl: "http://kura.kura.svc.cluster.local:4000"
```

이렇게 하면 서버 파드에서 `TUIST_CACHE_ENDPOINTS` 이(가) 설정됩니다. 개발자 머신과 CI에서 도달할 수 있는 주소를 사용하세요. 위의 클러스터 로컬 서비스 이름은 클러스터 내부에서 실행되는 클라이언트에 적합합니다.

> [!중요]
> 모든 Kura 노드는 자체 `KURA_DATA_DIR`를 소유해야 합니다. Kura는 데이터 디렉터리에 애플리케이션 수준 작성자 잠금을 적용하며 정확히 하나의 프로세스가 이를 소유할 것으로 예상합니다. Kubernetes에서는 파드당 하나의 영구 볼륨을 사용하세요. Kubernetes 외부에서는 여러 프로세스가 동일한 마운트된 디렉터리를 가리키지 않도록 하세요.

## Kubernetes 없이 배포 {#deploy-without-kubernetes}

Kura는 VM 또는 베어메탈 호스트에서 일반 컨테이너로 실행할 수도 있습니다. 이 모드에서는 프로세스 감독, 영구 스토리지, 라우팅 및 피어 검색을 직접 관리해야 합니다.

최소한 각 노드에는 영구 데이터 디렉터리, 임시 디렉터리, 공개 캐시 포트(하나의 리스너가 HTTP 캐시 API와 REAPI gRPC를 모두 처리), 내부 피어 URL, 그리고 정적 피어 목록 또는 검색 메커니즘 중 하나가 필요합니다.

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

자체 호스팅 Tuist 서버에서 개발자 머신과 CI가 도달할 수 있는 기본 캐시 URL을 구성하세요:

```bash
TUIST_CACHE_ENDPOINTS=https://cache.example.com
```

## 노드를 로드 밸런서 뒤에 배치 {#load-balancers}

클라이언트는 각 캐시 엔드포인트 URL을 HTTP와 gRPC 모두에 사용합니다. HTTP는 상태 확인 및 HTTP 캐시 API에, gRPC는 모듈 캐시 및 Bazel의 원격 캐시에 사용됩니다. 클라이언트와 Kura 사이의 모든 인그레스, 로드 밸런서 또는 CDN은 동일한 호스트 이름과 포트에서 두 프로토콜을 모두 전달해야 합니다. 이는 클라이언트가 받는 모든 엔드포인트에 적용되는데, CLI가 가장 빠르게 응답하는 엔드포인트를 선택하기 때문입니다. gRPC가 Kura에 도달하지 못하면 CLI는 원격 모듈 캐싱을 사용할 수 없다고 경고하고 로컬 모듈 캐시만 사용합니다.

다음 경로 접두사를 HTTP/2를 통한 gRPC로 Kura에 라우팅하고, 나머지는 HTTP로 라우팅하세요:

| 경로 접두사 | 사용 주체 |
| --- | --- |
| `/build.bazel.remote.execution.v2.` | 모듈 캐시, Bazel |
| `/google.bytestream.` | 모듈 캐시, Bazel |
| `/build.bazel.remote.asset.v1.` | Bazel |
| `/google.devtools.build.v1.` | Bazel 빌드 이벤트 |

Kura는 일반 텍스트 HTTP/2(h2c)를 `KURA_PORT`, TLS를 통한 HTTP/2는 `KURA_HTTPS_PORT` 일 때 `KURA_PUBLIC_TLS_CERT_PATH` 및 `KURA_PUBLIC_TLS_KEY_PATH` 이(가) 설정된 경우입니다. 프록시가 ingress-nginx처럼 요청 간에 업스트림 연결을 재사용한다면, `KURA_GATEWAY_GRPC_PORT` 로 설정하고 해당 포트로 gRPC 트래픽을 전송하세요. 이 포트는 gRPC만 처리하므로 HTTP/1.1과 gRPC 요청은 연결을 공유하지 않습니다.

다음과 같이 gRPC 라우트를 구성하세요:

- 요청 본문 크기 제한 없음. 업로드는 단일 요청으로 최대 2GiB의 파일 하나를 전송합니다.
- 요청 및 응답 버퍼링이 해제되어 있습니다.
- 읽기, 전송 및 유휴 시간 초과는 최소 300초여야 합니다.

Kura는 gRPC 상태 확인 서비스를 제공하지 않습니다. HTTP를 통해 노드의 상태를 확인하려면 `/ready`를 호출하세요. 로드 밸런서에 gRPC 상태 확인이 필요한 경우, `/build.bazel.remote.execution.v2.Capabilities/GetCapabilities` 을(를) 호출하고 gRPC 상태 코드 `0` 및 `16`를 허용하세요. 인증이 활성화된 노드는 토큰 없는 요청에 대해 `16` (`UNAUTHENTICATED`).

### ingress-nginx {#load-balancers-ingress-nginx}

Helm 차트를 사용할 때, HTTP 인그레스는 `/` 에 유지하고 동일한 호스트에 대한 gRPC 인그레스를 추가하세요. TLS는 HTTP 인그레스에서만 선언합니다:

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

gRPC 대상 그룹에는 HTTPS 리스너가 필요합니다. 해당 리스너에서:

1. 기본 규칙을 프로토콜 버전이 `HTTP1` 에 `KURA_PORT`, HTTP를 통한 상태 확인은 `/ready`.
2. 프로토콜 버전이 `gRPC`인 두 번째 대상 그룹을 생성합니다. 프로토콜 `HTTP` 에 `KURA_GATEWAY_GRPC_PORT` (또는 `KURA_PORT`), 또는 프로토콜 `HTTPS` 에 `KURA_HTTPS_PORT`로 설정합니다. 상태 확인은 위에서 설명한 대로 구성합니다.
3. 경로 패턴 `/build.bazel.remote.execution.v2.*`, `/google.bytestream.*`, `/build.bazel.remote.asset.v1.*`, 그리고 `/google.devtools.build.v1.*` 을(를) 두 번째 대상 그룹으로 전달하는 규칙을 추가합니다.
4. 로드 밸런서의 유휴 시간 초과 시간을 최소 300초로 늘립니다.

### CDN {#load-balancers-cdns}

노드 앞에 있는 CDN은 gRPC를 지원해야 하며 방화벽 규칙에서 gRPC 경로를 차단해서는 안 됩니다. 클라이언트는 최대 2MiB의 청크로 큰 아티팩트를 업로드하고 노드에서 이를 조립하므로, 큰 요청 본문이나 긴 업로드 시간이 필요한 요청은 없습니다. 모듈 캐시와 Xcode 컴파일 캐시는 이렇게 동작하며, Bazel도 다음 플래그로 빌드된 경우 이렇게 동작합니다: `--experimental_remote_cache_chunking` (Bazel 8.7 및 9.1 이상). 해당 플래그가 없으면 Bazel은 각 출력을 단일 요청으로 업로드하므로, CDN은 큰 요청 본문과 가장 느린 링크에서 가장 큰 출력에 필요한 만큼 긴 시간이 소요되는 업로드도 허용해야 합니다. CDN이 이러한 요구 사항을 충족할 수 없는 경우, 클라이언트에 이를 우회하는 호스트 이름(예: DNS 전용 레코드)을 제공하세요.

#### Cloudflare {#load-balancers-cloudflare}

모듈 캐싱은 모든 요금제에서 프록시된 Cloudflare 호스트 이름을 통해 작동합니다. 영역에서:

1. 다음에서 **Network**, 사용 설정 **gRPC**.
2. 다음에서 **SSL/TLS**, 암호화 모드를 다음으로 설정 **Full** 또는 **Full (strict)**. Cloudflare는 443 포트에서 오리진에 연결하므로, 오리진은 해당 포트에서 TLS를 제공해야 하며 ALPN을 통해 HTTP/2를 지원해야 합니다.
3. WAF 사용자 지정 규칙이나 관리형 규칙이 위에 나열된 gRPC 경로를 차단하지 않는지 확인하세요.

Cloudflare는 오리진이 약 2분 동안 응답을 시작하지 않으면 요청을 종료합니다. 없이 Bazel 업로드는 `--experimental_remote_cache_chunking` 마지막 바이트가 도착한 후에만 응답을 받기 때문에, Cloudflare에서는 해당 업로드가 이 시간보다 오래 걸리면 실패합니다.

## 노드를 Tuist에 연결 {#connect-nodes-to-tuist}

클라이언트 라우팅을 구성하고 노드를 Tuist에 등록하여 대시보드에 주소, 준비 상태 및 사용량이 표시되도록 하세요.

다음에서는 **자체 호스팅 Tuist 서버**, 다음으로 엔드포인트를 정적으로 선언합니다 `TUIST_CACHE_ENDPOINTS`, `TUIST_CACHE_ENDPOINT` , 위의 배포 섹션에 나와 있습니다. CLI는 첫 번째로 구성된 URL을 사용합니다.

개별 클라이언트에 대해 해당 URL을 재정의합니다. **다음에서는**, Tuist 호스팅 서버 `TUIST_CACHE_ENDPOINT` 설정

> [!중요]
> **!중요**
>
> Enterprise 플랜 **그리고 다음을 찾습니다** Self-hosted servers

### 섹션은 해당 플랜을 사용하는 계정에만 표시됩니다. {#generate-a-node-credential}

노드 자격 증명 생성 **캐시**, Cache **그리고 다음을 찾습니다**. Self-hosted servers **다음을 선택합니다** Generate credential

을(를) 선택하여 클라이언트 ID와 시크릿을 생성합니다.

이 자격 증명은 생성한 계정의 트래픽만 인증합니다.', '시크릿은 한 번만 표시되며 대화 상자를 닫으면 복구할 수 없으므로 노드가 읽는 시크릿 저장소에 바로 복사하세요. 자격 증명을 취소하면 해당 자격 증명을 사용하는 모든 노드의 인증이 즉시 중단되므로, 사용 중인 자격 증명을 취소하기 전에 대체 자격 증명을 생성하세요.

### 부트 시 노드 등록 {#enroll-the-node-on-boot}

노드를 시작하는 권장 방법은 등록입니다.  `KURA_ENROLL_ON_BOOT` 노드에 자격 증명과 자체 피어 URL을 부여합니다:

```bash
KURA_ENROLL_ON_BOOT=true
KURA_AUTH_TUIST_URL=https://tuist.dev
KURA_CONTROL_PLANE_URL=https://tuist.dev
KURA_CONTROL_PLANE_CLIENT_ID=<client ID>
KURA_CONTROL_PLANE_CLIENT_SECRET=<client secret>
KURA_NODE_URL=https://kura-1.internal:7443
```

노드의 다른 필수 설정인 포트, 리전, 데이터 및 임시 디렉터리, `KURA_OTEL_*` 변수에 이를 추가하세요. `http://` 피어 URL은 등록된 노드의 시작을 막으므로 `KURA_PEERS`는 설정하지 마세요. `KURA_TENANT_ID`도 설정하지 않거나 영구 테넌트로 설정하세요. 등록은 사용자가 설정한 값을 덮어쓰지 않습니다.

노드를 등록하려면 컨테이너로 실행하세요. Helm 차트에는 등록을 위한 설정이 없으며, 기본 `http://` 피어 URL은 등록된 노드의 시작을 막습니다.

노드는 로컬에서 키 쌍을 생성하므로 개인 키가 외부로 유출되지 않으며, 서명된 피어 인증서, 계정 CA, 테넌트 식별자, 피어 목록을 수신합니다. 이는 수동으로 구성해야 하는 모든 항목을 대체합니다. 등록된 노드에는 `KURA_TENANT_ID`, `KURA_PEERS`, 피어 TLS 설정이 필요 없습니다. 단, `KURA_AUTH_TUIST_URL`은 필요하며, 등록만으로는 [권한 부여](#authorize-requests).

다음 변수를 `KURA_INTERNAL_TLS_*` 설정하지 않은 상태로 둡니다. 등록은 인증서 자료를 다음 디렉터리에 기록합니다: `tls` 디렉터리를 다음 경로 아래에 `KURA_DATA_DIR`. 인증서를 직접 제공하는 경우에만 이 경로를 직접 설정합니다. 자세한 내용은 다음을 참조하세요: [캐시 메시 구축](#build-a-cache-mesh).

계정의 메시에 처음 참여하는 노드는 링의 서비스 멤버가 되기 전에 계정의 기존 캐시를 가져옵니다. 데이터 볼륨은 전체 캐시 크기에 맞게 조정하고, 광역 링크를 통한 첫 참여는 시간이 걸릴 수 있습니다. 노드는 다음을 보고합니다: `joining` 완료될 때까지 상태를 보고하며, 완료되면 `serving`.

### 엔드포인트 공개 {#advertise-the-endpoint}

등록을 통해 메시에 참여합니다. 등록은 노드의 클라이언트 대상 주소와 준비 상태를 Tuist에 보고합니다. 등록 변수를 설정하세요:

```bash
KURA_REGISTRATION_URL=https://tuist.dev/_internal/kura/mesh/registrations
KURA_ADVERTISED_HTTP_URL=https://kura-1.example.com:4443
```

노드는 180초 리스를 기준으로 60초마다 하트비트를 전송합니다. 리스가 만료되면 Tuist는 해당 등록을 사용할 수 없는 것으로 간주합니다. Tuist는 노드를 호출하지 않으므로, 클라이언트가 접근할 수 있기만 하면 되고 인터넷에서 직접 접근할 필요는 없습니다.

### 노드 서비스 상태 확인 {#verify-the-node-is-serving}

대시보드의 **캐시** 에서 노드는 다음 항목 아래에 표시됩니다: **등록된 노드** 엔드포인트, 리전, 상태, 마지막 하트비트 정보가 함께 표시됩니다. 전혀 표시되지 않는 노드는 등록 엔드포인트에 도달하지 못했거나 인증에 실패한 것입니다. 표시되었다가 사라지는 노드는 하트비트를 중단했거나 준비 상태 보고를 중단한 것입니다.

### 계정의 영구 테넌트 식별자 사용 {#match-the-tenant-identifier}

`KURA_TENANT_ID`는 계정의 영구적인 캐시 식별자입니다. 이름이 변경된 적이 없는 계정의 경우 소문자 계정 핸들과 동일합니다. 이름을 변경한 후에는 교체 노드를 포함한 모든 노드에서 원래 값을 유지해야 합니다. 값을 변경하면 다른 스토리지 네임스페이스가 선택되며, 계정 이름을 변경해도 저장된 아티팩트는 마이그레이션되지 않습니다. 계정의 현재 URL에서 추론하기보다는 이미 요청을 인증하는 노드의 테넌트를 재사용하거나 등록 시 반환된 `tenant_id`를 사용하세요. 자체 호스팅 서버에서는 계정의 `kura_tenant_id` 데이터베이스 필드를 확인할 수도 있습니다. 열린 노드에서 `default`를 복사하지 마세요.

컨트롤 플레인은 하트비트의 테넌트를 자격 증명에서 확인된 계정과 비교하며, 불일치하는 경우 다음 오류로 거부합니다 `409 tenant_mismatch`, 따라서 잘못된 값을 가진 노드는 인증에 성공하더라도 절대 등록되지 않습니다.

> [!중요]
> Helm 차트의 기본값은 `default`입니다. 노드를 등록하기 전에 계정의 테넌트 식별자로 변경하세요. 등록을 수행하는 컨테이너는 등록 과정에서 값이 자동으로 제공되므로 이 값을 설정하지 않아도 됩니다.

등록을 수행하지 않는 노드는 `KURA_TENANT_ID`가 필요하며, 해당 값 없이는 시작되지 않습니다. 변수가 설정되어 있지만 값이 비어 있으면 등록이 비활성화되어 대시보드에 아무것도 표시되지 않고 오류도 보고되지 않습니다. 노드가 정상 상태이지만 다음에서 누락된 경우 **등록된 노드**, 이 변수를 먼저 확인하세요.

### 클라이언트가 접근할 수 있는 공개 URL 선택 {#choose-an-advertised-url}

클라이언트가 접근할 수 있는 주소를 다음에 사용하세요: `KURA_ADVERTISED_HTTP_URL` 그리고 Tuist 서버 또는 CLI에 구성된 캐시 URL에도 사용하세요.

내부 전용 호스트 이름은 이를 사용하도록 구성된 모든 클라이언트가 해당 이름을 확인하고 접근할 수 있는 경우에 적합합니다. 다른 네트워크에 있는 클라이언트의 경우 공유 가능한 접근 주소를 사용하거나 각 환경에 접근 가능한 캐시 노드를 구성하세요.

## 캐시 메시 구축 {#build-a-cache-mesh}

캐시 메시지를 사용하면 필요한 컴퓨팅 리소스 옆에 캐시 용량을 배치할 수 있습니다. 기업은 주요 CI 러너 근처에 하나의 노드를, 유럽의 개발자 근처에 또 다른 노드를, 미국 사무실이나 지역 빌드 클러스터 근처에 또 다른 노드를 실행할 수 있습니다. 각 위치는 가장 가까운 노드에서 읽고 쓰며, Kura는 백그라운드에서 아티팩트와 메타데이터를 복제하므로 다른 위치의 이후 빌드에서 동일한 결과를 재사용할 수 있습니다.

메시는 노드가 Kura의 내부 피어 포트에서 서로 통신할 수 있을 때만 작동합니다. 이 피어 플레인은 Tuist 클라이언트가 사용하는 공용 캐시 엔드포인트와 분리되어 있습니다. Kura는 이를 사용하여 멤버십을 확인하고, 새로 가입한 노드를 백필하며, 로컬 쓰기가 수락된 후 아티팩트를 복제합니다.

다음 상황에서는 피어 플레인을 [mTLS](https://en.wikipedia.org/wiki/Mutual_authentication) 로 보호할 것을 강력히 권장합니다. 노드가 지역, 클라우드, VPC, 사무실 또는 캐시 배포에 완전히 비공개되지 않은 네트워크를 통해 통신하는 경우입니다. mTLS가 활성화되면 Kura는 구성된 CA에서 서명한 인증서를 제시하는 피어에게만 내부 복제 엔드포인트를 제공합니다. 피어 인증서는 노드가 서로를 호출하는 데 사용하는 DNS 이름을 포함해야 하며, 피어 URL은 `https://` 내부 포트에서 이를 사용해야 합니다.

> [!NOTE]
> Tuist 호스팅 컨트롤 플레인에 등록하는 노드는 등록 중에 피어 인증서와 계정 CA를 받으므로, 아래의 수동 단계는 등록하지 않는 메시에만 적용됩니다.

예를 들어, 이 명령은 개인 CA와 작은 메시의 모든 노드에 마운트할 수 있는 하나의 피어 인증서를 생성합니다. DNS 이름을 `KURA_NODE_URL` 및 `KURA_PEERS`.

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

### 노드 간 동기화 {#catch-up-between-nodes}

메시에 가입하거나 재가입하는 노드는 **백필합니다.**: 각 피어의 항목을 최신순으로 탐색하여 누락된 부분을 가져오는 방식이며, 라이브 복제는 피어가 보이는 동안 발생한 쓰기를 처리합니다. 백필 패스는 피어의 최신 항목에서 노드의 세그먼트 링 호라이즌과 마지막으로 완료된 패스 중 더 오래된 것까지 소급하여 적용되므로, 노드는 최근 데이터를 보유하도록 보장되지만 반드시 모든 데이터를 보유하는 것은 아닙니다. `KURA_BACKFILL_MARGIN_PERCENT` 은(는) 호라이즌이 얼마나 멀리까지 소급되는지를 설정합니다.

메시를 실행하기 전에 알아두어야 할 두 가지 결과가 있습니다.

- 노드는 `/ready` 세그먼트 링이 `KURA_BACKFILL_READY_RING_PERCENT` 가득 차거나 **또는** 첫 번째 백필 주기가 안정화되면 상태를 보고하며, 이후 프로세스 수명 동안 준비 상태가 유지됩니다. 이후 피어 상태가 변동되어도 서비스 중인 노드가 로테이션에서 제외되는 일은 없습니다.
- 피어가 충분히 오랫동안 연결할 수 없는 상태가 되어도 주기가 안정화됩니다. 따라서 유일한 피어가 다운된 노드는 거의 또는 전혀 데이터를 보유하지 않은 상태에서 준비 상태가 됩니다. 이 노드는 오류 대신 캐시 미스를 반환합니다. `/status/rollout` 을(를) 보고 `backfill_initial_cycle` (`pending`, `complete` 또는 `degraded`)를 사용하여 이 차이를 기준으로 롤아웃을 게이트할 수 있습니다.

**백필 변경을 통한 메시 업그레이드.** 백필 이전의 Kura 릴리스는 현재 제거된 다른 피어 프로토콜을 통해 캐치업했습니다. 백필을 실행하는 릴리스로 모든 노드를 롤링하십시오. **그 전에** 백필만 지원하는 릴리스를 적용해야 합니다. 두 프로토콜의 노드는 서로 캐치업할 수 없습니다. 웜 노드는 볼륨에서 계속 서비스를 제공하지만 격차를 좁히는 것을 중단하며, 해당 기간 동안 빈 볼륨에서 시작하는 노드는 절대 준비 상태가 되지 않습니다. 차트는 `KURA_BACKFILL_ENABLED=true` 을(를) 자동으로 설정하므로 차트 우선 업그레이드가 이를 처리합니다. 단일 `helm upgrade` 으로 차트와 이미지를 함께 이동하는 방식은 이를 처리하지 않습니다.

mTLS 외에도 네트워크 수준 제한을 사용하십시오. Kubernetes에서 Kura를 `StatefulSet` 로 실행하고 각 파드에 하나의 영구 볼륨과 피어 검색을 위한 헤드리스 서비스를 구성한 다음, 동일한 캐시 배포에 속한 파드 사이에서만 내부 피어 포트를 허용합니다. 예를 들어 `NetworkPolicy`을(를) 사용합니다. Kubernetes 외부에서는 각 노드에 안정적인 DNS 이름 또는 IP 주소를 할당하고 다른 노드의 내부 URL로 메시를 시딩한 다음, 캐시 노드만 피어 포트에 접근할 수 있도록 방화벽 규칙 또는 보안 그룹을 사용하십시오. 공용 캐시 트래픽은 내부 피어 플레인이 아닌 공용 HTTP 또는 gRPC 엔드포인트를 통해 진입해야 합니다.

## 구성 {#configuration}

Helm 차트는 `values.yaml`의 일반 런타임 설정을 렌더링합니다. Kubernetes 없이 Kura를 실행하는 경우 동일한 변수를 프로세스에 직접 설정하십시오. 차트가 직접 매핑하지 않는 변수는 `extraEnv` 또는 `extraEnvFrom`.

| 환경 변수 | 설명 | 필수 | 기본값 | Helm 값 |
| --- | --- | --- | --- | --- |
| `KURA_PORT` | 공개 캐시 포트. 하나의 리스너가 HTTP 캐시 API, 헬스 엔드포인트, Bazel/Buck2 REAPI gRPC(h2c)를 처리합니다. | 예 | 기본값 없음 | `service.httpPort` |
| `KURA_INTERNAL_PORT` | Kura 피어가 사용하는 내부 HTTP 또는 mTLS 포트입니다. | 예 | 기본값 없음 | `peerTls.internalPort` |
| `KURA_TENANT_ID` | 노드의 기본 테넌트 식별자입니다. | 예 | 기본값 없음 | `config.tenantId` |
| `KURA_REGION` | 메트릭 및 복제 상태에 사용되는 리전 레이블입니다. | 예 | 기본값 없음 | `config.region` |
| `KURA_TMP_DIR` | 스테이징된 요청 본문 및 멀티파트 어셈블리를 위한 임시 디렉터리입니다. | 예 | 기본값 없음 | 고정값 `/var/cache/kura/tmp` |
| `KURA_TMP_DIR_MAX_BYTES` | 허용되는 최대 스테이징 바이트 `KURA_TMP_DIR` 요청이 백프레셔를 받기 전 | 아니요 | `8589934592` | `config.tmpDirMaxBytes` |
| `KURA_DATA_DIR` | 메타데이터 상태 및 세그먼트 파일을 위한 영구 디렉터리입니다. | 예 | 기본값 없음 | 고정값 `/var/cache/kura` |
| `KURA_NODE_URL` | 다른 피어가 이 노드에 접근하는 데 사용하는 표준 내부 URL입니다. | 예 | 기본값 없음 | Pod DNS 이름과 다음에서 파생됨 `peerTls.internalPort` |
| `KURA_PEERS` | 디스커버리가 수렴되기 전에 사용되는 시드 피어 목록입니다. | 아니요 | `KURA_NODE_URL` | StatefulSet 레플리카에서 파생됨 |
| `KURA_DISCOVERY_DNS_NAME` | 자동 피어 디스커버리에 사용되는 DNS 이름입니다. | 아니요 | 비활성화됨 | 다음에 의해 활성화됨 `config.discovery.enabled` |
| `KURA_INTERNAL_TLS_CA_CERT_PATH` | 피어 mTLS를 인증하는 데 사용되는 CA 인증서입니다. | 아니요 | 비활성화되거나 다음 조건에서 파생됨 `KURA_DATA_DIR` 노드가 등록될 때 | `peerTls.enabled` 및 `peerTls.caCertFileName` |
| `KURA_INTERNAL_TLS_CERT_PATH` | 내부 피어 mTLS 리스너에서 사용하는 인증서입니다. | 아니요 | 비활성화되거나 다음 조건에서 파생됨 `KURA_DATA_DIR` 노드가 등록될 때 | `peerTls.enabled` 및 `peerTls.certFileName` |
| `KURA_INTERNAL_TLS_KEY_PATH` | 내부 피어 mTLS 리스너에서 사용하는 개인 키입니다. | 아니요 | 비활성화되거나 다음 조건에서 파생됨 `KURA_DATA_DIR` 노드가 등록될 때 | `peerTls.enabled` 및 `peerTls.keyFileName` |
| `KURA_PUBLIC_TLS_CERT_PATH` | 공동 호스팅 HTTPS 리스너에서 TLS를 종료하는 데 사용되는 인증서(`KURA_HTTPS_PORT`). | 아니요 | 비활성화됨 | `extraEnv` |
| `KURA_PUBLIC_TLS_KEY_PATH` | 쌍을 이루는 개인 키 `KURA_PUBLIC_TLS_CERT_PATH`. | 아니요 | 비활성화됨 | `extraEnv` |
| `KURA_HTTPS_PORT` | 동일한 공동 호스팅 HTTP + gRPC 인터페이스를 제공하는 TLS 포트(ALPN 협상). 공개 TLS 경로가 설정된 경우에만 바인딩됩니다. | 아니요 | `4443` | `extraEnv` |
| `KURA_GATEWAY_GRPC_PORT` | 업스트림 연결을 재사용하는 프록시를 위해 gRPC API만 제공하는 평문 HTTP/2 포트입니다. 자세한 내용은 다음을 참조하세요. [노드를 로드 밸런서 뒤에 배치](#load-balancers). | 아니요 | 비활성화됨 | `service.gatewayGrpcPort` |
| `KURA_FILE_DESCRIPTOR_POOL_SIZE` | 요청 및 백그라운드 I/O를 위한 파일 디스크립터 할당량입니다. | 아니요 | 자동 파생 | `config.fileDescriptors.poolSize` |
| `KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS` | FD 백프레셔로 체크아웃이 실패하기 전에 요청이 대기하는 시간입니다. | 아니요 | `5000` | `config.fileDescriptors.acquireTimeoutMs` |
| `KURA_SEGMENT_HANDLE_CACHE_SIZE` | 고정된 세그먼트 읽기 핸들의 최대 수입니다. | 아니요 | 자동 파생 | `config.fileDescriptors.segmentHandleCacheSize` |
| `KURA_DRAIN_COMPLETION_TIMEOUT_MS` | 종료 시 진행 중인 HTTP 및 gRPC 작업을 위한 유예 시간입니다. | 아니요 | `240000` | `config.shutdown.drainCompletionTimeoutMs` |
| `KURA_MEMORY_SOFT_LIMIT_BYTES` | Kura가 선택적 메모리 사용을 줄이기 시작하는 소프트 메모리 워터마크입니다. | 아니요 | 자동 파생 | `config.memory.softLimitBytes` |
| `KURA_MEMORY_HARD_LIMIT_BYTES` | Kura가 복제를 일시 중지하고 핫 캐시를 정리하는 하드 메모리 워터마크입니다. | 아니요 | 자동 파생 | `config.memory.hardLimitBytes` |
| `KURA_MANIFEST_CACHE_MAX_BYTES` | 인메모리 매니페스트 캐시의 최대 크기입니다. | 아니요 | 자동 파생 | `config.memory.manifestCacheMaxBytes` |
| `KURA_MAX_KEYVALUE_BYTES` | 요청별 키-값 페이로드의 최대 크기입니다. | 아니요 | `1048576` | `config.memory.maxKeyvalueBytes` |
| `KURA_METADATA_STORE_MAX_OPEN_FILES` | 메타데이터 저장소를 위해 예약된 파일 디스크립터 할당량입니다. | 아니요 | 자동 파생 | `config.metadataStore.maxOpenFiles` |
| `KURA_METADATA_STORE_MAX_BACKGROUND_JOBS` | 메타데이터 저장소의 백그라운드 플러시 및 압축 동시성입니다. | 아니요 | 자동 파생 | `config.metadataStore.maxBackgroundJobs` |
| `KURA_METADATA_STORE_READ_CACHE_BYTES` | 메타데이터 저장소 읽기 캐시의 용량입니다. | 아니요 | 자동 파생 | `extraEnv` |
| `KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES` | 메타데이터 쓰기 버퍼링을 위해 예약된 총 메모리 할당량입니다. | 아니요 | 자동 파생 | `extraEnv` |
| `KURA_METADATA_STORE_WRITE_BUFFER_BYTES` | 플러시 전 각 메타데이터 쓰기 버퍼의 크기입니다. | 아니요 | 자동 파생 | `extraEnv` |
| `KURA_METADATA_STORE_MAX_WRITE_BUFFERS` | 메모리에 유지되는 메타데이터 쓰기 버퍼의 최대 개수입니다. | 아니요 | 자동 파생 | `extraEnv` |
| `KURA_MULTIPART_UPLOAD_TTL_MS` | 진행 중인 멀티파트 업로드가 만료되기 전까지 대기할 수 있는 시간입니다. | 아니요 | `86400000` | `extraEnv` |
| `KURA_MULTIPART_JANITOR_INTERVAL_MS` | Kura가 오래된 멀티파트 업로드를 스캔하는 주기입니다. | 아니요 | `600000` | `extraEnv` |
| `KURA_BACKFILL_MARGIN_PERCENT` | 가장 최신 세그먼트부터 역순으로 계산하여 백필 패스가 도달할 수 있는 범위를 제한하는, 생성 순서대로 정렬된 세그먼트 링의 비율입니다. | 아니요 | `40` | `config.backfill.marginPercent` |
| `KURA_BACKFILL_READY_RING_PERCENT` | 첫 번째 백필 주기를 아직 실행 중인 노드가 준비 상태로 보고하는 세그먼트 링의 포화도입니다. | 아니요 | 절반 `KURA_BACKFILL_MARGIN_PERCENT` | `config.backfill.readyRingPercent` |
| `KURA_BACKFILL_BATCH_BYTES` | 단일 백필 데이터 배치를 구성할 때 기준이 되는 바이트 임계값이며, 이 크기를 초과하는 항목은 개별적으로 가져옵니다. | 아니요 | `33554432` | `config.backfill.batchBytes` |
| `KURA_TOKIO_WORKER_THREADS` | Tokio 워커 스레드 수입니다. | 아니요 | 자동 파생 | `extraEnv` |
| `KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | OTLP 추적 엔드포인트입니다. 추적을 비활성화하려면 비워 두세요. | 아니요 | 비활성화됨 | `config.telemetry.otlpTracesEndpoint` |
| `KURA_OTEL_SERVICE_NAME` | OpenTelemetry 서비스 이름입니다. | 예 | 기본값 없음 | Helm의 Pod 이름 |
| `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` | OpenTelemetry 배포 환경입니다. | 예 | 기본값 없음 | `config.telemetry.deploymentEnvironment` |
| `KURA_SENTRY_DSN` | 패닉 및 오류 보고를 위한 Sentry DSN입니다. | 아니요 | 비활성화됨 | `extraEnv` 또는 `extraEnvFrom` |
| `KURA_NODE_COUNTRY` | 노드가 실행되는 데이터센터의 ISO 3166-1 alpha-2 국가 코드이며, 내보낸 트레이스에 다음으로 기록됩니다: `geo.country.iso_code`. | 아니요 | 다음에서 파생: `KURA_REGION` 접두사가 국가 코드인 경우 | `extraEnv` |
| `KURA_NODE_SUBDIVISION` | 해당 데이터센터의 ISO 3166-2 하위 구역(예: `US-CA`), 다음으로 기록됨: `geo.region.iso_code`. | 아니요 | 설정 안 함 | `extraEnv` |
| `KURA_AUTH_ENABLED` | 호출자가 유효한 Tuist 토큰을 제시해야 합니다. `KURA_AUTH_TUIST_URL`을 설정하는 것만으로도 인증이 활성화되며, 이 값을 `false`로 설정한다고 해서 비활성화되지 않습니다. 인증 없이 노드를 실행하려면 URL 설정을 해제하세요. URL이 설정되지 않은 상태에서 `false`로 설정하면 시작 경고 없이 의도적으로 노드를 열린 상태로 유지하며, 노드에 접근할 수 있는 모든 사용자가 캐시를 정리할 수 있습니다. | 아니요 | 비활성화됨 | `auth.enabled` 또는 `false` 설정 시 `extraEnv` |
| `KURA_AUTH_TUIST_URL` | 노드가 인증을 요청할 Tuist 서버입니다. 자체적으로 인증을 활성화합니다. | 인증이 활성화된 경우 필수 | 기본값 없음 | `auth.tuistUrl` |
| `KURA_AUTH_TUIST_CONNECT_TIMEOUT_MS` | 해당 서버 호출에 대한 연결 시간 초과입니다. | 아니요 | `500` | `extraEnv` |
| `KURA_AUTH_TUIST_REQUEST_TIMEOUT_MS` | 해당 서버 호출에 대한 요청 시간 초과입니다. | 아니요 | `1500` | `extraEnv` |
| `KURA_AUTH_JWT_SECRET` | 노드가 자체적으로 읽을 수 있는 토큰의 공유 비밀로, 왕복을 건너뜁니다. 서명 및 검증 모두 수행하므로 노드와 서버가 동일한 신뢰 경계에 있는 경우에만 사용해야 합니다. 자체 호스팅 노드는 일반적으로 이를 설정하지 않은 상태로 둡니다. | 아니요 | 비활성화됨 | `extraEnv` 또는 `extraEnvFrom` |
| `KURA_AUTH_JWT_PUBLIC_KEY` | 서버가 캐시 토큰 서명에 사용하는 키 쌍의 공개 부분으로, 하나 이상 연결된 PEM 블록 형태입니다. 토큰을 발급할 수는 없지만 읽을 수 있으며, 인터넷에 노출된 노드가 보유해야 하는 구성입니다. 다음과는 상호 배타적입니다: `KURA_AUTH_JWT_SECRET`. | 아니요 | 비활성화됨 | `extraEnvFrom` |
| `KURA_AUTH_JWT_ALGORITHM` | 해당 키의 알고리즘: `HS256`, `HS384` 또는 `HS512` 시크릿과 함께, `ES256` 공개 키와 함께. | 아니요 | `HS256` 시크릿과 함께, `ES256` 공개 키와 함께 | `extraEnv` |
| `KURA_AUTH_JWT_ISSUER` | 토큰에 포함되어야 하는 발급자. | 아니요 | 선택 안 함 | `extraEnv` |
| `KURA_AUTH_JWT_AUDIENCES` | 토큰에 포함되어야 하는 쉼표로 구분된 대상. | 아니요 | 선택 안 함 | `extraEnv` |
| `KURA_AUTH_CACHE_MAX_ENTRIES` | 각 인증 및 권한 부여 캐시에 유지되는 최대 항목 수. | 아니요 | `100000` | `extraEnv` |
| `KURA_ENROLL_ON_BOOT` | 부팅할 때마다 노드를 제어 플레인에 등록하여 피어 인증서를 프로비저닝하고 `KURA_TENANT_ID` 및 `KURA_PEERS`. | 아니요 | 비활성화됨 | 차트에서 지원하지 않음 |
| `KURA_CONTROL_PLANE_URL` | 노드가 등록할 Tuist 서버. | 등록 시 필수 | 기본값 없음 | `extraEnv` |
| `KURA_CONTROL_PLANE_CLIENT_ID` | 대시보드에서 생성된 노드 자격 증명의 클라이언트 ID. | 인증, 인롤먼트 또는 등록 시 필수 | 기본값 없음 | `extraEnv` 또는 `extraEnvFrom` |
| `KURA_CONTROL_PLANE_CLIENT_SECRET` | 클라이언트 시크릿과 쌍을 이루는 `KURA_CONTROL_PLANE_CLIENT_ID`. | 인증, 인롤먼트 또는 등록 시 필수 | 기본값 없음 | `extraEnv` 또는 `extraEnvFrom` |
| `KURA_REGISTRATION_URL` | 노드가 클라이언트 대상 엔드포인트를 알리며 등록 하트비트를 전송하는 절대 URL. | 등록 시 필수 | 기본값 없음 | `extraEnv` |
| `KURA_ADVERTISED_HTTP_URL` | 제어 플레인이 클라이언트에 전달하는 클라이언트 대상 캐시 URL. 계정의 모든 클라이언트에서 접근할 수 있어야 합니다. | 등록 시 필수 | 기본값 없음 | `extraEnv` |
| `KURA_REGISTRATION_INTERVAL_MS` | 등록 하트비트 주기. 리스는 여러 번의 누락된 하트비트 동안 유효하므로, 단일 하트비트 유실로는 엔드포인트가 제거되지 않습니다. | 아니요 | `60000` | `extraEnv` |

내부 피어 mTLS를 활성화하면 `KURA_INTERNAL_TLS_CA_CERT_PATH`, `KURA_INTERNAL_TLS_CERT_PATH`, 그리고 `KURA_INTERNAL_TLS_KEY_PATH` 함께. `KURA_NODE_URL` 및 다음의 모든 값은 `KURA_PEERS` 반드시 사용해야 합니다 `https://` 내부 피어 포트와 함께.
