---
{
  "title": "서버",
  "titleTemplate": ":title | 자체 호스팅 | 서버 | 가이드 | Tuist",
  "description": "여러분의 인프라에 Tuist 서버를 배포하는 방법을 알아보세요."
}
---
# 서버 {#server}

인프라를 더 세밀하게 제어해야 하는 조직을 위해 Tuist 서버의 자체 호스팅 버전을 제공합니다. 이 버전을 사용하면 자체 인프라에 Tuist를 호스팅하여 데이터를 안전하게 보호하고 비공개로 유지할 수 있습니다.

> [!WARNING]
> **라이선스 필요**
>
> Tuist를 자체 호스팅하려면 유효한 유료 라이선스가 필요합니다. Tuist의 온프레미스 버전은 Enterprise 플랜을 사용하는 조직에서만 이용할 수 있습니다. 이 버전에 관심이 있으시면 다음 주소로 문의해 주세요. [contact@tuist.dev](mailto:contact@tuist.dev).

## 릴리스 주기 {#release-cadence}

Tuist 서버와 Kura 캐시 서버는 세 가지 GHCR 이미지 채널을 통해 배포됩니다. **canary** (매 커밋마다 `main`), **release candidate** (매주 월요일에 생성되어 일주일간 검증되며), **stable** (다음 주 월요일에 승격됩니다). stable 릴리스만 `:latest`로 이동하며 기본적으로 적용됩니다. canary와 release candidate는 태그를 고정하여 직접 선택하는 GitHub 사전 릴리스입니다. Server와 Kura는 <.localized_link href="/cli/release/channels">Tuist CLI의 릴리스 일정</.localized_link>과 보조를 맞춰 매주 동일한 주기로 릴리스됩니다..

