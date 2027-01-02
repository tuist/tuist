---
{
  "title": "GitHub",
  "titleTemplate": ":title | Git 포지 | 통합 | 가이드 | Tuist",
  "description": "향상된 워크플로를 위해 Tuist를 GitHub와 통합하는 방법을 알아보세요."
}
---
# GitHub 통합 {#github}

Git 저장소는 대부분의 소프트웨어 프로젝트에서 핵심적인 역할을 합니다. Tuist는 GitHub와 통합하여 풀 리퀘스트에서 바로 Tuist 인사이트를 제공하고, 기본 브랜치 동기화와 같은 설정 작업을 간소화합니다.

## 설정 {#setup}

조직의 `Integrations` 탭에서 Tuist GitHub 앱을 설치해야 합니다.
![통합 탭을 보여주는 이미지](/images/guides/integrations/gitforge/github/integrations.png)

GitHub에서 직접 앱을 설치할 수도 있습니다. 필요시 Tuist에 로그인하고, GitHub 앱을 승인하여 Tuist가 설치에 대한 접근 권한을 확인할 수 있도록 한 후, 연결할 Tuist 조직을 선택하세요. 앱이 설치될 GitHub 조직(또는 개인 GitHub 계정)의 소유자여야 합니다. 관리 중인 Tuist 조직과 개인 Tuist 계정만 선택할 수 있습니다. Tuist는 앱이 개인 GitHub 계정에 설치되었고 개인 Tuist 계정만 선택 가능한 경우에만 선택 단계를 건너뜁니다. GitHub 조직의 경우, 개인 계정만 선택 가능하더라도 Tuist는 항상 확인을 요청합니다. 팀의 Tuist 조직이 목록에 없다면 선택하세요 **조직 만들기**, 또는 해당 조직의 관리자에게 관리자 권한을 요청하세요. 페이지가 열려 있는 동안 목록이 업데이트되므로, Tuist로 돌아온 후 10분 이내에 선택하면 처음부터 다시 시작할 필요 없이 조직이 표시됩니다. Tuist에서 시작하면 조직이 이미 선택되어 있어 이 단계는 건너뜁니다.

그 후, GitHub 저장소와 Tuist 프로젝트 간의 프로젝트 연결을 추가할 수 있습니다.

![프로젝트 연결 추가를 보여주는 이미지](/images/guides/integrations/gitforge/github/add-project-connection.png)

앱 설치 후, 대시보드 없이도 프로젝트를 연결할 수 있습니다.

- **CLI:** `tuist project repository connect owner/name`를 실행하고, 연결을 제거하려면 `tuist project repository disconnect`를 사용하세요.
- **REST API:** `/api/projects/{account_handle}/{project_handle}/vcs-connection`에 `PUT` 및 `DELETE` 요청.
- **Model Context Protocol:** `connect_project_repository` 및 `disconnect_project_repository` 도구.

저장소는 GitHub 앱 설치본이 접근할 수 있는 저장소여야 하며, 프로젝트는 저장소의 기본 브랜치를 따릅니다. 계정 토큰에는 `project:admin:write` 스코프가 필요합니다.

