---
{
  "title": "문서",
  "titleTemplate": ":title · 코드 · 기여자 · Tuist",
  "description": "Tuist 문서 사이트에 기여하세요."
}
---
# 문서 {#docs}

소스: [github.com/tuist/tuist/tree/main/server/priv/docs](https://github.com/tuist/tuist/tree/main/server/priv/docs)

## 용도 {#what-it-is-for}

문서 사이트는 Tuist의 제품 및 기여자 문서를 제공합니다. Phoenix 애플리케이션인 Tuist 서버의 일부로, 다음 경로의 Markdown 페이지를 렌더링합니다 `server/priv/docs/en` 다음 경로에 `/docs`.

## 기여 방법 {#how-to-contribute}

다음 경로의 영어 페이지를 수정하세요 `server/priv/docs/en`. 번역은 별도로 관리되므로 다른 로케일 디렉터리는 수정하지 마세요. 사이드바는 다음 파일에 정의됩니다 `server/lib/tuist/docs_sidebar.ex`. 독자가 찾을 수 있도록 새 페이지를 여기에 추가하세요.

여러 페이지가 빌드 시스템 간 동일 섹션과 같이 같은 텍스트를 공유할 경우, 이름이 다음으로 시작하는 파일에 넣습니다 `_` 해당 페이지 옆에 두고 다음을 사용해 포함합니다 `@snippet:` 파일을 가리키는 HTML 주석을 사용합니다. 불안정한 테스트 페이지에서 사용하는 방식과 동일합니다. 다음으로 시작하는 파일은 `_` 단독 페이지로 게시되지 않습니다.

### 로컬 환경 설정 {#set-up-locally}

다음 디렉터리에서 서버를 실행합니다 `server` 디렉터리에서 다음 안내를 따라 [설정 지침](https://github.com/tuist/tuist/blob/main/server/AGENTS.md):

```bash
cd server
mise install
mise run dev
```

그런 다음 다음을 엽니다 [http://localhost:8080/en/docs](http://localhost:8080/en/docs).

### 생성된 콘텐츠 {#generated-content}

CLI 레퍼런스는 최신 CLI 릴리스의 명령어 사양에서 생성되므로 로컬에서 빌드할 필요가 없습니다.

ProjectDescription API 레퍼런스는 다음 경로의 DocC 사이트로 별도로 호스팅됩니다 [projectdescription.tuist.dev](https://projectdescription.tuist.dev). 로컬에서 빌드하려면 다음을 실행합니다 `mise run docs:project-description` 저장소 루트에서 실행합니다.