저희는 [시맨틱 버전 관리](https://semver.org/) 예측 가능한 버전 관리와 호환성을 보장하기 위함입니다. 메이저 버전은 자체 호스팅 사용자와의 조율이 필요한 Tuist 서버의 호환성 파괴 변경 사항을 나타냅니다. 메이저 버전이 변경될 것이라고 예상할 필요는 없으며, 만약 변경이 필요할 경우 원활한 전환을 위해 여러분과 긴밀히 협력할 것입니다.

각 채널이 어떻게 생성되는지, 배포 환경에서 특정 채널을 고정하는 방법, 그리고 스테이징 환경에서 다음 릴리스를 충분히 검증하는 동안 프로덕션은 변경 주기가 긴 안정 버전으로 유지하는 권장 전략에 대해서는 <.localized_link href="/guides/server/self-host/release/channels">릴리스 채널</.localized_link> 페이지를 참조하세요.

## 브라우저 세션 업그레이드 {#browser-session-upgrade}

브라우저 세션은 인증된 페이지 요청이나 LiveView 상호작용 없이 7일이 지나면 만료되며, 인증 후 최대 30일 이내에 만료됩니다. '로그인 상태 유지'는 동일한 서버 측 세션을 복원할 뿐이며 두 기한을 모두 연장할 수 없습니다. 활동 상태는 분당 한 번 체크포인트되므로, 유휴 세션은 최대 59초 일찍 만료될 수 있습니다. WebSocket 하트비트, 자동 재연결 및 백그라운드 업데이트는 활동을 갱신하지 않습니다. 이 기한은 머신 자격 증명이나 API 토큰 수명에 영향을 주지 않습니다.

업그레이드된 애플리케이션 프로세스를 시작하기 전에 추가 마이그레이션 `users_tokens`을 실행하세요. 기존 행은 백필되지 않으며, 생성 시간이 비활성 상태 및 절대 만료 시간을 결정하므로 SSO가 적용된 조직에 액세스하려면 새로 인증해야 합니다. 콜백의 제공자, 발급자 또는 검증된 Workspace, 그리고 사용자 지정 SSO 연결은 서버 측에 저장되어 조직의 현재 설정과 비교됩니다. 연결된 계정만으로는 세션 인증을 증명할 수 없습니다.

정책을 적용된 것으로 간주하기 전에 모든 웹 서비스 복제본을 업그레이드하세요. 이전 바이너리는 기존 60일 세션을 계속 수락할 수 있으며 새로운 LiveView 경계를 적용하지 않습니다. 혼합 버전은 스키마는 호환되지만 정책은 동등하지 않습니다. 사용자가 다시 로그인해야 할 것입니다. 이전 바이너리로 롤백하면 이러한 제어가 약해집니다. 스키마 롤백이 필요한 경우, 새 필드를 삭제하기 전에 해당 필드를 읽는 모든 바이너리를 중지하세요. 재인증을 피하기 위해 이전 세션을 연장하거나 출처를 추론하지 마세요.

## 인증 앱 MFA {#authenticator-app-mfa}

서버에는 네이티브 인증 앱(TOTP) 2단계 인증이 포함되어 있습니다. 대시보드에는 아직 링크가 없으며, 이후 릴리스에서 설정 진입점이 추가됩니다. 활성화 플래그, 호스팅 서비스 종속성 또는 ID 제공자 자격 증명이 필요하지 않습니다. PostgreSQL, 아래 마이그레이션, TOTP 인증 앱, 그리고 모든 서비스 복제본이 공유하는 안정적인 암호화 키(`TUIST_SECRET_KEY_ENCRYPTION`, 실패 시 `TUIST_SECRET_KEY_BASE`로 폴백)만 있으면 됩니다. 서버와 인증 앱의 시계를 동기화하세요. MFA 인증 및 5분당 5회 실패 코드 공유 한도는 Redis가 아닌 PostgreSQL 행 잠금을 사용합니다.

설정을 진행하려면 최근 5분 이내에 로그인하고, TOTP 인증 앱에 설정 키를 입력한 후, 앱에서 생성한 코드를 확인해야 합니다. 일회용 복구 코드 10개가 한 번만 표시되므로 안전하게 보관하세요. 인증 요소를 비활성화하려면 최근 로그인 기록과 사용되지 않은 인증 앱 또는 복구 코드가 필요합니다. 인증 요소를 변경하면 다른 브라우저 세션이 모두 무효화됩니다. 비밀번호를 재설정해도 MFA는 제거되지 않습니다. 단, 한 가지 예외가 있습니다. SCIM 프로비저닝으로 생성되거나 이름이 변경된 계정의 이메일 주소를 처음 인증할 때, 조직에서 미리 등록했을 수 있는 경우이므로 Tuist는 이전에 등록된 인증 앱을 제거합니다. 계정 소유자가 이미 계정을 클레임했거나, 이미 연결된 로그인을 통해 다시 접속하거나, 조직의 신뢰 로그인 도메인에 이메일 주소가 있거나, `TUIST_OPERATOR_EMAIL_DOMAIN`에 이메일 주소가 있는 경우에는 인증 앱이 유지됩니다. 그렇지 않은 경우, 이 구현에서는 인증 요소를 분실했을 때 이메일 인증만으로 우회하거나 관리자가 우회할 수 있는 기능을 제공하지 않습니다.

등록 후에는 페더레이션 로그인을 포함한 모든 새로운 브라우저 로그인에서 세션을 발급받거나 브라우저 기반 CLI/기기 인증을 완료하기 전에 네이티브 2차 인증이 필요합니다. 비밀번호 직접 입력 및 Apple API 로그인은 등록된 사용자를 거부하고 브라우저 로그인을 사용하도록 안내합니다. 등록된 사용자의 새로운 이메일 에이전트 클레임은 MFA가 인증된 브라우저 세션을 필요로 하며, 메일함 전용 레거시 클레임은 거부됩니다. 기존 API 토큰, 머신 자격 증명, 워크로드 ID 및 갱신 규칙은 변경되지 않습니다. 이는 선택적인 사용자별 지원이며, 조직 전체 MFA 의무화나 ID 제공자의 자체 MFA 정책 검증이 아닙니다. 조직 SSO는 네이티브 인증 요소 외에도 올바르게 구성된 제공자/발급자가 여전히 필요합니다.

등록, 로그인, 복구 코드 사용 또는 MFA 비활성화에는 이메일이 필요하지 않습니다. 인증 요소 변경 알림은 최선 노력으로 전송되며, 전송 실패 시에도 완료된 변경은 취소되지 않습니다.

별도의 추가 마이그레이션 `user_mfa`과/새 바이너리 적용 전에 `users_tokens.mfa_verified_at` 마이그레이션을 실행하세요. TOTP 시크릿은 기존 Vault 암호화 키를 사용하므로 해당 키와 백업을 보존하세요. 다음 업그레이드를 완료하세요 **MFA 등록을 허용하기 전 모든 인증 서비스 복제본에 대한**. 이전 바이너리는 네이티브 MFA를 우회할 수 있으므로 등록 후에는 정책 호환 롤백 대상이 될 수 없습니다. MFA 스키마를 삭제하면 등록 및 복구 상태가 손실되므로, 먼저 리더를 중지하고 암호화된 백업을 보관하세요. 혼합 버전 간 스키마 호환성은 MFA나 브라우저 세션 제어가 적용되고 있다는 증거가 아닙니다.

## OAuth 업그레이드 및 롤백 경계 {#oauth-upgrade-and-rollback-boundary}

기존 설치본에서 OAuth 엔티티 캐시를 제거하려면 단계별 업그레이드가 필요합니다. OAuth 캐시 무효화를 중지하는 버전을 배포하기 전에, 먼저 다음 출처의 권한 읽기 호환성 릴리스를 배포해야 합니다. [#14040](https://github.com/tuist/tuist/pull/14040) 까지 **모든 OAuth 리더 및 라이터**. 이 호환성 단계는 먼저 다음 릴리스 라인에 도입됩니다. **1.355** 릴리스 라인: `ghcr.io/tuist/tuist:1.355.0-rc.1`에 이 단계가 포함되어 있으며, 프로덕션 배포는 승격된 후 안정적인 `1.355.x` 릴리스를 사용해야 합니다. 1.354 이하 버전의 설치본은 무효화 제거가 포함된 이후 릴리스로 업그레이드하기 전에 이 단계를 반드시 완료해야 합니다. 1.355 라인은 호환성 전용으로 유지해야 하며, 무효화 제거를 이 라인에 백포트해서는 안 됩니다.

원래 호환성 커밋은 `ghcr.io/tuist/tuist:sha-c8e54471a425`로도 사용할 수 있습니다. 다른 이미지는 권한 읽기를 보존하고 **레거시 무효화를 유지하는** 경우에만 호환성 단계로 적합합니다. 오래된 소비자가 남아있는 동안 트래픽을 제공하기 전에 새로 고침 토큰 조회 인덱스를 포함하여 해당 단계의 일반 데이터베이스 마이그레이션을 실행하세요.

각 환경의 모든 웹 복제본, 백그라운드 워커, 예약된 작업 및 개별적으로 고정된 프로세서 이미지를 확인하세요. 무효화를 제거하기 전에 호환성 롤아웃이 완료될 때까지 기다리고 캐시를 읽는 바이너리가 남아있지 않은지 확인하세요. 자동 업그레이드 중에 부동 이미지 태그가 이 단계를 건너뛰지 않도록 하세요. 오래된 소비자가 없는 신규 설치본은 중간 배포가 필요하지 않습니다.

> [!WARNING]
> **권한 읽기 롤백 대상 유지**
>
> 무효화가 제거된 후, 일반적인 순차적 롤백은 #14040 또는 다른 권한 읽기 버전을 대상으로 해야 합니다. 무효화 프로세스가 모두 중지된 후에도 유지되는 OAuth 캐시 항목은 오래되었을 수 있으며, 재시작된 캐시 읽기 복제본이 피어에서 이를 가져올 수 있습니다.
>
> 추가로 롤백하려면 다음을 중지하고 드레이닝해야 합니다. **모든** 무효화 없는 OAuth 소비자를, 그 다음 캐시 읽기 소비자를 시작하기 전에 **모든** 유지되는 Boruta 캐시 참여자를 지우거나 교체해야 합니다. 유지되는 참여자가 다시 참여하지 못하도록 하세요. 인그레스만 드레이닝하거나 웹 복제본만 재시작하는 것으로는 충분하지 않습니다. 캐시를 지우거나 데이터베이스 마이그레이션을 자동으로 롤백하는 대신 Tuist 지원 담당자와 조율하여 이 복구를 수행하세요.

## 다중 복제본 클러스터링 {#multi-replica-clustering}

지원되는 다중 복제본 웹 배포는 인증 권한이 아닌, 복제본 간 Phoenix PubSub 및 Oban PG 알림을 위해 Erlang 클러스터링을 필요로 합니다. `server.cluster.enabled`가 false일 경우 차트는 하나의 복제본 이상으로 확장될 수 있는 오토스케일러를 포함한 다중 복제본을 거부합니다. 이전에 허용된 비클러스터 배포는 가드를 우회하지 말고 이 업그레이드를 계획해야 합니다. 멤버십을 변경하기 전에 무효화 제거를 포함하여 <.localized_link href="/guides/server/self-host/server#oauth-upgrade-and-rollback-boundary">OAuth 업그레이드 시퀀스</.localized_link>를 완료하세요.

시크릿 관리자를 사용하여 릴리스 네임스페이스에 비공개 쿠키 시크릿을 생성한 다음, 이름과 키를 구성하세요.

```yaml
server:
  replicaCount: 2
  cluster:
    enabled: true
    distributionPort: 9100
    cookieExistingSecret: tuist-server-cluster
    cookieExistingSecretKey: release-cookie
```

쿠키는 높은 엔트로피를 가져야 하며 모든 참여 웹 복제본에서 공유되어야 합니다. 게시된 이미지에 내장된 쿠키를 절대 사용하지 마세요. 배포 쿠키를 소유하게 되면 해당 노드에서 원격 실행이 허용됩니다. 분산 릴리스 시작 시 이제 누락된 비공개 `RELEASE_COOKIE` 또는 잘못된 포트를 거부하며, DNS 검색 없이 명시적으로 구성된 `RELEASE_DISTRIBUTION=name` 또는 `sname`도 포함됩니다. 비차트 배포는 `TUIST_CLUSTER_DNS_SERVICE`도 구성해야 합니다., `TUIST_CLUSTER_APP_NAME` 및 파드 IP/노드 이름을 일관되게 구성해야 합니다. 검색은 현재 IPv4 A 레코드를 사용합니다.

일반적인 서버 연결 `helm upgrade`에서 `cookieExistingSecret`을 비워두면 쿠키 시크릿이 생성되고 이후 업그레이드에서 현재 값이 재사용됩니다. 라이브 시크릿 조회가 없는 오프라인 `helm template`, Argo CD 및 기타 GitOps 렌더러는 해당 생성된 값을 유지할 수 없으므로, 별도로 관리되는 안정적인 시크릿이 지원하는 `cookieExistingSecret`을 사용해야 합니다. 라이브 클러스터를 암시적으로 순환시키기 위해 쿠키 키를 변경하지 마세요. 쿠키 순환에는 모든 참여자의 조정된 마이그레이션/재시작이 필요하며, 시크릿만 업데이트한다고 해서 기존 프로세스가 업데이트되지는 않습니다.

이미지 내장 쿠키를 사용한 첫 롤아웃은 모든 웹 복제본이 비공개 시크릿을 사용할 때까지 별도의 이전/신규 멤버십 섬을 형성합니다. 실시간 업데이트를 위한 마이그레이션 창을 계획하세요. 후속 순차적 배포는 혼합 버전 클러스터를 형성하므로, 실제 이전/신규 버전 간에 PubSub, Oban 알림 및 피어 교체를 검증하세요. 이러한 알림은 내구성 있는 전달 보장이 아닙니다. 호환되는 버전을 롤백할 때는 권한 읽기 롤백 이미지를 유지하고 동일한 비공개 쿠키를 보존하세요.

EPMD(TCP 4369) 및 구성된 배포 포트는 신뢰할 수 있는 서버 피어 간에만 허용해야 하며, 테넌트 워크로드나 공용 네트워크에서는 절대 허용하지 마세요. 환경에서 실제 인그레스/이그레스 격리를 확인하세요. NetworkPolicy를 렌더링한다고 해서 적용이나 백엔드 도달 가능성이 증명되는 것은 아닙니다. 지속적인 부하 하에 있는 두 개의 복제본 카나리는 승격 전에 가입, 순차적 교체 및 장애/복구를 통과해야 합니다. DNS는 피어를 검색하는 데 사용되며, 일시적인 실패 또는 부분적인 응답으로 인해 정상 노드를 연결 해제하는 데 사용되지 않습니다. 실제 노드 손실 및 OTP 파티션 방지는 여전히 적용됩니다. libcluster는 연결을 닫지 않고 유지 콜백에 대해 성공적인 "연결 해제" 작업을 로그에 기록할 수 있습니다. 해당 로그 줄이 아닌 노드 업/다운 이벤트나 `Node.list()`에서 실제 멤버십을 확인하세요.

## 지속적 배포 {#continuous-deployment}

프로덕션을 안정적인 마이너 라인(예: `ghcr.io/tuist/tuist:1.351`)에 고정하여 일상적인 업그레이드에서 백포트된 수정 사항만 배포하는 것을 권장합니다. 안정적인 라인은 릴리스 후보 채널에서 일주일 동안 소켓 테스트를 거친 후 매주 월요일 06:00 UTC에 승격됩니다. 카나리 또는 현재 릴리스 후보 태그의 스테이징 환경은 사용자에게 도달하기 전에 회귀를 포착합니다. 권장 고정 전략은 <.localized_link href="/guides/server/self-host/release/channels">릴리스 채널</.localized_link>을 참조하세요.

매니페스트를 수정하지 않고 안정화되는 즉시 새로운 기능을 도입하려면 `:latest`를 고정하세요. 이 태그는 매주 월요일 아침에 이동하므로 이에 따라 배포 창을 예약하세요. 다음은 해당 주기로 최신 안정적인 이미지를 확인하고 배포하는 GitHub Actions 워크플로우의 예입니다.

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

## 네트워크 신뢰 접근 {#network-trusted-access}

셀프 호스팅 설치 시 신뢰할 수 있는 네트워크의 개발자가 로그인 없이 인사이트를 제출하거나 캐시를 사용하거나, 또는 둘 다 수행할 수 있습니다. 대시보드 및 관리 기능은 여전히 인증이 필요합니다.

필요한 기능만 활성화:

| 서버 환경 변수 | 로그인 없이 허용 |
| --- | --- |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` | 빌드 및 테스트 인사이트 제출 |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS=true` | 캐시된 빌드 출력 읽기 및 쓰기 |

두 설정 모두 **기본적으로 비활성화되어 있으며**, 독립적이며, 비공개 프로젝트를 포함한 모든 계정과 프로젝트에 인스턴스 전체에 걸쳐 적용됩니다. 호스팅된 Tuist에서는 사용할 수 없으며 셀프 호스팅 라이선스를 대체하지 않습니다.

이전 `TUIST_NETWORK_TRUSTED_REPORT_PUBLISHING` 이름은 `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS`가 설정되지 않았을 때 호환성 폴백으로 유지됩니다.

> [!WARNING]
> 이 설정은 강제된 사내 네트워크 또는 VPN 경계 뒤에서만 활성화해야 합니다. 활성화된 엔드포인트에 접근할 수 있는 모든 사용자는 보고서를 제출하거나, 캐시 액세스가 활성화된 경우 캐시된 출력을 읽고 덮어쓸 수 있습니다. 이를 통해 위조된 텔레메트리, 캐시 중독, 용량 고갈이 발생할 수 있습니다. 보고 응답에서 비공개 프로젝트 핸들과 빌드 시스템이 노출될 수도 있습니다. Tuist는 VPN 멤버십을 확인하거나 전달된 IP 헤더를 멤버십 증명으로 신뢰하지 않습니다.

### 인스턴스 구성 {#network-trusted-instance-configuration}

1. 방화벽 또는 프라이빗 인그레스를 사용하여 Tuist 서버, 모든 Kura HTTP/gRPC 리스너, 그리고 모든 Bazel BES 인그레스를 신뢰할 수 있는 네트워크로 제한합니다.
2. 클라이언트를 업그레이드하기 전에 모든 서버 및 Kura 복제본을 업그레이드해야 합니다. `KURA_AUTH_TUIST_URL`과 제어 영역 자격 증명을 사용하여 Kura 인증을 활성화된 상태로 유지해야 합니다. 비활성화하면 이러한 제한이 우회됩니다. <.localized_link href="/guides/features/cache/self-hosting">셀프 호스팅 캐시 가이드</.localized_link>를 사용하여 캐시 엔드포인트를 구성하세요..
3. 관련된 모든 Tuist 서버 복제본에 위에서 원하는 변수를 설정한 다음 다시 시작하거나 재배포합니다. 정확히 `true` 값만 설정을 활성화합니다. 대시보드 토글이나 별도의 Kura 플래그는 없습니다.

### 클라이언트 구성 {#network-trusted-client-configuration}

각 호환 클라이언트에 최종 셀프 호스팅 서버 URL과 프로젝트를 구성합니다. 클라이언트는 자격 증명이 없을 때 활성화된 기능을 자동으로 검색하므로 클라이언트 측 옵트인이 필요 없습니다. 검색은 리디렉션을 따르지 않습니다. 기존 자격 증명은 계속 사용되며, 유효하지 않거나 새로 고침에 실패한 자격 증명은 익명 폴백 대신 오류를 발생시킵니다. 복구하려면 다시 로그인하거나 명시적으로 로그아웃하세요.

인사이트 액세스를 활성화하기 전에, 자격 증명을 공유하는 모든 도구를 손상되거나 거부된 자격 증명을 보존하고, 읽을 수 없는 자격 증명 디렉터리를 거부하며, 서명되지 않은 보고서에서 Git 원본을 생략하는 버전으로 업그레이드해야 합니다. 이전 도구는 자격 증명을 삭제하고 실수로 익명 폴백을 허용할 수 있으며, 서버만 업그레이드해서는 이 문제를 해결할 수 없습니다. 서버에 검색 지원이 없거나 이전 버전으로 롤백된 경우 클라이언트는 반드시 인증해야 합니다. 이전 `TUIST_NETWORK_TRUSTED_PUBLISHING` 클라이언트 설정은 더 이상 적용되지 않습니다.

- **인사이트:** 완료된 Xcode, Gradle, Elixir/Mix 및 Bazel 보고서만 제출하며, 아카이브, 첨부 파일, 커버리지, 샤드 계획 또는 기존 보고서 액세스는 지원하지 않습니다. 액터 클레임은 검증되지 않으며, 서명되지 않은 텔레메트리는 신뢰할 수 있는 테스트 증거나 자동화를 구동하지 않습니다. <.localized_link href="/guides/features/build-insights/xcode#network-trusted-publishing">Xcode</.localized_link>, <.localized_link href="/guides/features/build-insights/gradle#network-trusted-publishing">Gradle</.localized_link> 및 <.localized_link href="/guides/features/build-insights/elixir#network-trusted-publishing">Elixir</.localized_link> 가이드에서 클라이언트 설정 및 개인정보 보호 세부 정보를 확인하세요.
- **캐시:** 지원되는 CLI 컴파일/모듈 캐싱, Bazel 캐싱 및 Gradle 작업 캐싱. 캐시 삭제 및 원격 자산 다운로드에는 여전히 자격 증명이 필요합니다. 지원하지 않는 클라이언트는 계속 인증해야 합니다.
- **Bazel:** 보고서 작성에는 명시적인 `TUIST_BAZEL_BES_BACKEND`와 호환되는 Kura가 필요합니다. 캐시 및 보고서 옵션은 독립적으로 활성화됩니다. 자격 증명 또는 설정 중 하나를 변경한 후 `tuist bazel setup`을 다시 실행하고, 컴파일 캐시 구성을 변경한 경우 `tuist cache config`를 다시 실행하세요.

보고서 요청은 프로젝트당 8MB, 분당 60회, 하루 10,000회로 제한됩니다. 보고서는 포함할 수 있는 항목 수(예: 20,000개의 작업 또는 테스트 케이스)와 전체 JSON 구조에서도 제한을 받습니다. 대규모 저장소는 `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES`(서버의 50MB 요청 제한까지)와 모든 항목 및 구조 제한을 곱하는 `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER`를 사용하여 이러한 제한을 높일 수 있습니다. 제한을 초과하는 보고서는 HTTP 413으로 응답됩니다. 제한을 높이면 신뢰할 수 있는 네트워크의 누구나 비례하여 더 큰 요청을 보낼 수 있으므로 인그레스 본문 제한을 적절히 유지해야 합니다. 여러 복제본에서 배포 전체 할당량을 구성하려면 공유 Valkey를 구성하세요. 그렇지 않으면 제한이 프로세스별로 적용됩니다. 구성된 공유 할당량 백엔드를 사용할 수 없는 경우 서명되지 않은 보고서는 거부됩니다. 인그레스 연결, 본문 및 속도 제한도 함께 추가하세요.

### 네트워크 신뢰 기반 액세스 비활성화 {#disable-network-trusted-publishing}

관련 변수를 `false`로 설정한 다음 다시 시작 **관련된 모든 서버 복제본**. 오래된 복제본은 교체될 때까지 자격 증명 없는 요청을 계속 수락할 수 있습니다. 캐시 액세스는 마지막 복제본이 전환된 후 60초 이내에 새 요청에 대해 중지되며, 전송 중인 전송은 취소되지 않습니다. 즉시 해지가 필요한 경우 먼저 인그레스에서 트래픽을 차단하세요. 기존 보고서는 일반적인 가시성 및 보존 기간을 유지하며, 인증된 클라이언트는 계속 작동합니다.

## 런타임 요구 사항 {#runtime-requirements}

이 섹션에서는 인프라에 Tuist 서버를 호스팅하기 위한 요구 사항을 설명합니다.

### 호환성 매트릭스 {#compatibility-matrix}

Tuist 서버는 테스트를 거쳤으며 다음 최소 버전과 호환됩니다.

| 구성 요소 | 최소 버전 | 참고 |
| --- | --- | --- |
| PostgreSQL | 15 | |
| ClickHouse를 | {{minimum_supported_clickhouse_version}} | 분석에 필요 |

### Docker 가상화 이미지 실행 {#running-dockervirtualized-images}

서버는 [Docker](https://www.docker.com/) 이미지 형태로 배포되며, 경로는 [GitHub의 Container Registry](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry).

실행하려면 인프라에서 Docker 이미지 실행을 지원해야 합니다. 대부분의 인프라 제공업체는 프로덕션 환경에서 소프트웨어를 배포하고 실행하는 표준 컨테이너로 자리 잡았기 때문에 이를 지원합니다.

### Postgres 데이터베이스가 {#postgres-database}

Docker 이미지 실행 외에도 [Postgres 데이터베이스가](https://www.postgresql.org/) 관계형 데이터 저장에 필요합니다. 대부분의 인프라 제공업체는 서비스의 일환으로 Postgres 데이터베이스를 제공합니다(예: [AWS](https://aws.amazon.com/rds/postgresql/) & [Google Cloud](https://cloud.google.com/sql/docs/postgres)).

> [!NOTE]
> **마이그레이션**
>
> Docker 이미지의 진입점은 서비스를 시작하기 전에 대기 중인 스키마 마이그레이션을 자동으로 실행합니다.


### ClickHouse 데이터베이스 {#clickhouse-database}

Tuist는 [ClickHouse를](https://clickhouse.com/) 대용량 분석 데이터 저장 및 쿼리에 사용합니다. ClickHouse는 **필수** 이며, 빌드 인사이트와 같은 기능에 필요합니다. ClickHouse를 자체 호스팅할지, 호스팅 서비스를 사용할지 선택할 수 있습니다.

> [!NOTE]
> **마이그레이션**
>
> Docker 이미지의 진입점은 서비스를 시작하기 전에 대기 중인 ClickHouse 스키마 마이그레이션을 자동으로 실행합니다.

번들된 Docker Compose 및 Helm 내장 ClickHouse 구성은 이미지의 기본값인 `trace`에서 `information`으로 ClickHouse 텍스트 로그 레벨을 낮춥니다. 이는 `system.text_log` 볼륨의 대부분을 차지하는 부분입니다. 또한 둘 다 기본적으로 상한이 없는 ClickHouse 자체 `system.*` 운영 로그 테이블의 용량 상한을 설정할 수도 있지만, 기본적으로는 비활성화되어 있습니다. 자세한 내용은 아래를 참조하세요. 외부 ClickHouse 배포는 해당 ClickHouse 서비스에서 이러한 운영 로그를 직접 구성해야 합니다.

#### ClickHouse 복제 토폴로지 {#clickhouse-replication-topology}

Tuist 백엔드의 다중 복제본 ClickHouse는 ClickHouse Cloud에서만 지원됩니다. 자체 관리 ClickHouse는 단일 복제본입니다.

수집 마이그레이션은 일반 `MergeTree` 엔진을 생성합니다. Cloud에서는 이를 투명하게 `SharedMergeTree`로 변환하므로 쓰기가 공유 객체 스토리지에 저장되며 모든 복제본 수에서 작동합니다. 자체 관리 ClickHouse에서 `MergeTree`는 하나의 복제본에 있는 로컬 디스크에만 씁니다. 다중 복제본 설정은 연결된 사용자의 `database_replicated_allow_only_replicated_engine` 설정에 따라 복제본 간에 수집을 자동으로 분할하거나, `UNKNOWN_STORAGE: Only tables with a Replicated engine or tables which do not store data on disk are allowed in a Replicated database.` 오류와 함께 CREATE를 거부합니다.

자체 관리 ClickHouse에서는 하나의 복제본을 가진 하나의 샤드를 실행하고, ClickHouse 데이터 디렉터리를 정기적으로 백업하세요. 노드가 손실될 경우 대체할 수 있는 두 번째 복제본이 없습니다.

#### 운영 로그 보존 기간 제한 {#capping-operational-log-retention}

보존 기간은 `system.text_log`에, `system.query_log`, `system.query_thread_log`, `system.query_views_log`, `system.trace_log`, `system.metric_log`, `system.asynchronous_metric_log`, `system.part_log`에도 적용할 수 있습니다..

이 기능을 활성화하는 것은 이미 데이터가 존재하는 인스턴스에서 한 번만 수행되는 되돌릴 수 없는 작업이므로, 제공되는 번들 중 어느 것도 이를 자동으로 수행하지 않습니다. 보존 기간을 설정하면 해당 테이블 정의가 구성과 일치하지 않게 되므로, ClickHouse는 각 테이블의 이름을 변경하고 아래에 설명된 대로 새 테이블을 생성합니다. [대체된 로그 테이블](#superseded-log-tables). 남아 있는 구세대 테이블에는 지금까지 누적된 모든 데이터가 포함되어 있으며 자체 보존 기간이 없으므로, 동일한 단계에서 회수하지 않으면 디스크에 영구적으로 남게 되고 새 기간은 그때부터 기록되는 행에만 적용됩니다. 두 설정을 함께 활성화하세요:

```yaml
clickhouse:
  embedded:
    systemLogs:
      ttlDays: 14
      supersededTables: delete
```

해당 단일 `helm upgrade`는 독립적으로 완료됩니다. `ttlDays`를 빈 값에서 설정값으로 변경하면 드롭인 마운트가 추가되고 ClickHouse 파드가 롤링되기 때문입니다. 파드가 재시작되어 테이블이 대체되고, 업그레이드 후 Job이 이를 삭제합니다. Job 실행 전에 파드가 롤링되도록 `helm upgrade --wait`를 사용하여 배포하세요. 그렇지 않으면 Job이 확인한 후에 구세대 테이블이 나타나며, 다음 `helm upgrade`에서 이를 회수하게 됩니다.

Docker Compose를 사용할 경우, `docker-compose.yml`의 `clickhouse` 서비스에서 `clickhouse-log-ttl.xml` 볼륨 주석을 해제하고 `.env`에 두 변수를 설정하세요.:

```bash
CLICKHOUSE_SYSTEM_LOG_TTL_DAYS=14
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

공간을 회수한 후 `supersededTables`를 삭제할 수 있습니다./`CLICKHOUSE_SUPERSEDED_LOG_TABLES`를 다시 `ignore`로 설정하여, 이후 ClickHouse 업그레이드 시 히스토리가 자동으로 삭제되지 않도록 합니다.

#### 대체된 로그 테이블 {#superseded-log-tables}

ClickHouse는 시작 시 각 시스템 로그 테이블이 구성과 여전히 일치하는지 확인합니다. 일치하지 않으면 기존 테이블의 이름을 `system.<name>_0`, 그다음 `_1`로 변경합니다., `_2` 등으로 변경하고 새 테이블을 시작합니다. 이는 보존 기간을 변경하거나 시스템 로그 스키마가 변경되는 ClickHouse 업그레이드 시 발생합니다.

테이블 이름 변경은 데이터를 복사하지 않으므로 추가 디스크 공간을 소비하지 않습니다. 이후 대체된 테이블의 처리 방식은 원본 테이블에 따라 달라지는데, 대체된 시점에 활성 테이블이 가지고 있던 보존 정책을 그대로 유지하기 때문입니다. 보존을 처음 활성화할 때 대체되는 테이블은 보존 정책이 없으므로 지금까지 누적된 모든 히스토리를 보유하며 무기한 유지됩니다. 이후 기간을 변경하면 이미 TTL이 적용된 테이블이 대체되므로, 해당 데이터는 자동으로 만료되어 빈 테이블만 남게 됩니다. ClickHouse는 테이블 자체를 절대 삭제하지 않으므로, 장기간 운영되는 인스턴스에서는 어쨌든 테이블이 누적됩니다.

대체된 테이블은 기본적으로 유지되므로 업그레이드 시 운영 히스토리가 자동으로 삭제되지 않습니다. 대신 삭제하려면 정책을 `delete`로 설정하면 되며, 이는 `docker compose up` 및 각 `helm upgrade` 시 적용됩니다.:

```bash
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

Helm 차트를 사용하는 경우, 동일한 정책을 값으로 구성하세요.

```yaml
clickhouse:
  embedded:
    systemLogs:
      supersededTables: delete
```

대체된 테이블을 삭제하면 디스크 공간을 회수할 수 있습니다. 활성 테이블은 전혀 영향을 받지 않으며, 대체된 이후에 기록된 행 역시 마찬가지입니다.

정책을 변경하지 않고 한 번만 공간을 회수하려면 테이블을 수동으로 삭제하세요.

```sql
SELECT name FROM system.tables WHERE database = 'system' AND match(name, '_log_[0-9]+$');
DROP TABLE IF EXISTS system.text_log_0 SYNC;
```

`system` 데이터베이스는 `Atomic` 엔진을 사용하며, 일반적인 `DROP TABLE`을 `database_atomic_delay_before_drop_table_sec`(기본값 8분)만큼 지연시킵니다. `SYNC`는 데이터를 즉시 제거하므로, 디스크가 가득 차서 삭제할 때 원하는 동작입니다.


### 스토리지 {#storage}

파일(예: 프레임워크 및 라이브러리 바이너리)을 저장할 솔루션도 필요합니다. Tuist 서버는 서버 소유 아티팩트에 대해 S3 호환 스토리지 및 Azure Blob Storage를 지원합니다.

> [!TIP]
> **최적화된 캐싱**
>
> 캐시 지연 시간을 줄이는 것이 주된 목표라면 전체 서버를 자체 호스팅할 필요는 없을 수 있습니다. CI 또는 개발자 네트워크 근처에 자체 호스팅 Kura 노드를 배포하고 호스팅된 Tuist 서버나 자체 호스팅 서버에 연결할 수 있습니다.
>
> <.localized_link href="/guides/cache/self-host">자체 호스팅 캐시 가이드</.localized_link>를 참조하세요..


### 자체 호스팅 Kura 노드 {#self-hosted-cache-nodes}

자체 호스팅 Tuist 서버와 함께 자체 호스팅 Kura 노드를 사용하려면:

1. Tuist 서버에서 `KURA_CONTROL_PLANE_CLIENT_ID`와 `KURA_CONTROL_PLANE_CLIENT_SECRET`을 구성하세요. 클라이언트 ID는 **UUID여야 합니다.**. <.localized_link href="/guides/cache/self-host#control-plane-client">자체 호스팅 캐시 가이드</.localized_link>의 명령어를 사용하여 UUID와 임의의 시크릿을 생성하고 배포 시크릿에 저장하세요.
2. 동일한 컨트롤 플레인 자격 증명을 사용하여 <.localized_link href="/guides/cache/self-host">자체 호스팅 캐시 가이드</.localized_link>에 따라 Kura 노드를 배포하세요.
3. 각 Kura 노드에 `KURA_REGISTRATION_URL`과 `KURA_ADVERTISED_HTTP_URL`을 구성하세요. 등록 하트비트는 서버에 준비된 클라이언트 대상 Kura 엔드포인트 중 CLI에 광고할 수 있는 것을 알려줍니다.

## 구성 {#configuration}

서비스 구성은 런타임에 환경 변수를 통해 수행됩니다. 이러한 변수의 민감한 특성을 고려하여, 암호화하여 안전한 비밀번호 관리 솔루션에 저장하는 것을 권장합니다. Tuist는 이러한 변수를 세심하게 처리하여 로그에 절대 표시되지 않도록 합니다.

> [!NOTE]
> **시작 시 검사**
>
> 시작 시 필요한 변수가 검증됩니다. 누락된 변수가 있으면 시작이 실패하며 오류 메시지에 누락된 변수에 대한 상세 정보가 표시됩니다.


### 조직 분석 {#organization-context}

셀프 호스팅 서버는 기본적으로 조직 분석이 비활성화되어 있습니다. 로컬에서 일일 집계를 계산하려면 `TUIST_ORGANIZATION_CONTEXT_ENABLED=1`을 설정하고 서버와 워커를 재시작하세요. 권한이 있는 에이전트는 다음 도구를 통해 집계를 요청할 수 있습니다: [`get_organization_context` MCP 도구](/guides/features/agentic-coding/mcp).

매일 04:17 UTC에 백그라운드 작업이 ClickHouse에서 지난 7일간의 CI 테스트와 Xcode 빌드 활동을 읽어 PostgreSQL의 스냅샷을 갱신합니다. 첫 번째 갱신 이후 컨텍스트를 사용할 수 있습니다. Tuist는 48시간이 지난 스냅샷은 무시합니다.

### 라이선스 구성 {#license-configuration}

온프레미스 사용자는 라이선스를 받게 되며, 이를 환경 변수로 노출해야 합니다. 라이선스는 배포를 검증하고 서비스가 계약 조건 내에서 실행되고 있는지 확인하는 데 사용됩니다.

| 환경 변수 | 설명 | 필수 | 기본값 | 예시 |
| --- | --- | --- | --- | --- |
| `TUIST_LICENSE` | 서비스 수준 계약 체결 후 제공되는 라이선스입니다. 표준 라이선스 키 또는 서버가 외부 서비스에 연결할 수 없는 에어갭 환경에서 사용되는 base64로 인코딩된 인증서를 허용합니다. | 예 | | `******` |

> [!WARNING]
> **만료일**
>
> 라이선스에는 만료일이 있습니다. 라이선스가 30일 이내에 만료될 경우, 서버와 연동되는 Tuist 명령어 사용 중 경고가 표시됩니다. 라이선스 갱신을 원하시면 다음 주소로 문의해 주세요. [contact@tuist.dev](mailto:contact@tuist.dev).


### 기본 환경 구성 {#base-environment-configuration}

| 환경 변수 | 설명 | 필수 | 기본값 | 예시 |
| --- | --- | --- | --- | --- |
| `TUIST_APP_URL` | 인터넷에서 인스턴스에 접근하기 위한 기본 URL | 예 | | <https://tuist.dev> |
| `TUIST_SECRET_KEY_BASE` | 정보를 암호화하는 데 사용할 키(예: 쿠키의 세션) | 예 | | `c5786d9f869239cbddeca645575349a570ffebb332b64400c37256e1c9cb7ec831345d03dc0188edd129d09580d8cbf3ceaf17768e2048c037d9c31da5dcacfa` |
| `TUIST_SECRET_KEY_PASSWORD` | 해시된 비밀번호를 생성하기 위한 페퍼 | 아니요 | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS` | 무작위 토큰을 생성하기 위한 비밀 키 | 아니요 | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS` | 이전 `TUIST_SECRET_KEY_TOKENS`로, 로테이션 전에 발급된 토큰을 여전히 검증합니다. 토큰이 만료(30일)되면 제거하세요. | 아니요 | | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS_ACCESS_UNTIL` | 이전 키가 리프레시 토큰 외에는 검증하지 않게 될 때. 이전 키가 유출된 경우, 이전 설정을 사용하는 마지막 서버가 종료된 후 24시간으로 설정하세요. | 아니요 | | `2026-12-31T12:00:00Z` |
| `TUIST_SECRET_KEY_ENCRYPTION` | 민감한 데이터의 AES-GCM 암호화를 위한 키입니다. 32바이트를 초과하는 값은 처음 32바이트만 사용되므로 `TUIST_SECRET_KEY_ENCRYPTION_KEYS`를 사용하는 것을 권장합니다. | 아니요 | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_ENCRYPTION_KEYS` | 쉼표로 구분된 `id:base64` 암호화 키 목록으로, 각 키는 32바이트입니다(`openssl rand -base64 32`). 첫 번째 키는 새 데이터를 암호화하며, 나머지 키와 `TUIST_SECRET_KEY_ENCRYPTION`(id `V1`)은 기존 데이터를 계속 복호화합니다. `bin/tuist eval 'Tuist.Release.reencrypt_vault("<id>")'` 명령어로 기존 데이터를 현재 키로 이동하세요. | 아니요 | | `k2:3q2+7w...` |
| `TUIST_SECRET_KEY_ENCRYPTION_CURRENT_KEY` | `TUIST_SECRET_KEY_ENCRYPTION_KEYS`의 첫 번째 키가 아닌 다른 키로 새 데이터를 암호화해야 할 때 사용할 키의 ID | 아니요 | | `V1` |
| `TUIST_SSO_CLIENT_ASSERTION_PRIVATE_KEYS` | 조직이 클라이언트 비밀값 대신 `private_key_jwt`를 사용하여 OAuth2 SSO 공급자에 대해 Tuist를 인증할 수 있도록 하는 하나 이상의 RSA 개인 키(2048비트 이상)로, PEM 형식으로 연결됩니다. 첫 번째 키가 서명하며, 모든 키는 `/.well-known/sso-client-jwks.json`에 게시되고 각 키의 인증서는 `/.well-known/sso-client-certificates/<kid>.pem`에 게시됩니다. 키를 로테이션하려면 새 키를 추가하고 조직이 이를 등록한 후 첫 번째 위치로 이동시키면 됩니다. 이 키가 없으면 조직은 클라이언트 비밀값만 사용할 수 있습니다. | 아니요 | | |
| `TUIST_USE_IPV6` | `1`로 설정하면 앱이 IPv6 주소를 사용하도록 구성됩니다. | 아니요 | `0` | `1`|
| `TUIST_LOG_LEVEL` | 앱에 사용할 로그 수준 | 아니요 | `info` | [로그 수준](https://hexdocs.pm/logger/1.12.3/Logger.html#module-levels) |
| `TUIST_GITHUB_APP_NAME` | `https://github.com/apps/<slug>`에서 가져온 GitHub 앱의 슬러그입니다. 앱을 설치하는 데 필요합니다. <.localized_link href="/guides/server/self-host/server#platform-github">GitHub</.localized_link> 가이드를 참조하세요. | 아니요 | | `my-app` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | 자동 PR 댓글 게시와 같은 추가 기능을 활성화하기 위해 GitHub 앱에 사용되는 base64로 인코딩된 개인 키 | 아니요 | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` | |
| `TUIST_GITHUB_APP_PRIVATE_KEY` | 자동 PR 댓글 게시와 같은 추가 기능을 활성화하기 위해 GitHub 앱에 사용되는 개인 키입니다. **특수 문자로 인한 문제를 방지하기 위해 base64로 인코딩된 버전을 사용하는 것을 권장합니다.** | 아니요 | `-----BEGIN RSA...` | |
| `TUIST_OPERATOR_EMAIL_DOMAIN` | 이메일 주소가 `@<this-domain>`으로 끝나고 이를 제어할 수 있음을 증명한 사용자는 운영 URL(`/ops/*`)에 접근할 수 있습니다. 설정하지 않으면 아무도 접근할 수 없습니다. 자세한 내용은 [운영](#operations) | 아니요 | | `example.com` |
| `TUIST_SERVER_VERSION_IDENTIFIER` | 서버 인스턴스를 식별하기 위해 대시보드 내비게이션 바에 배지로 표시되는 레이블(예: 버전 번호 또는 브랜치 이름) | 아니요 | 개발 환경의 Git 브랜치 | `v1.2.3` |
| `TUIST_WEB` | 웹 서버 엔드포인트 활성화 | 아니요 | `1` | `1` 또는 `0` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS` | 로그인 없이 빌드 및 테스트 인사이트 제출을 허용합니다. 자세한 내용은 [네트워크 신뢰 접근](#network-trusted-access) 의 설정 및 보안 요구 사항을 참조하세요. | 아니요 | `false` | `true` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES` | 로그인 없이 제출된 보고서의 압축 전후 최대 본문 크기입니다. 서버의 50MB 요청 제한은 여전히 적용됩니다. 자세한 내용은 [네트워크 신뢰 접근](#network-trusted-access). | 아니요 | `8000000` | `20000000` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER` | 로그인 없이 제출된 보고서의 항목 및 구조 제한을 곱합니다. 자세한 내용은 [네트워크 신뢰 접근](#network-trusted-access). | 아니요 | `1` | `3` |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS` | 로그인 없이 캐시 읽기 및 쓰기를 허용합니다. 자세한 내용은 [네트워크 신뢰 접근](#network-trusted-access) 의 설정 및 보안 요구 사항을 참조하세요. | 아니요 | `false` | `true` |
| `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` | 트레이스를 전송할 OpenTelemetry Collector의 gRPC 엔드포인트 | 아니요 | | `http://localhost:4317` |
| `TUIST_LOKI_URL` | 로그를 푸시할 Loki 호환 엔드포인트의 기본 URL(예: Grafana Alloy 또는 Loki) | 아니요 | | `http://localhost:3100` |

> [!WARNING]
> **HTTPS를 통해 앱 제공**
>
> 세션 쿠키는 `Secure`로 플래그가 지정되므로, 일반 `http://`를 통하면 브라우저에서 이를 삭제하여 사용자가 로그인할 수 없습니다. 서버 앞에서 TLS를 종료하고(내부 CA의 인증서를 가진 역방향 프록시만으로 충분함), 내부 또는 VPN 전용 배포의 경우에도 `TUIST_APP_URL`을 `https://` URL로 설정하세요.

#### 역방향 프록시 뒤의 클라이언트 주소 {#client-addresses-behind-a-reverse-proxy}

서버는 클라이언트 주소를 기준으로 로그인 및 API 속도 제한을 설정하고 요청을 기록합니다. 역방향 프록시 뒤에서는 `X-Forwarded-For`에서 해당 주소를 읽으며, 프라이빗 네트워크(RFC 1918, 캐리어 등급 NAT, 루프백, 링크 로컬 또는 IPv6 고유 로컬 주소)에 있는 프록시가 작성한 내용만 신뢰합니다. 헤더에서 가장 오른쪽에 있는 공용 주소를 가져오므로 클라이언트가 헤더를 전송하여 자신의 주소를 선택할 수 없습니다. `203.0.113.7:51234`와 같이 포트가 포함된 항목도 읽힙니다.

프록시가 공용 주소에서 서버에 연결하는 경우, 서버는 헤더를 무시하고 모든 요청을 프록시에서 오는 것으로 간주하므로 모든 클라이언트가 하나의 속도 제한 예산을 공유합니다. 클라이언트별 제한을 유지하려면 프라이빗 네트워크를 통해 프록시를 서버에 연결하세요. 이전 버전에서는 모든 연결에서 가장 왼쪽에 있는 `X-Forwarded-For` 항목을 사용했습니다.

Kubernetes 클러스터의 다른 워크로드와 같이 신뢰할 수 없는 항목이 해당 프라이빗 네트워크를 통해 서버에 도달할 수 있는 경우, 자체적으로 이러한 헤더를 전송하고 주소를 선택할 수 있습니다. `TUIST_TRUSTED_PROXIES`를 쉼표로 구분된 주소, CIDR 범위 및 DNS 이름 목록으로 프록시에 설정하면, 서버는 해당 프록시에서 전달된 헤더만 신뢰합니다. DNS 이름은 5초마다 확인되므로, 인그레스 컨트롤러 Pod를 선택하는 헤드리스 Service는 Pod가 교체될 때 목록을 최신 상태로 유지합니다(예: `TUIST_TRUSTED_PROXIES=ingress-nginx-controller-peers.ingress-nginx.svc.cluster.local`). 다른 피어에서의 요청은 해당 피어에서 온 것으로 간주됩니다.

`TUIST_TRUSTED_PROXIES`가 설정되면 주소로 확인되지 않는 이름은 어떤 프록시도 신뢰하지 않습니다. 모든 프라이빗 피어를 신뢰하는 것으로 폴백하지 않으므로, 프록시를 통한 모든 요청은 프록시에서 온 것으로 간주되어 모든 클라이언트가 하나의 속도 제한 예산을 공유합니다. 서버는 해당 상태가 유지되는 동안 매분 오류를 기록합니다. DNS 서버에 도달할 수 없는 경우, 서버는 이름의 마지막 주소를 최대 5분 동안 유지하며, 이름이 존재하지 않는다는 응답을 받으면 즉시 삭제합니다. 부팅 시 서버는 이름이 확인될 때까지 최대 3초간 대기한 후, 이를 신뢰하지 않은 상태에서 시작하고 재시도를 계속합니다. 변수를 설정하기 전에 Service를 생성하세요.

### 데이터베이스 구성 {#database-configuration}

데이터베이스 연결을 구성하는 데 다음 환경 변수가 사용됩니다.

| 환경 변수 | 설명 | 필수 | 기본값 | 예시 |
| --- | --- | --- | --- | --- |
| `DATABASE_URL` | Postgres 데이터베이스에 접근하기 위한 URL입니다. URL에 인증 정보가 포함되어야 합니다. | 예 | | `postgres://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_SCHEMA` | Tuist의 애플리케이션 테이블에서 사용하는 PostgreSQL 스키마입니다. 데이터베이스 정책에서 `public` 스키마 사용을 허용하지 않는 경우 설정하세요. 스키마 이름은 따옴표가 없는 PostgreSQL 식별자여야 합니다. | 아니요 | `public` | `tuist` |
| `TUIST_MIGRATION_DATABASE_URL` | `Tuist.Release.migrate`에서만 사용하는 선택적 Postgres URL입니다. `DATABASE_URL`이 더 제한적인 런타임 역할을 가리키는 경우 소유자 역할 URL로 설정하세요. | 아니요 | `DATABASE_URL` | `postgres://owner:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_RUNTIME_ROLE` | 마이그레이션 완료 후 애플리케이션 테이블 권한을 부여해야 하는 런타임 Postgres 역할입니다. 웹 서버가 스키마 소유자로 연결되면 안 되는 경우 `TUIST_MIGRATION_DATABASE_URL`과 함께 사용하세요. | 아니요 | | `tuist_web` |
| `TUIST_CLICKHOUSE_URL` | ClickHouse 데이터베이스에 접근하기 위한 URL입니다. URL에 인증 정보가 포함되어야 합니다. | 아니요 | | `http://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_USE_SSL_FOR_DATABASE` | true일 때 [SSL](https://en.wikipedia.org/wiki/Transport_Layer_Security) 을 사용하여 데이터베이스에 연결합니다. `TUIST_DATABASE_SSL_VERIFY`가 활성화되지 않으면 서버 인증서가 검증되지 않습니다. | 아니요 | `1` | `1` |
| `TUIST_DATABASE_SSL_VERIFY` | true이면 데이터베이스 서버 인증서가 신뢰할 수 있는 CA로 체인을 이루어야 하며 `DATABASE_URL` 호스트와 일치해야 합니다. `TUIST_USE_SSL_FOR_DATABASE`가 필요합니다. 활성화하는 것을 권장합니다. | 아니요 | `0` | `1` |
| `TUIST_DATABASE_SSL_CA_CERT_FILE` | 데이터베이스 서버 검증에 사용되는 CA 인증서가 포함된 PEM 파일의 경로입니다. 설정하지 않으면 운영 체제의 신뢰 저장소가 사용됩니다. | 아니요 | | `/etc/tuist/rds-global-bundle.pem` |
| `TUIST_DATABASE_POOL_SIZE` | 연결 풀에서 열어둘 연결 수 | 아니요 | `10` | `10` |
| `TUIST_DATABASE_QUEUE_TARGET` | 풀에서 체크아웃한 모든 연결이 대기열 간격보다 오래 걸렸는지 확인하는 간격(밀리초) [(자세한 정보)](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | 아니요 | `300` | `300` |
| `TUIST_DATABASE_QUEUE_INTERVAL` | 풀이 새 연결 삭제를 시작할지 결정하는 데 사용하는 대기열의 임계 시간(밀리초) [(자세한 정보)](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | 아니요 | `1000` | `1000` |
| `TUIST_CLICKHOUSE_FLUSH_INTERVAL_MS` | ClickHouse 버퍼 플러시 사이의 시간 간격(밀리초) | 아니요 | `5000` | `5000` |
| `TUIST_CLICKHOUSE_MAX_BUFFER_SIZE` | 강제 플러시 전 최대 ClickHouse 버퍼 크기(바이트) | 아니요 | `1000000` | `1000000` |
| `TUIST_CLICKHOUSE_BUFFER_POOL_SIZE` | 실행할 ClickHouse 버퍼 프로세스 수 | 아니요 | `5` | `5` |

기본적으로 Tuist는 데이터베이스 연결을 암호화하지만 서버 인증서를 검증하지 않으므로 네트워크 경로의 공격자가 데이터베이스를 가장할 수 있습니다. 검증하려면 `TUIST_DATABASE_SSL_VERIFY=1`로 설정하세요. Amazon RDS 및 Google Cloud SQL과 같이 제공자가 자체 CA로 인증서에 서명하는 경우 CA 번들을 다운로드하여 컨테이너에 마운트하고 `TUIST_DATABASE_SSL_CA_CERT_FILE`을 가리키도록 설정하세요. `DATABASE_URL`의 호스트는 인증서의 이름 또는 IP 주소와 일치해야 합니다. 검증이 활성화되면 이 검사를 통과하지 못하는 인증서로 인해 모든 데이터베이스 연결이 실패하므로, 활성화한 후 서버 로그에서 `Bad Certificate` 또는 `Unknown CA`를 확인하세요.

`TUIST_DATABASE_SCHEMA`가 `public`이 아닌 경우, 릴리스 마이그레이션은 Ecto 마이그레이션 체인을 실행하기 전에 스키마가 아직 존재하지 않으면 생성합니다. 마이그레이션 역할이 스키마를 생성할 수 없는 경우, 스키마를 미리 생성하고 마이그레이션 역할을 소유자로 설정하세요.

Tuist는 세션 `search_path`를 설정하여 연결을 사용자 정의 스키마로 지정합니다. 일부 풀링 또는 프록시 Postgres 설정(예: PgBouncer 또는 시작 매개변수를 제한하는 관리형 데이터베이스)은 이를 적용하지 않아 세션이 `public`으로 폴백하며, 이는 마이그레이션 중에 `permission denied for schema public` 오류로 나타납니다. 이러한 설정을 통해 연결할 때는 프록시와 관계없이 모든 세션이 해당 스키마에서 시작되도록 역할 자체에 스키마를 고정하세요.

```sql
CREATE SCHEMA IF NOT EXISTS tuist AUTHORIZATION <migration_role>;
ALTER ROLE <migration_role> IN DATABASE <database> SET search_path = tuist;
-- If the web server connects as a separate runtime role (TUIST_DATABASE_RUNTIME_ROLE):
ALTER ROLE <runtime_role> IN DATABASE <database> SET search_path = tuist;
```

### 인증 환경 구성 {#authentication-environment-configuration}

다음을 통해 인증을 지원합니다 [ID 제공자(IdP)](https://en.wikipedia.org/wiki/Identity_provider). 이를 활용하려면 선택한 제공업체에 필요한 모든 환경 변수가 서버 환경에 있어야 합니다. **누락된 변수** 가 누락되면 Tuist는 해당 제공업체를 우회합니다.

#### 이메일 및 비밀번호 {#email-and-password}

이메일 및 비밀번호 로그인과 셀프 서비스 등록은 기본 제공되며 기본적으로 활성화되어 있습니다. ID 제공업체를 필수로 요구하는 인스턴스(예: SSO를 강제할 때)에서는 이를 완전히 끌 수 있습니다. 이렇게 하면 로그인 환경에서 이메일/비밀번호 양식, 가입 링크, 비밀번호 재설정 흐름이 제거되고, CLI에서 사용하는 이메일/비밀번호 엔드포인트(`tuist auth`"를 포함한 모든 관련 서버 측 엔드포인트가 닫힙니다.).

| 환경 변수 | 설명 | 필수 | 기본값 | 예시 |
| --- | --- | --- | --- | --- |
| `TUIST_EMAIL_AUTH_ENABLED` | 이메일과 비밀번호를 사용하여 로그인하고 등록할 수 있는지 여부. 로그인 페이지에서 이메일/비밀번호 양식, 가입 링크, 비밀번호 재설정 흐름을 제거하고 관련 서버 측 엔드포인트를 닫으려면 `0`으로 설정합니다. | 아니요 | `1` | `0` |

#### 구성된 ID 제공업체 비활성화 {#disabling-a-configured-identity-provider}

기본적으로 제공업체는 구성될 때마다 로그인 옵션으로 표시됩니다. 제공업체 구성을 유지(자격 증명이 설정된 상태)하면서 로그인 및 가입 페이지에서 제거하려면 해당 레버를 `0`으로 설정합니다. GitHub, Google, Apple의 경우 로그인 콜백도 닫히므로 해당 방법은 엔드투엔드로 사용할 수 없습니다.

| 환경 변수 | 설명 | 필수 | 기본값 | 예시 |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_AUTH_ENABLED` | GitHub을(를) 사용하여 로그인할 수 있는지 여부( [GitHub](#github) 섹션에서 앱이 로그인과 자격 증명을 공유하는 이유 참조) | 아니요 | `1` | `0` |
| `TUIST_GOOGLE_AUTH_ENABLED` | Google을(를) 사용하여 로그인할 수 있는지 여부 | 아니요 | `1` | `0` |
| `TUIST_OKTA_AUTH_ENABLED` | 구성된 Okta 제공업체가 로그인 옵션으로 나타나는지 여부 | 아니요 | `1` | `0` |
| `TUIST_APPLE_AUTH_ENABLED` | Apple을(를) 사용하여 로그인할 수 있는지 여부 | 아니요 | `1` | `0` |

#### GitHub {#github}

다음을 사용한 인증을 권장합니다: [GitHub App](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) 를 사용할 수도 있지만 [OAuth App](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/creating-an-oauth-app). GitHub에서 지정한 모든 필수 환경 변수를 서버 환경에 포함해야 합니다. 변수가 누락되면 Tuist가 GitHub 인증을 무시하게 됩니다. GitHub 앱을 올바르게 설정하려면:
- GitHub 앱의 일반 설정에서:
    - `Client ID`를 복사하여 `TUIST_GITHUB_APP_CLIENT_ID`로 설정합니다.
    - 새 `client secret`을 생성하고 복사하여 `TUIST_GITHUB_APP_CLIENT_SECRET`으로 설정합니다.
    - `Callback URL`을 `http://YOUR_APP_URL/users/auth/github/callback`로 설정합니다.. `YOUR_APP_URL`은 서버의 IP 주소일 수도 있습니다.
- 다음 권한이 필요합니다:
  - 저장소:
    - 풀 리퀘스트: 읽기 및 쓰기
  - 계정:
    - 이메일 주소: 읽기 전용

`Permissions and events`의 `Account permissions` 섹션에서 `Email addresses` 권한을 `Read-only`로 설정합니다..

그런 다음 Tuist 서버가 실행되는 환경에서 다음 환경 변수를 노출해야 합니다.

| 환경 변수 | 설명 | 필수 | 기본값 | 예시 |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_CLIENT_ID` | GitHub 애플리케이션의 클라이언트 ID | 예 | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | 애플리케이션의 클라이언트 시크릿 | 예 | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_AUTH_ENABLED` | GitHub을 로그인에 사용할지 여부입니다. 플랫폼 통합(PR 댓글 등)을 위해 구성한 GitHub App은 클라이언트 자격 증명을 로그인과 공유하므로, 별도로 로그인 옵션으로 표시됩니다. 앱을 유지하면서 로그인 페이지에서 GitHub을 제거하려면 `0`으로 설정합니다. | 아니요 | `1` | `0` |

#### Google {#google}

Google 인증은 다음을 사용하여 설정할 수 있습니다. [OAuth 2](https://developers.google.com/identity/protocols/oauth2). 이를 위해 OAuth 클라이언트 ID 유형의 새 자격 증명을 만들어야 합니다. 자격 증명을 만들 때 애플리케이션 유형으로 "Web Application"을 선택하고, 이름을 `Tuist`로 지정하고, 리디렉션 URI를 `{base_url}/users/auth/google/callback`로 설정합니다. 여기서 `base_url`은 호스팅 서비스가 실행 중인 URL입니다. 앱을 만든 후 클라이언트 ID와 시크릿을 복사하여 각각 `GOOGLE_CLIENT_ID` 및 `GOOGLE_CLIENT_SECRET` 환경 변수로 설정합니다.

> [!NOTE]
> **동의 화면 범위**
>
> 동의 화면을 만들어야 할 수도 있습니다. 만들 때 `userinfo.email` 및 `openid` 범위를 추가하고 앱을 내부용으로 표시해야 합니다.


#### Okta {#okta}

Okta 인증은 [OAuth 2.0](https://oauth.net/2/)  프로토콜을 통해 활성화할 수 있습니다. 다음을 수행해야 합니다. [앱 생성](https://developer.okta.com/docs/en/guides/implement-oauth-for-okta/main/#create-an-oauth-2-0-app-in-okta) Okta에서 <.localized_link href="/guides/integrations/authentication/sso#okta">이 지침</.localized_link>을 따라 수행합니다..

Okta 애플리케이션 설정 중 클라이언트 ID와 시크릿을 얻은 후 다음 환경 변수를 설정해야 합니다.

| 환경 변수 | 설명 | 필수 | 기본값 | 예시 |
| --- | --- | --- | --- | --- |
| `TUIST_OKTA_1_CLIENT_ID` | Okta에 인증하기 위한 클라이언트 ID입니다. 이 값은 조직 ID여야 합니다. | 예 | | |
| `TUIST_OKTA_1_CLIENT_SECRET` | Okta에 인증하기 위한 클라이언트 시크릿 | 예 | | |

`1` 숫자는 조직 ID로 대체해야 합니다. 보통 1이지만, 데이터베이스에서 확인하세요.

### 저장소 환경 구성 {#storage-environment-configuration}

 Tuist는 API를 통해 업로드된 아티팩트를 저장할 저장소가 필요합니다. **지원되는 저장소 솔루션 중 하나를 구성하는 것이** Tuist가 원활하게 작동하는 데 필수적입니다.

서버 아티팩트 백엔드를 선택하려면 `TUIST_OBJECT_STORAGE_PROVIDER`를 설정하세요.

| 환경 변수 | 설명 | 필수 | 기본값 | 예시 |
| --- | --- | --- | --- | --- |
| `TUIST_OBJECT_STORAGE_PROVIDER` | 서버 아티팩트 저장소 백엔드입니다. S3 호환 저장소는 `s3`, Azure Blob Storage는 `azure_blob`을 사용하세요. | 아니요 | `s3` | `azure_blob` |

#### S3 호환 저장소 {#s3compliant-storages}

아티팩트 저장에는 S3 호환 저장소 제공자를 사용할 수 있습니다. 저장소 제공자와의 연동을 인증하고 구성하려면 다음 환경 변수가 필요합니다.

| 환경 변수 | 설명 | 필수 | 기본값 | 예시 |
| --- | --- | --- | --- | --- |
| `TUIST_S3_ACCESS_KEY_ID` 또는 `AWS_ACCESS_KEY_ID` | 저장소 제공자를 인증하기 위한 액세스 키 ID | 예 | | `AKIAIOSFOD` |
| `TUIST_S3_SECRET_ACCESS_KEY` 또는 `AWS_SECRET_ACCESS_KEY` | 저장소 제공자를 인증하기 위한 비밀 액세스 키 | 예 | | `wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY` |
| `TUIST_S3_REGION` 또는 `AWS_REGION` | 버킷이 위치한 리전 | 아니요 | `auto` | `us-west-2` |
| `TUIST_S3_ENDPOINT` 또는 `AWS_ENDPOINT` | 저장소 제공자의 엔드포인트 | 예 | | `https://s3.us-west-2.amazonaws.com` |
| `TUIST_S3_BUCKET_NAME` | 아티팩트가 저장될 버킷 이름 | 예 | | `tuist-artifacts` |
| `TUIST_S3_CA_CERT_PEM` | S3 HTTPS 연결을 검증하기 위한 PEM 인코딩 CA 인증서입니다. 자체 서명된 인증서나 내부 인증 기관을 사용하는 에어갭 환경에서 유용합니다. | 아니요 | 시스템 CA 번들 | `-----BEGIN CERTIFICATE-----\n...\n-----END CERTIFICATE-----` |
| `TUIST_S3_CONNECT_TIMEOUT` | 저장소 제공자와의 연결을 설정하기 위한 타임아웃(밀리초) | 아니요 | `3000` | `3000` |
| `TUIST_S3_RECEIVE_TIMEOUT` | 스토리지 제공자로부터 데이터를 수신하는 타임아웃(밀리초) | 아니요 | `5000` | `5000` |
| `TUIST_S3_POOL_TIMEOUT` | 스토리지 제공자에 대한 연결 풀의 타임아웃(밀리초). 타임아웃을 설정하지 않으려면 `infinity`를 사용하세요. | 아니요 | `5000` | `5000` |
| `TUIST_S3_POOL_MAX_IDLE_TIME` | 풀 내 연결의 최대 유휴 시간(밀리초). 연결을 무기한 유지하려면 `infinity`를 사용하세요. | 아니요 | `infinity` | `60000` |
| `TUIST_S3_POOL_SIZE` | 풀당 최대 연결 수 | 아니요 | `500` | `500` |
| `TUIST_S3_POOL_COUNT` | 사용할 연결 풀의 수 | 아니요 | 시스템 스케줄러 수 | `4` |
| `TUIST_S3_PROTOCOL` | 스토리지 제공자에 연결할 때 사용할 프로토콜(`http1` 또는 `http2`) | 아니요 | `http1` | `http1` |
| `TUIST_S3_VIRTUAL_HOST` | URL을 버킷 이름을 하위 도메인(가상 호스트)으로 구성할지 여부 | 아니요 | `false` | `1` |

> [!NOTE]
> **환경 변수를 사용한 AWS 웹 ID 인증**
>
> 스토리지 제공자가 AWS이고 웹 ID 토큰을 사용하여 인증하려는 경우, 환경 변수 `TUIST_S3_AUTHENTICATION_METHOD`을 `aws_web_identity_token_from_env_vars`로 설정할 수 있으며, Tuist는 일반적인 AWS 환경 변수를 사용하여 해당 방법을 사용합니다.


#### Google Cloud Storage {#google-cloud-storage}
Google Cloud Storage의 경우 [이 문서](https://cloud.google.com/storage/docs/authentication/managing-hmackeys) 를 참고하여 `AWS_ACCESS_KEY_ID` 및 `AWS_SECRET_ACCESS_KEY` 쌍을 확인하세요. `AWS_ENDPOINT`는 `https://storage.googleapis.com`으로 설정해야 합니다. 다른 환경 변수는 다른 S3 호환 스토리지와 동일합니다.

#### Azure Blob Storage {#azure-blob-storage}

Azure Blob Storage의 경우 `TUIST_OBJECT_STORAGE_PROVIDER=azure_blob`을 설정하고 Azure 스토리지 계정 자격 증명을 구성하세요.

| 환경 변수 | 설명 | 필수 | 기본값 | 예시 |
| --- | --- | --- | --- | --- |
| `TUIST_AZURE_STORAGE_ACCOUNT_NAME` | Azure Storage 계정 이름 | 예 | | `tuiststorage` |
| `TUIST_AZURE_STORAGE_ACCOUNT_KEY` | Azure Blob REST 요청 및 SAS URL에 서명하는 데 사용되는 스토리지 계정 액세스 키 | 예 | | `******` |
| `TUIST_AZURE_BLOB_CONTAINER_NAME` | 서버 아티팩트가 저장되는 컨테이너 | 예 | | `tuist-artifacts` |
| `TUIST_AZURE_BLOB_ENDPOINT` | Blob 서비스 엔드포인트. `https://<account>.blob.core.windows.net`을 사용하려면 생략하세요. | 아니요 | 계정 이름에서 파생 | `https://tuiststorage.blob.core.windows.net` |
| `TUIST_AZURE_BLOB_SERVICE_VERSION` | 서명된 요청 및 SAS URL에 사용되는 Azure Blob REST API 버전 | 아니요 | `2020-12-06` | `2020-12-06` |

Helm 차트를 사용할 때는 `server.storage.provider=azure_blob`로 설정하고 `server.azureBlob.*` 값을 채우세요. 차트의 최상위 `objectStorage` 설정은 S3 호환 상태를 유지합니다. 선택적 캐시 및 레지스트리 미러 워크로드에서 여전히 S3 호환 스토리지를 필요로 하기 때문입니다. 해당 워크로드가 비활성화되어 있고 서버에서 Azure Blob을 사용하는 경우, 내장된 MinIO 서비스 배포를 방지하려면 `objectStorage.mode=external`로 설정하고 외부 오브젝트 스토리지 엔드포인트와 자격 증명은 비워두세요.

#### 아티팩트 보존 {#artifact-retention}

자체 호스팅 인스턴스에서는 기본적으로 아티팩트 정리가 비활성화되어 있습니다. 지원되는 각 아티팩트 유형에는 자체 환경 변수가 있습니다. 특정 아티팩트 유형에 대한 정리를 활성화하려면 변수를 양의 정수 일수로 설정하세요. 변수를 설정하지 않거나 비워두면 해당 아티팩트 유형에 대해서만 정리가 비활성화됩니다.

```bash
TUIST_CACHE_ARTIFACT_RETENTION_DAYS=30
TUIST_APP_PREVIEW_RETENTION_DAYS=30
TUIST_BUILD_ARCHIVE_RETENTION_DAYS=60
TUIST_RUN_ARTIFACT_RETENTION_DAYS=30
TUIST_TEST_ATTACHMENT_RETENTION_DAYS=30
TUIST_SHARD_BUNDLE_RETENTION_DAYS=14
```

Helm 차트에서는 동일한 기간을 맵으로 구성합니다.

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

6개의 키는 모두 선택 사항입니다. 이 예시에서는 독립적인 보존 기간을 사용하여 지원되는 모든 아티팩트 유형을 활성화합니다. 특정 아티팩트 유형에 대해 정리를 비활성화하려면 키를 생략하거나 값을 비워두세요. 자체 호스팅 보존 기간에는 30일 상한이 없습니다. 양의 정수가 아닌 값으로 구성하면 서버가 시작될 때 실패합니다.

보존 변수를 변경한 후에는 서버를 재시작해야 합니다. 대기 중인 자체 호스팅 정리 배치 작업은 파일을 삭제하기 전에 현재 구성을 확인하므로, 변수를 설정 해제하거나 비우거나 기간을 늘리면 재시작 후에도 대기 중인 작업으로부터 파일을 보호할 수 있습니다.

| 환경 변수 | 오브젝트 스토리지에서 제거되는 아티팩트 파일 |
| --- | --- |
| `TUIST_CACHE_ARTIFACT_RETENTION_DAYS` | Xcode 캐시, 레거시 콘텐츠 주소 지정 스토리지 캐시, 모듈 캐시 및 Gradle 캐시 파일 |
| `TUIST_APP_PREVIEW_RETENTION_DAYS` | 앱 미리보기 빌드 및 아이콘 |
| `TUIST_BUILD_ARCHIVE_RETENTION_DAYS` | 현재 및 레거시 빌드 아카이브 |
| `TUIST_RUN_ARTIFACT_RETENTION_DAYS` | 만료된 실행의 아티팩트 접두사 아래에 저장된 모든 오브젝트(결과 번들, 호출 기록, 세션 아카이브 포함) |
| `TUIST_TEST_ATTACHMENT_RETENTION_DAYS` | 테스트 실행 첨부 파일 |
| `TUIST_SHARD_BUNDLE_RETENTION_DAYS` | 테스트 샤드 번들 |

예약된 정리는 아티팩트 블롭만 제거합니다. 해당 PostgreSQL 및 ClickHouse 행은 유지되므로, 다운로드가 만료된 후에도 빌드, 테스트, 실행, 미리보기 및 샤드 메타데이터가 대시보드에 계속 표시될 수 있습니다. 이 구성은 ClickHouse 테이블 보존 규칙을 변경하지 않습니다.

### 이메일 구성 {#email-configuration}

Tuist는 사용자 인증 및 트랜잭션 알림(예: 비밀번호 재설정, 계정 알림)을 위해 이메일 기능이 필요합니다. 현재, **Mailgun만 지원됩니다** 이메일 제공업체로 사용됩니다.

| 환경 변수 | 설명 | 필수 | 기본값 | 예시 |
| --- | --- | --- | --- | --- |
| `TUIST_MAILGUN_API_KEY` | Mailgun 인증을 위한 API 키 | 예* | | `key-1234567890abcdef` |
| `TUIST_MAILING_DOMAIN` | 이메일을 보낼 도메인 | 예* | | `mg.tuist.io` |
| `TUIST_MAILING_FROM_ADDRESS` | "보낸 사람" 필드에 표시될 이메일 주소 | 예* | | `noreply@tuist.io` |
| `TUIST_MAILING_REPLY_TO_ADDRESS` | 사용자 회신을 위한 선택적 회신 주소 | 아니요 | | `support@tuist.dev` |
| `TUIST_SKIP_EMAIL_CONFIRMATION` | 신규 사용자 등록 시 이메일 확인을 건너뜁니다. 활성화하면 사용자가 자동으로 확인되어 등록 후 즉시 로그인할 수 있습니다. | 아니요 | 이메일이 구성되지 않은 경우 `true`, 구성된 경우 `false` | `true`, `false`, `1`, `0` |

\* 이메일 구성 변수는 이메일을 보내려는 경우에만 필요합니다. 구성하지 않으면 이메일 확인이 자동으로 건너뛰어집니다.

> [!NOTE]
> **SMTP 지원**
>
> 일반 SMTP 지원은 현재 사용할 수 없습니다. 온프레미스 배포에 SMTP 지원이 필요한 경우 다음 주소로 문의해 주세요. [contact@tuist.dev](mailto:contact@tuist.dev) 요구사항을 논의하려면.


> [!NOTE]
> **에어갭 배포**
>
> 인터넷 접속이나 이메일 제공자 구성이 없는 온프레미스 설치의 경우, 이메일 확인이 기본적으로 자동으로 건너뛰어집니다. 사용자는 가입 후 즉시 로그인할 수 있습니다. 이메일이 구성되어 있지만 확인을 건너뛰려면 `TUIST_SKIP_EMAIL_CONFIRMATION=true`로 설정하세요. 이메일이 구성되어 있을 때 이메일 확인을 필수로 하려면 `TUIST_SKIP_EMAIL_CONFIRMATION=false`로 설정하세요..

> [!NOTE]
> **이메일 할당량 및 비밀번호 재설정 링크**
>
> 이메일이 구성되어 있으면 초대 이메일(생성, 대량 생성, 재전송)은 수신자당 5분에 한 번으로 제한되며, 조직 및 초대자당 시간당 50개씩 보충되는 50개의 버스트로 제한됩니다. 초대를 취소해도 할당량이 복원되지 않으며, 초대 API는 소진된 할당량에 대해 `429` 및 `Retry-After`로 응답합니다. 여러 개의 복제본이 있는 경우 배포 전체 할당량을 위해 공유 Valkey를 구성하세요. 구성되었지만 사용할 수 없는 경우 초대 이메일이 거부됩니다. 비밀번호 재설정 링크는 15분 후에 만료됩니다.


### Git 플랫폼 구성 {#git-platform-configuration}

Tuist는 <.localized_link href="/guides/server/authentication">Git 플랫폼과 통합</.localized_link>되어 풀 리퀘스트에 자동으로 댓글을 게시하는 등의 추가 기능을 제공할 수 있습니다.

#### GitHub {#platform-github}

자체 호스팅 Tuist 서버는 `https://tuist.dev`에서 실행되는 GitHub App을 설치할 수 없습니다. GitHub App은 등록한 서버에 바인딩되므로, 배포 시 github.com에 자체 App이 필요합니다.

##### 앱 등록 {#platform-github-registering-the-app}

[GitHub App 만들기](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) GitHub 조직이 소유합니다. OAuth App을 생성하지 않았다면 인증용으로 만든 App을 재사용할 수 있습니다. `YOUR_APP_URL`을 `TUIST_APP_URL` 값으로 대체하여 다음 설정을 구성하세요.:

| 설정 | 값 |
| --- | --- |
| 콜백 URL | `YOUR_APP_URL/users/auth/github/callback`, `YOUR_APP_URL/integrations/github/authorize` 및 `YOUR_APP_URL/integrations/github/connect/callback` |
| 설정 URL | `YOUR_APP_URL/integrations/github/setup` |
| 업데이트 시 리디렉션 | 활성화됨 |
| Webhook URL | `YOUR_APP_URL/webhooks/github` |
| Webhook 시크릿 | 임의의 문자열. `TUIST_GITHUB_APP_WEBHOOK_SECRET`으로 설정하게 됩니다. |

다음 리포지토리 권한을 부여하세요:

| 권한 | 액세스 |
| --- | --- |
| 콘텐츠 | 읽기 전용 |
| 메타데이터 | 읽기 전용 |
| 이슈 | 읽기 및 쓰기 |
| 풀 리퀘스트 | 읽기 및 쓰기 |
| Checks | 읽기 및 쓰기 |

다음 **Members: 읽기 전용** 조직 권한도 부여하세요. github.com 설정 중, Tuist는 조직 설치를 연결하는 사람이 해당 리포지토리 중 하나에 대한 액세스 권한만 있는 사람이 아니라 활성 GitHub 조직 소유자인지 확인합니다.

앱을 `Check run`,, `Pull request`, 및 `Issue comment` 이벤트.

유지 **설치 중 사용자 인증(OAuth) 요청** 비활성화하여 GitHub가 설치 프로그램을 Setup URL로 보내도록 합니다. Tuist는 설치 소유권을 확인하기 위해 추가 `/integrations/github/authorize` 콜백을 사용하여 별도의 인증 단계를 시작합니다. Luft에서 GitHub 계정을 연결하면 `/integrations/github/connect/callback` 콜백을 통해 로그인한 Tuist 사용자가 어떤 GitHub 사용자인지 확인합니다. Tuist는 GitHub 사용자 ID와 로그인 정보만 유지하며 토큰은 절대 저장하지 않습니다. GitHub에서 설치가 시작되면 설치자가 Tuist 조직을 선택합니다. GitHub 조직에 대한 설치는 항상 이 선택 사항을 표시하며, Tuist에서 시작된 설치는 해당 조직을 유지합니다.

##### 서버 구성 {#platform-github-configuring-the-server}

다음 환경 변수를 설정한 후 서버를 재시작하세요:

| 환경 변수 | 설명 | 필수 | 기본값 | 예시 |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_NAME` | 앱의 슬러그로, 공개 페이지 URL `https://github.com/apps/<slug>`의 마지막 경로 구성 요소입니다 | 예 | | `my-company-tuist` |
| `TUIST_GITHUB_APP_ID` | 설치 소유권을 확인하는 데 사용되는 숫자 형식의 앱 ID | 예 | | `123456` |
| `TUIST_GITHUB_APP_CLIENT_ID` | GitHub 애플리케이션의 클라이언트 ID | 예 | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | 애플리케이션의 클라이언트 시크릿 | 예 | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | GitHub 애플리케이션의 base64로 인코딩된 개인 키입니다. 플랫폼의 줄바꿈 처리 방식에 민감한 `TUIST_GITHUB_APP_PRIVATE_KEY`보다 선호됩니다 | 예 | | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` |
| `TUIST_GITHUB_APP_WEBHOOK_SECRET` | GitHub 애플리케이션에 구성된 웹훅 시크릿 | 아니요 | | `a4c1e0f2b8d6...` |

> [!IMPORTANT]
> **필수 앱 자격 증명을 모두 구성하세요**
>
> 조직의 통합 페이지에 있는 **GitHub 앱 설치** 버튼은 `TUIST_GITHUB_APP_NAME`,, `TUIST_GITHUB_APP_CLIENT_ID`,  `TUIST_GITHUB_APP_CLIENT_SECRET` 및 개인 키가 모두 설정될 때까지 비활성화 상태로 유지됩니다. 숫자 형식의 `TUIST_GITHUB_APP_ID`는 설치 소유권을 확인하는 데에도 필요합니다. 설치 URL에는 앱 슬러그가 포함되므로, 특히 `TUIST_GITHUB_APP_NAME`이 누락되면 GitHub에서 404 오류를 반환하는 링크가 생성됩니다.

서버가 재시작되면 조직 관리자는 <.localized_link href="/guides/integrations/gitforge/github">GitHub 통합 가이드</.localized_link>에 따라 앱을 설치하고 저장소를 프로젝트에 연결합니다.

##### 앱 자격 증명 교체 {#platform-github-rotating-credentials}

서버는 매번 사용 시 이러한 환경 변수에서 앱 자격 증명을 읽으므로, 모든 서버 및 프로세서 레플리카가 새 값으로 재시작되면 교체가 적용됩니다.

- **개인 키:** GitHub의 앱 설정에서 새 개인 키를 생성합니다. GitHub 앱은 여러 개의 활성 키를 가질 수 있으므로 기존 키도 계속 작동합니다. `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64`(또는 `TUIST_GITHUB_APP_PRIVATE_KEY`)를 업데이트하고 모든 레플리카를 재시작합니다. 기존 키로 실행 중인 레플리카는 롤링 재시작 중에도 계속 작동하며, 기존 키로 발급된 설치 토큰은 레플리카가 새 키로 실행되면 더 이상 재사용되지 않습니다. 모든 레플리카가 재시작되면 GitHub에서 기존 키를 삭제합니다.
- **Webhook 시크릿:** GitHub는 한 번에 하나의 시크릿으로 전송에 서명합니다. GitHub와 `TUIST_GITHUB_APP_WEBHOOK_SECRET`의 시크릿을 함께 업데이트한 후 재시작합니다. 그 사이에 거부된 전송은 앱의 **고급** 설정에서 실패로 표시되며, 여기서 다시 전송할 수 있습니다.
- **클라이언트 시크릿:** GitHub에서 두 번째 클라이언트 시크릿을 생성하고, `TUIST_GITHUB_APP_CLIENT_SECRET`을 업데이트한 후 모든 레플리카를 재시작하고, GitHub에서 기존 클라이언트 시크릿을 삭제합니다. GitHub는 두 시크릿이 모두 존재하는 동안 둘 다 허용합니다.

매니페스트 흐름을 통해 등록된 GitHub Enterprise Server 앱은 대신 통합 페이지에서 교체합니다. <.localized_link href="/guides/integrations/gitforge/github#rotating-credentials">GitHub 통합 가이드</.localized_link>를 참조하세요..

##### OIDC 인증은 이 설정에 의존합니다 {#platform-github-oidc}

<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 인증</.localized_link>은 CI 토큰의 저장소 클레임을 프로젝트에 연결된 저장소와 대조하여 해결하며, 연결은 설치된 GitHub 앱을 통해서만 생성할 수 있습니다. CI 워크플로가 OIDC로 인증하기 전에 위의 설정을 완료하세요.

Tuist 서버는 CI 제공업체의 OIDC 발급자에서 서명 키를 가져오기 위해 아웃바운드 액세스도 필요합니다:

| CI 제공업체 | 호스트 |
| --- | --- |
| GitHub Actions | `token.actions.githubusercontent.com` |
| CircleCI | `oidc.circleci.com` |
| Bitrise ([신뢰 정책](/guides/server/authentication#bitrise)) | `token.builds.bitrise.io` |

##### GitHub Enterprise Server {#platform-github-enterprise-server}

위의 환경 변수는 Tuist의 github.com 앱만 구성합니다. 대신 Tuist를 GitHub Enterprise Server(GHES) 인스턴스와 통합하려면, 조직 관리자가 통합 페이지의 **Enterprise server** 탭으로 전환하고 GHES 기본 URL을 입력합니다. Tuist는 GitHub의 [앱 매니페스트 흐름](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest) 을(를) 통해 GHES 인스턴스에 새 Tuist 앱을 등록하는 과정을 안내합니다. 새 앱의 자격 증명은 설치별로 암호화되어 저장되므로 추가 `TUIST_GITHUB_APP_*` 환경 변수가 필요하지 않습니다.

#### Origin {#platform-origin}

자체 호스팅 Tuist 서버에는 배포의 URL 및 서명 키로 구성된 자체 Origin 앱이 필요합니다. 설치 및 자격 증명이 독립적으로 유지되도록 각 Tuist 환경에 대해 별도의 앱을 등록하세요.

##### 앱 등록 {#platform-origin-registering-the-app}

1. Ed25519를 지원하는 OpenSSL을 사용하여 Ed25519 서명 키 쌍을 생성합니다:

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out origin-app-private.pem
   openssl pkey -in origin-app-private.pem -pubout -out origin-app-public.pem
   ```

2. 다음에서 앱을 생성합니다 [Origin 앱 설정](https://cursor.com/codebase/settings/apps). `origin-app-public.pem`의 내용을 공개 서명 키로 등록합니다. `origin-app-private.pem`은 비밀로 유지하세요. 이 파일은 Tuist 서버에 제공해야 하며 Cursor에 업로드하면 안 됩니다.
3. 다음 설정을 구성하고, `YOUR_APP_URL`을 Tuist 배포의 HTTPS 기본 URL로 바꿉니다.

   | 설정 | 값 |
   | --- | --- |
   | 홈페이지 URL | `YOUR_APP_URL` |
   | 리디렉션 URI | `YOUR_APP_URL/integrations/origin/setup` |
   | Webhook URL | `YOUR_APP_URL/webhooks/origin` |

4. `app_`로 시작하는 등록된 앱 ID를 복사합니다..

Tuist는 설치 중에 다음 권한을 요청합니다.

| 범위 | 용도 |
| --- | --- |
| `repository:pull_requests:read` | 풀 리퀘스트 및 현재 헤드 커밋을 찾습니다. |
| `repository:pull_requests:reviews:write` | 보고서 댓글을 읽고, 게시하고, 업데이트합니다. Origin에는 해당 리뷰 읽기 권한이 포함되어 있습니다. |
| `repository:metadata:read` | 저장소를 검색하고 기본 브랜치를 읽습니다. Origin에 의해 자동으로 부여됩니다. |

선택적 저장소 webhook 이벤트는 선택하지 않은 상태로 둡니다. 설치 수명 주기 알림으로 충분하므로 소스 코드 액세스, 병합 권한 및 검사 실행 권한은 필요하지 않습니다.

##### 서버 구성 {#platform-origin-configuring-the-server}

다음 환경 변수를 설정한 후 서버를 재시작하세요:

| 환경 변수 | 설명 | 필수 | 기본값 | 예시 |
| --- | --- | --- | --- | --- |
| `TUIST_ORIGIN_APP_ID` | Origin 앱 설정에서 복사한 앱 ID입니다. | 예 | | `app_...` |
| `TUIST_ORIGIN_APP_PRIVATE_KEY` | `BEGIN PRIVATE KEY` 및 `END PRIVATE KEY` 줄과 모든 줄 바꿈을 포함한 `origin-app-private.pem`의 전체 내용입니다. | 예 | | `-----BEGIN PRIVATE KEY-----...` |

배포의 비밀 관리자에 개인 키를 저장합니다. 여러 줄 PEM 형식을 유지해야 하며, 이 설정은 base64로 인코딩된 대체 값을 허용하지 않습니다. 키를 소스 컨트롤에 커밋하거나 로그에 노출해서는 안 됩니다. 두 변수는 모두 동일한 등록된 앱에 속해야 합니다.

Tuist 서버에는 `api.cursor.com`으로의 아웃바운드 HTTPS 액세스가 필요합니다. Cursor는 webhook URL로 요청을 전달할 수 있어야 하며, 관리자는 브라우저에서 리디렉션 URI로 돌아갈 수 있어야 합니다. 두 개의 등록된 URL은 모두 배포의 HTTPS 기본 URL과 일치해야 합니다.

##### 앱 설치 {#platform-origin-installing-the-app}

서버가 재시작되면 관리자가  **설정 → 통합**, 에서  **연결** Origin 아래에서 선택하여 앱이 적절한 Origin 계정 및 저장소에 접근할 수 있도록 승인합니다. 이 과정에서 Tuist 조직 정보는 유지됩니다. 반대로 Origin에서 직접 설치를 시작하는 경우, 관리자는 로그인 후 연결할 Tuist 조직을 선택하라는 안내를 받습니다. 그 후 다음을 선택합니다: **새 프로젝트 연결 추가** 를 선택하여 Tuist 프로젝트를 네이티브 저장소에 연결합니다.

프로젝트 연결 및 결과 업로드 요구 사항에 대해서는 <.localized_link href="/guides/integrations/gitforge/origin">Origin 통합 가이드</.localized_link>를 따르세요. 앱을 설치해도 빌드나 테스트 워크플로가 시작되지 않으며, 해당 워크플로는 계속 Tuist 서버로 결과를 보고합니다.

#### Entire {#platform-entire}

자체 호스팅 Tuist 서버에는 배포 환경의 URL 및 서명 키로 구성된 자체 Entire 플러그인이 필요합니다. Entire 플러그인은 파트너 등록이 필요하므로 시작 전에 Entire에 문의하세요. 각 Tuist 환경마다 설치 및 자격 증명이 독립적으로 유지되도록 별도의 플러그인이나 최소한 별도의 서명 키를 등록하세요.

##### 플러그인 등록 {#platform-entire-registering-the-plugin}

1. Ed25519를 지원하는 OpenSSL을 사용하여 Ed25519 서명 키 쌍을 생성합니다:

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out entire-plugin-private.pem
   openssl pkey -in entire-plugin-private.pem -pubout -out entire-plugin-public.pem
   ```

2. Entire의  [플러그인 등록 가이드](https://docs.entire.com/guides/api/plugins/register). `entire-plugin-public.pem`의 내용이나 이를 게시하는 JWKS URL을 플러그인의 서명 키로 공유하세요. `entire-plugin-private.pem`은 비밀로 유지해야 하며, Entire가 아닌 Tuist 서버에 제공하게 됩니다.
3. 다음 URL을 구성하되, `YOUR_APP_URL`을 Tuist 배포의 HTTPS 기본 URL로 대체하세요:

   | 설정 | 값 |
   | --- | --- |
   | 설치 후 URL | `YOUR_APP_URL/integrations/entire/callback` |
   | Webhook URL | `YOUR_APP_URL/webhooks/entire` |

4. Entire가 확인한 플러그인 슬러그와 제공하는 webhook 서명 키 URL을 기록해 두세요.

다음 권한을 요청하세요:

| 권한 | 용도 |
| --- | --- |
| `contents:read` | Trail 이벤트를 수신하고 헤드 커밋이 포함된 열려 있거나 초안 상태인 Trail을 찾습니다. |
| `checks:write` | Tuist 게이트를 게시합니다. |
| `findings:write` | 실패했거나 불안정한 테스트 결과를 게시하고 해결합니다. |
| `discussions:write` | 요약 댓글을 게시하고 업데이트합니다. 이 권한을 부여하지 않은 설치도 게이트와 결과는 계속 수신합니다. |

저장소 쓰기 접근 권한은 필요하지 않습니다. 기존 등록에 권한을 추가하는 경우, Entire에 업데이트를 요청하고 설치에서 새 권한이 부여되었는지 확인하세요. Entire의  [Checks](https://docs.entire.com/guides/api/plugins/report-checks), [Findings](https://docs.entire.com/guides/api/plugins/trail-findings), 및  [Trail 댓글](https://docs.entire.com/guides/api/plugins/trail-comments.md) 계약서.

##### 서버 구성 {#platform-entire-configuring-the-server}

다음 환경 변수를 설정한 후 서버를 재시작하세요:

| 환경 변수 | 설명 | 필수 | 기본값 | 예시 |
| --- | --- | --- | --- | --- |
| `TUIST_ENTIRE_PLUGIN_SLUG` | Entire에서 확인된 플러그인 슬러그입니다. | 예 | | `tuist` |
| `TUIST_ENTIRE_PLUGIN_PRIVATE_KEY` | `entire-plugin-private.pem`의 전체 내용(`BEGIN PRIVATE KEY` 및 `END PRIVATE KEY` 줄과 모든 줄 바꿈 포함)입니다. | 예 | | `-----BEGIN PRIVATE KEY-----...` |
| `TUIST_ENTIRE_DELIVERY_JWKS_URL` | 등록 시 Entire에서 제공한 웹훅 서명 키 URL입니다. | 예 | | |
| `TUIST_ENTIRE_PLUGIN_KEY_ID` | JWKS를 통해 서명 키를 등록한 경우의 키 ID입니다. | 아니요 | | |
| `TUIST_ENTIRE_CORE_URL` | 설치 요청에 사용되는 Entire Core URL입니다. | 아니요 | `https://eu.auth.entire.io` | |

배포 환경의 시크릿 매니저에 개인 키를 저장하고 멀티라인 PEM 형식을 유지하세요. 키를 소스 코드 관리 시스템에 커밋하거나 로그에 노출해서는 안 됩니다. Tuist Helm 차트를 사용하는 경우, PEM을 1Password 보관소에 `ENTIRE_PLUGIN/private_key`로 저장하고 `server.config.managedSecrets`와 함께 `server.config.entirePluginKey.enabled`를 활성화할 수 있습니다. 항목 및 필드 이름은 `server.config.entirePluginKey.item`과 `.field`를 통해 구성할 수 있습니다. 이 매핑은 슬러그나 웹훅 서명 키 URL을 설정하지 않습니다.

Tuist 서버는 `entire.io` 또는 `entire.com` 도메인 아래의 Entire Core 및 리포지토리를 제공하는 지역별 Entire API 호스트로 나가는 HTTPS 액세스가 필요합니다. Tuist는 설치 영수증과 웹훅 서명을 검증하고, 단기 저장소 범위 토큰을 생성하며, 보고서 링크에 토큰을 포함하지 않습니다.

##### 통합 활성화 {#platform-entire-enabling-the-integration}

애플리케이션을 배포하기 전에 서버 마이그레이션을 적용한 다음, `entire_trails` 기능 플래그를 전역적으로 활성화하여 모든 계정 또는 선택한 계정에 통합을 제공하세요. 플래그를 활성화한다고 해서 Entire에서 플러그인을 설치할 수 있는 사용자가 변경되는 것은 아닙니다. 플러그인을 소유한 Entire 프로젝트 외부에서 제공하려면 Entire 담당자에게 허용을 요청하세요. 이 통합은 Tuist의 CI 실행 구성과 독립적입니다.

애플리케이션을 롤백하는 경우, 이후 업그레이드 시 진행 중이던 게시물을 복구할 수 있도록 `entire_trail_reports` 테이블을 유지하세요.

그런 다음 관리자는 <.localized_link href="/guides/integrations/gitforge/entire">Entire 통합 가이드</.localized_link>에 따라 플러그인을 설치하고 리포지토리를 프로젝트에 연결합니다. 플러그인을 설치한다고 해서 빌드나 테스트 워크플로가 시작되는 것은 아니며, 해당 워크플로는 계속 Tuist 서버로 결과를 보고합니다.

## 로컬 테스트 {#testing-locally}

인프라에 배포하기 전에 로컬 머신에서 Tuist 서버를 테스트하는 데 필요한 모든 종속성을 포함하는 종합적인 Docker Compose 구성을 제공합니다.

- PostgreSQL 15
- 분석용 ClickHouse 26.5
- 조정을 위한 ClickHouse Keeper
- S3 호환 스토리지용 MinIO
- 로컬 자체 호스팅 캐시 테스트용 Kura
- 데이터베이스 관리를 위한 pgweb

> [!주의]
> **라이선스 필요**
>
> 로컬 개발 인스턴스를 포함하여 Tuist 서버를 실행하려면 유효한 `TUIST_LICENSE` 환경 변수가 법적으로 필요합니다. 라이선스가 필요하면 다음 주소로 문의해 주세요. [contact@tuist.dev](mailto:contact@tuist.dev).


**빠른 시작:**

1. 구성 파일 다운로드:
   ```bash
   curl -O https://tuist.dev/server/self-host/docker-compose.yml
   curl -O https://tuist.dev/server/self-host/clickhouse-config.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-log-level.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-log-ttl.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-keeper-config.xml
   curl -O https://tuist.dev/server/self-host/.env.example
   ```

2. 환경 변수 구성:
   ```bash
   cp .env.example .env
   # Edit .env and add your TUIST_LICENSE, TUIST_SECRET_KEY_BASE, and authentication credentials
   ```

   번들된 ClickHouse 서비스는 다음 선택적 운영 로그 제어를 허용합니다.

   | 환경 변수 | 설명 | 기본값 | 예시 |
   | --- | --- | --- | --- |
   | `CLICKHOUSE_SYSTEM_LOG_TTL_DAYS` | `text_log`와 같은 ClickHouse `system.*` 로그 테이블의 보존 기간(일), `query_log`, `trace_log`, `metric_log` 및 `part_log` | `14` | `7` |
   | `CLICKHOUSE_TEXT_LOG_LEVEL` | ClickHouse 서버 로거 및 `system.text_log` 수준 | `information` | `warning` |
   | `CLICKHOUSE_SUPERSEDED_LOG_TABLES` | ClickHouse가 시스템 로그 테이블을 대체할 때 남기는 `<name>_N` 테이블 처리 방법. `ignore`는 테이블을 유지하고, `delete`는 삭제합니다. | `ignore` | `delete` |

3. 모든 서비스 시작:
   ```bash
   docker compose up -d
   # or with podman:
   podman compose up -d
   ```

   Apple Silicon 환경에서는 Docker Desktop이 Tuist 및 의존성 이미지의 `linux/arm64` 변형을 자동으로 가져옵니다. 디버깅을 위해 amd64 에뮬레이션을 강제하려면 `DOCKER_DEFAULT_PLATFORM=linux/amd64`와 함께 Compose를 실행하세요..

   번들된 compose 파일은 영구 데이터를 위해 명명된 Docker 볼륨을 사용합니다. 이를 호스트 바인드 마운트로 대체하려면,
   먼저 호스트 디렉터리를 생성하고 컨테이너 사용자가 쓸 수 있도록 권한을 부여해야 합니다. 특히 ClickHouse 및
   ClickHouse Keeper 데이터 디렉터리.

4. <http://localhost:8080>에서 서버에 접속하세요.

**서비스 엔드포인트:**
- Tuist Server: <http://localhost:8080>
- Kura 캐시(단일 포트에서 HTTP + REAPI gRPC 사용): <http://localhost:4000>
- MinIO Console: <http://localhost:9003> (자격 증명: `tuist` / `tuist_dev_password`)
- MinIO API: <http://localhost:9002>
- pgweb(PostgreSQL UI): <http://localhost:8081>
- Prometheus Metrics: <http://localhost:9091/metrics>
- ClickHouse HTTP: <http://localhost:8124>

**주요 명령어:**

서비스 상태 확인:
```bash
docker compose ps
# or: podman compose ps
```

로그 확인:
```bash
docker compose logs -f tuist
```

서비스 중지:
```bash
docker compose down
```

전체 초기화(모든 데이터 삭제):
```bash
docker compose down -v
```

**구성 파일:**
- [docker-compose.yml](/server/self-host/docker-compose.yml) - 전체 Docker Compose 구성
- [clickhouse-config.xml](/server/self-host/clickhouse-config.xml) - ClickHouse 구성
- [clickhouse-keeper-config.xml](/server/self-host/clickhouse-keeper-config.xml) - ClickHouse Keeper 구성
- [.env.example](/server/self-host/.env.example) - 환경 변수 예시 파일

## Helm을 사용한 Kubernetes {#kubernetes-with-helm}

Tuist는 Kubernetes 배포를 위한 공식 Helm 차트를 제공합니다. 이 차트는 Tuist 서버와 함께 내장된 인프라 의존성을 패키징하며, 필요에 따라 외부 제공자로 교체할 수 있습니다. 캐싱의 경우, 자체 차트로 Kura 노드를 배포하고 <.localized_link href="/guides/features/cache/self-hosting">자체 호스팅 캐시 가이드</.localized_link>에 설명된 대로 `server.cacheEndpointUrl`을 사용하여 서버를 해당 노드로 지정하세요. 이 차트는 더 이상 레거시 캐시 서비스를 배포하지 않으므로, 업그레이드 시 values에서 `cache:` 블록을 제거해야 합니다.

### 차트 설치 {#installing-the-chart}

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY"
```

특정 차트 버전을 고정하려면:

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY" \
  --version 0.1.0
```

### 라이선스 {#helm-license}

`server.license.key` 값은 표준 라이선스 키와 에어갭 설치를 위한 Base64로 인코딩된 라이선스 인증서를 모두 허용하며, 서버가 어떤 값인지 자동으로 감지합니다.

`--set`으로 라이선스를 전달하는 방식은 빠른 설치에 유용합니다. values를 버전 관리 시스템에서 관리하는 경우, Vault, Sealed Secrets 또는 SOPS 등을 사용하여 Helm 외부에서 관리하는 Kubernetes Secret에 라이선스를 저장하고 차트가 이를 참조하도록 설정하세요.

```yaml
# values.yaml
server:
  license:
    existingSecret: tuist-license
    existingSecretKeys:
      key: TUIST_LICENSE
      certificateBase64: ""
```

`existingSecretKeys.key` 아래의 항목은 라이선스 값을 보관하는 Secret의 필드 이름을 지정하며, 이는 라이선스 키 또는 에어갭 설치를 위한 Base64로 인코딩된 라이선스 인증서일 수 있습니다. `existingSecretKeys` 아래의 각 항목은 기본적으로 차트의 자체 키 이름으로 설정되므로, 위의 `certificateBase64`처럼 Secret에 포함되지 않은 항목은 빈 문자열로 설정해야 합니다. 그렇지 않으면 파드가 존재하지 않는 키를 참조하여 시작에 실패합니다. 차트를 설치하거나 업그레이드하기 전에 릴리스 네임스페이스에 Secret을 생성하세요.

라이선스는 `server.license.key` 또는 `server.license.existingSecret` 중 하나의 소스를 통해서만 구성해야 합니다. 어느 것도 설정되지 않았거나 소스가 결합된 경우 차트 렌더링에 실패합니다. `server.extraEnv`를 통해 전달된 라이선스는 소스로 간주되지 않으므로 대신 `existingSecret`을 사용하세요.

### 인프라 의존성 {#helm-infrastructure-dependencies}

차트는 세 가지 인프라 의존성을 관리합니다: `postgresql`, `clickhouse`, `objectStorage`. 각 항목의 기본값은 **embedded** 모드이며, 이는 차트가 해당 컴포넌트를 클러스터 내부에 배포한다는 의미입니다. 대신 자체 외부 인스턴스를 사용하려면 종속성의 `mode`를 `external`로 설정하고 `values.yaml`에 연결 세부 정보를 입력하세요. 예를 들어, 외부 PostgreSQL 데이터베이스를 사용하려면:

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

Helm 외부에서 PostgreSQL 자격 증명을 관리하는 경우 차트를
기존 Kubernetes Secret으로 대신 지정하세요:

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

차트는 Secret에서 호스트, 사용자 이름, 비밀번호를 읽어
Kubernetes 환경 변수 대체를 통해 `DATABASE_URL`을 구성하므로 비밀번호가
Helm 매니페스트에 렌더링되지 않습니다. Secret의 비밀번호 값은 URL에 안전한
형태여야 합니다. 이는 데이터베이스 URL에 보간되기 때문입니다.

동일한 패턴이 `clickhouse` 및 `objectStorage`에도 적용됩니다. 구성 가능한 전체 필드 세트는 차트의 `values.yaml` 각 섹션 아래에 있는 `external` 블록을 참조하세요.

### 공유 스케줄링 및 레이블 {#helm-shared-scheduling-and-labels}

차트는 `global` 아래에 소수의 공유 Pod 설정을 노출하여 운영자가 모든 워크로드에 대해 동일한 값을 반복하지 않고도 배포를 클러스터에 맞게 조정할 수 있도록 합니다:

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

다음과 같은 경우에 이 설정을 사용하세요:

- 모든 Pod에 클러스터별 레이블 추가
- 프라이빗 레지스트리에서 미러링된 이미지 풀링
- 전용 노드 풀 타겟팅
- Tuist 워크로드를 위해 예약된 테인트 노드에 Pod 허용

### 워크로드 ID 및 서비스 계정 {#helm-workload-identity}

차트는 애플리케이션 워크로드별로 서비스 계정 범위를 지정하여 필요한 경우에만 ID를 부여할 수 있도록 합니다:

- `server.serviceAccount`는 Tuist 서버 배포 및 마이그레이션 작업에 적용됩니다.

예를 들어, 서버가 EKS에서 외부 S3 버킷을 사용하는 경우, 임베디드 데이터베이스에 동일한 IAM 역할을 연결하지 않고도 서버 워크로드에 대해 IRSA를 활성화할 수 있습니다:

```yaml
server:
  serviceAccount:
    create: true
    annotations:
      eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/tuist-server
```

### 호환성 재정의 {#helm-compatibility-overrides}

차트는 스토리지 및 메시별 조정을 선택적으로 유지하여 기본값의 이식성을 유지합니다:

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

클러스터에 필요한 경우에만 이 재정의를 사용하세요:

- `clickhouse.embedded.service.nativePort`의 기본값은 ClickHouse의 표준 `9000` 네이티브 서비스 포트이며, 서비스 메시나 플랫폼이 해당 포트와 충돌할 경우 변경할 수 있습니다.
- `clickhouse.embedded.systemLogs.ttlDays`는 기본적으로 비어 있어 `system.text_log`와 같은 임베디드 내부 로그 테이블에 대한 ClickHouse의 무제한 보존이 유지됩니다., `system.query_log`, `system.trace_log`, `system.metric_log`, `system.part_log`입니다. 이를 설정하면 해당 테이블이 한 번 재정의되므로 `supersededTables: delete`와 함께 사용해야 합니다. — <.localized_link href="/guides/server/self-host/server#capping-operational-log-retention">운영 로그 보존 제한</.localized_link> 참조.
- `clickhouse.embedded.systemLogs.level`의 기본값은 임베디드 ClickHouse 서버 로거 및 `system.text_log`에 대해 `information`입니다. `ttlDays`와 달리 테이블 정의의 일부가 아니므로 변경해도 테이블이 재정의되지 않습니다.
- `clickhouse.embedded.systemLogs.supersededTables`의 기본값은 `ignore`이며, ClickHouse가 시스템 로그 테이블을 재정의할 때 남기는 `<name>_N` 테이블의 처리 방식을 결정합니다. 각 `helm upgrade` 시 해당 테이블을 삭제하려면 `delete`로 설정하세요..
- `ttlDays` 및 `level`에 대한 편집은 다음 번 재시작 시 ClickHouse Pod에 반영됩니다. 두 설정 모두 `subPath` 마운트이며 차트는 ConfigMap이 변경될 때 StatefulSet을 롤링하지 않기 때문입니다.

### 관측성 {#helm-observability}

차트에는 선택적 관측성 스택(OpenTelemetry Collector, Prometheus, Grafana, Loki, Tempo)이 포함되어 있습니다. 이 스택은 **기본적으로 비활성화되어 있습니다**. `values.yaml`에서 이를 활성화하려면:

```yaml
# values.yaml
observability:
  enabled: true
```

활성화하면 로그, 트레이스, 메트릭 드릴다운이 사전 구성된 상태로 Grafana를 사용할 수 있습니다. 외부 관측성을 사용하려면 이 기능을 비활성화 상태로 유지하고 `server.extraEnv`를 통해 엔드포인트를 구성하세요.:

```yaml
# values.yaml
server:
  extraEnv:
    - name: TUIST_OTEL_EXPORTER_OTLP_ENDPOINT
      value: "http://your-otel-collector:4317"
    - name: TUIST_LOKI_URL
      value: "http://your-loki:3100"
```

### 값 참조 {#helm-values-reference}

구성 가능한 값의 전체 목록은 차트의 [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml).

## 배포 {#deployment}

공식 Tuist Docker 이미지는 다음에서 사용할 수 있습니다:
```
ghcr.io/tuist/tuist
```

게시된 이미지에는 `.xcactivitylog` 아카이브에 대한 임베디드 Linux 빌드 처리가 포함되어 있으므로, 자체 호스팅 배포는 추가 서비스를 실행하지 않고도 빌드를 처리할 수 있습니다. `ProcessBuildWorker` Oban 작업은 각 서버 Pod에서 프로세스 내로 실행됩니다. 빌드 처리를 전용 레플리카 세트로 오프로드하려는 경우(예: 웹 계층과 독립적으로 파스 처리량을 확장하려는 경우), Helm 차트에서 `processor.enabled: true`로 설정하세요. 차트는 동일한 이미지를 큐 전용 컨슈머(`TUIST_PROCESSOR_MODE=true`)로 배포합니다. 자세한 내용은 [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml) 전체 설정 옵션을 확인하세요.

> [!NOTE]
> `.xcresult` 파싱은 Xcode의 `xcresulttool`에 의존하므로 macOS에서만 실행할 수 있습니다. CLI는 자체 호스팅 배포에 대해 이를 투명하게 처리합니다. `tuist test`는 기본적으로 **로컬** `tuist.dev`가 아닌 모든 서버에 대해 처리 모드를 사용하며, 개발자 머신(빌드 자체를 위해 이미 Xcode가 설치되어 있음)에서 xcresult를 파싱하고 구조화된 결과를 업로드합니다. 테스트 결과는 추가 인프라 없이 수집됩니다.

### Docker 이미지 가져오기 {#pulling-the-docker-image}

다음 명령어를 실행하여 이미지를 가져올 수 있습니다.

```bash
docker pull ghcr.io/tuist/tuist:latest
```

이미지는 `linux/amd64`와 `linux/arm64` 모두에 대해 게시되므로, Docker가 호스트의 기본 Linux 아키텍처를 자동으로 선택합니다.

또는 특정 버전을 가져옵니다.
```bash
docker pull ghcr.io/tuist/tuist:0.1.0
```

### Docker 이미지 배포 {#deploying-the-docker-image}

Docker 이미지 배포 프로세스는 선택한 클라우드 제공업체와 조직의 지속적 배포 방식에 따라 달라집니다. 다음과 같은 대부분의 클라우드 솔루션 및 도구는 [Kubernetes](https://kubernetes.io/)는 Docker 이미지를 기본 단위로 사용하므로, 이 섹션의 예시는 기존 설정과 잘 맞을 것입니다.

> [!WARNING]
> 배포 파이프라인에서 서버가 정상적으로 실행 중인지 확인해야 하는 경우, `/ready`로 `GET` HTTP 요청을 전송하고 응답에서 `200` 상태 코드를 확인하면 됩니다.


#### Fly {#fly}

앱을 배포하려면 [Fly](https://fly.io/), `fly.toml` 구성 파일이 필요합니다. 지속적 배포(CD) 파이프라인 내에서 동적으로 생성하는 것을 고려하세요. 다음은 참고용 예시입니다.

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

그런 다음 `fly launch --local-only --no-deploy`를 실행하여 앱을 시작할 수 있습니다. 이후 배포에서는 `fly launch --local-only`를 실행하는 대신 `fly deploy --local-only`를 실행해야 합니다. Fly.io는 비공개 Docker 이미지 가져오기를 허용하지 않으므로 `--local-only` 플래그를 사용해야 합니다.


## Prometheus 메트릭 {#prometheus-metrics}

Tuist는 자체 호스팅 인스턴스 모니터링을 돕기 위해 `/metrics`에서 Prometheus 메트릭을 노출합니다. 이 메트릭에는 다음이 포함됩니다.

### Finch HTTP 클라이언트 메트릭 {#finch-metrics}

Tuist는 [Finch](https://github.com/sneako/finch) 를 HTTP 클라이언트로 사용하며 HTTP 요청에 대한 자세한 메트릭을 노출합니다.

#### 요청 메트릭
- `tuist_prom_ex_finch_request_count_total` - Finch 요청 총 수(카운터)
  - 레이블: `finch_name`, `method`, `scheme`, `host`, `port`, `status`
- `tuist_prom_ex_finch_request_duration_milliseconds` - HTTP 요청 지속 시간(히스토그램)
  - 레이블: `finch_name`, `method`, `scheme`, `host`, `port`, `status`
  - 버킷: 10ms, 50ms, 100ms, 250ms, 500ms, 1s, 2.5s, 5s, 10s
- `tuist_prom_ex_finch_request_exception_count_total` - Finch 요청 예외 총 수(카운터)
  - 레이블: `finch_name`, `method`, `scheme`, `host`, `port`, `kind`, `reason`

#### 연결 풀 큐 메트릭
- `tuist_prom_ex_finch_queue_duration_milliseconds` - 연결 풀 큐에서 대기한 시간(히스토그램)
  - 레이블: `finch_name`, `scheme`, `host`, `port`, `pool`
  - 버킷: 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms, 1s
- `tuist_prom_ex_finch_queue_idle_time_milliseconds` - 사용 전 연결이 유휴 상태로 보낸 시간(히스토그램)
  - 레이블: `finch_name`, `scheme`, `host`, `port`, `pool`
  - 버킷: 10ms, 50ms, 100ms, 250ms, 500ms, 1s, 5s
- `tuist_prom_ex_finch_queue_exception_count_total` - Finch 큐 예외의 총 수(카운터)
  - 레이블: `finch_name`, `scheme`, `host`, `port`, `kind`, `reason`

#### 연결 메트릭
- `tuist_prom_ex_finch_connect_duration_milliseconds` - 연결 설정에 소요된 시간(히스토그램)
  - 레이블: `finch_name`, `scheme`, `host`, `port`, `error`
  - 버킷: 10ms, 50ms, 100ms, 250ms, 500ms, 1s, 2.5s, 5s
- `tuist_prom_ex_finch_connect_count_total` - 연결 시도 총 수(카운터)
  - 레이블: `finch_name`, `scheme`, `host`, `port`

#### 전송 메트릭
- `tuist_prom_ex_finch_send_duration_milliseconds` - 요청 전송에 소요된 시간(히스토그램)
  - 레이블: `finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - 버킷: 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms, 1s
- `tuist_prom_ex_finch_send_idle_time_milliseconds` - 전송 전 연결이 유휴 상태로 머물렀던 시간(히스토그램)
  - 레이블: `finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - 버킷: 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms

모든 히스토그램 메트릭은 `_bucket`,, `_sum`, `_count` 변형 값을 제공하여 상세 분석을 지원합니다.

### 기타 메트릭

Finch 메트릭 외에도 Tuist는 다음에 대한 메트릭을 제공합니다.
- BEAM 가상 머신 성능
- 커스텀 비즈니스 로직 메트릭(스토리지, 계정, 프로젝트 등)
- 데이터베이스 성능(Tuist 호스팅 인프라 사용 시)

## 운영 {#operations}

Tuist는 인스턴스를 관리하는 데 사용할 수 있는 `/ops/` 아래의 유틸리티 모음을 제공합니다.

> [!WARNING]
> **권한**
>
> 이메일 도메인이 `TUIST_OPERATOR_EMAIL_DOMAIN`과 일치하는 사용자만 `/ops/` 엔드포인트에 접근할 수 있습니다. 변수가 설정되지 않으면 아무도 접근할 수 없습니다. 메일함을 제어할 수 있는 도메인으로 설정하세요.
>
> 사용자는 이메일 주소에 대한 제어 권한을 증명해야 합니다. 확인 또는 비밀번호 재설정 이메일을 따르거나, Google, GitHub, Apple로 로그인하거나, 일회용 코드를 입력하거나 에이전트 로그인의 인증된 이메일을 제시하여 증명할 수 있습니다. 메일 제공업체가 없을 때 기본값인 자동 확인된 계정은 이를 수행하기 전까지 자격을 갖추지 못합니다. 계정 생성 후, 주소가 `TUIST_OPERATOR_EMAIL_DOMAIN`에 있는 동안만 증명이 기록되므로, 변수를 설정하거나 변경한 후에는 해당 도메인에서 주소를 증명하지 않은 운영자는 다시 증명해야 합니다. 해당 제공업체 중 하나로 로그인하거나 에이전트 로그인을 통해 생성된 계정은 생성 시점부터 증명을 유지합니다. 메일 제공업체가 없는 상태에서 비밀번호로 등록된 계정은 해당 제공업체를 연결할 수 없으므로, Google, GitHub, Apple로 로그인하여 운영자 계정을 만들거나 메일 제공업체를 구성하세요.
>
> 이 검사가 존재하기 전에 생성된 계정은 아직 해당 증명을 기록하지 않았으므로, 기존 운영자는 비밀번호를 재설정하거나 해당 제공업체 중 하나로 한 번 로그인하면 접근 권한을 다시 얻게 됩니다.
>
> 해당 증명 없이 운영자 도메인에 있는 계정이 위 방법으로 주소를 처음 증명할 때, Tuist는 주소를 등록한 사람이 실제 소유자가 아닐 수 있으므로 비밀번호, 패스키, 조직 단일 로그인 제공업체 링크를 제거하고 브라우저 및 CLI에서 로그아웃시킵니다. 이러한 계정의 비밀번호 재설정은 새 비밀번호를 설정하는 것을 제외하고는 동일한 작업을 수행합니다. 계정에 설정된 인증기 앱은 유지됩니다. 소유자의 것이 아니라면 대신 제거해 주세요. 운영자 도메인 외부의 확인된 계정은 자격 증명을 유지합니다. 소유자는 제공업체를 통해 계속 로그인하거나 재설정을 통해 새 비밀번호를 설정할 수 있습니다.
>
> SCIM 프로비저닝으로 생성되거나 이름이 변경된 계정은 소유자가 증명을 제공할 때까지 증명이 없습니다.


- **오류(`/ops/errors`)):** 애플리케이션에서 발생한 예기치 않은 오류를 확인할 수 있습니다. 이는 디버깅 및 문제 파악에 유용하며, 문제가 발생했을 때 이 정보를 공유해 달라고 요청할 수 있습니다.
- **대시보드(`/ops/dashboard`)):** 애플리케이션의 성능 및 상태에 대한 인사이트(예: 메모리 사용량, 실행 중인 프로세스, 요청 수)를 제공하는 대시보드를 확인할 수 있습니다. 이 대시보드는 사용 중인 하드웨어가 부하를 처리하기에 충분한지 이해하는 데 매우 유용합니다.
