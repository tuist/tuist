---
{
  "title": "계정 및 프로젝트",
  "titleTemplate": ":title | Server | Guides | Tuist",
  "description": "Tuist에서 계정을 생성하고 관리하는 방법을 알아보세요."
}
---
# 계정 및 프로젝트 {#accounts-and-projects}

일부 Tuist 기능은 데이터 영구성을 제공하고 다른 서비스와 상호작용할 수 있는 서버를 필요로 합니다. 서버와 상호작용하려면 로컬 프로젝트에 연결할 계정과 프로젝트가 필요합니다.

## 계정 {#accounts}

서버를 사용하려면 계정이 필요합니다. 가입 시 첫 조직과 함께 계정이 생성되므로 바로 프로젝트를 등록할 수 있습니다. 핸들은 ID 제공업체(예: GitHub) 또는 이메일 주소의 앞부분에서 가져오며, 사용자 이름으로도 사용됩니다.

조직은 프로젝트를 소유하며 다른 멤버를 초대해 협업할 수 있습니다. 조직은 다음으로 식별됩니다. *핸들* 이는 URL을 구성할 때 사용됩니다. 회사용 등 추가 조직을 만들 수 있으며, 더 이상 필요하지 않은 첫 조직은 다음에서 삭제할 수 있습니다. **설정** 조직을 삭제하면 해당 프로젝트도 모두 삭제되지만 로그인 및 사용자 이름은 유지됩니다. 따라서 해당 핸들은 다른 조직에 사용할 수 없습니다.

<.localized_link href="/cli/organization">`tuist organization`</.localized_link>의 하위 명령어를 통해 조직을 관리할 수 있습니다. 새 조직을 생성하려면 다음 명령어를 실행하세요.
```bash
tuist organization create {account-handle}
```

### 조직 멤버십 {#organization-membership}

사용자는 초대, 자동 SSO 등록 또는 <.localized_link href="/guides/integrations/authentication/scim">SCIM(System for Cross-domain Identity Management) 프로비저닝</.localized_link>을 통해 조직 멤버가 될 수 있습니다..

조직의 ID 제공업체로 인증하는 것만으로는 멤버십이 부여되지 않습니다. 조직의 <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">SSO 등록 정책</.localized_link>에 따라 신뢰하는 도메인의 사용자에게 초대장이 필요한지 또는 자동으로 가입할 수 있는지가 결정됩니다.

관리자는 대시보드나 <.localized_link href="/cli/organization/invite">`tuist organization invite`</.localized_link> 명령어로 멤버를 초대할 수 있습니다. 초대 대상이 수락할 때 `user` 외의 역할을 부여하려면 `--role admin` 또는 `--role viewer`를 사용하세요. 초대는 초대한 사람이 해당 역할로 다른 사람을 초대할 수 있는 동안에만 유효합니다. 해당 사용자의 역할이 변경되면 다른 관리자가 다음에서 초대를 재전송할 수 있습니다 **멤버**. 멤버를 제거하면 해당 멤버가 보낸 초대가 삭제됩니다.

### 역할 {#roles}

모든 조직 멤버는 다음 세 가지 역할 중 하나를 가집니다.

| 역할 | 권한 |
| --- | --- |
| **Admin** | 사용자가 수행할 수 있는 모든 작업과 조직 관리 기능: 멤버 및 초대, 프로젝트, 청구, 토큰, 웹훅, 설정. |
| **User** | 조직의 작업을 읽고 실행: 빌드 및 테스트 실행, 캐시 쓰기, 프리뷰 생성 및 삭제, 테스트 케이스 상태 변경. |
| **Viewer** | 조직의 작업을 읽을 수 있으나 변경할 수는 없습니다. 대시보드, 빌드, 테스트 실행, 불안정하거나 격리된 테스트, 프리뷰, 번들, 러너 활동은 모두 읽을 수 있습니다. 러너에 대화형 셸이나 VNC 세션을 연결할 수는 없습니다. 머신에서 명령을 실행하기 때문입니다. 실행 세션 아카이브를 다운로드할 수도 없습니다. 로그에 자격 증명이 포함될 수 있기 때문입니다. |

초대 시 역할을 선택하고, 나중에 **멤버** 대시보드에서 변경할 수 있습니다. 이렇게 설정된 역할은 이후 로그인 시에도 덮어쓰이지 않습니다.

### 감사 로그 {#audit-log}

**설정 > 감사 로그** 계정 볼트, 웹훅, 워크로드 신뢰 정책, 이미지, Amp 워크스페이스 연결 변경 내역을 최신순으로 나열합니다. 이벤트 또는 리소스별로 필터링할 수 있습니다. 볼트 및 시크릿 변경 내역에는 시크릿 값이 절대 포함되지 않습니다. 시크릿을 전달받은 작업은 볼트 자체의 <.localized_link href="/guides/features/remote-builds#secrets">활동 로그</.localized_link>에서 확인할 수 있습니다..

관리자는 감사 로그를 조회할 수 있습니다. 일반 사용자도 조회할 수 있게 하려면 **감사 로그 보기** 에서 **멤버 > 사용자 권한**.

터미널에서도 조회할 수 있습니다.

```bash
tuist account audit-log {account-handle}
tuist account audit-log {account-handle} --resource-type vault_secret --action deleted
tuist account audit-log {account-handle} --json
```

스크립트에서 수집하여 자체 로깅 시스템으로 복사하려면 `account:audit_log:read` 스코프와 모든 프로젝트 접근 권한이 있는 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>으로 `GET /api/accounts/{account_handle}/audit-log`를 호출합니다. 응답의 `next_cursor`를 `after` 매개변수로 전달하여 다음 페이지를 조회합니다.

## 프로젝트 {#projects}

프로젝트는 원격 프로젝트를 통해 계정과 통합되어야 합니다. GitHub와 비교하자면, 변경 사항을 푸시할 로컬 및 원격 저장소를 갖는 것과 같습니다. <.localized_link href="/cli/project">`tuist project`</.localized_link>를 사용하여 프로젝트를 생성하고 관리할 수 있습니다.

프로젝트는 조직 핸들과 프로젝트 핸들을 연결한 전체 핸들로 식별됩니다. 예를 들어, 핸들이 `tuist`인 조직과 핸들이 `tuist`인 프로젝트가 있는 경우 전체 핸들은 `tuist/tuist`가 됩니다..

로컬 프로젝트와 원격 프로젝트 간의 바인딩은 구성 파일을 통해 이루어집니다. 구성 파일이 없다면 `Tuist.swift`에 생성하고 다음 내용을 추가합니다.

```swift
let tuist = Tuist(fullHandle: "{account-handle}/{project-handle}") // e.g. tuist/tuist
```

> [!WARNING]
> **Tuist 프로젝트 전용 기능**
>
> <.localized_link href="/guides/features/cache/module-cache">모듈 캐싱</.localized_link>과 같은 일부 기능은 Tuist가 관리하는 프로젝트를 필요로 합니다. Tuist를 사용하여 프로젝트를 관리하지 않는 경우 해당 기능을 사용할 수 없습니다.


프로젝트 URL은 전체 핸들을 사용하여 구성됩니다. 예를 들어, 공개된 Tuist의 대시보드는 다음에서 접근할 수 있습니다. [tuist.dev/tuist/tuist](https://tuist.dev/tuist/tuist), 여기서 `tuist/tuist`는 프로젝트의 전체 핸들입니다.