> [!TIP]
> **IP 허용 목록 설정**
>
> GitHub 조직에서 [IP 허용 목록](https://docs.github.com/en/organizations/keeping-your-organization-secure/managing-security-settings-for-your-organization/managing-allowed-ip-addresses-for-your-organization) 을 사용하거나 GitHub 인스턴스가 방화벽 뒤에 있는 경우, 통합 기능이 저장소와 통신할 수 있도록 Tuist의 <.localized_link href="/guides/server/network#outbound-ip-addresses">아웃바운드 IP 주소</.localized_link>를 허용 목록에 추가해야 합니다.

### GitHub Enterprise Server {#github-enterprise-server}

Tuist는 자체 호스팅되는 GitHub Enterprise Server(GHES) 인스턴스와도 통합됩니다. GitHub 통합 카드에서 **Enterprise server** 탭으로 전환하고, GHES 기본 URL(예: `https://github.example.com`)을 입력한 후 설치를 클릭하세요.

GitHub 앱은 단일 GitHub 인스턴스로 범위가 제한되므로, Tuist는 github.com 앱을 GHES에서 재사용할 수 없습니다. 대신 설치 버튼을 클릭하면 GitHub의 [앱 매니페스트 흐름](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest)을 통해 진행됩니다. GHES는 관리자가 인스턴스에 새 Tuist 앱을 등록하도록 안내한 후, 새 앱의 자격 증명을 Tuist에 전달합니다. Tuist는 해당 자격 증명을 설치별로 암호화하여 저장하고, 이후 모든 API 호출, 웹훅 서명, 저장소 연결에 사용합니다.

추가 Tuist 서버 구성은 필요하지 않으며, 매니페스트 흐름이 모든 것을 자동으로 생성하고 프로비저닝합니다.

#### 앱 권한 및 웹훅 이벤트 {#github-app-permissions}

Tuist는 PR 코멘트 및 번들 크기 확인을 위해 다음 **저장소 권한** PR 댓글, 번들 크기 검사, 커버리지 검사를 위해:

| 권한 | 접근 | 사용 목적 |
|---|---|---|
| 메타데이터(`metadata`) | 읽기 전용 | 기본 저장소 메타데이터. 모든 App에 GitHub에서 필수입니다. |
| Pull requests (`pull_requests`) | 읽기 및 쓰기 | PR의 헤드 커밋 SHA를 포함한 Pull request 읽기, 그리고 PR 댓글 나열, 게시 및 업데이트 |
| Checks (`checks`) | 읽기 및 쓰기 | 번들 크기 및 커버리지 검사를 포함한 검사 실행 생성 및 업데이트 |
| 콘텐츠(`contents`)) | 읽기 전용 | 커밋 읽기 및 비교(비공개 저장소의 커버리지 검사 및 패치 커버리지용) |

Tuist는 `check_run` 웹훅 이벤트를 사용하여 번들 크기 및 커버리지 검사의 작업을 처리합니다. 매니페스트 플로우에서 이 구독을 자동으로 구성합니다.

앱이 다음 없이 등록된 경우 **목차**, 비공개 저장소는 커버리지 검사나 패치 커버리지를 제공받지 못하며, **프로젝트 설정 → 코드 커버리지** 라고 표시되며, 커버리지 게이트가 켜져 있으면 이 권한이 필요합니다. GitHub Enterprise Server 인스턴스의 앱 설정에서 권한을 추가한 후 앱이 설치된 위치에서 수락하세요.

2026년 11월 이전에 등록된 앱은 다음 권한도 요청했습니다 **이슈** (읽기 및 쓰기) 및 `Pull request`와 `Issue comment` 이벤트. Tuist는 보고서 및 검사에 이를 사용하지 않습니다. 앱 설정에서 제거할 수 있으며, 권한 제거는 앱을 다시 설치하지 않아도 즉시 적용됩니다.

#### Workflows를 위한 앱 권한 {#github-app-workflows}

<.localized_link href="/guides/features/workflows">Workflows</.localized_link>는 매니페스트 플로우가 요청하는 것 이상의 권한이 필요합니다. 인스턴스의 앱 설정에서 해당 권한을 추가한 후, 앱을 설치한 곳에서 새 권한을 승인하세요:

- **목차** (`contents`), 읽기 전용. 푸시를 수신하고 비공개 저장소를 복제하려면 앱에 아직 이 권한이 없는 경우 추가하세요.
- 실행을 시작하는 `Push` 및 `Pull request` 이벤트.

#### 자격 증명 순환 {#rotating-credentials}

Tuist는 인스턴스의 앱 개인 키와 웹훅 시크릿을 저장합니다. 조직 관리자는 앱을 다시 설치하지 않고도 조직의 통합 페이지에 있는 GitHub 카드에서 두 항목을 모두 교체할 수 있습니다.

- **개인 키:** GitHub 인스턴스의 앱 설정에서 새 개인 키를 생성한 후,  **개인 키 교체…**, 를 클릭하고 대화상자에 다운로드한 PEM 파일을 붙여넣은 후 확인합니다. Tuist는 키를 저장하기 전에 GitHub가 앱의 키를 수락하는지 확인합니다. 그런 다음 앱 설정에서 이전 키를 삭제합니다. GitHub 앱은 여러 개의 활성 키를 가질 수 있으므로, 두 단계 사이에도 작동이 중단되지 않습니다.
- **웹훅 시크릿:** 클릭 **웹훅 시크릿 순환…** 을 클릭하고 대화상자에서 확인합니다. Tuist는 새 시크릿을 생성하여 GitHub API를 통해 앱에 설정합니다. 기본적으로 Tuist는 이전 시크릿으로 서명된 전달을 1시간 더 수락합니다. GitHub가 업데이트를 확인하지 못하면 페이지에 다음 메시지가 표시됩니다. **시크릿 업데이트를 확인하지 못했습니다**. 클릭 **업데이트 재시도** 를 클릭하여 API 연결을 확인합니다. Tuist는 페이지를 새로고침한 후에도 저장된 교체 항목을 다시 전송합니다. 응답이 불확실한 경우 이전 구성을 복원하지 않습니다.
- **웹훅 시크릿 유출이 의심되는 경우:** 선택 **이전 시크릿 즉시 폐기** 를 순환 대화상자에서 확인 전에 선택합니다. Tuist는 GitHub가 교체를 확인하지 못하더라도 중복 기간 없이 이전 시크릿 수락을 중단합니다. 이로 인해 재시도할 때까지 전달이 중단될 수 있습니다. 새 시크릿을 생성하지 않고 기존 중복을 종료하려면  **폐기…** 를  **이전 시크릿**  행에서 클릭하고 확인합니다. GitHub는 실패한 웹훅을 자동으로 다시 전달하지 않으므로, 복구 후 앱의 고급 설정에서 영향을 받은 전달을 수동으로 다시 전달해야 합니다.

