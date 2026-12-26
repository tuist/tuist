---
{
  "title": "Rust 테스트 인사이트",
  "titleTemplate": ":title · 테스트 인사이트 · 기능 · 가이드 · Tuist",
  "description": "Tuist 대시보드에서 Rust doctest를 포함한 Cargo 테스트 결과를 추적합니다."
}
---
# Rust 테스트 인사이트 {#rust-test-insights}

Tuist는 유닛 테스트, 통합 테스트, doctest를 포함해 `cargo test`의 개별 테스트 결과를 보고합니다. Rust 종속성이나 추가 테스트 러너가 필요하지 않습니다.

> [!IMPORTANT]
> **요구 사항**
>
> - <.localized_link href="/guides/get-started/rust-project">Rust 프로젝트 설정</.localized_link>을 따르세요..

## 테스트 실행 보고 {#report-your-test-runs}

```sh
tuist cargo test --workspace
```

mise Cargo 래퍼가 구성되면 계속 `cargo test`를 입력할 수 있습니다. Cargo는 평소와 동일한 인수, 출력, 종료 코드로 테스트를 컴파일하고 실행합니다. 보고 실패가 테스트 결과를 변경하지는 않습니다.

평소와 같이 패키지를 선택하거나 테스트를 필터링할 수 있습니다.

```sh
tuist cargo test -p store
tuist cargo test authentication
```

## Tuist가 추적하는 항목 {#what-is-tracked}

- 완료된 테스트 스위트의 통과, 실패, 무시된 테스트.
- 유닛 테스트, 통합 테스트 및 doctest.
- 전체 스위트 소요 시간 및 Tuist가 테스트를 자체 프로세스에서 실행할 때의 각 테스트 소요 시간.
- 사용 가능한 브랜치, 커밋, CI 및 러너 메타데이터.

필터링된 테스트와 실패 후 실행되지 않은 테스트는 통과로 보고되지 않습니다. 결과는 **테스트** 대시보드에서 확인할 수 있습니다.

## 지속적 통합 {#continuous-integration}

Tuist는 GitHub Actions, GitLab CI, Bitrise, CircleCI, Buildkite 및 Codemagic을 인식하고 각 실행을 CI 작업에 연결합니다. 다른 CI 시스템에서는 `CI` 환경 변수가 설정된 경우 실행을 CI 실행으로 간주합니다. 대부분의 CI 시스템은 이를 설정하지만, Fly.io Machines처럼 설정하지 않는 환경에서는 직접 설정해야 합니다. 불안정한 테스트 감지는 CI 실행만 비교합니다.

브랜치가 아닌 커밋을 체크아웃하는 작업은 Git에 이름 지정할 브랜치를 남기지 않으므로 해당 실행에는 브랜치가 없습니다. Tuist가 인식하는 CI 시스템에서는 브랜치가 제공업체에서 전달됩니다. 다른 환경에서는 `TUIST_GIT_BRANCH`로 이름을 지정하세요.:

```sh
CI=true TUIST_GIT_BRANCH=main tuist cargo test --workspace
```

## 패키지, 모듈 및 테스트 케이스 {#test-hierarchy}

Tuist는 Cargo 패키지 및 타겟별로 결과를 그룹화합니다. Rust 모듈 경로는 타겟 내의 개별 테스트를 그룹화합니다.

| 대시보드 레이블 | Rust 의미 | 예시 |
| --- | --- | --- |
| 모듈 | Cargo 패키지 및 타겟 | `store::api` |
| 테스트 스위트 | Rust 모듈 경로 | `api::authentication` |
| 테스트 케이스 | 개별 테스트 | `rejects_invalid_token` |

Doctest는 `store::doctest/store`와 같은 별도의 모듈을 사용합니다. 이름에 소스 위치가 포함되므로 예제를 이동하면 식별자가 변경될 수 있습니다.

## Doctest 및 소요 시간 {#cargo-test}

Doctest는 `compile_fail`,, `should_panic` 및 `no_run` 예제를 포함한 일반적인 테스트 명령으로 실행됩니다. Doctest만 실행하려면:

```sh
tuist cargo test --doc
```

Tuist는 코드 커버리지를 수집하거나 격리 또는 선택적 테스팅으로 테스트가 건너뛰어지는 테스트 타겟에서 각 테스트를 독립적인 프로세스로 실행하여 소요 시간을 측정합니다. 그 외의 환경에서는 libtest가 개별 테스트 소요 시간이 아닌 전체 스위트 시간만 보고합니다. 측정되지 않은 소요 시간은 케이스별 소요 시간 이력과 소요 시간 분석에서 제외되지만, 테스트 결과는 여전히 신뢰도 및 실행 횟수 집계에 반영됩니다.

## 보고 제한 {#reporting-limits}

개별 결과는 Cargo/libtest의 기본 출력에서 수집됩니다. `--no-run`,, `--list`, 조용하거나 Cargo-verbose 출력, 대체 형식 또는 캡처되지 않은 테스트 출력을 사용하는 명령은 개별 테스트 보고 없이 정상적으로 실행됩니다. 사용자 지정 하니스, 불완전한 요약, 모호한 타겟 할당 및 과도하게 큰 보고서는 업로드되지 않습니다.

워크스페이스 패키지에 이름이 동일한 통합 타겟이 있는 경우 `-p <package>`로 하나를 선택하세요. 보고는 정확한 워크스페이스 패키지 이름을 지원합니다. 종속성 패키지, 버전 한정 선택기 및 글로브는 정상적으로 실행되지만 보고되지 않습니다. 절대 doctest 경로는 테스트 식별자에서 체크아웃 경로를 제외하기 위해 생략됩니다.

Tuist는 결과를 수집하면서 출력을 스트리밍합니다. 이로 인해 자동 색상 감지에 영향을 미칠 수 있습니다. Cargo가 종료된 후에도 출력 파이프를 열어두는 백그라운드 프로세스는 보고서가 누락되는 원인이 될 수 있지만, Cargo의 종료 상태는 변경하지 않습니다.

## 안정성 및 선택 {#reliability-and-selection}

<.localized_link href="/guides/features/test-insights/flaky-tests/rust">불안정한 테스트 감지 및 격리</.localized_link>를 사용하여 불안정한 테스트를 조사하고 음소거하거나 건너뜁니다. <.localized_link href="/guides/features/test-sharding/rust">테스트 샤딩</.localized_link>은 전체 Cargo 타겟을 CI 워커에 분산시킵니다. <.localized_link href="/guides/features/test-code-coverage/rust">코드 커버리지</.localized_link>를 켜서 테스트 실행의 라인 커버리지를 추적하세요. 커버리지 기반 테스트 선택 및 단일 빌드 배포는 일반 Cargo 테스트 실행에서는 사용할 수 없습니다.

## 문제 해결 {#troubleshooting}

테스트 실행이 대시보드에 표시되지 않으면 디버그 출력을 활성화하여 보고서가 전송되지 않은 이유를 확인하세요.

```sh
TUIST_DEBUG=1 tuist cargo test --workspace
```
