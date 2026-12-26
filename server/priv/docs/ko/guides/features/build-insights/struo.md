---
{
  "title": "Struo 빌드 인사이트",
  "titleTemplate": ":title · 빌드 인사이트 · 기능 · 가이드 · Tuist",
  "description": "Tuist 대시보드에서 Struo 실행을 실시간으로 팔로우하고 액션, 소요 시간, 실패 및 캐시 결정을 확인하세요."
}
---
# Struo 빌드 인사이트 {#struo-build-insights}

<a id="once-build-insights"></a>

Struo는 실행 중 Tuist로 실행을 스트리밍하므로 최종 CI 로그를 기다리지 않고도 진행 상황을 확인할 수 있습니다. 실행 시작 시 출력되는 대시보드 링크를 열어 그래프, 액션 상태 및 캐시 결정을 확인하세요.

> [중요]
> **요구 사항**
>
> - 완료 <.localized_link href="/guides/get-started/struo-project">Struo 시작하기</.localized_link> 및 Struo를 실행하는 기기를 인증합니다.

## 빌드 보고 {#report-your-builds}

기존 Struo 명령어를 계속 사용하세요:

```bash
struo build MyApplication
```

실시간 보고는 최선 노력 방식으로 동작합니다. 보고 엔드포인트를 사용할 수 없거나 세션이 만료되어도 빌드가 실패하지 않습니다. 다음으로 다시 로그인하세요: `struo auth login --provider tuist` 세션이 만료된 경우.

## 대시보드 표시 내용 {#what-the-dashboard-shows}

다음 기능을 사용하여 **Builds** 및 **Build Runs** 을(를) 사용하여 시간, 브랜치, 로컬 또는 CI 환경별 실행을 비교할 수 있습니다. 각 실행에는 다음이 포함될 수 있습니다:

- 요청된 명령어, 상태, 시작 시간 및 소요 시간.
- Struo 버전 및 보고된 호스트 정보.
- 액션 및 종속성, 상태, 소요 시간, 캐시 결과.
- 보고된 액션 오류.
- 클라이언트에서 보고한 경우 Git 브랜치, 커밋 및 CI 컨텍스트.

액션을 검색하고 필터링하여 실패했거나 느린 작업을 찾을 수 있습니다. 보고된 액션 이름과 소스 파일은 작업을 코드와 연결하는 데 도움이 되며, 이전 클라이언트는 세부 정보가 적을 수 있습니다. 캐시되거나 건너뛴 액션은 실행된 작업이 아니며, 누락된 시간 정보는 0초 실행을 의미하지 않습니다.

Tuist는 현재 Struo의 원시 액션 로그 스트림을 수집하지 않습니다. 전체 프로세스 출력을 위해 CI 로그를 보관하세요. 실행 요약 및 구조화된 오류는 해당 로그를 대체하지 않습니다.

다음 **Cache** 뷰는 액션 결정과 콘텐츠 객체 전송을 구분합니다. 자세한 내용은 <.localized_link href="/guides/features/cache/struo">Struo 캐시</.localized_link> 를 참조하여 캐시 활동을 해석할 수 있습니다.

## 테스트 {#tests}

테스트 명령어도 Struo 실행을 생성합니다. 보고된 스위트와 케이스는 **테스트**; 호스팅된 샤드는 추가로 결합된 테스트 실행을 게시합니다. 자세한 내용은 <.localized_link href="/guides/features/test-insights/struo">Struo 테스트 인사이트</.localized_link>.

## 코딩 에이전트 및 Grafana {#coding-agents-and-grafana}

다음 <.localized_link href="/guides/features/agentic-coding/mcp#struo-runs">Model Context Protocol 도구</.localized_link> 를 사용하면 에이전트가 Struo 실행을 나열하고 실행의 액션 및 캐시 합계를 읽을 수 있습니다. 동일한 읽기 작업은 HTTP API를 통해서도 사용할 수 있습니다.

다음 사용 <.localized_link href="/guides/integrations/grafana">Grafana 연동</.localized_link> 최종 확정된 Struo 빌드 상태 지표용입니다. Struo는 현재 캐시로 절감한 시간을 보고하지 않으므로, 해당 측정값은 0이 아닌 측정 불가 상태로 유지됩니다.