Tuist는 앱의 OAuth 클라이언트 시크릿을 저장하지 않습니다. 앱 설정에서 클라이언트 시크릿을 삭제할 수 있습니다.

자체 호스팅 Tuist 서버와 함께 github.com에서 수동으로 App을 설정하려면 <.localized_link href="/guides/server/self-host/server#platform-github-registering-the-app">자체 호스팅 가이드</.localized_link>를 참조하세요..

#### 브라우저 및 API URL 분리 {#separate-browser-and-api-urls}

엔지니어가 내부 호스트 이름을 통해 GitHub Enterprise에 접속하는 반면 서드파티 서비스가 외부 프록시를 사용하는 경우, 설치를 클릭하기 전에 두 주소를 모두 구성하세요.

| 필드 | 예시 | 사용처 |
|---|---|---|
| **Server URL** | `https://github.internal.company.com` | App 등록 및 설치, Tuist에서 GitHub로 연결되는 링크에 사용되는 브라우저 |
| **API URL** | `https://github-proxy.company.com/api/v3` | 매니페스트-코드 교환, 액세스 토큰, 저장소 액세스, PR 댓글 및 검사를 위한 Tuist 서버 |

API URL은 프록시에서 노출하는 `/api/v3` 또는 이에 해당하는 경로를 포함한 전체 REST API 기본 URL입니다. Tuist는 명시적 API URL에 `/api/v3`을 추가하지 않습니다. 브라우저와 Tuist 모두에 하나의 호스트 이름으로 작동하는 경우 비워두세요. 기존 연결은 계속 `<Server URL>/api/v3`을 사용합니다..

두 주소는 모두 다음으로 라우팅되어야 합니다. **동일한 GitHub Enterprise 인스턴스**. 브라우저는 API 프록시가 아닌 Server URL에만 연결되면 됩니다. Tuist 서버는 내부 브라우저 호스트 이름이 아닌 API URL에만 연결되면 됩니다.

외부 프록시의 경우:

- Tuist 서버에서 신뢰하는 인증서와 공개 IP 주소로 확인되는 공개 DNS를 사용하는 HTTPS를 사용하세요. API URL 재정의는 Tuist의 비공개 IP/SSRF 보호를 우회하지 않습니다. 재정의는 `github.com` 또는 `*.github.com` 엔드포인트가 아닌 Enterprise 인스턴스를 대상으로 해야 합니다.
- 모든 Tuist <.localized_link href="/guides/server/network#outbound-ip-addresses">아웃바운드 IP 주소</.localized_link>를 허용 목록에 추가하세요..
- Tuist가 사용하는 REST API 엔드포인트 전달. `POST /api/v3/app-manifests/{code}/conversions` 포함, `POST /api/v3/app/installations/{installation_id}/access_tokens` 및 댓글과 검사를 위한 저장소 API 엔드포인트. 이들은 GitHub의 업스트림 경로이므로, 프록시가 다른 접두사를 노출하는 경우 변환하세요.
- HTTP 리디렉션이나 대화형 로그인 페이지 없이 GitHub로 요청을 전달하세요. Tuist는 Enterprise API 리디렉션을 자동으로 따르지 않으므로 공개 IP 검사를 우회할 수 없습니다. 매니페스트 변환 엔드포인트는 Tuist가 App 자격 증명을 얻기 전인 설정 중에 도달할 수 있어야 합니다. GitHub Actions 로그 다운로드가 예외입니다. Tuist는 HTTPS를 통해서만 서명된 아카이브 리디렉션을 따르며, 모든 대상이 공개 IP로 확인되고 고정되는지 검사하고, 설치 토큰을 전달하지 않습니다.

