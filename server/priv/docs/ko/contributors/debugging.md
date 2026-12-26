---
{
  "title": "디버깅",
  "titleTemplate": ":title · Contributors · Tuist",
  "description": "코딩 에이전트와 로컬 실행을 활용해 Tuist의 문제를 디버깅하세요."
}
---
# 디버깅 {#debugging}

오픈 소스라는 점은 실질적인 이점이 있습니다. 코드를 직접 확인하고 로컬에서 실행할 수 있으며, 코딩 에이전트를 활용해 빠르게 질문에 답하고 코드베이스의 잠재적 버그를 디버깅할 수 있습니다.

디버깅 중 누락되거나 불완전한 문서를 발견하면, 영어 문서를 업데이트하고 `server/priv/docs/en` PR을 열어주세요.

## CI에서 스레드 덤프 캡처 {#thread-dump-ci}

CLI가 간헐적으로 멈출 때 프로세스를 중지하지 않고 스레드 덤프를 캡처할 수 있습니다. 시그널 핸들러를 활성화하고 `SIGUSR1` 실행 중인 `tuist` 프로세스에 전송하세요.

```bash
export TUIST_THREAD_DUMP_SIGNAL=1
export TUIST_THREAD_DUMP_SAMPLE=1 # macOS only, captures all threads via /usr/bin/sample
tuist generate &
TUIST_PID=$!
sleep 600
kill -USR1 "$TUIST_PID"
wait "$TUIST_PID"
```

만약 `TUIST_THREAD_DUMP_SAMPLE` 이 설정되지 않으면 핸들러가 현재 스레드 스택을 출력합니다. 출력은 stderr에 기록되므로 CI 로그에 표시됩니다.

## 코딩 에이전트 활용 {#use-coding-agents}

코딩 에이전트는 다음과 같은 작업에 유용합니다.

- 코드베이스에서 특정 동작이 구현된 위치 탐색
- 로컬에서 문제 재현 및 빠른 반복
- Tuist를 통한 입력 흐름을 추적하여 근본 원인 파악

가능한 한 가장 작은 재현 사례를 공유하고, 에이전트를 특정 컴포넌트(CLI, 서버, 캐시, 문서 또는 핸드북)로 지정하세요. 범위가 집중될수록 디버깅 과정이 더 빠르고 정확해집니다.

### 자주 필요한 프롬프트(FNP) {#frequently-needed-prompts}

#### 예상치 못한 프로젝트 생성 {#unexpected-project-generation}

프로젝트 생성이 예상과 다른 결과를 내고 있습니다. 다음 경로의 프로젝트에 대해 Tuist CLI를 실행하고 `/path/to/project` 이러한 현상이 발생하는 이유를 파악하세요. 생성기 파이프라인을 추적하여 해당 출력을 생성하는 코드 경로를 찾으세요.

#### 생성된 프로젝트의 재현 가능한 버그 {#reproducible-bug-in-generated-projects}

생성된 프로젝트의 버그로 보입니다. 다음 경로에 재현 가능한 프로젝트를 생성하고 `examples/`, 기존 예제를 참고하여 작성하세요. 실패하는 인수 테스트를 추가하고 다음 명령어로 실행하여 `xcodebuild` 해당 테스트만 선택한 상태로 실행하고, 문제를 수정한 후, 테스트를 다시 실행하여 통과하는지 확인하고 PR을 열어주세요.
