---
{
  "title": "Elixir 테스트 인사이트",
  "titleTemplate": ":title · 테스트 인사이트 · 기능 · 가이드 · Tuist",
  "description": "Tuist 대시보드에서 Elixir 프로젝트의 테스트를 추적하여 테스트 성능을 모니터링하세요."
}
---
# Elixir 테스트 인사이트 {#elixir-test-insights}

Tuist의 Hex 패키지는 각 테스트 실행 후 Elixir 프로젝트의 테스트 결과를 업로드하여, Tuist 대시보드에서 직접 테스트 성능과 불안정한 테스트를 확인할 수 있게 해줍니다.

> [!IMPORTANT]
> **요구 사항**
>
> - <.localized_link href="/guides/get-started/elixir-project">Elixir 시작하기</.localized_link> 완료

## 테스트 실행 보고 {#report-your-test-runs}

공유 설정은 테스트 통합을 설치합니다. 기존과 동일하게 `mix test`를 사용하고, 동일한 인수, 출력 및 종료 코드를 유지하세요:

```bash
mix test test/my_app_test.exs:12 --trace
```

Tuist는 실행이 완료되면 결과를 보고합니다. 추가 테스트 별칭은 필요하지 않습니다.

Tuist 대시보드에서 테스트 인사이트에 접근하여 시간에 따른 변화를 확인할 수 있습니다:

![Phoenix 애플리케이션의 테스트 대시보드](/images/guides/features/elixir/tests-dashboard.png)

## 추적 대상 {#what-is-tracked}

이 패키지는 ExUnit의 결과를 수집하며, 다음을 포함합니다:
- 개별 테스트의 통과/실패 상태 및 소요 시간
- 각 테스트가 속한 모듈 및 `describe` 블록
- 각 실패의 메시지 및 위치
- 실행 간 불안정한 테스트 감지
- 브랜치 및 커밋, 그리고 CI 환경에서는 제공자 및 실행 정보
- CI 환경에서 [Git 기록](#git-history) 체크아웃의

Doctest는 다른 테스트와 동일하게 보고됩니다. `--cover` 옵션을 사용하면 실행의 라인 커버리지 또한 업로드됩니다. <.localized_link href="/guides/features/test-code-coverage/elixir">Elixir 코드 커버리지</.localized_link>를 참조하세요..

> [!NOTE]
> 이 패키지는 이미 사용 중인 포맷터 옆에 추가되는 ExUnit 포맷터를 통해 결과를 보고합니다. 명령줄에서 `--formatter`를 전달하면 Mix가 전체 목록을 대체하므로 실행이 보고되지 않으며 작업이 이에 대해 경고합니다.

### Git 기록 {#git-history}

CI 환경에서 이 패키지는 체크아웃의 커밋 기록도 업로드합니다. 커밋 SHA, 부모 커밋, 커밋 날짜, 그리고 실행 및 풀 리퀘스트의 기본 브랜치가 위치한 브랜치 정보가 포함됩니다. 파일 내용, 커밋 메시지, 작성자는 업로드되지 않습니다. 이를 통해 Tuist는 어떤 커밋이 기본 브랜치에 병합되었는지, 예를 들어 병합 큐에서 테스트한 커밋이 무엇인지 알 수 있습니다. 이 패키지는 체크아웃에 이미 있는 기록을 읽으며, 체크아웃에 기본 브랜치가 없는 경우 원격 저장소에 최신 커밋을 요청합니다(`git ls-remote`). 코드 커버리지(`--cover`) 외에는 기록을 가져오지 않습니다. 코드 커버리지 사용 시, 파일 내용 없이 얕은 체크아웃을 깊게 만들어 풀 리퀘스트가 분기된 위치를 찾고, CI 환경에서는 Tuist가 이미 보유한 커밋에 도달할 수 있도록 하여, 부모 커밋 없이 커밋이 업로드되는 일이 없도록 합니다.

| 변수 | 효과 |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | Git 기록을 읽거나 업로드하지 않습니다. |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | 원격 저장소와 통신하지 않고 체크아웃만 읽습니다. |
| `TUIST_GIT_BRANCH=<branch>` | CI 제공자 및 체크아웃의 브랜치보다 우선하여 실행의 브랜치 이름을 지정합니다. 브랜치 대신 커밋을 체크아웃하여 그렇지 않으면 브랜치 정보가 없는 실행을 수행하는, Tuist가 인식하지 못하는 CI 시스템에서 설정하세요. |

## 문제 해결 {#troubleshooting}

보고 기능은 테스트 결과를 절대 변경하지 않습니다. 보고서를 보낼 수 없는 경우, 실행은 원래대로 종료되며 아무것도 출력되지 않습니다. 보고서가 전송되지 않은 이유를 확인하려면 `TUIST_DEBUG=1`을 설정하세요.:

```bash
TUIST_DEBUG=1 mix test
```
