---
{
  "title": "인증",
  "titleTemplate": ":title | Server | Guides | Tuist",
  "description": "CLI에서 Tuist 서버로 인증하는 방법을 알아보세요."
}
---
# 인증 {#authentication}

서버와 상호작용하려면 CLI가 다음을 사용하여 요청을 인증해야 합니다: [Bearer 인증](https://swagger.io/docs/specification/authentication/bearer-authentication/). CLI는 사용자, 계정 또는 OIDC 토큰을 사용한 인증을 지원합니다.

## 사용자로 인증 {#as-a-user}

로컬 머신에서 CLI를 사용할 때는 사용자로 인증하는 것을 권장합니다. 사용자로 인증하려면 다음 명령어를 실행해야 합니다:

```bash
tuist auth login
```

명령어를 실행하면 웹 기반 인증 절차가 진행됩니다. 인증이 완료되면 CLI는 장기 유효한 리프레시 토큰과 단기 유효한 액세스 토큰을 `~/.config/tuist/credentials`에 저장합니다. 디렉터리의 각 파일은 인증한 도메인을 나타내며, 기본값은 `tuist.dev.json`입니다. 해당 디렉터리에 저장된 정보는 민감하므로 **안전하게 보관해야 합니다**.

CLI는 서버에 요청을 보낼 때 자동으로 자격 증명을 조회합니다. 액세스 토큰이 만료된 경우, CLI는 리프레시 토큰을 사용하여 새 액세스 토큰을 발급받습니다.

> [!NOTE]
> 조직에서 SSO를 사용하는 경우 브라우저에서 기업 로그인 옵션을 선택하고 업무용 이메일 주소를 입력하세요. Tuist는 기존 조직 멤버십 또는 <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">인증된 로그인 이메일 도메인</.localized_link>을 통해 제공자를 찾을 수 있습니다..

## OIDC 토큰 {#oidc-tokens}

OpenID Connect(OIDC)를 지원하는 CI 환경에서는 장기 유효한 시크릿을 관리할 필요 없이 Tuist가 자동으로 인증할 수 있습니다. 지원되는 CI 환경에서 실행될 때, CLI는 OIDC 토큰 제공자를 자동으로 감지하고 CI에서 제공한 토큰을 Tuist 액세스 토큰으로 교환합니다.

### 지원되는 제공자 {#supported-ci-providers}

Tuist는 다음 CI 제공자를 인식하며, 저장소 연결을 통해 해당 토큰을 프로젝트에 매핑합니다:

- GitHub Actions
- CircleCI

[Amp](#amp-orbs) Tuist 계정에 연결한 Amp 워크스페이스를 통해 orb가 인증되며, [Claude Code 세션](#claude-code-sessions) Tuist 샌드박스에서 실행되도록 연결한 Claude Code 환경을 통해, 그리고 [Devin 세션](#devin-sessions) Tuist 샌드박스에서 실행하는 Devin 통합을 통해 인증됩니다.

OpenID Connect 토큰을 발급하는 다른 모든 ID 제공자는 [워크로드 ID 신뢰 정책](#workload-identity-trust-policies) 을 계정의 모든 현재 및 향후 프로젝트에 대해 한 번 구성하면 됩니다. 예: [Bitrise](#bitrise) 또는 [Fly.io Machines](#flyio-machines).

### OIDC 인증 설정 {#setting-up-oidc-authentication}

GitHub Actions 및 CircleCI의 경우:

1. **저장소를 Tuist에 연결**: <.localized_link href="/guides/integrations/gitforge/github">GitHub 통합 가이드</.localized_link>에 따라 GitHub 저장소를 Tuist 프로젝트에 연결하세요.

2. **ID 토큰 부여**: GitHub Actions에서는 작업에 `permissions: id-token: write` 권한을 부여하고, CircleCI에서는 프로젝트에 OIDC를 활성화하세요. Tuist 4.218.0부터는 CLI에 로그인되지 않고 `TUIST_TOKEN`이 설정되지 않은 경우 CI 환경을 감지하여 첫 요청 시 ID 토큰을 교환하므로 로그인 단계가 필요 없습니다. 이전 버전에서는 먼저 `tuist auth login`을 실행해야 하며, 명시적으로 로그인하고 토큰 교환이 거부될 때 조기에 실패하도록 하기 위해 이를 계속 실행할 수 있습니다.

제공자별 구성 예시는 <.localized_link href="/guides/integrations/continuous-integration">지속적 통합 가이드</.localized_link>를 참조하세요.

### Amp orbs {#amp-orbs}

[Amp](https://ampcode.com) orbs는 Amp 워크스페이스를 식별하는 OIDC 토큰을 생성할 수 있습니다. 워크스페이스를 Tuist 계정에 한 번 연결하면, 해당 워크스페이스의 모든 orb에 있는 Tuist CLI와 `tuist_ex` Mix 작업이 저장된 토큰이나 로그인 단계 없이 자동으로 로그인합니다:

1. ID 찾기: orb에서 실행되는 워크스페이스 스레드에서 `echo $AMP_WORKSPACE_ID $AMP_PROJECT_ID`를 실행하세요.
2. Tuist 계정에서 **설정 → 통합**, 선택 **워크스페이스 연결** Amp 카드에서 선택한 후 워크스페이스 ID를 붙여넣으세요. 단일 Amp 프로젝트의 Orb만 허용하려면 해당 프로젝트 ID도 함께 붙여넣으세요. 계정 관리자나 소유자여야 합니다.
3. 워크스페이스의 Orb에서 Tuist를 사용합니다. 로그인되지 않은 상태에서 CLI나 Mix 작업이 Orb를 감지하면, `amp orb id-token --audience https://tuist.dev`로 토큰을 생성하고 Tuist 세션으로 교환합니다. `tuist auth login`과 `mix tuist.login`은 동일한 교환을 명시적으로 수행합니다.

다음의 신뢰 구성과 마찬가지로 [Amp의 OIDC 가이드](https://ampcode.com/manual/orbs/oidc), Tuist는 모든 토큰에서 Amp의 서명을 검증하고, audience가 `https://tuist.dev`이고, `token_use`가 `exchanged`이며, `workspace_id`가 연결된 워크스페이스와 일치하고, 프로젝트로 제한된 연결의 경우 `project_id`가 해당 프로젝트와 일치할 때만 수락합니다. `sub`는 해당 클레임과 동일한 워크스페이스를, 프로젝트 연결의 경우 동일한 프로젝트를 명시해야 합니다. 즉, `workspace:<workspace-id>:project:<project-id>:…` 형식이며, 이는 `amp orb id-token`이 기본적으로 생성합니다.

연결이 허용된 모든 orb는 캐시 업로드를 포함하여 계정이 소유한 현재 및 미래의 모든 프로젝트에 대한 CI 액세스 권한을 얻습니다. 또한 `account:sandboxes:write` 스코프를 얻어 계정 멤버처럼 <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>를 생성하고 그 안에서 명령을 실행할 수 있습니다. 예를 들어 Linux orb에서 macOS 샌드박스를 사용해 빌드할 수 있습니다. 또한 `account:remote_builds:write` 스코프를 얻어 `tuist xcodebuild --remote` 또는 `tuist gradle --remote`로 계정의 프로젝트에 대한 <.localized_link href="/guides/features/remote-builds">원격 빌드</.localized_link>를 시작하고 추적하거나 취소할 수 있지만, 러너 프로필, 시크릿 또는 볼륨은 변경할 수 없습니다. 해당 액세스 권한을 신뢰할 수 있는 멤버가 있는 워크스페이스만 연결하세요. ID를 주의해서 확인해야 합니다. Tuist는 여러분이 연결하는 워크스페이스의 소속을 확인할 수 없습니다. 워크스페이스가 여러 Tuist 계정에 연결된 경우, orb는 로그인할 계정으로 `TUIST_OIDC_ACCOUNT`를 설정해야 합니다. Amp 프로젝트의 환경에 이를 설정하면 로그인이 해당 계정에 고정됩니다. 워크스페이스 외부의 스레드는 워크스페이스 ID가 없으므로 연결을 사용할 수 없습니다. 새로운 로그인을 중지하려면 Amp 카드에서 워크스페이스 연결을 해제하세요. 이미 발급된 세션은 1시간 후 만료될 때까지 유효합니다. 세션에는 갱신 토큰이 필요하지 않습니다. 만료되기 직전이면 orb의 CLI가 새로운 Amp 토큰을 생성하여 다시 교환하므로, 워크스페이스가 연결된 동안에는 장시간 실행되는 orb도 로그인 상태를 유지합니다.

워크스페이스 연결 전에 생성한 Amp 발급자에 대한 신뢰 정책은 `TUIST_OIDC_ACCOUNT`를 설정할 때도 계속 작동합니다.

### Claude Code 세션 {#claude-code-sessions}

자체 호스팅 환경의 각 Claude Code 클라우드 세션에는 Anthropic이 서명한 ID 토큰(`CLAUDE_CODE_SESSION_ACCESS_TOKEN`)이 포함됩니다. <.localized_link href="/guides/features/sandboxes/claude#claude-code">Tuist 샌드박스에서 실행되도록 연결</.localized_link>한 환경에서는 Tuist가 이를 `TUIST_OIDC_TOKEN`으로 세션에 전달하므로, Tuist CLI와 `tuist_ex` Mix 작업이 자동으로 로그인합니다.

Tuist는 Anthropic의 서명을 확인하고, 토큰이 세션 토큰(`ccr:role`이 `session_worker`)이고 해당 audience에 명시된 환경이 Tuist 계정에 연결되어 활성화된 경우에만 토큰을 수락합니다. 연결된 환경의 모든 세션은 캐시 업로드를 포함하여 계정이 소유한 현재 및 미래의 모든 프로젝트에 대한 CI 액세스 권한을 얻으며, 계정 멤버처럼 계정의 샌드박스를 생성하고 사용하고 원격 빌드를 시작할 수 있습니다. 따라서 Claude 조직에서 해당 환경 사용을 허용한 모든 사용자가 캐시에 게시하고, 빌드용 Mac과 같은 샌드박스를 시작하고, 원격 빌드를 시작할 수 있습니다. 세션의 Tuist 세션은 1시간 후 또는 ID 토큰과 함께 만료됩니다(먼저 도래하는 쪽). 토큰은 세션 시작 시 사용된 토큰이며 기본적으로 4시간 동안 유효하므로, 더 긴 세션은 다음 메시지가 새로운 러너에서 재개할 때까지 Tuist 액세스 권한을 잃게 됩니다. 새로운 로그인을 중지하려면 환경 연결을 해제하거나 비활성화하세요.

### Devin 세션 {#devin-sessions}

각 Devin 세션에는 Devin이 서명한 ID 토큰이 있습니다. <.localized_link href="/guides/features/sandboxes/devin">Devin 통합</.localized_link>의 `tuist-linux` 및 `tuist-macos` 아웃포스트에서 Tuist가 실행하는 세션에서, Tuist CLI와 Gradle 플러그인은 세션의 토큰을 찾아 Devin과 Tuist 주소 토큰으로 교환한 후, 저장된 토큰이나 로그인 단계 없이 자체적으로 로그인합니다.

Tuist는 audience가 `tuist`이고, Devin 조직이 Tuist 계정에 연결된 조직이며, Tuist가 해당 세션용 샌드박스를 실행하는 경우에만 Devin의 서명을 확인하고 토큰을 수락합니다. 세션은 캐시 업로드를 포함하여 계정이 소유한 현재 및 미래의 모든 프로젝트에 대한 CI 액세스 권한을 얻지만, Devin 조직에서 세션 시작을 허용한 모든 사용자가 액세스할 수 있으므로 샌드박스나 원격 빌드에 대한 액세스 권한은 없습니다. 새로운 로그인을 중지하려면 Devin 연결을 해제하세요. 이미 발급된 세션은 1시간 후 만료될 때까지 유효합니다.

### 워크로드 ID 신뢰 정책 {#workload-identity-trust-policies}

신뢰 정책을 사용하면 배포 플랫폼, Kubernetes 클러스터, 자체 관리 CI 시스템과 같은 다른 ID 제공자의 워크로드가 장기 Tuist 시크릿 없이 프로젝트에 접근할 수 있습니다. 제공자는 다음을 충족해야 합니다.

- 공개 주소에서 HTTPS를 통해 접근할 수 있어야 합니다. Tuist는 리디렉션을 따르지 않으며 자체 호스팅 Tuist 서버를 포함한 비공개 또는 내부 네트워크 주소로는 연결하지 않습니다.
- 비대칭 키(예: `RS256` 또는 `ES256`)로 서명된 JWT를 발급해야 합니다. 서명되지 않은 토큰과 공유 시크릿(`HS256` 등)으로 서명된 토큰은 거부됩니다.
- 고정된 HTTPS URL에서 JSON Web Key Set(JWKS)으로 서명 키를 게시해야 합니다. 응답은 최대 64 KiB여야 하며 최대 20개의 키를 포함할 수 있습니다.
- 모든 토큰에 만료 시간(`exp`)을 포함해야 합니다.

GitHub Actions 및 CircleCI 발급자는 위의 저장소 기반 흐름에 예약되어 있으며 신뢰 정책에서 사용할 수 없습니다.

> [!NOTE]
> 자체 호스팅 배포의 경우, 워크로드 ID를 구성하거나 작업을 해당 ID로 이동하기 전에 데이터베이스 마이그레이션을 적용하고 모든 Tuist 서버 복제본을 업그레이드하세요. 그런 다음 CLI 또는 Elixir 통합을 `TUIST_OIDC_TOKEN` 및 `TUIST_OIDC_ACCOUNT`를 지원하는 버전으로 업그레이드하세요. 기존 GitHub Actions 및 CircleCI 작업은 계속 저장소 기반 인증을 사용하며 계정 핸들이 필요하지 않습니다. 프로덕션 작업을 전환하기 전에 의도한 워크로드로 단기 토큰 교환과 캐시 작업을 확인하세요. 새로운 교환을 중지하려면 정책을 제거하세요. 이미 발급된 Tuist 액세스 토큰이 만료되도록 최대 1시간의 여유를 두세요. 정책을 삭제한다고 해서 해당 토큰이 즉시 취소되는 것은 아닙니다.

#### 정책 생성 {#create-a-trust-policy}

Tuist 대시보드에서 계정의 **설정** > **인증** 을 연 후 **워크로드 ID** 섹션을 찾으세요. 계정 관리자(또는 개인 계정 소유자)여야 합니다. 각 계정은 최대 20개의 정책을 가질 수 있습니다. 계정 전체 CI 접근 권한을 위해 ID를 한 번만 구성하면 되며, 프로젝트 선택은 필요하지 않습니다.

다음 옆의 스위치를 사용하여 **워크로드 ID** 를 열어 정책 양식을 엽니다. 계정에 저장된 ID가 있으면 스위치가 켜진 상태로 시작되며 저장 후에도 켜져 있습니다. ID가 없는 계정의 경우 꺼진 상태로 시작됩니다. 이 섹션은 다음 아래에 표시됩니다 **SCIM 프로비저닝** 조직의 경우. 양식을 숨기면 초안이 보존되고 워크로드 인증이 비활성화되지 않습니다. 저장된 ID 카드와 설정 문서 링크는 계속 표시됩니다. 각 카드에는 ID의 이름, 발급자 및 JWKS URL, audience, 정확한 JSON 클레임, 계정 전체 스코프 및 생성 시간이 표시됩니다. 카드의 작업을 사용하여 ID를 제거하세요.

선택 **사용자 지정 제공업체** 을(를) 선택하여 아래 필드에 직접 입력하거나,  **Fly.io Machines** 를 선택하여 조직 슬러그와 숫자 형식의 조직 및 애플리케이션 ID로부터 값을 생성할 수 있습니다. Fly 템플릿은 생성된 발급자, JWKS URL, 클레임을  **고급 구성**.  아래에서 편집할 수 있습니다. 템플릿이나 도우미 값을 변경해도 수동으로 편집한 필드는 유지됩니다. 발급자, JWKS URL, 클레임이 템플릿을 재정의하는 경우, Tuist는  **고급 구성** 을(를) 펼치고 경고를 표시하여 저장될 정책을 검토할 수 있도록 합니다. Fly 도우미 없이 계속하려면  **사용자 지정 제공업체** 로 다시 전환하세요. 템플릿은 구성 값만 채워주며, Tuist가 토큰을 검증하는 방식은 변경하지 않습니다.

| 필드 | 설명 |
| --- | --- |
| 이름 | 정책을 식별하는 레이블로, 계정 내에서 고유해야 합니다. |
| 발급자 URL | 토큰의 `iss` 클레임입니다. 끝에 슬래시가 포함되더라도 정확히 일치해야 합니다. |
| JWKS URL | 제공자의 서명 키에 대한 HTTPS URL입니다. Tuist는 이 URL을 직접 사용하며 제공자의 OpenID Connect 검색 문서를 읽지 않으므로, 제공자 문서나 `<issuer>/.well-known/openid-configuration`에서 `jwks_uri`를 복사하세요.. |
| 대상 | 토큰이 발급되어야 하는 대상으로, 기본값은 `tuist`입니다. 토큰의 `aud`는 이 값과 동일해야 하며, `aud`가 목록인 경우 이 값을 포함해야 합니다. 다른 서비스용으로 발급된 토큰이 여기서 재사용되지 않도록 Tuist만 허용하는 값을 사용하세요. |
| 클레임 | 토큰에 포함되어야 하는 1개에서 10개의 클레임을 가진 JSON 객체입니다. 예: `{"sub": "system:serviceaccount:ci:builder"}`. JSON 입력은 8KiB로 제한됩니다. 값은 문자열, 부호 있는 64비트 정수 또는 부울이어야 하며, 타입을 포함해 정확히 일치해야 합니다. `"123"`은 `123`과 일치하지 않습니다. 중첩된 객체, 목록, 그리고 `iss`와 같은 시간 또는 토큰 클레임, `aud`, `exp`, `nbf`, , `iat`, `jti`는 허용되지 않습니다. |

각 정책은 다음에 대한 CI 액세스를 부여합니다:  **계정이 소유한 모든 현재 및 향후 프로젝트**, . 개별 프로젝트를 선택할 필요는 없습니다. 첫 번째 프로젝트를 만들기 전에 ID를 구성할 수 있습니다. 이는 계정 관리 권한이나 다른 계정에 대한 액세스를 부여하지 않습니다.

일치하는 클레임으로 토큰을 획득할 수 있는 모든 워크로드는 해당 프로젝트에 액세스할 수 있으므로, 제공자가 보장하고 아무도 재사용할 수 없는 클레임을 선택하세요. 삭제 후 이름이 변경되거나 다시 등록될 수 있는 이름보다는 안정적인 숫자 ID를 선호합니다.

> [!WARNING]
> 공유 ID 제공자의 경우, 정책을 조직 또는 테넌트 **와(과)**  의도한 애플리케이션, 프로젝트 또는 서비스 계정에 바인딩하세요. `main`과 같은 브랜치 이름, `production`과 같은 환경 또는 일반 역할만으로는 ID 경계가 되지 않습니다. 다른 테넌트가 동일한 값으로 토큰을 획득할 수 있기 때문입니다. 예를 들어, GitLab.com 정책은 `ref`뿐만 아니라 의도한 프로젝트의 안정적인 `project_id`를 포함해야 합니다. 일치하는 토큰은 캐시 쓰기를 포함하여 계정 전체 CI 액세스를 부여하므로, 관련 없는 워크로드를 신뢰하는 정책은 캐시 오염을 허용할 수 있습니다.

Tuist는 발급자, 대상, 만료 시간, 유효 시작 시간(최대 60초의 시계 오차 허용), 그리고 모든 클레임을 확인한 후, 해당 토큰에 서명한 키를 자체 JWKS URL에 보유하고 있는 정책에 대해서만 액세스를 부여합니다. 발급된 1시간 유효한 CI 토큰은 계정 전체에 적용되며 프로젝트 ID의 스냅샷이 아닙니다. 발급 후 계정에 생성되거나 전송된 프로젝트도 포함됩니다. 프로젝트 인증에는 여전히 현재 계정 소유권이 필요하므로, 프로젝트를 외부로 전송하면 해당 계정의 토큰으로의 액세스가 제거됩니다.

#### 워크로드 인증 {#authenticate-a-workload}

1. 정책의 대상을 사용하여 제공자로부터 ID 토큰을 요청하세요.
2. `TUIST_OIDC_TOKEN`을 해당 토큰으로, `TUIST_OIDC_ACCOUNT`를 프로젝트를 소유한 Tuist 계정의 핸들로 설정하세요. 계정은 모든 신뢰 정책 교환에 필요합니다. 이는 검색 위치만 선택할 뿐 자체적으로는 아무것도 부여하지 않습니다.
3. Tuist를 실행하세요. `TUIST_TOKEN`이나 유효한 저장된 자격 증명이 없는 경우, CLI와 Elixir 통합이 토큰을 자동으로 교환합니다. `tuist auth login`과 `mix tuist.login`은 동일한 교환을 명시적으로 수행합니다.

결과 Tuist 액세스 토큰은 `ci` 범위 그룹만 가지며 선택한 계정이 소유한 모든 현재 및 향후 프로젝트를 커버합니다. 계정의 20개 이상의 정책이 동일한 토큰과 일치하거나 2개 초과의 서로 다른 JWKS URL을 사용하는 경우 교환이 실패합니다.

Tuist는 이러한 세션을 갱신하지 않습니다. 액세스 토큰은 1시간 후에 만료되며 갱신 토큰이 없습니다. 제공자 ID 토큰은 보통 몇 분 동안만 유효하므로, 오래된 `TUIST_OIDC_TOKEN`을 유지하는 것은 갱신 전략이 아닙니다. 1시간 이상 실행되는 작업의 경우, Tuist 세션이 만료되기 전에 새 ID 토큰을 요청하고 다시 로그인하세요. 정책을 제거하면 새 교환이 중단되지만, 이미 발급된 액세스 토큰은 만료될 때까지 유효합니다.

Tuist는 전용 크기 제한 캐시에서 성공적으로 가져온 후 최대 15분 동안 제공자의 서명 키를 캐시합니다. 항목은 더 일찍 축출되어 다시 가져올 수 있습니다. 가져오기 실패는 캐시되지 않습니다. 제공자가 키를 회전하는 경우, 캐시된 세트에 없는 키로 서명된 토큰은 캐시가 만료될 때까지 거부되므로 토큰에 서명하기 최소 15분 전에 JWKS에 새 키를 게시해야 합니다. 키 ID(`kid`)가 없는 토큰은 JWKS에 적격 서명 키가 하나만 포함된 경우에만 허용됩니다. JWKS에 키 ID가 있는 경우, 최대 256바이트의 문자열이어야 합니다.

> [!NOTE]
> `TUIST_OIDC_TOKEN`은 일반적인 토큰 입력이며 서버 신뢰를 우회하는 방법이 아닙니다. 이 토큰은 CI 제공업체 감지보다 우선하며, 서버는 여전히 일치하는 신뢰 정책이 있는 기본 제공업체와 ID만 허용합니다. Tuist 자격 증명을 예상하는 `TUIST_TOKEN`에 ID 토큰을 입력하지 마세요.

토큰 교환에 실패하면 발급자, 대상, 정책의 모든 클레임이 토큰과 정확히 일치하는지, JWKS URL이 토큰에 서명한 키를 제공하는지, 정책이 제거되지 않았는지, 그리고 `TUIST_OIDC_ACCOUNT`가 프로젝트를 소유한 계정을 가리키는지 확인하세요. 어떤 ID가 신뢰받는지 노출되는 것을 방지하기 위해, Tuist는 이 모든 경우에 동일한 오류를 반환합니다.

### AI 에이전트 플랫폼 {#ai-agent-platforms}

이  **AI 에이전트 플랫폼(Workload Authorization Grant)** 템플릿은 다른 종류의 정책을 생성합니다. Claude Managed Agents와 같은 에이전트 플랫폼을 신뢰하며, 해당 에이전트는 CI 접근이 아닌 MCP 서버를 통해 계정에 대한 읽기 전용 접근 권한을 얻기 위해 Workload Authorization Grant를 교환합니다. 이 정책은 발급자 URL과 플랫폼이 서명하는 `tenant`와 같은 최소 하나의 클레임을 인자로 받습니다. Tuist는 발급자의 키를 검색하고, 이 인스턴스를 대상으로 하며 `aud_tenant`가 계정을 가리키는 권한 부여를 요구합니다. 자세한 내용은 [AI 에이전트 플랫폼의 에이전트](/en/docs/guides/features/agentic-coding/mcp#workload-authorization-grants).

### Bitrise {#bitrise}

Bitrise 빌드는 신뢰 정책을 통해 인증됩니다. Bitrise ID 토큰이 지정하는 저장소는 Bitrise 앱의 설정에서 가져오며, 모든 앱 관리자가 이를 어떤 저장소로든 설정할 수 있으므로 Tuist는 Bitrise에 대해 저장소별 액세스를 부여하지 않습니다. 대신 자체 Bitrise 워크스페이스나 앱을 신뢰하세요:

1. Bitrise에서 워크스페이스 슬러그를 다음에서 확인하세요: **워크스페이스 설정**, 또는 프로젝트 URL에서 앱 슬러그를 확인하세요.
2. 발급자 `https://token.builds.bitrise.io`, JWKS URL `https://token.builds.bitrise.io/.well-known/jwks`, 대상 `tuist`, 그리고 워크스페이스나 앱을 지정하는 클레임(예: `{"workspace_slug": "<workspace-slug>"}`)을 사용하여 신뢰 정책을 생성하세요., `{"app_slug": "<app-slug>"}` 또는 `{"sub": "app:<app-slug>:workflow:<workflow>"}`. Tuist는 이 중 어느 것도 지정하지 않는 Bitrise 정책을 거부합니다.
3. Bitrise 워크플로에서 **Get OIDC Identity Token** 단계를 대상 `tuist`로 추가하고, `TUIST_OIDC_ACCOUNT`를 Tuist 계정 핸들로 설정하세요.

> [!중요]
> 2027년 1월 10일까지는 연락을 드린 소수 계정의 Bitrise 빌드가 `TUIST_OIDC_ACCOUNT`를 설정하지 않아도 해당 Bitrise 앱 이름으로 연결된 GitHub 저장소의 프로젝트에 계속 액세스할 수 있습니다. 그 외의 모든 Bitrise 빌드에는 신뢰 정책이 필요하며, 2027년 1월 11일부터는 해당 계정의 빌드에도 동일하게 적용됩니다.

다른 신뢰 정책과 마찬가지로, 일치하는 Bitrise 빌드는 캐시 쓰기를 포함하여 계정의 모든 현재 및 향후 프로젝트에 대한 CI 액세스 권한을 얻습니다. `repository_*`에만, `branch` 또는 `workflow` 클레임만으로는 부족합니다. Bitrise 사용자가 해당 값을 선택하기 때문입니다. 앱이 포크의 PR을 빌드하는 경우, 자체 빌드의 토큰이 가지는 정확한 값으로 `from_fork` 클레임도 추가하여 다른 사용자의 코드 빌드가 일치하지 않도록 하세요. `TUIST_OIDC_ACCOUNT`를 설정하려면 Tuist 4.215.0 이상, `tuist_ex` 또는 Gradle 플러그인이 필요합니다. `bitrise.yml`의 `app: envs:` 아래 등 전체 워크플로에 대해 설정하세요..

### Fly.io Machines {#flyio-machines}

[Fly.io는 OIDC 워크로드 ID를 지원합니다](https://docs.fly.io/reference/openid-connect/). Machine은 Fly API 토큰이나 장기 실행 Tuist 시크릿 없이 로컬 `/.fly/api` Unix 소켓에서 단기 서명된 ID 토큰을 요청할 수 있습니다. Fly 토큰은 소스 저장소가 아닌 조직과 애플리케이션을 식별하므로, GitHub 저장소를 연결하는 대신 신뢰 정책을 사용하세요:

1. Fly Machine 내부에서 발급된 ID 토큰에서 발급자(`iss`), 조직 ID(`org_id`), 애플리케이션 ID(`app_id`)를 가져오세요. 발급자는 `https://oidc.fly.io/<organization-slug>`입니다. 조직이나 앱 이름이 아닌 숫자 ID를 사용하세요.
2. [신뢰 정책 생성](#create-a-trust-policy) 다음 템플릿을 사용하여 **Fly.io Machines** 템플릿을 선택하고 조직 슬러그와 두 숫자 ID를 입력하세요. 아래 값이 채워지고 ID는 문자열로 유지됩니다. 다음을 사용하여 수동으로 입력할 수도 있습니다. **사용자 지정 제공업체**; 클레임에서 ID 주위의 따옴표를 유지하세요.

   | 필드 | 값 |
   | --- | --- |
   | 발급자 URL | `https://oidc.fly.io/<organization-slug>` |
   | JWKS URL | `https://oidc.fly.io/<organization-slug>/.well-known/jwks` |
   | 대상 | `tuist` |
   | 클레임 | `{"org_id": "<organization-id>", "app_id": "<application-id>"}` |

3. Machine 내부에서 `TUIST_OIDC_ACCOUNT`를 프로젝트를 소유한 Tuist 계정 핸들(Fly 조직 슬러그 아님)로 설정하고, 대상이 `tuist`인 토큰을 요청한 후 `TUIST_OIDC_TOKEN`을 사용하여 `tuist auth login`에 전달하세요.:

```bash
set -euo pipefail
export TUIST_OIDC_ACCOUNT="my-tuist-account"

TUIST_OIDC_TOKEN="$(curl --fail --silent --show-error \
  --unix-socket /.fly/api \
  -X POST http://localhost/v1/tokens/oidc \
  -H 'Content-Type: application/json' \
  --data '{"aud":"tuist"}')"
export TUIST_OIDC_TOKEN

tuist auth login
unset TUIST_OIDC_TOKEN
```

초기 설정 시 토큰을 내보낸 후 unset하기 전에 로컬에서 ID 필드만 확인할 수 있습니다. 이는 구성을 위해 클레임을 디코딩하는 것이며, Tuist는 인증 중에 서명을 별도로 검증합니다.

```bash
python3 - <<'PY'
import base64, json, os
payload = os.environ["TUIST_OIDC_TOKEN"].split(".")[1]
claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
print(json.dumps({key: claims[key] for key in ("iss", "org_id", "app_id")}, indent=2))
PY
```

토큰 자체를 출력하거나 커밋하지 마세요. 승인된 Fly 앱의 모든 Machine은 Tuist 계정의 모든 현재 및 향후 프로젝트에 인증할 수 있습니다. 추가 앱마다 별도의 정책을 생성하세요. Fly ID 토큰은 약 10분 후에 만료되므로, 장기 실행 Machine에서는 1시간 Tuist 세션이 만료되기 전에 새 토큰을 요청하고 `tuist auth login`을 다시 실행하세요.

### OIDC 토큰 범위 {#oidc-token-scopes}

OIDC 토큰에는 `ci` 스코프 그룹이 부여됩니다. GitHub Actions 및 CircleCI의 경우, 이는 저장소에 연결된 모든 프로젝트에 대한 액세스 권한을 제공합니다. 연결된 Amp 워크스페이스, 연결된 Claude Code 환경, Devin 세션 및 Bitrise를 포함한 워크로드 ID 신뢰 정책의 경우, 선택한 계정이 소유한 현재 및 미래의 모든 프로젝트에 대한 액세스 권한을 제공하지만, 프로젝트 생성, 프로젝트 관리, 러너 관리 또는 계정 멤버 관리 권한은 부여하지 않습니다. 다음을 참조하세요. [스코프 그룹](#scope-groups) `ci` 범위에 포함된 내용에 대한 세부 정보를 확인하세요.

> [!TIP]
> **보안 이점**
>
> OIDC 인증은 다음과 같은 이유로 장기 실행 토큰보다 더 안전합니다:
> - 교체하거나 관리할 시크릿이 없음
> - 토큰은 단기 유효함
> - 인증은 저장소 ID 또는 명시적으로 승인된 워크로드 ID에 연결됨


## Gradle 플러그인 인증 {#gradle-plugin-authentication}

Gradle 플러그인은 Tuist CLI 인증 상태를 사용하며 별도의 로그인 흐름을 정의하지 않습니다. CLI로 한 번 인증하면 플러그인이 해당 자격 증명을 재사용합니다. CI에서는 아래 설명된 대로 CLI 없이 OIDC를 사용하여 인증할 수도 있습니다.

`project` 및 `url`을 포함한 프로젝트 및 서버 구성의 경우 공식 <.localized_link href="/references/tuist-toml">tuist.toml 참조</.localized_link>를 사용하세요..

로컬에서 사용하려면 다음을 실행하세요.

```bash
tuist auth login
```

CI에서는 다음 중 하나를 사용하세요.

- <.localized_link href="/guides/server/authentication#setting-up-oidc-authentication">OIDC 인증</.localized_link>(사용 가능한 경우 권장)
- `TUIST_TOKEN`을 통한 <.localized_link href="/guides/server/authentication#continuous-integration">계정 토큰 인증</.localized_link>

OIDC를 사용하면 플러그인에 로그인 단계나 러너의 Tuist CLI가 필요하지 않습니다. GitHub Actions(`permissions: id-token: write` 포함) 및 CircleCI에서 [Bitrise 신뢰 정책](#bitrise), 다음  [Devin 세션](#devin-sessions), 또는 <.localized_link href="/guides/server/authentication#workload-identity-trust-policies">워크로드 ID 신뢰 정책</.localized_link>의 `TUIST_OIDC_TOKEN` 및 `TUIST_OIDC_ACCOUNT`와 함께 사용하면, `TUIST_TOKEN`이나 저장된 자격 증명이 없을 때 플러그인이 자체적으로 ID 토큰을 교환합니다. 빌드 동안 세션을 메모리에 유지하며 자격 증명 파일에 기록하지 않습니다. `TUIST_TOKEN`은 저장된 자격 증명보다 우선하며, 둘 다 OIDC보다 우선합니다.

자체 호스팅 Tuist 서버의 경우 `tuist.toml`에 서버 URL을 정의하고(예: `url = "https://tuist.your-company.com"`) 표준 로그인 흐름을 실행하세요. URL은 플러그인에서 사용하는 것과 동일한 구성 파일에서 확인됩니다.

인증이 구성되면 평소와 같이 Gradle 캐싱 명령어와 작업을 실행하세요.

## 계정 토큰 {#account-tokens}

OIDC를 지원하지 않는 CI 환경이나 세분화된 권한 제어가 필요한 경우 계정 토큰을 사용할 수 있습니다. 계정 토큰을 사용하면 토큰이 접근할 수 있는 범위와 프로젝트를 정확하게 지정할 수 있습니다.

### 계정 토큰 생성 {#creating-an-account-token}

계정 토큰을 생성하는 가장 쉬운 방법은 대시보드를 사용하는 것입니다.

1. Tuist 대시보드에서 조직을 엽니다.
2. 이동 **설정** > **토큰**.
3. 선택 **토큰 생성**.
4. 이름, 선택 사항인 만료 기간, 프로젝트 접근 권한, 그리고 토큰에 필요한 범위를 선택합니다.
5. 대화 상자를 닫기 전에 생성된 토큰 값을 복사하세요. 토큰 값은 한 번만 표시됩니다.

스크립팅이나 자동화에 유용한 CLI를 통해서도 계정 토큰을 생성할 수 있습니다.

```bash
tuist account tokens create account-handle \
  --scopes account:cache:write project:cache:read project:cache:write \
  --name ci-cache-token \
  --expires 1y
```

> [!중요]
> `account-handle`을 토큰이 접근하려는 프로젝트가 속한 계정의 핸들로 바꾸세요. 이는 개인 계정이 아닌 조직 계정일 수 있습니다.

이 명령어는 다음 옵션을 허용합니다.

| 옵션 | 설명 |
| --- | --- |
| `--scopes` | 필수. 토큰에 부여할 범위의 공백으로 구분된 목록입니다. |
| `--name` | 필수. 토큰의 고유 식별자입니다(1-32자, 영숫자, 하이픈 및 밑줄만 허용). |
| `--expires` | 선택 사항. 토큰 만료 시기입니다. `30d`(일), `6m`(개월) 또는 `1y`(년)과 같은 형식을 사용하세요. 지정하지 않으면 토큰이 만료되지 않습니다. |
| `--projects` | 토큰을 특정 프로젝트 핸들로 제한합니다. 지정하지 않으면 토큰이 모든 프로젝트에 접근할 수 있습니다. |

### 사용 가능한 범위 {#available-scopes}

| 범위 | 설명 |
| --- | --- |
| `account:audit_log:read` | 계정의 <.localized_link href="/guides/server/accounts-and-projects#audit-log">감사 로그</.localized_link>를 확인하세요. 토큰에 모든 프로젝트 접근 권한이 필요합니다. |
| `account:cache:read` | 계정 범위의 캐시된 바이너리 다운로드 |
| `account:cache:write` | 계정 범위의 캐시된 바이너리 업로드 |
| `account:members:read` | 계정 구성원 읽기 |
| `account:members:write` | 계정 구성원 관리 |
| `account:pulse:write` | 토큰을 DSN 키로 사용하여 Sentry SDK에서 계정의 Pulse로 오류 전송 |
| `account:registry:read` | Swift 패키지 레지스트리에서 읽기 |
| `account:registry:write` | Swift 패키지 레지스트리에 게시 |
| `account:remote_builds:write` | 러너 프로필, 시크릿 또는 볼륨을 관리하지 않고 계정의 프로젝트에 대한 <.localized_link href="/guides/features/remote-builds">원격 빌드</.localized_link>를 시작하고 추적하거나 취소 |
| `account:runners:read` | 러너 작업, 워크플로, 프로필 및 볼륨 읽기 |
| `account:runners:write` | 러너 프로필 관리 및 러너 볼륨 삭제 |
| `account:sandboxes:write` | 계정 구성원처럼 샌드박스를 생성하고 그 안에서 명령어 실행 |
| `account:secrets:read` | 계정의 <.localized_link href="/guides/features/remote-builds#secrets">볼트</.localized_link>, 시크릿, 수신 대상 및 로그를 조회할 수 있습니다. 단, 실제 값은 제외됩니다. |
| `account:secrets:write` | 계정의 볼트를 생성 및 삭제하고, 시크릿 값을 변경하거나 삭제하며, 볼트 연결을 해제할 수 있습니다. 로그인한 사용자만 시크릿을 추가하거나 볼트를 연결할 수 있습니다. |
| `project:previews:read` | 미리보기 다운로드 |
| `project:previews:write` | 미리보기 업로드 |
| `project:admin:read` | 프로젝트 및 해당 설정 읽기 |
| `project:admin:write` | 프로젝트를 생성, 수정, 삭제합니다. 프로젝트 생성은 모든 프로젝트에 대한 액세스 권한이 있는 토큰이 필요합니다. |
| `project:cache:read` | 캐시된 바이너리 다운로드 |
| `project:cache:write` | 캐시된 바이너리 업로드 및 원격 캐시 정리 |
| `project:bundles:read` | 번들 보기 |
| `project:bundles:write` | 번들 업로드 |
| `project:tests:read` | 테스트 결과 읽기 |
| `project:tests:write` | 테스트 결과 업로드 |
| `project:builds:read` | 빌드 분석 읽기 |
| `project:builds:write` | 빌드 분석 업로드 |
| `project:runs:read` | 세션 아카이브를 제외한 명령 실행 읽기 |
| `project:runs:write` | 명령 실행 생성 및 업데이트, 세션 아카이브 다운로드 |

### 스코프 그룹 {#scope-groups}

스코프 그룹은 단일 식별자로 여러 관련 스코프를 편리하게 부여하는 방법입니다. 스코프 그룹을 사용하면 포함된 모든 개별 스코프가 자동으로 확장되어 적용됩니다.

`ci` 그룹 및 CI OIDC 인증은 원격 캐시를 읽고 쓸 수 있습니다. 2027년 1월 4일부터는 원격 캐시를 정리할 수 없으므로 CI 파이프라인에서 `tuist clean --remote`를 제거하세요. `tuist cache`는 누락된 항목만 업로드합니다. 의도적으로 캐시를 정리하려면 프로젝트 토큰이나 `project:cache:write` 스코프로 생성된 계정 토큰을 사용하세요.

| 스코프 그룹 | 포함된 스코프 |
| --- | --- |
| `ci` | `account:cache:write`, `project:cache:write`, `project:previews:write`, `project:bundles:write`, `project:tests:write`, `project:builds:write`, `project:runs:write` |
| `mcp` | `project:cache:read`, `project:previews:read`, `project:bundles:read`, `project:tests:read`, `project:builds:read`, `project:runs:read` |

### 지속적인 통합 {#continuous-integration}

OIDC를 지원하지 않는 CI 환경에서는 `ci` 스코프 그룹이 포함된 계정 토큰을 생성하여 CI 워크플로를 인증하세요. 대시보드에서 다음을 선택합니다: **CI** 토큰 생성 시 프리셋을 선택합니다.

CLI에서도 동일한 토큰을 생성할 수 있습니다:

```bash
tuist account tokens create account-handle --scopes ci --name ci
```

이를 통해 일반적인 CI 작업(캐시, 프리뷰, 번들, 테스트, 빌드, 실행)에 필요한 모든 스코프가 포함된 토큰이 생성됩니다. 생성된 토큰을 CI 환경의 시크릿으로 저장하고 `TUIST_TOKEN` 환경 변수로 설정하세요.

### 계정 토큰 관리 {#managing-account-tokens}

열기 **설정** > **토큰** 계정 대시보드에서 계정 토큰을 확인하고, 토큰의 스코프와 프로젝트 액세스 권한을 검토하고, 로테이션 시 토큰을 해지할 수 있습니다.

계정의 모든 토큰 목록을 확인하려면:

```bash
tuist account tokens list account-handle
```

이름으로 토큰을 해지하려면:

```bash
tuist account tokens revoke account-handle ci-cache-token
```

### 계정 토큰 사용 {#using-account-tokens}

계정 토큰은 `TUIST_TOKEN` 환경 변수로 정의되어야 합니다.:

```bash
export TUIST_TOKEN=your-account-token
```

> [!TIP]
> **계정 토큰을 사용해야 하는 경우**
>
> 다음과 같은 경우 계정 토큰을 사용하세요:
> - OIDC를 지원하지 않는 CI 환경에서의 인증
> - 토큰이 수행할 수 있는 작업에 대한 세밀한 제어
> - 계정 내 여러 프로젝트에 액세스할 수 있는 토큰
> - 자동으로 만료되는 시간 제한 토큰
