---
{
  "title": "Entire",
  "titleTemplate": ":title | Git forges | Integrations | Guides | Tuist",
  "description": "Entire Trail에서 Tuist 빌드, 테스트, 번들, 프리뷰 인사이트를 게시합니다."
}
---
# Entire 통합 {#entire}

Tuist는 공개 및 초안 상태의 [Trail](https://docs.entire.com/guides/trails/overview) 안 [Entire](https://entire.com) 저장소에 빌드, 테스트, 프리뷰, 번들 인사이트를 게시할 수 있습니다. 각 Trail에는 실행 보고서, 실패 및 불안정한 테스트에 대한 전체 변경 사항 발견, 그리고 새로운 인사이트가 도착할 때마다 Tuist가 업데이트하여 매번 새 댓글을 게시하지 않는 요약 댓글이 포함된 Tuist 게이트가 제공됩니다.

플러그인을 설치해도 빌드나 테스트가 실행되지 않습니다. 기존 워크플로는 계속 Tuist에 결과를 업로드하며, 통합을 통해 해당 결과가 Trail에 반영됩니다.

## 설정 {#setup}

Tuist 계정 관리자가 플러그인을 설치한 다음, <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link> 및 <.localized_link href="/guides/integrations/gitforge/origin">Origin</.localized_link> 통합과 마찬가지로 저장소를 Tuist 프로젝트에 연결합니다.

1. 계정의 **설정 → 통합**.
2. Entire 카드에서 **Entire 플러그인 설치**. Tuist와 공유할 Entire 프로젝트 및 저장소를 선택합니다.

   ![계정 통합에서 Entire 플러그인 설치](/images/guides/integrations/gitforge/entire/integrations.png)

3. Tuist로 돌아가서 **새 프로젝트 연결 추가**. 안 **연결할 저장소 선택**, 에서 Tuist 프로젝트와 Entire 저장소를 선택한 후 **연결 생성**. 사용 가능한 Tuist 프로젝트가 하나뿐인 경우 자동으로 선택됩니다.

   ![Tuist 프로젝트를 Entire 저장소에 연결](/images/guides/integrations/gitforge/entire/add-project-connection.png)

4. 기존 인증된 Tuist 명령어(예: <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link> 사용)를 사용하여 CI에서 결과를 계속 업로드합니다. Tuist는 결과를 각 Trail의 현재 헤드 커밋과 매칭하므로 Entire 전용 플래그는 필요하지 않습니다.

Tuist 프로젝트는 Entire에 게시하면서도 GitHub 연결을 유지할 수 있으며, 이는 Entire 저장소가 GitHub 저장소를 미러링할 때 유용합니다. 이 통합은 Tuist의 CI 실행자를 필요로 하거나 CI 제공자를 변경하지 않습니다.

## 보고서 및 권한 {#reports-and-permissions}

플러그인을 설치할 때 Trail을 찾고 보고서를 게시하는 데 필요한 권한을 부여합니다.

| 권한 | 용도 |
| --- | --- |
| 저장소 콘텐츠: 읽기 | Trail 이벤트를 수신하고 헤드 커밋이 포함된 공개 및 초안 Trail을 찾습니다. |
| 검사: 쓰기 | Trail의 헤드 커밋에 Tuist 게이트를 게시합니다. |
| 발견 사항: 쓰기 | 실패 및 불안정한 테스트를 발견 사항으로 게시하고, 새 보고서로 대체되는 발견 사항을 해결합니다. |
| 토론: 쓰기 | 요약 댓글을 게시하고 업데이트합니다. 이 권한이 없어도 Tuist는 게이트와 발견 사항을 계속 게시합니다. |

Tuist는 소스 코드에 대한 쓰기 권한이나 Trail 병합 권한을 필요로 하지 않습니다.

Tuist는 각 Trail에 다음 세 가지를 게시합니다.

- **게이트:** Tuist 검사는 다음 아래에 표시됩니다 **게이트** 실행 보고서 및 Tuist의 프로젝트 링크와 함께 표시됩니다. Tuist 플러그인 아래에 나열되며, GitHub 미러의 **검사** 게이트와 별도로 표시됩니다. `neutral` 결론으로 완료되며, 업로드된 결과는 Tuist에 모든 예상 CI 작업이 완료되었는지 알려주지 않기 때문에 Entire에서는 통과된 것으로 표시됩니다. 발견된 사항이 있더라도 병합을 차단하지 않으므로, 통과/실패를 강제하려면 CI 제공업체의 필수 검사를 유지하세요.
- **발견된 사항:** 실패한 테스트와 불안정한 테스트는 Tuist의 테스트 케이스로 연결되는 전체 변경에 대한 발견된 사항으로 표시됩니다. 발견된 사항은 Entire의 에이전트 검토 게이트에 영향을 주지 않습니다.
- **요약 댓글:** GitHub 및 Origin의 풀 리퀘스트 댓글과 마찬가지로, 각 프로젝트는 Trail당 하나의 Tuist Run Report 댓글을 유지합니다. 삭제하면 다음 보고서에서 다시 게시됩니다.

새로운 결과가 도착하면 Tuist는 Trail의 현재 헤드 커밋에 대한 업데이트된 보고서를 게시하고 대체되는 발견된 사항을 해결합니다. Entire의 게시 응답이 손실된 경우를 포함하여 재시도해도 중복 검토, 발견된 사항 또는 댓글이 생성되지 않습니다. Trail을 열거나 다시 열면 헤드 커밋에 대해 이미 업로드된 결과가 적용됩니다. 현재 헤드 커밋에 대한 결과가 없으면 Tuist는 새로운 내용을 게시하지 않으므로 이전 커밋의 게이트는 새 헤드의 요구 사항을 충족할 수 없습니다. 닫히거나 병합된 Trail은 업데이트되지 않습니다.

Entire 카드는 프로젝트-저장소 연결을 나열합니다. 다음을 선택하세요 **관리 → 연결 제거** 를 프로젝트 연결에서 선택하면 플러그인을 제거하지 않고도 보고를 중지할 수 있습니다. 이미 게시된 보고서는 Entire에 남아 있으며, 다시 연결하면 새 보고서가 시작됩니다. 플러그인의 저장소 액세스를 변경하거나 제거하려면 프로젝트의 **플러그인** Entire의 설정을 사용하세요.

## 자체 호스팅 서버 {#server-configuration}

자체 Tuist 서버를 호스팅하는 경우, 먼저 배포를 위한 Entire 플러그인을 등록하고 구성해야 합니다. <.localized_link href="/guides/server/self-host/server#platform-entire">Entire 자체 호스팅 지침</.localized_link>을 따른 다음 위의 설정 단계로 돌아가 계정과 프로젝트를 연결하세요.
