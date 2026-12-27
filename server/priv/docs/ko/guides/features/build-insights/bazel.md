---
{
  "title": "Bazel 빌드 인사이트",
  "titleTemplate": ":title · 빌드 인사이트 · 기능 · 가이드 · Tuist",
  "description": "Tuist 대시보드에서 Bazel 명령 실행 시간, 캐시 통계, 크리티컬 경로 진단을 추적하세요."
}
---
# Bazel 빌드 인사이트 {#bazel-build-insights}

완료된 모든 `build`, `test` 및 기타 Bazel 명령은 프로젝트의 **실행** 대시보드에 표시됩니다. 여기에는 명령 종류, 종료 상태, 시작 및 종료 시간, 실행 시간, 그리고 해당 실행에 할당된 Bazel의 캐시 히트, 미스, 다운로드, 업로드 정보가 포함됩니다.

실행 데이터는 Bazel의 [Build Event Protocol](https://bazel.build/remote/bep)을 통해 전달됩니다. 다음을 실행하면 설정이 자동으로 연결해 줍니다. `tuist bazel setup`; 별도의 플래그 없이도 실행 정보를 바로 확인할 수 있습니다.

## 대시보드 표시 항목 {#what-the-dashboard-shows}

각 실행에는 다음 정보가 기록됩니다.

- Bazel이 실행한 명령, 종료 코드, 시작 및 종료 시간, 총 실행 시간.
- 액션, 타겟, 패키지 수.
- 제한된 빌드 타임라인 및 크리티컬 경로 요약.
- 해당 실행에 할당된 캐시 히트, 미스, 다운로드, 업로드.
- 실행 중 캡처된 진행 로그 줄(실행 순서대로).
- Bazel 버전, Bazel이 보고하는 경우의 Git 브랜치 및 커밋, CI에서의 실행 여부.

명령이 실행 중간에 중단된 경우와 같이 Bazel이 완료된 실행에 할당할 수 없는 캐시 활동도 프로젝트의 **개요** 페이지에 원시 원격 캐시 관찰 결과로 표시됩니다. 이는 명령 성공, 실행 시간 또는 테스트 결과의 증거로 간주되지 않습니다.

## 사용자 정의 메타데이터 {#custom-metadata}

서로 다른 팀, 하드웨어 또는 워크플로의 실행을 비교하기 위해 실행에 키-값 데이터를 첨부할 수 있습니다. 값은 각 실행의 세부 정보 페이지와 API 및 Model Context Protocol 도구를 통해 확인할 수 있습니다.

Bazel의 내장 `--build_metadata` 플래그:

```bash
bazel build --build_metadata=TICKET=TUIST-123 --build_metadata=RUNNER=macos-14 //...
```

또는  `.bazelrc`:

```text
build:ci --build_metadata=RUNNER=macos-14
```

각 실행에는 최대 20개의 사용자 정의 항목을 포함할 수 있습니다. 키는 최대 50자, 값은 최대 500자까지 포함할 수 있습니다. 해당 범위를 초과하는 항목은 실행이 저장되기 전에 삭제되므로, 잘못된 항목이 나머지 보고서의 기록을 방해하지 않습니다.

Tuist가 빌드 환경에서 파생하는 컨텍스트 키(예: `CI`, `GIT_BRANCH` 및  `GIT_COMMIT`)는 실행의 기본 필드에 이미 채워지므로 사용자 정의 값으로 저장되지 않습니다.

사용자 정의 메타데이터는 대시보드와 API 및 Model Context Protocol 도구를 통해 프로젝트 멤버에게 공개됩니다. 자격 증명, 액세스 토큰 또는 기타 민감한 데이터에는 사용하지 마세요.

## 사용 중지 {#opting-out}

Build Event Protocol 스트림은 명령줄 인수, 환경 값 및 명령 출력을 전달합니다. Tuist는 위에 나열된 완료된 명령 필드만 유지하고 나머지는 삭제하지만, 이벤트 스트림을 전혀 전송하지 않으려면 다음을 사용하여 설정을 다시 실행하세요.

```bash
tuist bazel setup --no-build-insights
```

생성된  `.bazelrc.tuist` 은(는) 원격 캐시만 구성합니다. 실행은 대시보드에 표시되지 않게 되며, 캐시 관찰 결과는  **개요** 페이지에 남습니다.

## 데이터 보존 {#data-retention}

Tuist는 Bazel 실행 및 해당 로그를 90일 동안 보존합니다. 자세한 내용은  <.localized_link href="/guides/server/data-retention">데이터 보존</.localized_link> 전체 정책을 확인하려면.