GitHub는 내부 호스트 이름을 사용하여 페이지네이션 링크를 반환할 수 있습니다. Tuist는 구성된 GitHub 인스턴스의 링크를 API URL로 재기준화하여 프록시의 경로 접두사를 유지합니다. 관련 없는 출처로의 링크는 거부됩니다.

별도로, GitHub는 `https://tuist.dev/webhooks/github`(또는 자체 호스팅 Tuist 서버의 `/webhooks/github`)로 웹훅을 전달할 수 있어야 합니다. 엔지니어는 브라우저 콜백을 완료하기 위해 Tuist로 돌아올 수 있어야 합니다. API URL은 두 대상 모두를 변경하지 않습니다.

조직 관리자는 또한 다음을 사용하여 기존 Enterprise 통합의 API URL을 변경하거나 지울 수 있습니다. **API URL 저장** 통합 카드에서. App을 다시 설치하거나 프로젝트를 다시 연결할 필요가 없습니다. 지우면 `<Server URL>/api/v3`로 복원됩니다. 저장하면 프록시 연결 상태가 아닌 URL 형식이 유효성 검사됩니다. 설치 조회가 캐시되므로 웹훅 처리가 변경된 주소를 사용하는 데 최대 1분 정도 걸릴 수 있습니다. 이미 진행 중인 요청은 여전히 이전 주소를 사용할 수 있습니다.

> [과 함께 사용할 때 특히 유용합니다. 병합 대기열 실행은 PR에 연결되지 않으므로 댓글이 게시되지 않지만 작업 요약에는 여전히 결과가 표시됩니다.]
> **호스팅 Tuist 서버에서는 Enterprise 플랜만 해당**
>
> 호스팅 Tuist 서버(`https://tuist.dev`)에서 GitHub Enterprise Server 통합은 다음 플랜을 사용하는 조직에만 제공됩니다. **Enterprise** 플랜. 자체 호스팅 Tuist 배포는 모든 플랜에서 사용할 수 있습니다.

## Pull/merge request 댓글 {#pull-merge-request-comments}

GitHub 앱은 PR 요약 및 최신 <.localized_link href="/guides/features/previews/xcode#pullmerge-request-comments">프리뷰</.localized_link> 또는 <.localized_link href="/guides/features/selective-testing/generated-xcode-project#pullmerge-request-comments">테스트</.localized_link> 링크를 포함한 Tuist 실행 보고서를 게시합니다.:

Tuist는 결과가 도착하는 대로 하나의 댓글을 업데이트합니다. Gradle 빌드는 각 루트 프로젝트와 요청된 작업 세트에 대해 별도로 표시되며, 동일한 작업을 다시 실행하면 해당 호출의 이전 결과가 대체됩니다. 전체 빌드 기록은 Tuist에서 계속 확인할 수 있습니다.

댓글은 기본적으로 활성화되어 기존 연동에 대한 보고를 유지합니다. 프로젝트의 댓글을 끄거나 다시 켜려면 **프로젝트 설정 → 연동** 으로 이동하여 **GitHub → 실행 보고서 댓글**. 을 토글합니다.

각 프로젝트에는 자체 설정이 있으며, 저장소 연결은 조직 설정에서 계속 관리됩니다.

![댓글을 비활성화해도 빌드 또는 테스트 업로드, GitHub Actions 작업 요약, 저장소 연결 또는 기타 GitHub 연동 기능이 비활성화되지는 않습니다. 기존 댓글은 삭제되지 않습니다.](/images/guides/integrations/gitforge/github/pull-request-comment.png)

> [과 함께 사용할 때 특히 유용합니다. 병합 대기열 실행은 PR에 연결되지 않으므로 댓글이 게시되지 않지만 작업 요약에는 여전히 결과가 표시됩니다.]
> **!NOTE**
>
> 댓글은 CI 실행이 <.localized_link href="/guides/server/authentication#continuous-integration">인증된</.localized_link> 경우에만 게시됩니다..

