## tuist share의 트랙 {#share-tracks}

`tuist share`로 게시하는 워크플로우에서는 `--track`을 사용하여 트랙을 선택하세요:

```bash
tuist share App --track beta
tuist share App --track nightly
```

## 릴리스 노트 {#release-notes}

환경 그룹에는 트랙을, 개별 빌드의 목적에는 릴리스 노트를 사용하세요:

```bash
tuist share App --track QA --release-notes "Fix sign-in and improve the checkout flow"
```

`App`을 앱 이름, 애플리케이션 파일 경로 또는 실행 파일 배포 및 `--executable` 옵션으로 바꾸세요. 릴리스 노트는 최대 10,000자까지 작성할 수 있는 선택 사항인 일반 텍스트입니다. 첫 번째 빈 줄이 아닌 줄은 미리보기 목록에 한 줄짜리 스니펫으로 표시되므로, 빌드 번호 및 기타 식별 정보를 한눈에 확인할 수 있습니다. 긴 줄은 잘리며, 전체 노트는 상세 페이지에 표시됩니다. 검색은 스니펫에 표시되지 않은 줄을 포함하여 표시 이름과 전체 릴리스 노트를 일치시킵니다. `--release-notes "$(< release-notes.txt)"`와 같이 여러 줄로 된 노트를 지원합니다. 이는 앱의 표시 이름이나 트랙을 변경하지 않습니다.

### 호환성 {#preview-metadata-compatibility}

릴리스 노트는 빌드가 속한 미리보기를 변경하지 않습니다. 미리보기가 받은 첫 번째 노트는 유지됩니다. 이후 업로드 시 노트가 없는 미리보기에 노트를 추가할 수 있지만, 기존 노트를 덮어쓰거나 지울 수는 없습니다. 릴리스 노트 기능이 생기기 전에 업로드된 미리보기는 노트 없이도 유효하게 유지됩니다.

셀프 호스팅 배포에는 릴리스 노트 및 트랙 필터링을 지원하는 서버 버전과 업데이트된 클라이언트가 필요합니다. 이전 버전의 서버는 노트를 무시합니다. 목록 엔드포인트의 트랙 및 검색 필터에 대해서는 [API 레퍼런스](https://tuist.dev/api/docs).

## 풀 리퀘스트/머지 리퀘스트 댓글 {#pullmerge-request-comments}

> [!WARNING]
> **Git 포지 통합 필요**
>
> 자동 풀 리퀘스트/머지 리퀘스트 댓글을 받으려면 <.localized_link href="/guides/server/accounts-and-projects">원격 프로젝트</.localized_link> 를 다음 Git 포지와 통합하세요: <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>, 또는 <.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.

Tuist 프로젝트가 Git 플랫폼에 연결되면 <.localized_link href="/cli/share">`tuist share`</.localized_link> CI에서 애플리케이션 빌드에 성공한 후 다음을 추가하세요. Tuist가 풀 리퀘스트/머지 리퀘스트에 미리보기 링크를 직접 게시하므로, 리뷰어가 로컬에서 빌드하지 않고도 테스트할 수 있습니다:

![Tuist 미리보기 링크가 포함된 GitHub 앱 댓글](/images/guides/features/github-app-with-preview.png)

## 자동화 {#automations}

CI 단계를 추가하지 않고 테스터에게 알림을 보내려면, **미리보기 게시됨** <.localized_link href="/guides/features/automations#project-events">자동화</.localized_link>에서 선택하고 Slack 또는 웹훅 작업을 추가하세요.

사용자 지정 CI 워크플로에서는 `--json`을 사용해 `tuist share`의 JSON 출력을 가져오세요.:

```bash
tuist share --json
```

CI에서 Slack 메시지를 게시하는 등 사용자 지정 자동화에 결과를 사용하세요. `url` 키에는 전체 미리보기 링크가 포함되며, `qrCodeURL`은 기기에서 미리보기를 열 수 있는 QR 코드 이미지를 가리킵니다:

```json
{
  "id": 1234567890,
  "url": "https://tuist.dev/preview/1234567890",
  "qrCodeURL": "https://tuist.dev/preview/1234567890/qr-code.svg"
}
```
