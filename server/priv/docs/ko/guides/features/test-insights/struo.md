---
{
  "title": "Struo 테스트 인사이트",
  "titleTemplate": ":title · 테스트 인사이트 · 기능 · 가이드 · Tuist",
  "description": "Tuist 대시보드에서 Struo 테스트 스위트, 개별 결과, 실패 및 소요 시간을 확인하세요."
}
---
# Struo 테스트 인사이트 {#struo-test-insights}

<a id="once-test-insights"></a>

Struo가 Tuist에 테스트 결과를 보고하므로, 개별 워커의 보고서를 수집할 필요 없이 로컬 및 CI 실행 전반에서 테스트 스위트를 추적하고 실패를 조사하며 느린 테스트를 찾을 수 있습니다.

> [!IMPORTANT]
> **요구 사항**
>
> - <.localized_link href="/guides/get-started/struo-project">Struo 시작하기</.localized_link> 완료.
> - 구조화된 결과를 보고하는 테스트 타겟을 사용하세요. 사용 가능한 세부 정보는 타겟 유형과 테스트 러너에 따라 다릅니다.

## 테스트 실행 보고하기 {#report-your-test-runs}

전체 스위트를 실행하거나 타겟을 선택하세요.

```bash
struo test
struo test MyTests
```

Struo는 네이티브 테스트 이벤트를 스트리밍하고 완료된 결과를 Tuist의 공유 테스트 모델로 게시합니다. **테스트** 및 **테스트 실행** 실행을 표시하며, 개별 케이스에도 공유 테스트 기록이 있습니다. <.localized_link href="/guides/features/test-sharding/struo">호스팅 샤딩 실행</.localized_link>은 진단 이벤트 스트림을 다시 계산하는 대신 각 워커의 보고서를 하나의 결합된 실행으로 게시합니다.

## 추적 대상 {#what-is-tracked}

- 보고된 테스트 타겟, 스위트 및 개별 케이스.
- 러너에서 제공한 경우 소요 시간과 함께 통과, 실패 및 건너뛴 결과.
- 호스팅 샤딩 보고서에서 러너가 제공하는 실패 메시지.
- 테스트가 실패했다가 나중에 통과하는 경우의 순차적인 재시도 및 불안정한 테스트 결과.
- Struo에서 제공하는 브랜치, 커밋 및 CI 컨텍스트.

테스트 식별자는 네이티브 타겟, 스위트 및 케이스 이름을 사용합니다. 샤딩 배치 ID는 테스트 이름이 아닌 스케줄링 단위입니다.

일반적인 `struo test` 보고는 결과와 재시도 시도를 보존하지만, 현재 공유 테스트 기록에 실패 메시지는 포함하지 않습니다. 호스팅 샤딩 보고서에는 실패 메시지가 포함될 수 있지만, 어떤 보고 경로도 소스 위치를 제공하지 않습니다. Tuist에서 사용할 수 없는 진단 정보는 CI 로그를 보관하세요.

모든 테스트 타겟이 동일한 세부 정보를 제공하는 것은 아닙니다. 일부 러너는 개별 케이스를 보고하고, 다른 러너는 요약만 보고합니다. 정확한 파일 또는 케이스 실행은 별도의 기능입니다. 다음을 참조하세요. [Struo의 테스트 에코시스템 커버리지](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-test-insights#understand-current-ecosystem-coverage) 케이스별 분석이나 세밀한 스케줄링에 의존하기 전에.

## 불안정한 테스트 {#flaky-tests}

Tuist는 보고된 시도와 CI 기록을 사용하여 일관성 없는 결과를 식별합니다. 시도 보고는 재시도 활성화와 동일하지 않습니다. 재시도를 지원하는 러너에서 재시도를 구성하세요. 감지 및 현재 격리 경계에 대해서는 <.localized_link href="/guides/features/test-insights/flaky-tests/struo">Struo 불안정한 테스트</.localized_link>를 참조하세요.

## 선택 및 코드 커버리지 {#selection-and-code-coverage}

Struo는 `--changed-path`를 사용하여 로컬 그래프에서 보수적으로 테스트를 선택합니다. `coverage_per_test = True`로 설정된 테스트 타겟은 `struo test --all --coverage-report`를 사용해 커버리지를 업로드할 수 있고, `--coverage-selection`을 통해 변경 사항이 영향을 미칠 수 있는 테스트로 그래프의 선택 범위를 좁힐 수 있습니다. 자세한 내용은 <.localized_link href="/guides/features/test-code-coverage/struo">Struo 코드 커버리지</.localized_link> 및 <.localized_link href="/guides/features/selective-testing/struo">Struo의 선택적 테스팅</.localized_link>을 참조하세요. 일반 테스트 보고서나 샤드 계획만으로는 코드 커버리지 대시보드를 채울 수 없습니다.

## 문제 해결 {#troubleshooting}

실행이 누락된 경우 유효한 캐시 제공자가 Tuist 프로젝트를 올바르게 참조하는지 확인하고, `struo auth login --provider tuist`로 다시 인증하세요. 실시간 보고는 최선으로 수행되며, 보고 서비스를 사용할 수 없더라도 테스트 명령의 성공 여부는 변경되지 않습니다.

실행 요약 및 구조화된 테스트 실패는 전체 프로세스 로그가 아닙니다. 이 서버는 현재 Struo의 원시 작업 로그 스트림을 수집하지 않습니다. 구조화된 결과에 포함되지 않은 출력은 CI 로그를 보관하세요.