> [과 함께 사용할 때 특히 유용합니다. 병합 대기열 실행은 PR에 연결되지 않으므로 댓글이 게시되지 않지만 작업 요약에는 여전히 결과가 표시됩니다.]
> **`GITHUB_REF`**
>
> PR 커밋이 아닌 GitHub 댓글 등에서 트리거되는 사용자 지정 워크플로우가 있는 경우, `GITHUB_REF` 변수가 `refs/pull/<PR_NUMBER>/merge` 또는 `refs/pull/<PR_NUMBER>/head` 중 하나로 설정되어 있는지 확인해야 할 수 있습니다..
>
> 접두사 `GITHUB_REF` 환경 변수와 함께 `tuist share`와 같은 관련 명령어를 실행할 수 있습니다. <code v-pre>GITHUB_REF="refs/pull/${{ github.event.issue.number }}/head" tuist share</code>

## 풀 리퀘스트 아티팩트 {#pull-request-artifacts}

GitHub.com에서 Tuist는 실행 보고서를 [풀 리퀘스트 아티팩트](https://docs.github.com/en/pull-requests/reference/pull-request-artifacts)로 게시합니다. 풀 리퀘스트의 **Artifacts** 탭에서 열리며, 다음 주의가 필요한 사항부터 보여줍니다:

- **테스트 실패**, 항목에는 오류와 지난 30일간 다른 CI 실행에서 각 테스트가 통과한 빈도가 표시됩니다.
- **불안정한 테스트** 항목은 동일한 커밋에서 실패와 통과를 반복한 테스트와 마지막으로 불안정했던 시점을 보여줍니다.
- **테스트 없이 변경된 줄**, 코드로 표시됩니다.

이어서 모듈 및 파일별 미리보기, 테스트 실행, 빌드, 커버리지가 표시됩니다.

![테스트, 커버리지, 빌드 요약 및 불안정한 테스트가 포함된 풀 리퀘스트 아티팩트 형태의 Tuist 실행 보고서](/images/guides/integrations/gitforge/github/pull-request-artifact.png)

풀 리퀘스트 아티팩트는 공개 미리보기 상태이므로, 보고서를 확인하려는 사용자는 자신의 GitHub 계정에서 이를 활성화해야 합니다.

1. GitHub에서 프로필 사진을 클릭한 후 **Feature preview**.
2. 선택 **Pull Request Artifacts**, 을 선택하고 **Enable**.

풀 리퀘스트 댓글은 다른 모든 사용자와 GitHub Enterprise Server에서도 계속 사용할 수 있습니다.  **실행 보고서 댓글** 에서 **프로젝트 설정 → 연동** 비활성화하면 둘 다 해제됩니다.

## GitHub Actions 작업 요약 {#github-actions-job-summary}

GitHub Actions 작업 요약 [Tuist CLI 및 Gradle 플러그인은 테스트 및 빌드 결과를](https://github.blog/news-insights/product-news/supercharging-github-actions-with-job-summaries/) 작업 요약

Gradle의 경우 성공적으로 업로드된 각 빌드 또는 테스트 보고서는 `gradle/actions/setup-gradle`와 같은 도구에서 작성된 다른 콘텐츠를 유지하면서 자체 요약을 추가합니다. 이 기능을 사용하려면 작업 요약을 지원하는 플러그인 버전이 필요합니다. 이전 Gradle 플러그인 버전은 GitHub 앱의 PR 댓글을 통해서만 보고합니다. 작업 요약에는 GitHub 앱 연결이 필요하지 않으며 비활성화하면 **실행 보고서 댓글** 실행 보고서 댓글

GitHub Actions 요약 대상을 사용할 수 있는 경우, `uploadInBackground`이(가) 활성화되어 있어도 Gradle은 종료 전에 업로드 및 요약을 기다립니다. GitHub는 워크플로우 단계가 완료될 때 요약을 캡처합니다.

![GitHub Actions 작업 요약에 Tuist 실행 보고서를 보여주는 이미지](/images/guides/integrations/gitforge/github/github-actions-job-summary.png)

GitHub Actions 작업 요약에 Tuist 실행 보고서를 보여주는 이미지 [이 기능은](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue)병합 대기열

> [과 함께 사용할 때 특히 유용합니다. 병합 대기열 실행은 PR에 연결되지 않으므로 댓글이 게시되지 않지만 작업 요약에는 여전히 결과가 표시됩니다.]
> **!NOTE**
>
> 작업 요약에는 성공적인 보고서 업로드가 필요합니다. 호스팅되는 Tuist 서버에서는 CI 실행이 <.localized_link href="/guides/server/authentication#continuous-integration">인증</.localized_link>되어야 합니다. 자체 호스팅 인스턴스는 네트워크 신뢰 보고서 게시가 활성화된 경우 자격 증명 없는 보고서도 수락할 수 있습니다.
